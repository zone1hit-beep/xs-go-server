#!/usr/bin/env bash
# Bậc thang production cho Groq (§18): 1 → 3 → 10 → liên tục.
#
# Dừng giữa mỗi bậc CÓ CHỦ Ý. Bộ kiểm tất định bắt được lỗi máy móc — số sai,
# sai hệ chữ, bịa fact — nhưng KHÔNG bắt được câu dịch nhạt hay lệch sắc thái.
# Chỗ đó cần mắt người, và giữa các bậc là lúc để nhìn.
set -u
cd "$(dirname "$0")"
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
export XSGO_SERVER_URL=${XSGO_SERVER_URL:-https://xs-go-server.fly.dev}
export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)

BAC=${1:-1}
echo "== bậc $BAC video =="
python3 translate_worker.py --max-jobs "$BAC" "${@:2}"
echo
echo "== soi lại =="
python3 report.py | tail -12
echo
echo "  Đọc vài câu bằng mắt ở trang admin trước khi lên bậc sau."
echo "  Bậc tiếp: bash ramp.sh 3    rồi   bash ramp.sh 10"
