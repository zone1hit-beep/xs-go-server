#!/usr/bin/env bash
# CỔNG AN TOÀN TRƯỚC DEPLOY — cửa nhận bản dịch từ worker miễn phí (§13).
#
# Chạy TOÀN BỘ ở máy này. Không đụng production: không SSH, không SFTP, không
# ghi DB, không deploy. Việc của nó là trả lời một câu duy nhất — "đem lên có
# an toàn không" — và trả lời bằng bằng chứng, không bằng cảm giác.
#
#   bash scripts/ci/predeploy_gate.sh
#
# Mã thoát khác 0 = KHÔNG được deploy.
set -uo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/development/flutter/bin:$PATH"

RC=0
DAT() { printf '  ✓ %s\n' "$1"; }
TRUOT() { printf '  ✗ %s\n' "$1"; RC=1; }
MUC() { printf '\n== %s ==\n' "$1"; }

MUC "1. Cây mã sạch và có điểm lùi"
if [ -z "$(git status --porcelain)" ]; then
  DAT "không có thay đổi chưa commit"
else
  TRUOT "còn thay đổi chưa commit — deploy thứ không có trong git là không lùi được"
fi
LUI=$(git rev-parse --short HEAD)
echo "     điểm lùi: $LUI ($(git branch --show-current))"

MUC "2. Di trú phải THUẦN THÊM MỚI"
# Vì sao canh: sự cố hỏng DB hồi 13/8 bắt đầu từ một thao tác ghi đè. Bảng mới
# thì thêm bao nhiêu cũng được; UPDATE/DROP/ALTER chạy lúc khởi động thì không.
MOI=$(git diff "origin/$(git branch --show-current)...HEAD" -- lib/db.dart 2>/dev/null \
      || git show HEAD -- lib/db.dart)
# DROP / ALTER ... DROP: cấm tuyệt đối, không có ngoại lệ nào.
if echo "$MOI" | grep -E '^\+' | grep -qiE '\b(DROP TABLE|DROP INDEX|DROP COLUMN|ALTER TABLE .* DROP)\b'; then
  TRUOT "di trú có lệnh DROP"
else
  DAT "không có DROP trong phần thêm"
fi
# DELETE FROM: chỉ cho phép trên BẢNG SỔ SÁCH SUY RA ĐƯỢC — mất một dòng thì
# hệ thống tự dựng lại, không mất nội dung bài học của ai. Bảng nào vào danh
# sách này là một quyết định phải nhìn thấy được bằng mắt, nên nó nằm ở đây
# chứ không nằm rải rác trong mã.
#
#   translation_qa_quarantine — ô đã trượt bộ kiểm, chờ dịch lại. Xoá một dòng
#   nghĩa là ô đó thôi được phát ra dịch lại; bản dịch và dấu vết QA không đụng
#   tới. Dựng lại được bằng một lượt chạy qa_backfill.py.
CHO_XOA='translation_qa_quarantine'
XAU=$(echo "$MOI" | grep -E '^\+' | grep -ioE 'DELETE FROM [a-z_]+' \
      | awk '{print $3}' | sort -u | grep -vxE "$CHO_XOA" || true)
if [ -z "$XAU" ]; then
  DAT "DELETE FROM chỉ chạm bảng sổ sách suy ra được"
else
  TRUOT "DELETE FROM chạm bảng CHỨA NỘI DUNG: $(echo "$XAU" | tr '\n' ' ')"
fi
if echo "$MOI" | grep -E '^\+' | grep -q 'CREATE TABLE IF NOT EXISTS translation_submissions'; then
  DAT "bảng mới tạo theo kiểu IF NOT EXISTS"
else
  echo "     (không thấy bảng mới trong diff — có thể đã commit từ trước)"
fi

MUC "3. Không còn đường trỏ ra ngoài repo (§11)"
if grep -rqiE 'antigravity|/Users/[A-Za-z0-9._-]+/' lib/ bin/; then
  TRUOT "còn đường dẫn máy cá nhân hoặc Antigravity trong lib/ bin/"
else
  DAT "lib/ và bin/ sạch"
fi

MUC "4. Không lộ khoá"
if bash scripts/ci/scan_secrets.sh >/dev/null 2>&1; then
  DAT "quét khoá: sạch"
else
  TRUOT "quét khoá báo có vấn đề — chạy scripts/ci/scan_secrets.sh để xem"
fi

MUC "5. Phân tích tĩnh"
if dart analyze lib/ bin/ 2>&1 | tail -1 | grep -q "No issues found"; then
  DAT "dart analyze sạch"
else
  TRUOT "dart analyze có lỗi"
fi

MUC "6. Toàn bộ test máy chủ"
KQ=$(dart test 2>&1 | tail -1)
if echo "$KQ" | grep -q "All tests passed"; then
  DAT "$KQ"
else
  TRUOT "$KQ"
fi

MUC "7. Test của worker (bộ kiểm đã chứng nhận)"
for t in test_validators.py test_worker.py test_router.py \
         test_cost_guard.py test_locale_isolate.py \
         test_locale_disabled.py test_do_trang_thai.py test_idempotency.py \
         test_qa_backfill.py; do
  if python3 "scripts/translation/$t" >/dev/null 2>&1; then
    DAT "$t"
  else
    TRUOT "$t"
  fi
done

