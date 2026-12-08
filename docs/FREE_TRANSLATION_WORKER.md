# Đường dịch MIỄN PHÍ qua worker (Phương án A+)

*Ngày 29/8/2026. Trạng thái: **code xong, cổng an toàn ĐẠT, CHƯA deploy**.*

## Vì sao có tài liệu này

Trước đây bản dịch chỉ do chính máy chủ gọi AI trả tiền sinh ra. Bộ dịch miễn
phí đã chứng nhận ở lab (Groq, 7 thứ tiếng, lô 20×7) **không có chỗ để vào
production**: `POST /videos/<id>/translate` gọi AI của chính máy chủ,
`cacheTranslation` chỉ được gọi từ bên trong, còn cửa worker mới chỉ có
`captions-json3` và `furigana`.

Tài liệu này mô tả đường mới, và quan trọng hơn — **những gì nó cố ý không
làm**.

## Đường đi một video

```
sếp thêm URL  →  nạp phụ đề  →  XẾP HÀNG (không dịch)
                                     ↓
              worker ở nhà: claim → đọc câu nguồn → Groq free
                                     ↓
              bộ kiểm tất định: loại từng ô hỏng, KHÔNG nới để điểm đẹp
                                     ↓
              nộp phần ĐẠT  →  máy chủ kiểm lại  →  ghi trong 1 giao dịch
                                     ↓
                          CHỜ DUYỆT  →  sếp bấm publish
```

Worker **không** publish. Cửa worker không có route publish nào cả — không phải
"có nhưng chặn".

## Máy chủ không tin worker

Worker là máy ở nhà, không phải nguồn tin cậy. Mọi thứ worker khai đều đối chiếu
lại với DB trước khi ghi:

| Khai | Đối chiếu | Sai thì |
|---|---|---|
| job nào | có tồn tại, đang PROCESSING | 404 / 409 |
| là ai | khớp `lease_owner`, còn hạn thuê | 409 |
| video nào | khớp `video_id` của job | 400 |
| dịch từ bản nguồn nào | vân tay `sourceRevision` | **409 STALE_SOURCE** |
| câu nào | `stableId` có trong video, không trùng | 400 |
| tiếng gì | trong danh sách 7 tiếng | 400 |
| nội dung | không rỗng, không quá dài, không chép nguyên câu Nhật | 400 |

**Vân tay nguồn là chốt quan trọng nhất.** Worker nhận việc xong, phụ đề vẫn có
thể bị xử lý lại. Không so vân tay thì bản dịch của văn bản CŨ sẽ lặng lẽ dán
vào văn bản MỚI — và không ai phát hiện ra, vì mọi câu đều "có bản dịch".

## Bốn quy tắc ghi

1. **Duyệt sạch trước, ghi sau.** Một món hỏng thì cả lượt không vào. Nửa video
   có bản dịch còn tệ hơn không có, vì nhìn vào tưởng đã xong.
2. **Một giao dịch.** Hỏng giữa chừng thì không ghi gì.
3. **Không đè bản dịch đã có.** Công soát của người không được mất vì worker
   chạy lại.
4. **Nộp lại là PASS, không ghi nhân đôi.** Khoá chống trùng =
   `job + vân tay nguồn + phiên bản chính sách + opId`. Mất mạng giữa chừng rồi
   gửi lại là chuyện thường, không phải lỗi.

## Cờ tính năng

`TRANSLATION_FREE_WORKER_ENABLED=1`

Chưa bật thì **cửa coi như không tồn tại** (404), kể cả khi có token worker
đúng. Đây là đường lùi: gỡ cờ là đóng cửa, không cần deploy lại.

Bật cờ còn đổi hai chỗ nữa:

- máy chủ **thôi** tự gọi AI trả tiền dịch trọn video (cả ở route học viên lẫn
  lúc nạp phụ đề)
- nạp phụ đề xong thì **xếp hàng** cho worker, ưu tiên video chính thức

Cố ý **không** có nhánh "worker hỏng thì quay lại gọi Claude". Tự động rơi về
đường trả tiền nghĩa là tiền trôi mà không ai bấm nút nào cả. Groq hết hạn mức
thì việc được nhả về hàng đợi chờ vòng sau.

## Chạy worker

```bash
export XSGO_SERVER_URL=https://xs-go-server.fly.dev
export XSGO_WORKER_TOKEN=...                     # không echo, không commit
source ~/.xsgo_secrets/translation_router.env    # GROQ_API_KEY
python3 scripts/translation/translate_worker.py --dry-run   # soi trước
python3 scripts/translation/translate_worker.py --max-jobs 1
```

`--dry-run` dịch và kiểm nhưng **không nộp** — dùng để nhìn tỉ lệ loại trước khi
mở van.

## Bậc thang mở van (§15)

| Bậc | Lệnh | Xong thì soi |
|---|---|---|
| 0 | `--dry-run` | tỉ lệ loại có bình thường không |
| 1 | `--max-jobs 1` | 1 video: đọc tay vài câu mỗi tiếng |
| 2 | `--max-jobs 3` | có câu nào lệch ánh xạ không |
| 3 | `--max-jobs 10` | hạn mức Groq còn bao nhiêu |
| 4 | chạy liên tục | |

Giữa các bậc: xem `AUDIT` trên Fly, và **đọc bản dịch bằng mắt** — bộ kiểm bắt
được lỗi máy móc, không bắt được câu dịch nhạt.

## Quan trắc

Mỗi lượt nộp để lại một dòng:

```
AUDIT {"hanh_dong":"worker_translations","jobId":..,"videoId":..,
       "sourceRevision":"..","provider":"groq","model":"..",
       "validatorVersion":"v1","batchPolicyVersion":"20x7",
       "sentences":..,"written":..,"skippedExisting":..,"luc":".."}
```

Chỉ **con số và nhãn** — không nội dung bản dịch, không token. Nhật ký hay bị
dán vào chat lúc gỡ lỗi; thứ gì lọt vào đây coi như đã công khai. Lượt bị từ
chối thì **không** ghi vết (nhật ký ghi cả lượt hỏng là nhật ký nói dối).

## Trước khi deploy

```bash
bash scripts/ci/predeploy_gate.sh
```

Chạy toàn bộ ở máy này, không đụng production. Có dựng máy chủ thật ở localhost
để kiểm hai thứ chỉ chạy thật mới biết: chưa có token ⇒ 403, và cờ tắt ⇒ 404.

## Đường lùi

| Mức | Làm gì | Mất bao lâu |
|---|---|---|
| 1 | `fly secrets unset TRANSLATION_FREE_WORKER_ENABLED` | ~1 phút, cửa đóng |
| 2 | tắt worker ở máy nhà | tức thì |
| 3 | `git revert` + deploy | ~5 phút |

Không mức nào cần đụng DB. Bản dịch đã ghi vẫn ở nguyên đó — nếu cần bỏ thì đó
là việc sửa nội dung, làm qua cửa admin, **không** phải rollback.

## Nợ còn lại

- `completeVideoJob` mới đòi đủ **4** tiếng (vi/my/ne/id) trước khi cho lên CHỜ
  DUYỆT, trong khi cửa mới ghi **7**. Chưa siết lên 7 vì đó là đổi hành vi của
  đường đang chạy — cần sếp quyết.
- Route học viên `/videos/<id>/translate` vẫn dịch lô nhỏ bằng AI trả tiền khi
  học viên đang ngồi đợi (đã có hạn mức AI riêng chặn). Chỉ phần dịch **hàng
  loạt** bị cắt. Nếu sếp muốn cắt nốt thì nói.
