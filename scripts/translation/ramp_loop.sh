#!/usr/bin/env bash
# Chạy worker nhiều lượt cho ĐÚNG một video, tới khi xong hoặc hết tiến triển.
#
# Vì sao cần vòng lặp: trần Groq là 8.000 token/phút, nên mỗi lượt chạy chỉ ghi
# được vài trăm ô rồi hoãn. Video 300 có 929 câu (~4.400 ô còn thiếu), nên phải
# chạy lại nhiều lượt. Mỗi lượt đều GIỮ NGUYÊN công đã làm.
#
# Điểm dừng an toàn:
#   • job đã sang CHỜ DUYỆT (xong)
#   • hai lượt liên tiếp không ghi thêm ô nào (hết tiến triển)
#   • có tín hiệu tính tiền (dừng ngay)
#   • hết trần số lượt
set -u
cd "$(dirname "$0")"
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
export XSGO_SERVER_URL=${XSGO_SERVER_URL:-https://xs-go-server.fly.dev}
export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)

VIDEO=${1:?can video id}
TRAN=${2:-20}
khong_tien=0
tong=0

for i in $(seq 1 "$TRAN"); do
  # Giữ log ĐẦY ĐỦ từng lượt: bản trước chỉ in dòng tổng, nên khi con số trông
  # sai thì không có gì để soi — phải đoán. Đoán là thứ đang cố tránh.
  LOG="/tmp/ramp_${VIDEO}_$(printf '%02d' "$i").log"
  python3 -u translate_worker.py --max-jobs 1 --video "$VIDEO" > "$LOG" 2>&1
  OUT=$(cat "$LOG")
  GHI=$(printf '%s' "$OUT" | grep -oE 'ghi [0-9]+ ô' | grep -oE '[0-9]+' | awk '{s+=$1} END {print s+0}')
  tong=$((tong + GHI))
  KQ=$(printf '%s' "$OUT" | grep -oE '→ .*' | tail -1)
  printf '  lượt %2d: +%-4s ô (cộng dồn %s)  %s\n' "$i" "$GHI" "$tong" "$KQ"

  case "$OUT" in
    *MUI_TRA_TIEN*) echo "  DỪNG: có tín hiệu tính tiền"; break ;;
    *XONG*)         echo "  XONG: job đã sang CHỜ DUYỆT"; break ;;
    *BO_QUA*)       echo "  DỪNG: không còn việc của video $VIDEO"; break ;;
  esac
  if [ "$GHI" -eq 0 ]; then
    khong_tien=$((khong_tien + 1))
    [ "$khong_tien" -ge 2 ] && { echo "  DỪNG: hai lượt liền không tiến triển"; break; }
  else
    khong_tien=0
  fi
  sleep 5
done
echo "  tổng ô ghi được cả vòng: $tong"
