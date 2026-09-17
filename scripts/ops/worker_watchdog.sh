#!/usr/bin/env bash
# Canh NHỊP TIM của worker dịch, giết nếu nó kẹt.
#
# Vì sao cần dù đã có `KeepAlive`: launchd chỉ biết tiến trình CÒN hay MẤT.
# Ngày 16–17/9 worker treo 19 giờ 6 phút trong `_ssl__SSLSocket_read` —
# tiến trình còn sống nguyên nên launchd không đụng tới, log im vì `tail` chỉ
# xả khi tiến trình thoát, và không ai biết cho tới khi sếp hỏi "sao không
# thấy dịch".
#
# "Còn sống" không phải "đang làm việc". Thứ duy nhất đáng tin là dấu thời
# gian CÓ TIẾN LÊN.
#
# Giết xong thì thôi — `KeepAlive` của launchd lo phần dựng lại. Ở đây chỉ
# làm đúng một việc mà launchd không làm được: nhận ra kẹt.
set -uo pipefail

NHIP=${XSGO_NHIP_TIM:-$HOME/.xsgo_worker/dich_nhiptim}
# Bao lâu không đập nhịp thì coi là kẹt.
#
# Một lượt bình thường: 6 việc, mỗi việc vài lô, mỗi lô một lượt gọi nhà cung
# cấp. Chuông SIGALRM đã cắt mọi lượt gọi ở 210 giây, nên một nhịp KHÔNG BAO
# GIỜ nên cách nhau quá vài phút. 12 phút là rộng rãi mà vẫn bắt được kẹt
# trong vòng một phần tư giờ thay vì 19 tiếng.
GIA=${XSGO_NHIP_TOI_DA_GIAY:-720}
DIR=${XSGO_MON_DIR:-$HOME/.xs_go_monitor}
LOG="$DIR/watchdog.log"
mkdir -p "$DIR"

ghi(){ printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >> "$LOG"; }
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
keu(){ ghi "ALERT $1 — $2"; bash "$HERE/notify.sh" urgent "$1" "$2" || true; }

# Không có tiến trình worker ⇒ không có gì để canh. KHÔNG kêu: worker có thể
# đang được bảo trì, và một cảnh báo kêu mỗi hai phút thì thành tiếng ồn.
if ! pgrep -f 'translate_worker\.py' >/dev/null; then
  ghi "không có worker đang chạy — bỏ qua"; exit 0
fi

# Chưa có tệp nhịp ⇒ worker vừa khởi động, chưa kịp đập. Cho nó một nhịp.
[ -f "$NHIP" ] || { ghi "chưa có tệp nhịp (worker vừa dậy?) — bỏ qua"; exit 0; }

# Đọc CẢ PID từ nhịp tim, và chỉ giết đúng pid đó.
#
# Bản đầu dùng `pgrep -f translate_worker.py | head -1` — bắt tiến trình đầu
# tiên trùng TÊN. Thử trong hộp cát ngày 17/9, nó giết luôn worker THẬT đang
# chạy còn tiến trình giả thì sống nhăn. Một bộ canh giết nhầm còn tệ hơn
# không có bộ canh.
#
# Nhịp tim tự khai pid của chính nó, nên đó là địa chỉ duy nhất đúng.
LUC=$(python3 -c "
import json
try:
    d=json.load(open('$NHIP'))
    print(int(d.get('luc',0)), int(d.get('pid',0)), d.get('dang_lam','?'), sep='|')
except Exception:
    print('0|0|đọc lỗi')
" 2>/dev/null)
T=${LUC%%|*}; R=${LUC#*|}; PID=${R%%|*}; VIEC=${R#*|}
[ -z "$T" ] && T=0
[ -z "$PID" ] && PID=0
TUOI=$(( $(date +%s) - T ))

if [ "$TUOI" -lt "$GIA" ]; then
  ghi "OK nhịp $TUOI giây — $VIEC"
  exit 0
fi

# Pid trong nhịp phải CÒN SỐNG và phải ĐÚNG là worker dịch. Thiếu một trong
# hai thì không giết gì cả — thà bỏ lỡ một lần kẹt còn hơn giết nhầm.
if [ "$PID" -le 1 ] || ! kill -0 "$PID" 2>/dev/null; then
  ghi "nhịp cũ $TUOI giây nhưng pid $PID không còn — worker đã tự thay, bỏ qua"
  exit 0
fi
if ! ps -p "$PID" -o command= 2>/dev/null | grep -q 'translate_worker\.py'; then
  ghi "pid $PID KHÔNG phải worker dịch — KHÔNG giết"
  exit 0
fi

ghi "KẸT: nhịp đã $TUOI giây (ngưỡng $GIA) — $VIEC · giết pid $PID"
kill "$PID" 2>/dev/null
sleep 5
if kill -0 "$PID" 2>/dev/null; then
  ghi "  không chết bằng TERM — dùng KILL"
  kill -9 "$PID" 2>/dev/null
fi
keu "XS GO: worker dịch KẸT, đã giết" \
    "Nhịp tim đứng $((TUOI/60)) phút ở bước \"$VIEC\". Đã giết pid $PID; launchd sẽ dựng lại. Kẹt kiểu này KeepAlive không thấy được vì tiến trình vẫn sống."
exit 1
