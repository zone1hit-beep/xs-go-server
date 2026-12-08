#!/usr/bin/env bash
# Backup production an toàn cho SQLite trên Fly.
#
# KHÔNG BAO GIỜ copy file DB đang được ghi. Sự cố 28/8/2026 bắt đầu đúng từ chỗ
# đó: một file tải lên bị đứt giữa chừng rồi bị copy đè lên /data/xs_go.db.
#
# Cách làm ở đây:
#   1. chụp snapshot volume (nguyên tử, ở tầng khối)
#   2. phục hồi snapshot ra MỘT VOLUME TẠM
#   3. trên volume tạm KHÔNG có tiến trình nào ghi -> copy lúc này mới an toàn
#   4. chạy cổng nghiệm thu; chỉ PASS mới được gọi KNOWN_GOOD
#   5. dọn tài nguyên tạm, GIỮ bản sao + manifest
#
# Production không bị đụng vào ở bất kỳ bước nào.
set -euo pipefail

APP=${APP:-xs-go-server}
REGION=${REGION:-sjc}
FLY=${FLY:-$HOME/.fly/bin/flyctl}
OUT=${OUT:-$HOME/xs_go_backups}
IMG=${IMG:-}
KEEP=${KEEP:-7}

log(){ printf '  %s\n' "$*"; }
die(){ printf '  LỖI: %s\n' "$*" >&2; exit 1; }

# Token RIÊNG cho vận hành, phạm vi đúng app này. KHÔNG dùng token cá nhân của
# sếp trong automation: thu hồi một công cụ không được kéo sập mọi đường vào.
OPS=${XSGO_OPS_DIR:-$HOME/.xs_go_ops}
[ -n "${FLY_API_TOKEN:-}" ] || {
  [ -f "$OPS/fly_ops_token" ] || die "thiếu $OPS/fly_ops_token"
  FLY_API_TOKEN=$(cat "$OPS/fly_ops_token"); export FLY_API_TOKEN
}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
bao(){ bash "$HERE/notify.sh" "$@" || true; }
die(){ printf '  LỖI: %s\n' "$*" >&2; bao urgent "XS GO: BACKUP HỎNG" "$*"; exit 1; }

# CHỜ MẠNG trước khi bắt đầu.
#
# Hai lượt hỏng 29-30/8 không phải lỗi mã và cũng không phải token: nhật ký ghi
# `dial tcp: lookup api.fly.io: no such host`. Máy chạy lúc 03:15, lúc đó Mac
# vừa thức hoặc Wi-Fi chưa lên, nên flyctl in lỗi ra stderr, stdout rỗng, và
# python nghẹn với `JSONDecodeError` — một thông báo chẳng nói gì về nguyên
# nhân thật. Backup hằng ngày không được hỏng chỉ vì mạng chậm vài phút.
cho_mang(){
  local i
  for i in $(seq 1 30); do
    if /usr/bin/nc -z -G 5 api.fly.io 443 >/dev/null 2>&1; then
      [ "$i" -gt 1 ] && log "mạng đã lên sau $((i*10))s"
      return 0
    fi
    sleep 10
  done
  die "KHÔNG CÓ MẠNG sau 5 phút — không gọi được api.fly.io. Backup bỏ lượt \
này, bản KNOWN_GOOD cũ vẫn nguyên."
}
cho_mang

# Gọi flyctl và KIỂM mã thoát trước khi parse.
#
# `set -o pipefail` bắt được lỗi, nhưng thứ sếp đọc lại là traceback Python.
# Ở đây tách hai bước để câu báo lỗi nói đúng chuyện gì xảy ra.
fly_json(){
  local ra ma
  # `2>&1` gộp cả stderr vào, mà flyctl hay in cảnh báo ra stderr:
  # "Warning: Metrics send issue: ... lookup flyctl-metrics.fly.dev: no such
  # host". Dòng đó đứng TRƯỚC JSON và làm `json.load` chết với "Extra data",
  # rồi log đầy traceback che mất lỗi thật. Tách stderr ra riêng.
  local loi
  loi=$(mktemp)
  ra=$("$FLY" "$@" --json 2>"$loi"); ma=$?
  if [ $ma -ne 0 ] || [ -z "$ra" ]; then
    die "flyctl $1 $2 thất bại (mã $ma): $(head -c 200 "$loi"; rm -f "$loi")"
  fi
  rm -f "$loi"
  printf '%s' "$ra"
}
mkdir -p "$OUT/manifests"

STAMP=$(date -u '+%Y%m%dT%H%M%SZ')

