#!/usr/bin/env bash
# Chạy cả bộ ngữ pháp JLPT: soạn tiếng Việt → dịch 3 tiếng, từng bậc một.
#
# Giãn nhịp vì nhà cung cấp miễn phí giới hạn THEO PHÚT (đo 12/10: cả 10 nhà
# vào cooldown sau 24 từ). Chạy nền hàng giờ, không dồn một trận.
set -u
cd "$(dirname "$0")"
set -a; . ~/.xsgo_secrets/translation_router.env 2>/dev/null; set +a
SO=${XSGO_NGU_PHAP_SO:-45}
for bac in n5 n4 n3 n2 n1; do
  echo "═══ $bac · soạn tiếng Việt ═══"
  python3 -u jlpt_soan_ngu_phap.py --bac "$bac" --so "$SO"
  echo "═══ $bac · dịch 3 tiếng ═══"
  python3 -u jlpt_dich_ngu_phap.py --bac "$bac"
done
echo "XONG CẢ BỘ"
