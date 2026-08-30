#!/usr/bin/env bash
# Worker chạy LIÊN TỤC cho toàn bộ hàng đợi — không chỉ định video.
#
# Khác `ramp_loop.sh` (bám đúng một video cho bậc thang): cái này lấy việc nào
# có việc nấy, đúng thứ tự ưu tiên của hàng đợi.
#
# Dừng khi: hàng đợi rỗng nhiều lượt liền, có tín hiệu tính tiền, hoặc hết trần.
set -u
cd "$(dirname "$0")"
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
export XSGO_SERVER_URL=${XSGO_SERVER_URL:-https://xs-go-server.fly.dev}
export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)

TRAN=${1:-50}
rong=0
for i in $(seq 1 "$TRAN"); do
  LOG="/tmp/lientuc_$(printf '%03d' "$i").log"
  python3 -u translate_worker.py --max-jobs 1 > "$LOG" 2>&1
  KQ=$(grep -oE '→ .*' "$LOG" | tail -1)
  VIEC=$(grep -oE 'việc #[0-9]+ · video [0-9]+' "$LOG" | tail -1)
  printf '  %3d  %-28s %s\n' "$i" "${VIEC:-—}" "${KQ:0:110}"

  case "$(cat "$LOG")" in
    *MUI_TRA_TIEN*) echo "  DỪNG: tín hiệu tính tiền"; break ;;
  esac
  if grep -q "HANG_DOI_RONG" "$LOG"; then
    rong=$((rong+1))
    [ "$rong" -ge 3 ] && { echo "  DỪNG: hàng đợi rỗng 3 lượt liền"; break; }
    sleep 30
  else
    rong=0
    sleep 3
  fi
done
