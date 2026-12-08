#!/usr/bin/env bash
# Vỏ bọc worker MÁY NHÀ (nguồn + bóc tiếng) — BẢN ĐÃ CÀI.
#
# Vì sao phải cài ra đây: bản cũ trỏ thẳng vào cây mã dưới /private/tmp, và
# macOS dọn thư mục đó. Đã mất tệp ba lần trong hai ngày; agent trỏ vào đấy thì
# sau một lần dọn hoặc reboot là chết im lặng, còn `launchctl list` vẫn hiện
# "loaded" nên nhìn qua tưởng vẫn chạy.
#
# Nguồn chuẩn: xs_go_server/scripts/translation/. Đây là BẢN CÀI.
#
# TỰ CHÉP lúc khởi động, không còn bước thủ công.
#
# Vì sao: dòng này trước ghi "sửa worker xong phải chép lại sang đây", và
# `dich_chay.sh` đã trả giá cho đúng câu đó HAI lần trong hai ngày — bản cài
# chạy mã CŨ trong khi repo đã vá, một lần nuốt bản vá thước đo tiến độ, một
# lần nuốt bản bật si/bn/fil. Nhìn log thì mọi thứ có vẻ chạy tốt.
#
# Tệ hơn: tới 5/10/2026 cả cụm tệp máy nhà (`may_nha_worker.py`,
# `may_nha_asr.py`, `phan_loai_nguon.py`, và chính tệp này) CHỈ tồn tại ở bản
# cài — không có trong repo, không có test, không có đồng bộ. Chặng quyết định
# video của sếp có dùng được hay không mà không được version. Nay đã đưa vào
# repo cùng `test_phan_loai_nguon.py`.
#
# Repo không có (máy khác) thì dùng bản cài đang có, KHÔNG chết — nhưng nói ra
# để không ai tưởng nó vừa đồng bộ.
set -u
cd "$(dirname "$0")"

NGUON=${XSGO_NGUON_MA:-$HOME/development/xs_go_server/scripts/translation}
if [ -d "$NGUON" ]; then
  for f in "$NGUON"/may_nha_worker.py "$NGUON"/may_nha_asr.py \
           "$NGUON"/phan_loai_nguon.py "$NGUON"/may_nha_chay.sh; do
    [ -r "$f" ] || continue
    ten=$(basename "$f")
    if ! cmp -s "$f" "./$ten"; then
      cp "$f" "./$ten" && echo "đồng bộ từ repo: $ten"
    fi
  done
else
  echo "CẢNH BÁO: không thấy $NGUON — chạy bản cài hiện có, KHÔNG đồng bộ"
fi

export XSGO_SERVER_URL=${XSGO_SERVER_URL:-https://xs-go-server.fly.dev}
[ -r ~/.xsgo_worker_token ] || { echo "thiếu ~/.xsgo_worker_token"; exit 2; }
export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

for c in yt-dlp ffmpeg; do
  command -v "$c" >/dev/null || { echo "thiếu $c"; exit 2; }
done

exec python3 -u may_nha_worker.py
