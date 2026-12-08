# Canary v2 — đọc số, và việc còn lại của sếp

**Nhánh song song. KHÔNG bật nhà nào. KHÔNG deploy. KHÔNG ghi sổ thật.**
Trạng thái cao nhất task này cấp là `READY_FOR_INTEGRATION` — nghĩa là *đáng
để phiên Integration xét*, không phải *đã dùng được*.

## Việc CẦN SẾP làm — Cerebras

Khoá Cerebras hỏng, và **không phải lỗi cấu hình**. Ba phép thử tách được hai
khả năng đó:

| Gọi `https://api.cerebras.ai/v1/models` | HTTP | Thân trả lời |
|---|---|---|
| `Authorization: Bearer <khoá>` | **401** | `{"message":"Wrong API Key","code":"wrong_api_key","param":"api_key"}` |
| `x-api-key: <khoá>` | 403 | `{"detail":"Not authenticated"}` |
| không gửi khoá | 403 | `{"detail":"Not authenticated"}` |

Đọc bảng này theo chiều dọc thì câu trả lời tự hiện ra. Hai dòng dưới trả lỗi
**chung chung** — request chưa từng tới tầng kiểm khoá. Dòng đầu trả lỗi **cụ
thể, gọi đúng tên tham số** `api_key`. Nghĩa là: URL đúng, đường dẫn đúng,
kiểu header đúng, khoá được trình lên đúng chỗ — và máy chủ xét **giá trị**
của nó rồi từ chối.

Không có cấu hình nào sửa được việc đó. Khoá đã bị thu hồi hoặc chưa từng
đúng.

**Các bước của sếp** (tôi không tự làm, theo lệnh):

1. Vào `cloud.cerebras.ai` → API Keys.
2. Đối chiếu khoá đang có: `len=58`, `sha256[:8]=e2ae186f`. Nếu không còn
   trong danh sách ⇒ đã bị thu hồi.
3. Tạo khoá mới. **Không** bật billing, không nâng gói — Cerebras có bậc miễn
   phí, khoá free là đủ cho phép đo này.
4. Thay giá trị `CEREBRAS_API_KEY` trong `~/.xsgo_secrets/translation_router.env`
   (file 600, không dán vào chat).
5. Báo lại — phần Cerebras chạy tiếp mất khoảng 15 phút: liệt kê model đang
   sống, chọn 1–3 con đa ngữ, canary vi/my/ne/id.

Tới đó **DỪNG phần Cerebras**, đúng như sếp dặn.

## Ứng viên đáng nhất — theo thứ tự

### 1. `@cf/aisingapore/gemma-sea-lion-v4-27b-it` (Cloudflare) — tốt nhất cả đợt

100% cả bốn tiếng, **lô 30 câu**, 0 câu mất ánh xạ, và sạch ở **cả 6 lượt gọi**
(năm bậc thang 1/5/10/20/30 cộng một lô canary 20 câu). Không có ô nào phải
biện hộ.

Đây cũng là ứng viên duy nhất được chọn vì một lý do *ngôn ngữ* chứ không phải
vì bảng xếp hạng chung: SEA-LION do AI Singapore huấn luyện riêng cho tiếng
Đông Nam Á — `id` và `my` nằm đúng trong miền của nó. Giả thuyết đó kiểm chứng
được, và nó đúng.

**Nhưng trần thì chật.** Cloudflare tính theo **Neuron**, không theo lượt:
10.000 Neuron/ngày cho cả tài khoản (nhà tự khai nguyên văn trong thân 429).
Đo được hôm nay: **~22 lượt cỡ này là hết sạch ngày** — hai model sau trong
danh sách không còn gì để chạy. Nên đừng đọc "lô 30" thành "thông lượng lớn":
chất lượng thì hạng nhất, sức chứa thì phải đo một ngày thật mới biết.

### 2. `gemini-3.1-flash-lite` (Gemini) — 100% cả bốn tiếng, lô 30, nhanh

9,6 giây/lượt, tức **nhanh gấp 4 lần SEA-LION** ở cùng cỡ lô. Trần 20 lượt/ngày.

### 3. `cohere/command-a-translate-08-2025` — model DỊCH chuyên dụng

Lô 20, `vi/ne/id` = 100%, `my` = 90% (vừa đúng cổng). v1 không hề thử con này.
Điểm trừ: **71 giây/lượt**, và cả khoá Cohere chỉ có 1.000 lượt/THÁNG.

