#!/usr/bin/env bash
# Canh chừng production từ NGOÀI Fly.
#
# Sự cố 28/8/2026: backend chết lúc 10:47 UTC, tới 11:00 mới biết — và biết được
# là vì tình cờ gọi API, không phải vì có cảnh báo. 29 phút không ai hay.
#
# Chạy trên máy của sếp qua launchd, độc lập hoàn toàn với Fly: Fly sập cả cụm
# thì thứ này vẫn chạy và vẫn kêu.
#
#   XSGO_ALERT_WEBHOOK=<url>  (tuỳ chọn) đẩy cảnh báo ra Slack/Discord/ntfy
#   XSGO_HEALTH_URL=<url>     (mặc định production)
set -uo pipefail

URL=${XSGO_HEALTH_URL:-https://xs-go-server.fly.dev/health}
DIR=${XSGO_MON_DIR:-$HOME/.xs_go_monitor}
NGUONG=${XSGO_FAIL_THRESHOLD:-2}     # số lần hỏng LIÊN TIẾP mới kêu
TIMEOUT=${XSGO_TIMEOUT:-15}

# Hỏng CHẬP CHỜN: đủ nhiều trong một cửa sổ, dù không lần nào liên tiếp.
#
# Sự cố 14/9: 58 lần `/health` trả 000 rải suốt ngày, nhưng LUÔN hỏng đúng một
# lần rồi tự khỏi. Ngưỡng "2 lần liên tiếp" không bao giờ chạm, nên chuông im
# suốt — sếp phải tự nhìn ra app mở không lên. Với học viên thì một lần hỏng
# là một lần không vào được app; chúng không cần liên tiếp mới đau.
#
# Ngưỡng chọn bằng ĐO trên 8.015 lần kiểm (28/8–14/9), không đoán: 4/60 phút
# im trên mọi ngày lành (7, 10, 11, 12, 13/9) và kêu đúng mọi ngày hỏng
# (8/9, 9/9, 14/9).
CHAP_CHON_SO=${XSGO_FLAKY_COUNT:-4}
CHAP_CHON_PHUT=${XSGO_FLAKY_WINDOW_MIN:-60}

mkdir -p "$DIR"
DEM="$DIR/consecutive_failures"
DAKEU="$DIR/alerted"
DAKEU_CC="$DIR/alerted_flaky"
LOG="$DIR/health.log"

ghi(){ printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >> "$LOG"; }

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
keu(){ # $1=mức $2=tiêu đề $3=nội dung
  ghi "ALERT $2 — $3"
  bash "$HERE/notify.sh" "$1" "$2" "$3" || true
}

# Backup quá cũ cũng là sự cố — chỉ là loại chậm. Kiểm mỗi ngày một lần.
kiem_backup_cu(){
  local out=${XSGO_BACKUP_DIR:-$HOME/xs_go_backups}
  local moc="$DIR/backup_age_alerted"
  # đã kêu trong 24h thì thôi
  [ -f "$moc" ] && [ $(( $(date +%s) - $(stat -f %m "$moc" 2>/dev/null || echo 0) )) -lt 86400 ] && return 0
  local moi
  moi=$(ls -1t "$out"/KNOWN_GOOD_*.db 2>/dev/null | head -1)
  if [ -z "$moi" ]; then
    keu warning "XS GO: chưa có backup nào" "Không tìm thấy bản KNOWN_GOOD nào trong $out"
    touch "$moc"; return 0
  fi
  local tuoi=$(( ( $(date +%s) - $(stat -f %m "$moi") ) / 3600 ))
  if [ "$tuoi" -gt "${XSGO_BACKUP_MAX_AGE_H:-36}" ]; then
    keu warning "XS GO: backup quá cũ" "Bản known-good mới nhất đã $tuoi giờ tuổi — lịch backup có thể đã chết"
    touch "$moc"
  fi
}

# Đếm số lần FAIL trong cửa sổ gần đây, đọc từ chính nhật ký.
#
# Dùng nhật ký chứ không giữ bộ đếm riêng: bộ đếm riêng thì mỗi lần máy ngủ
# dậy hay launchd nạp lại là mất, còn nhật ký thì không.
dem_chap_chon(){
  local mocc
  mocc=$(date -u -v-"${CHAP_CHON_PHUT}"M '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null) || return 0
  awk -v moc="$mocc" '$2=="FAIL" && $1>=moc' "$LOG" 2>/dev/null | wc -l | tr -d ' '
}

MA=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$URL" 2>/dev/null)
n=$(cat "$DEM" 2>/dev/null || echo 0)

if [ "$MA" = "200" ]; then
  ghi "OK 200"
  # Vừa sống lại sau khi đã kêu -> báo phục hồi, đừng để sếp phải tự đoán.
  if [ -f "$DAKEU" ]; then
    keu info "XS GO đã sống lại" "$URL trả 200 trở lại sau $n lần hỏng liên tiếp"
    rm -f "$DAKEU"
  fi
  echo 0 > "$DEM"
  # Hết chập chờn thì gỡ cờ, để lần sau còn kêu được.
  if [ -f "$DAKEU_CC" ] && [ "$(dem_chap_chon)" -eq 0 ]; then
    keu info "XS GO hết chập chờn" \
      "$URL sạch suốt $CHAP_CHON_PHUT phút qua"
    rm -f "$DAKEU_CC"
  fi
  kiem_backup_cu
  exit 0
fi

n=$((n+1)); echo "$n" > "$DEM"
ghi "FAIL mã=$MA (lần $n liên tiếp)"

if [ "$n" -ge "$NGUONG" ] && [ ! -f "$DAKEU" ]; then
  keu urgent "XS GO backend CHẾT" "$URL trả '$MA' $n lần liên tiếp"
  touch "$DAKEU"   # chỉ kêu MỘT lần cho mỗi lần sập, không spam
fi

# Chập chờn: không sập hẳn nhưng học viên vẫn mở không lên.
cc=$(dem_chap_chon)
if [ "${cc:-0}" -ge "$CHAP_CHON_SO" ] && [ ! -f "$DAKEU" ] \
   && [ ! -f "$DAKEU_CC" ]; then
  keu urgent "XS GO CHẬP CHỜN" \
    "$URL hỏng $cc lần trong $CHAP_CHON_PHUT phút qua (không liên tiếp nên cổng 'sập hẳn' không chạm). Học viên mở app có lúc không lên."
  touch "$DAKEU_CC"
fi
exit 1
