#!/usr/bin/env bash
# Quét canary bóng cho nhiều model, có TRẦN ngân sách (§19).
# Chạy tuần tự, không song song: hạn mức free tính theo lượt/ngày, bắn song
# song chỉ làm dính 429 sớm hơn chứ không nhanh hơn.
set -u
cd "$(dirname "$0")"
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
NHA=$1; shift
OUT=${OUT:-/tmp/canary_$NHA.jsonl}
: > "$OUT"
for M in "$@"; do
  echo "=== $NHA/$M ===" >&2
  python3 canary.py --provider "$NHA" --model "$M" \
    --n 20 --lo 10 --ngan-sach "${NGAN_SACH:-2}" --ghi-so \
    2>>"${OUT%.jsonl}.err" | python3 -c "
import json,sys
try: d=json.load(sys.stdin)
except Exception as e: d={'loi_doc': str(e)}
print(json.dumps(d, ensure_ascii=False))
" >> "$OUT"
  sleep 3
done
echo "xong → $OUT" >&2