### 4. `minimaxai/minimax-m3` (NVIDIA) — thay được ID đã 410, nhưng chậm

Lô 10, 100/95/100/100. **155 giây/lượt** — với hàng đợi thật thì đó là vấn đề
lớn hơn con số chất lượng.

## Đạt cổng nhưng bằng chứng MỎNG — nói rõ để khỏi tưởng đã xong

Bốn con dưới đây được bộ đo chấm `READY_FOR_INTEGRATION`, và tôi **không hạ cấp
ngầm** chúng — tự hạ cấp cũng là một dạng giấu số liệu. Nhưng chúng chỉ đạt ở
**lô 1 câu**, tức 4 đơn vị/lượt:

| Model | Lô | Chấm được | Ổn định |
|---|---|---|---|
| `gemini-flash-lite-latest` | 1 | 15/20 câu | 15/15 lô |
| `mistral/ministral-8b-latest` | 1 | 11/20 câu | 11/13 lô |
| `@cf/qwen/qwen3.8-27b` | 1 | 12/20 câu | 12/14 lô |
| `openrouter/minimax/minimax-m2.7:free` | 1 | 20/20 câu | 20/20 lô |

Lô 1 câu nghĩa là mỗi lượt gọi chỉ dịch được 4 đơn vị. Với trần 20–50
lượt/ngày, cả bốn cộng lại không gánh nổi **một** video. Chúng là ứng viên dự
phòng, không phải nguồn công suất.

## Công suất thêm được — MODELED, chưa đo ngày thật

**≈ 5.320 đơn vị/ngày ≈ 3,5 video/ngày**, và con số này lạc quan theo hai
hướng đã biết: Cloudflare không quy đổi được sang lượt, NVIDIA/Mistral không
khai trần ngày nào. Bảng đầy đủ ở `BAO_CAO_V2.md`.

Một chi tiết đáng tiền: trần Gemini là **`PerModel`** — nhà ghi rõ trong thân
429 (`GenerateRequestsPerDayPerProjectPerModel-FreeTier`). Cắm thêm một model
Gemini là **cộng** thêm 20 lượt/ngày, không phải chia nhỏ bể cũ. OpenRouter và
Cohere thì ngược lại: một bể cho cả khoá, cắm thêm model không thêm gì.

## Bộ kiểm phạt nhầm — lần thứ tư, cùng một dạng

Câu 「5000円じゃない、5万円だ！」, bản tiếng Miến:
`ယန်း ၅၀၀၀ မဟုတ်ဘူး၊ ယန်း ၅ သောင်း!`

`သောင်း` là đơn vị **vạn** của tiếng Miến — `၅ သောင်း` = 5 × 10.000 = **50.000**.
Bản dịch **đúng hoàn toàn**, và còn đúng theo cách tự nhiên nhất của tiếng đó.
Bộ kiểm chỉ đọc chữ số, thấy `5`, và báo "mất số 50000".

Trớ trêu là bộ kiểm **đã biết** cơ chế này — nó nở `5万` → `50000` ở phía
**nguồn** (`DON_VI_NHAT` trong `validators.py`). Chỉ là phía **đích** không có
bảng tương ứng. Cùng một ý tưởng, làm một nửa.

Ảnh hưởng: `my` của `gemini-3.5-flash-lite` và của `minimax-m3` bị trừ oan;
con thứ nhất vì thế trượt xuống `REJECTED`. Miền ảnh hưởng rộng hơn bốn tiếng
đang bật — `my` သောင်း/သိန်း, `ne` लाख/हजार, `id` ribu/juta, `vi` vạn/nghìn/triệu.

**Tôi KHÔNG sửa bộ kiểm trong đợt này.** Đổi thước đo giữa lúc đang đo thì mọi
so sánh với v1 mất giá trị, và một bộ kiểm nới ra để model đẹp điểm là đúng
thứ §7 cấm. Đề xuất tách thành việc riêng, có test hồi quy, để sếp duyệt:
bảng đơn vị đích trong `soi_truot.py:DON_VI_DICH` đã viết sẵn và chạy được.

## Ba nhà bị chặn — bằng chứng, không phải phỏng đoán

- **SambaNova — PAYMENT_BLOCKED, giữ nguyên.** Danh mục đọc được (HTTP 200 ⇒
  khoá còn tốt), 7 model, **cả 7 đều có giá > 0**, không con nào miễn phí.
  Gọi chat thì 402. Không có "free status thay đổi" nào để mà xét lại.
