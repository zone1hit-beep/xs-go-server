# Sự cố lộ credential — việc cần làm

## Chuyện gì đã xảy ra

25/8/2026, trong lúc kiểm tra vì sao `flyctl` không đăng nhập được, Claude chạy
`cat ~/.fly/config.yml` và che `access_token` bằng `sed` — nhưng **sót dòng
`metrics_token` ngay bên dưới**. Giá trị đó nằm lại trong lịch sử chat.

Che thủ công là thứ sẽ sót lần nữa. Nên nó đã được thay bằng lưới tự động:
`scripts/worker_log.py::che_bi_mat()`, có test hồi quy dựng lại đúng hình dạng
file cấu hình đã gây ra sự cố.

## Mức độ thiệt hại — đã đo, không phỏng đoán

Giải mã token: phạm vi `Organization 1802639`, mask **rỗng**, hạn tới **2126**.
Nhìn trên giấy thì đáng lo. Nhưng dùng chính token đó thử:

| Thử | Kết quả |
|---|---|
| `fly apps list` | ❌ Not authorized |
| `fly secrets list` | ❌ lỗi |
| `fly machine list` | ❌ unauthorized |
| `fly volumes list` | ❌ Not authorized |
| `api.fly.io/prometheus/.../query` | ❌ 403 (không token thì **401** ⇒ nó có xác thực, chỉ là không có quyền) |

⚠️ Đây là **5 phép thử**, không phải bằng chứng vô hại tuyệt đối.

## Vì sao Claude không tự thu hồi được

`fly tokens revoke` cần ID. Nhưng:

* `fly tokens list --scope app` → **rỗng**
* `fly tokens list --scope org` → **rỗng**
* GraphQL `accessTokens` → **0**

Đây là credential của PHIÊN ĐĂNG NHẬP, không phải token quản lý được qua CLI.

## ✅ Việc của Owner

- [ ] Bảng điều khiển Fly → **Account → Access Tokens** → thu hồi token cũ
      (hoặc `fly auth login` để sinh phiên mới)
- [ ] Sau khi đăng nhập lại, kiểm: `fly auth whoami` ra đúng email
- [ ] Kiểm app còn sống: `curl -s -o /dev/null -w "%{http_code}" https://xs-go-server.fly.dev/health`
- [ ] Nếu có biến `FLY_API_TOKEN` cũ nằm trong `~/.zshrc` hay tương tự thì gỡ đi
      (`echo "${FLY_API_TOKEN:+CÒN}"` để kiểm, không in giá trị)

Việc này **không chặn** phát triển hay test ở máy nhà.

## Ranh giới Claude tự đặt

* Không `fly auth login` thay Owner — đó là đăng nhập bằng danh tính người khác.
* Không in token ra chat, kể cả token đã lộ.
* Không `cat` file cấu hình có chứa credential. Cần xem thì lọc từng dòng cụ thể.
* Bàn giao credential qua file quyền 600, không qua chat.
