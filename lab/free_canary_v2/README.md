# Canary v2 — phục hồi nhà miễn phí (task SONG SONG)

**KHÔNG bật nhà nào · KHÔNG deploy · KHÔNG ghi sổ thật · KHÔNG chạm dữ liệu học viên.**

Đọc `KHUYEN_NGHI_V2.md` trước (đọc số + việc của sếp), `BAO_CAO_V2.md` sau
(bảng đầy đủ). Trạng thái cao nhất task này cấp là `READY_FOR_INTEGRATION` —
`CERTIFIED_PRODUCTION` **không** được dùng ở đây.

## Vì sao có v2 (v1 sai ở đâu)

v1 lấy `model_id` từ **sổ**, mà sổ là ảnh chụp của một ngày. Bốn ô đo mất vì
đúng lý do đó: NVIDIA trả 410 Gone, `gemini-2.0-flash` trả 404. v2 lấy ứng
viên từ **danh mục chạy cùng ngày**, và thăm dò bằng một lượt gọi thật trước
khi tiêu hạn mức — vì danh mục cũng nói dối: `gemini-2.5-flash` **có** trong
ListModels nhưng gọi thì 404 *"no longer available to new users"*.

## Ba bước

| Bước | File | Tốn | Trả lời câu gì |
|---|---|---|---|
| A. khám danh mục | `kham_pha.py` | 1 GET/nhà | hôm nay nhà này còn model nào? |
| B. thăm dò | `tham_do.py` | 1 lượt/model | con nào GỌI ĐƯỢC, và vì sao con kia không? |
| C. đo | `do_v2.py` | ≤ ngân sách nhà | cỡ lô riêng + chất lượng từng tiếng |
| — soi lỗi | `soi_truot.py` | 0 | lỗi của MODEL hay của BỘ KIỂM? |
| — bảng | `bao_cao_v2.py` | 0 | — |

Bước B là bước đáng tiền nhất. Nó tách **chưa đo được** khỏi **đo rồi trượt**
bằng một lượt gọi — v1 trộn hai câu đó và suýt ghi vĩnh viễn rằng Cerebras
"trượt chất lượng" trong khi nó **chưa dịch câu nào**.

## Chạy

```bash
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
python3 kham_pha.py                      # danh mục mọi nhà
python3 tham_do.py --chi cloudflare --ra TD_cloudflare.json
python3 do_v2.py --nha cloudflare --n 20 --nghi 2
python3 soi_truot.py                     # soi từng câu trượt
python3 bao_cao_v2.py > BAO_CAO_V2.md
```

## Ngân sách — theo NHÀ, không theo model

Hạn mức miễn phí là tài nguyên **chung với production**. Trần thật, đo được
hôm nay, đều lấy từ chính API:

| Nhà | Trần | Kiểu | Nguồn |
|---|---|---|---|
| gemini | 20 lượt/ngày | **mỗi model một bể** | thân 429: `…PerProjectPerModel-FreeTier` `quotaValue=20` |
| openrouter | 50 lượt/ngày | cả khoá chung | `/api/v1/key`: `is_free_tier: true` |
| cohere | 1.000 lượt/tháng | cả khoá chung | header `x-endpoint-monthly-call-limit` |
| cloudflare | 10.000 Neuron/ngày | cả tài khoản | thân 429 nói nguyên văn |
| nvidia · mistral | không khai trần ngày | — | không có header |

Chữ **PerModel** của Gemini là con số đáng tiền nhất đợt này: cắm thêm model
Gemini là **cộng** thêm hạn mức. Với OpenRouter/Cohere thì ngược lại.

Nó cũng trả lời câu hỏi treo của v1 — *"gemini cỡ lô không tái lập được"*.
Model không bất ổn: v1 tiêu hết 20 lượt của ngày, những lượt sau trả 429, nên
lần chạy thứ hai thấy cỡ lô nhỏ hơn. Bất ổn là của hạn mức, không phải của model.

## Cách ly

| Thứ | Đường |
|---|---|
| Sổ THẬT (worker production đọc) | `~/.xsgo_worker/provider_registry.json` — **chỉ đọc** |
| Sổ của task này | `lab/free_canary_v2/registry_canary_v2.json` — mọi bản ghi `enabled: false` |
| Nhật ký của task này | `lab/free_canary_v2/registry_audit.jsonl` |

`do_v2.py` gọi `os.environ.pop('XSGO_WORKER_TOKEN' / 'XSGO_ADMIN_TOKEN')` ngay
đầu `main()`: không token production nào tồn tại trong tiến trình đo, nên
không có đường ghi thật kể cả khi có lỗi lập trình.

**Không sửa file production nào.** Từ vựng trạng thái v2 được **dịch** sang từ
vựng của sổ (`SANG_TU_VUNG_SO`) khi ghi, thay vì nới `registry.TRANG_THAI` —
sổ production không nên biết tới một trạng thái chỉ có nghĩa trong lab.

## Hai điều bộ đo phải tự bảo vệ mình khỏi

1. **Model trả 200 mà không dịch.** `nvidia/riva-translate-4b-instruct-v2` trả
   lại nguyên khuôn mẫu trong prompt — JSON đúng, parse được, rỗng nội dung.
   Chỉ hỏi "có phải JSON không" thì nó lọt vào vòng đo và tiêu 12 lượt để nói
   KHÔNG gì cả. `tham_do.py` bắt bằng nhãn `ECHO_TEMPLATE`, một lượt gọi.
2. **Lỗi sổ sách không được vứt đi số đo.** Kết quả lưu **trước**, ghi sổ sau,
   và ghi sổ bọc `try/except`. Mất ba phép đo đã tiêu hạn mức mới học được
   điều này.