- **Cloudflare GLM — PAYMENT_BLOCKED, không phải khoá hỏng.** `@cf/zai-org/`
  `glm-5.3-flash` trả 403 với nguyên văn *"is not available on the Workers Free
  plan"*. Bản đầu của bộ thăm dò đọc 403 thành `AUTH_ERROR` — tức là đi sửa
  khoá cho một vấn đề không phải của khoá. Đã tách riêng nhánh này.
- **`thinkingmachines/inkling:free` — POLICY_BLOCKED.** 403 *"only available on
  agentic harnesses"*. Chính sách của nhà, không phải hạn mức, không phải khoá.

## Model không dùng được với giao thức lô JSON

Ba con trả HTTP 200 nhưng **không dịch**: `nvidia/riva-translate-4b-instruct-v2`
trả lại nguyên khuôn mẫu `[{"id":"t1","t":{"vi":"...","id":"..."}}]`;
`gemma-4-31b-it` và `gemma-4-26b-a4b-it` (Gemini) mô tả *cách* dịch thay vì
dịch; `nvidia/nemotron-3.5-lightning:free` in ra dòng suy nghĩ của nó.

Riva đau nhất vì nó là model dịch chuyên dụng — ưu tiên số 1 của sếp. Nhưng nó
là model dịch *thuần*: đưa gì nó dịch nấy, kể cả lời dặn. Đúng cái bẫy
translategemma ngày 22/8. Muốn dùng phải viết adapter khác (một câu một lượt,
chữ vào chữ ra) — và ở lô 1 câu thì thông lượng không đáng.

Bộ thăm dò giờ bắt được dạng này bằng **một** lượt gọi, thay vì tiêu 12 lượt
rồi mới biết.

## Lỗi của chính bộ đo — đã sửa

`registry.py` từ chối `READY_FOR_INTEGRATION` (đúng — đó là từ vựng của task
này, sổ production không nên biết tới nó). Nhưng bộ đo ghi sổ **trước** khi lưu
kết quả, nên khi nó ném thì **cả phép đo đã hoàn thành cũng mất theo** — mất
thật ba lần: SEA-LION, minimax-m3, gemini-3.1-flash-lite, đều đã tiêu hạn mức
để có.

Sửa theo hai hướng, không hướng nào đụng production:
- lưu kết quả **trước**, ghi sổ sau, và bọc `try/except` — lỗi sổ sách không
  được phép vứt đi thứ đã trả bằng hạn mức;
- **dịch** từ vựng v2 sang từ vựng sổ (`SANG_TU_VUNG_SO`), giữ nguyên trạng
  thái v2 ở trường riêng — thay vì nới `TRANG_THAI` của production cho vừa lab.

## Cách ly — bằng chứng

| Thứ | Trạng thái |
|---|---|
| `~/.xsgo_worker/provider_registry.json` | chỉ đọc · sha256 `17070d98…` · sửa lần cuối 21:20, trước phiên này |
| Nhật ký kiểm toán production | **0** bản ghi của canary v2 |
| Sổ của task | `lab/free_canary_v2/registry_canary_v2.json` — 5 bản ghi, **0 con `enabled: true`** |
| File production bị sửa | **không có** (`git diff scripts/` trống, trừ một `.pyc`) |
| Token production trong tiến trình đo | bị `os.environ.pop` ngay đầu `main()` |

## Việc tiếp, xếp theo giá trị

1. Sếp cấp khoá Cerebras mới → chạy nốt phần đang treo.
2. Chạy **một ngày thật** cho SEA-LION để biết 10.000 Neuron đổi ra bao nhiêu
   lô 30 câu. Đây là số duy nhất còn thiếu để xếp lịch được.
3. Duyệt bản vá đơn vị đếm tiếng đích cho bộ kiểm (kèm test hồi quy), rồi
   **đo lại** `gemini-3.5-flash-lite` — nhiều khả năng nó đang bị `REJECTED` oan.
4. Đo lại OpenRouter vào khung giờ khác: `z-ai/glm-5.2:free` và
   `google/gemma-4-31b-it:free` hôm nay 429 *upstream*, chưa hề được chấm.
5. Cloudflare còn 2 con chưa đo (`llama-4-scout`, `mistral-small-3.1`) — hết
   Neuron giữa chừng, không phải trượt.