# Lấy JSON về BIẾN trước, parse sau — cố ý KHÔNG pipe thẳng flyctl vào python3.
#
# `die` bên trong `$(...)` chạy ở subshell, nên `exit` của nó chỉ giết subshell
# chứ không giết script. Pipeline thì hai vế chạy song song: python3 vẫn đọc
# stdin rỗng và phun JSONDecodeError NGAY SAU câu báo lỗi tử tế. Log nào
# thường xuyên có traceback thì người ta thôi đọc, và lần hỏng thật trôi qua.
# Tách hai bước thì `set -e` cắt ở lượt gán, python3 không bao giờ được gọi.
# Volume của MÁY CHẠY APP, không phải "volume đầu tiên có gắn máy nào đó".
#
# Sự cố 20/9: app có NĂM volume cùng tên `data` — rác từ những lượt sao lưu
# trước không dọn được máy tạm. Bản cũ lấy volume đầu tiên có
# `attached_machine_id`, và nó vớ đúng một volume tạm đang gắn máy tạm sót
# lại. Từ 17/9 mọi bản sao là ảnh chụp của MỘT BẢN DB CŨ.
#
# Bằng chứng: job id trong bản sao tụt từ 1379 về 473. Xoá video không làm
# mất id của gần một nghìn việc đã chạy — đó là trạng thái cũ, không phải
# mất dữ liệu. Production vẫn nguyên (video 461/462 còn sống).
#
# Cổng nghiệm thu BẮT ĐƯỢC (báo FAIL hai ngày liền) nhưng quy sai nguyên
# nhân: nó nói "mất dữ liệu production", thật ra là "bản sao lấy nhầm
# volume". Một cảnh báo đúng mà chỉ sai chỗ vẫn dẫn người đọc đi nhầm đường.
MAY_APP=$("$FLY" machine list -a "$APP" --json 2>/dev/null | python3 -c "
import sys, json
ms = json.load(sys.stdin)
# Máy CỦA APP: process group 'app' và đang chạy. Máy tạm của backup có tên
# 'backup-*' và không thuộc nhóm này.
for m in ms:
    cfg = m.get('config') or {}
    meta = cfg.get('metadata') or {}
    if meta.get('fly_process_group') == 'app' and m.get('state') == 'started':
        print(m['id']); break")
[ -n "$MAY_APP" ] || die "không tìm được máy đang chạy app"
log "máy app: $MAY_APP"

RA_VOL=$(fly_json volumes list -a "$APP")
VOL_PROD=$(printf '%s' "$RA_VOL" | MAY="$MAY_APP" python3 -c "
import sys, json, os
may = os.environ['MAY']
for v in json.load(sys.stdin):
    if v.get('attached_machine_id') == may:
        print(v['id']); break")
[ -n "$VOL_PROD" ] || die "không tìm được volume gắn máy app $MAY_APP"
log "volume production: $VOL_PROD (gắn máy app $MAY_APP)"

log "1/5 chụp snapshot"
# Lấy ĐÚNG snapshot của lượt chạy NÀY, không phải "cái mới nhất".
#
# Bản cũ: tạo snapshot → ngủ cứng 25 giây → lấy created_at lớn nhất. Ngày
# 3/9/2026 snapshot vừa tạo chưa kịp hiện trong danh sách, nên nó lấy một
# snapshot cũ hơn BA TIẾNG — chụp trước lượt khôi phục v329 — rồi báo rằng
# production vẫn thiếu 1.181 câu, trong khi dữ liệu đã đúng từ lâu. Một phép
# đo nói dối nguy hiểm hơn một phép đo hỏng: không ai nghĩ tới việc nghi ngờ nó.
#
# `snapshot_moi.py` chờ đúng ID mới xuất hiện và HỎNG HẲN nếu không thấy.
T0_ISO=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
SNAP=$(FLY="$FLY" python3 "$HERE/snapshot_moi.py" "$VOL_PROD" "$T0_ISO") \
  || die "không xác định được snapshot của lượt chạy này: $SNAP"
[ -n "$SNAP" ] || die "không lấy được snapshot"
log "    snapshot: $SNAP  (tạo sau $T0_ISO)"

# Khẳng định danh tính trước khi phục hồi: volume phải là volume ĐANG GẮN máy,
# và snapshot phải thuộc đúng volume ấy. Lệch một trong hai ⇒ dừng.
RA_KIEM=$(fly_json volumes snapshots list "$VOL_PROD")
printf '%s' "$RA_KIEM" | SNAP="$SNAP" python3 -c "
import sys,json,os
c=[s for s in json.load(sys.stdin) if s.get('id')==os.environ['SNAP']]
sys.exit(0 if c else 1)" \
  || die "snapshot $SNAP không thuộc volume $VOL_PROD — DỪNG"

TMPVOL=""; TMPMACH=""
don_dep(){
  [ -n "$TMPMACH" ] && "$FLY" machine destroy "$TMPMACH" -a "$APP" --force >/dev/null 2>&1 || true
  [ -n "$TMPVOL" ] && "$FLY" volumes destroy "$TMPVOL" -a "$APP" --yes >/dev/null 2>&1 || true
}
trap don_dep EXIT

log "2/5 phục hồi ra volume tạm"
RA_TAO=$(fly_json volumes create data -a "$APP" --region "$REGION" --size 1 \
  --snapshot-id "$SNAP" --yes)
TMPVOL=$(printf '%s' "$RA_TAO" | python3 -c "import sys,json;print(json.load(sys.stdin)['id'])")
log "    volume tạm: $TMPVOL"

# Chỉ hỏi Fly khi CHƯA biết image — giữ nguyên điều kiện của bản cũ.
if [ -z "$IMG" ]; then
  RA_MAY=$(fly_json machine list -a "$APP")
  IMG=$(printf '%s' "$RA_MAY" | python3 -c "
import sys,json
ms=[m for m in json.load(sys.stdin) if m.get('image_ref')]
r=ms[0]['image_ref']
print('registry.fly.io/'+r['repository'].split('/')[-1]+':'+r['tag'])")
fi
log "    image: $IMG"

log "3/5 gắn volume tạm vào máy tạm (không chạy server)"
# `machine run` không có --json; lấy id từ dòng "Machine ID:".
TMPMACH=$("$FLY" machine run "$IMG" 900 --entrypoint /bin/sleep \
  -a "$APP" --region "$REGION" --name "backup-$STAMP" \
  -v "$TMPVOL:/data" 2>&1 | sed -n 's/.*Machine ID: *\([a-f0-9]*\).*/\1/p' | head -1)
[ -n "$TMPMACH" ] || die "không dựng được máy tạm"
log "    máy tạm: $TMPMACH"
sleep 8

log "4/5 kéo bản sao TĨNH về"
DB="$OUT/xs_go_$STAMP.db"
# Kiểm mã thoát: kéo hỏng mà im lặng thì bước nghiệm thu sau đó báo
# "không mở nổi", và người đọc đi soi nhầm dữ liệu thay vì soi đường truyền.
"$FLY" ssh sftp get /data/xs_go.db      "$DB"      -a "$APP" --machine "$TMPMACH" >/dev/null \
  || die "kéo /data/xs_go.db thất bại"
[ -s "$DB" ] || die "kéo về nhưng tệp rỗng: $DB"
"$FLY" ssh sftp get /data/xs_go.db-wal  "$DB-wal"  -a "$APP" --machine "$TMPMACH" >/dev/null 2>&1 || true
# Gộp WAL vào file chính -> bản sao đứng một mình, mở được ở bất cứ đâu.
# Gộp WAL rồi mới xoá. Xoá -wal mà chưa gộp là vứt các giao dịch cuối.
sqlite3 "$DB" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null \
  || die "gộp WAL thất bại — KHÔNG xoá -wal, giữ nguyên để soi"
rm -f "$DB-wal" "$DB-shm"
# checkpoint tạo lại -shm; dọn lần nữa cho bản sao đứng một mình.
rm -f "$DB-shm"

log "5/5 nghiệm thu"
BASE="$OUT/manifests/baseline.json"
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if python3 "$HERE/backup_verify.py" "$DB" \
     ${BASE:+--baseline "$BASE"} \
     --write-manifest "$OUT/manifests/$STAMP.json"; then
  mv "$DB" "$OUT/KNOWN_GOOD_$STAMP.db"
  cp "$OUT/manifests/$STAMP.json" "$BASE"
  log "==> KNOWN_GOOD: $OUT/KNOWN_GOOD_$STAMP.db"
else
  mv "$DB" "$OUT/FAILED_$STAMP.db"
  log "==> FAIL — giữ lại để soi: $OUT/FAILED_$STAMP.db"
  log "    KHÔNG cập nhật mốc. Bản KNOWN_GOOD cũ vẫn nguyên."
  bao urgent "XS GO: BACKUP KHÔNG ĐẠT" \
     "Bản $STAMP trượt cổng nghiệm thu. Mốc và bản known-good cũ giữ nguyên. Vào soi FAILED_$STAMP.db"
  exit 1
fi

# Dọn bản cũ nhưng KHÔNG BAO GIỜ xoá bản known-good cuối cùng.
cnt=$(ls -1 "$OUT"/KNOWN_GOOD_*.db 2>/dev/null | wc -l | tr -d ' ')
if [ "$cnt" -gt "$KEEP" ]; then
  ls -1t "$OUT"/KNOWN_GOOD_*.db | tail -n +$((KEEP+1)) | while read -r f; do
    log "    dọn bản cũ: $(basename "$f")"; rm -f "$f"
  done
fi
log "còn giữ $(ls -1 "$OUT"/KNOWN_GOOD_*.db 2>/dev/null | wc -l | tr -d ' ') bản known-good"