MUC "7b. Công cụ kiểm toán furigana"
# Định nghĩa "thiếu furigana" phải khớp từng chữ giữa Python và Dart. Lệch một
# chỗ là công cụ đo và máy chủ báo hai con số, và không ai biết bên nào đúng.
if python3 scripts/test_furigana_audit.py >/dev/null 2>&1; then
  DAT "test_furigana_audit.py"
else
  TRUOT "test_furigana_audit.py"
fi

MUC "8. Cờ tính năng mặc định TẮT"
# Deploy mà cửa mở sẵn thì không còn là deploy có kiểm soát. Cửa phải đóng cho
# tới khi sếp bật bằng tay.
if [ "${TRANSLATION_FREE_WORKER_ENABLED:-}" = "1" ]; then
  TRUOT "biến môi trường đang bật ở shell này — đừng deploy kèm cờ bật"
else
  DAT "TRANSLATION_FREE_WORKER_ENABLED chưa bật"
fi
if [ "${FURIGANA_STRICT_GATE:-}" = "1" ]; then
  TRUOT "FURIGANA_STRICT_GATE đang bật ở shell này — siết cổng phải là một cú gạt riêng, SAU khi drain xong"
else
  DAT "FURIGANA_STRICT_GATE chưa bật (siết cổng sau khi drain)"
fi
if grep -q "translationIntakeEnabled?.call() ?? false" lib/job_queue.dart; then
  DAT "mặc định trong code là ĐÓNG (fail-closed)"
else
  TRUOT "mặc định trong code không phải fail-closed"
fi

MUC "9. Khói: dựng máy chủ thật ở localhost"
# Cửa worker phải fail-closed khi chưa đặt token — đây là thứ chỉ chạy thật mới
# biết, vì nó phụ thuộc biến môi trường lúc khởi động.
PORT=8791
DB=$(mktemp -d)/smoke.db
# Secret dùng một lần cho lần chạy này. Máy chủ CỐ Ý từ chối khởi động nếu
# thiếu — đó là nếp đúng, nên ở đây sinh tạm một chuỗi ngẫu nhiên chứ không nới
# nếp ra. Không in nó ra, và nó chết theo tiến trình.
SMOKE_JWT=$(openssl rand -hex 32)
env -u XSGO_WORKER_TOKEN -u TRANSLATION_FREE_WORKER_ENABLED \
  XSGO_JWT_SECRET="$SMOKE_JWT" XSGO_DB="$DB" PORT=$PORT \
  dart run bin/server.dart >/tmp/xsgo_smoke.log 2>&1 &
SV=$!
unset SMOKE_JWT
for _ in $(seq 1 40); do
  curl -fsS "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && break
  sleep 0.5
done
M=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
      "http://127.0.0.1:$PORT/worker/video-jobs/1/translations" \
      -H 'content-type: application/json' -d '{}')
[ "$M" = "403" ] && DAT "chưa có token worker ⇒ 403 (fail-closed)" \
                 || TRUOT "chưa có token worker mà trả $M, đáng lẽ 403"
M=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/health")
[ "$M" = "200" ] && DAT "/health 200" || TRUOT "/health trả $M"
kill $SV 2>/dev/null; wait $SV 2>/dev/null

# Lần hai: CÓ token worker nhưng cờ TẮT ⇒ cửa phải coi như không tồn tại (404).
# Đây là bằng chứng cho đường lùi: gỡ cờ là cửa đóng, không cần deploy lại.
PORT2=8792
SMOKE_JWT=$(openssl rand -hex 32)
SMOKE_WT=$(openssl rand -hex 24)
env -u TRANSLATION_FREE_WORKER_ENABLED \
  XSGO_JWT_SECRET="$SMOKE_JWT" XSGO_WORKER_TOKEN="$SMOKE_WT" \
  XSGO_DB="$DB.2" PORT=$PORT2 \
  dart run bin/server.dart >/tmp/xsgo_smoke2.log 2>&1 &
SV2=$!
for _ in $(seq 1 40); do
  curl -fsS "http://127.0.0.1:$PORT2/health" >/dev/null 2>&1 && break
  sleep 0.5
done
M=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
      "http://127.0.0.1:$PORT2/worker/video-jobs/1/translations" \
      -H 'content-type: application/json' -H "x-worker-token: $SMOKE_WT" -d '{}')
[ "$M" = "404" ] && DAT "có token nhưng cờ tắt ⇒ 404 (đường lùi chạy được)" \
                 || TRUOT "cờ tắt mà cửa trả $M, đáng lẽ 404"
# Cửa cũ vẫn phải sống: gắn thêm cửa mới không được làm hỏng hàng đợi sẵn có.
M=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
      "http://127.0.0.1:$PORT2/worker/jobs/claim" \
      -H 'content-type: application/json' -H "x-worker-token: $SMOKE_WT" \
      -d '{"workerId":"khoi"}')
[ "$M" = "204" ] && DAT "hàng đợi cũ vẫn chạy (204 = rỗng)" \
                 || TRUOT "/worker/jobs/claim trả $M, đáng lẽ 204"
kill $SV2 2>/dev/null; wait $SV2 2>/dev/null
unset SMOKE_JWT SMOKE_WT

MUC "KẾT LUẬN"
if [ $RC -eq 0 ]; then
  echo "  ĐẠT — được phép deploy. Điểm lùi: $LUI"
  echo "  Sau deploy, cửa vẫn ĐÓNG cho tới khi bật cờ bằng tay."
else
  echo "  TRƯỢT — KHÔNG deploy."
fi
exit $RC
