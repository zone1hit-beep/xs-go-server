#!/usr/bin/env bash
# Vỏ bọc chạy worker DỊCH — BẢN ĐÃ CÀI, LaunchAgent gọi tệp này.
#
# Vì sao phải có agent riêng: nguồn và furigana đã có LaunchAgent nên sống qua
# mọi phiên làm việc, còn chặng DỊCH thì chưa — nó vốn chạy nhờ một phiên chat.
# Đo được 2/9: phiên đóng lúc 07:46, tới 14:58 chặng dịch đã chết 7 tiếng mà
# không ai biết, trong khi 203 video / 253.944 ô vẫn đang chờ. Nguồn và
# furigana vẫn chạy đều nên nhìn bề ngoài mọi thứ có vẻ ổn.
#
# Cũng KHÔNG trỏ vào cây mã dưới /private/tmp: macOS dọn thư mục đó, agent trỏ
# vào đấy thì sau một lần reboot là chết im lặng.
#
# Nguồn chuẩn: xs_go_server/scripts/translation/. Đây là BẢN CÀI.
#
# TRƯỚC 5/9 chỗ này ghi "sửa worker xong phải chép lại sang đây" — một bước thủ
# công, và nó hỏng đúng như mọi bước thủ công vẫn hỏng: hai lần trong hai ngày,
# bản cài chạy mã CŨ trong khi repo đã vá. Lần một nuốt bản vá thước đo tiến độ;
# lần hai nuốt bản bật si/bn/fil — máy chủ giao bảy tiếng, worker vẫn lọc còn
# bốn, và nhìn log thì mọi thứ có vẻ chạy tốt.
#
# Nay tự chép lúc khởi động. Repo không có (máy khác) thì dùng bản cài đang có,
# KHÔNG chết — nhưng nói ra để không ai tưởng nó vừa đồng bộ.
set -u
cd "$(dirname "$0")"

NGUON=${XSGO_NGUON_MA:-$HOME/development/xs_go_server/scripts/translation}
if [ -d "$NGUON" ]; then
  # Chép cả `.sh`, không chỉ `.py`.
  #
  # Đo 13/9: sửa `--max-jobs` trong repo rồi khởi động lại, bản cài vẫn chạy
  # số cũ — vì vòng này chỉ chép `*.py`, mà chính tệp vỏ này là `.sh`. Đúng
  # kiểu lỗi mà phần đầu tệp đã cảnh báo: một bước thủ công còn sót lại.
  for f in "$NGUON"/*.py "$NGUON"/*.sh; do
    ten=$(basename "$f")
    case "$ten" in test_*) continue;; esac      # test không cần ở bản cài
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

# Khoá các nhà cung cấp MIỄN PHÍ. Không có tệp này thì bể rỗng và mọi lượt gọi
# đều trượt — nên thiếu là dừng hẳn, đừng chạy vòng vô ích.
[ -r ~/.xsgo_secrets/translation_router.env ] || {
  echo "thiếu ~/.xsgo_secrets/translation_router.env"; exit 2; }
set -a; . ~/.xsgo_secrets/translation_router.env; set +a

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
PY=$(command -v python3) || { echo "thiếu python3"; exit 2; }

# Nghỉ giữa hai vòng. Máy chủ là 1 vCPU / 512 MB và đang gánh cả nguồn lẫn
# furigana — đo được 2/9: ba đường cùng đập liên tục thì máy chủ treo. 45 giây
# đủ thưa để không góp phần làm ngạt, vẫn đủ dày để 253.944 ô tiến đều.
NGHI=${XSGO_DICH_NGHI:-45}
# Nhiều việc mỗi lượt.
#
# Một việc mỗi lượt thì mỗi job tốn trọn 45s nghỉ — kể cả job bị treo hết ô,
# vốn chỉ tốn 1 giây. Đo 13/9: 68% vòng không ghi được ô nào vì cứ gặp lại ba
# video mà mọi ô còn thiếu đều đã bị treo.
#
# Worker vẫn tự dừng lượt khi gặp hết hạn mức hoặc hàng đợi rỗng, nên con số
# này là TRẦN chứ không phải ép chạy đủ.
# HẠ từ 6 xuống 2 (14/9).
#
# Sáu việc mỗi lượt nghĩa là tới 12 lần quét toàn video cho bộ đếm tiến độ, và
# máy chủ chỉ có MỘT vCPU chia sẻ. Đo 14/9: `/health` hết giờ 29 lần trong
# ngày — app không mở được với người đang học. Ba ngày trước đó: 0 lần.
#
# Thông lượng dịch không đáng đánh đổi bằng việc học viên không vào được app.
VIEC=${XSGO_DICH_VIEC:-2}

echo "worker dịch → $XSGO_SERVER_URL (tối đa ${VIEC} việc/lượt, nghỉ ${NGHI}s)"
while true; do
  # Giữ dòng TƯƠNG XỨNG số việc mỗi lượt.
  #
  # `tail -60` hợp với 1 việc/lượt; với 6 việc thì nó cắt mất gần hết, và lúc
  # cần soi thì không còn gì để soi. `tail` cũng gom đệm tới khi tiến trình
  # thoát, nên trong lúc một lượt đang chạy, log đứng im — đừng nhầm là treo.
  "$PY" -u translate_worker.py --max-jobs "$VIEC" 2>&1 | tail -"$((VIEC * 50))"
  sleep "$NGHI"
done
