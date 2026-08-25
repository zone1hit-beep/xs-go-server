# Runbook: backup · deploy · quay về

Ngắn, để dùng lúc đang cuống. Mọi lệnh đều chạy từ `~/development/xs_go_server`.

> `flyctl` 0.4.83 **không tự đọc** `~/.fly/config.yml`. Token vẫn tốt, chỉ là
> phải nạp qua biến môi trường:
> ```
> export FLY_API_TOKEN="$(python3 -c "import io,re;s=io.open('$HOME/.fly/config.yml',encoding='utf-8').read();import sys;m=re.search(r'access_token:\s*(.*)',s);print(m.group(1).strip())")"
> ```

## 1. TRƯỚC KHI DEPLOY — ba lớp, không bỏ lớp nào

Thứ tự có lý do: snapshot volume là ảnh chụp ở mức khối, nhất quán; bản sao file
chạy sau, dùng để KIỂM CHỨNG được ngay tại chỗ.

```
fly volumes list -a xs-go-server                    # lấy id volume đang gắn
fly volumes snapshots create <vol_id>
fly status -a xs-go-server | grep Image             # GHI LẠI ảnh đang chạy
fly image show -a xs-go-server                      # GHI LẠI digest
mkdir -p ~/development/xs_go_backups/$(date +%Y%m%d)_pre_deploy
for f in xs_go.db xs_go.db-wal xs_go.db-shm; do
  fly ssh sftp get "/data/$f" "<thư_mục_backup>/$f" -a xs-go-server
done
```

**Backup chưa kiểm chứng thì không phải backup.** Mở ra xem:

```
sqlite3 <thư_mục_backup>/xs_go.db "PRAGMA integrity_check;
  SELECT 'videos', COUNT(*) FROM videos;
  SELECT 'sentences', COUNT(*) FROM sentences;"
```

Phải thấy `ok` và số đếm hợp lý. Không thấy thì **DỪNG**, đừng deploy.

## 2. DEPLOY

```
dart analyze && dart test          # đỏ thì dừng, không deploy
fly deploy -a xs-go-server
```

## 3. NGAY SAU DEPLOY — ba nhóm kiểm

```
B=https://xs-go-server.fly.dev
curl -s -o /dev/null -w "health %{http_code}\n" $B/health      # 200
curl -s -o /dev/null -w "videos %{http_code}\n" $B/videos      # 200

# bảo mật: worker KHÔNG có đường publish
curl -s -o /dev/null -w "worker publish %{http_code}\n" -X POST $B/worker/jobs/1/publish   # 404
curl -s -o /dev/null -w "worker approve %{http_code}\n" -X POST $B/worker/jobs/1/approve   # 404
curl -s -o /dev/null -w "claim no-token %{http_code}\n" -X POST $B/worker/jobs/claim       # 403
curl -s -o /dev/null -w "admin jobs %{http_code}\n" $B/admin/jobs                          # 403

# DB còn sống: claim với token ĐÚNG trên hàng đợi rỗng phải ra 204
curl -s -o /dev/null -w "claim ok-token %{http_code}\n" -X POST \
  -H "x-worker-token: $XSGO_WORKER_TOKEN" -d '{"workerId":"smoke"}' $B/worker/jobs/claim   # 204
```

Số video API trả về **ít hơn** số trong DB là **bình thường**: `/videos` cho
khách chưa đăng nhập chỉ trả video chính thức, không trả video riêng của người
dùng. Đừng hoảng — đối chiếu bằng:
`SELECT COUNT(*) FROM videos WHERE is_official=1 AND owner_user_id IS NULL AND hidden=0;`

## 4. HỎNG THÌ QUAY VỀ

```
fly deploy -a xs-go-server --image registry.fly.io/xs-go-server@sha256:<digest_đã_ghi>
```

### ⛔ Không làm khi quay về

* **KHÔNG `DROP TABLE video_jobs`.** Ảnh cũ không biết bảng đó tồn tại nên nó
  cứ nằm im, vô hại. Xoá đi là mất sạch trạng thái hàng đợi mà chẳng được gì.
* **KHÔNG xoá** `incoming.db`, snapshot cũ, hay volume `sin` cũ
  (`vol_vjyn2gze36q8mxxv`).
* **KHÔNG khôi phục DB** nếu chỉ là lỗi mã nguồn. Quay ảnh về là đủ; khôi phục
  DB làm mất mọi thứ người dùng đã làm kể từ lúc backup.

## 5. Đổi schema

Thêm bảng/cột mới thì được (ảnh cũ không đụng tới). **Sửa hay xoá** cột đang có
thì phải xin phép Owner trước — ảnh cũ vẫn đọc cột đó, quay về sẽ hỏng.
