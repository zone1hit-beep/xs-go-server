# Khuyến nghị — nhà nào đáng cho vào pool production

Số liệu ở `BAO_CAO.md`. Đây là phần **đọc số**, tách riêng để ai không đồng ý
với kết luận vẫn dùng lại được số liệu.

**Không có nhà nào được bật trong task này.** Groq production không bị đụng.

## Đáng merge — theo thứ tự

### 1. `mistral/mistral-small-latest` — ứng viên số một

100% cả bốn tiếng, cỡ lô **30 câu = 120 đơn vị/lượt**, 1/1 lô sạch, 0 câu mất
ánh xạ. Hạn mức đọc được từ header: 50 lượt/phút ∩ 50.000 token/phút, tức
~15 lượt/phút thật vì token chạm trần trước.

Đây là con duy nhất vừa **chất lượng cao nhất** vừa **hạn mức rộng nhất**. Với
1.532 đơn vị/video, một mình nó thừa sức nuốt 87 video tồn đọng — nếu trần
ngày/tháng không chặn, mà **cái đó chưa đo được**: header chỉ nói về phút.
Trước khi xếp lịch dài phải chạy một ngày thật để xem trần ngày ở đâu.

### 2. `cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast`

100 / 95 / 100 / 100, cỡ lô **30 = 118 đơn vị/lượt**, 1/1 lô sạch.

Chất lượng ngang Mistral. Vấn đề duy nhất: Cloudflare **không trả header hạn
mức nào** — nên "bao nhiêu video/ngày" hiện là câu chưa trả lời được, và tôi
không điền số đoán vào đó. Muốn xếp lịch thì phải đo bằng thực nghiệm (chạy tới
khi 429 rồi đếm ngược).

### 3. `cohere/command-a-03-2025` — dự phòng chất lượng cao, KHÔNG phải ngựa kéo

Điểm đẹp nhất bảng: **100% cả bốn tiếng**, lô 30 = 120 đơn vị/lượt.

Nhưng header nói thẳng trần: `x-endpoint-monthly-call-limit: 1000` →
**2,6 video/ngày**. Dùng nó làm nhà chính là đứng hàng đợi.

Kèm theo một kết quả phụ đáng giá: header có tiền tố `x-trial-endpoint-*`.
Đó chính là bằng chứng loại khoá mà §79 kết luận là "Cohere không cho biết
trial hay production" — **hỏi sai chỗ chứ không phải không hỏi được**. Khoá này
là TRIAL, tức miễn phí. Câu hỏi treo của §79 nay đã có đáp án lấy từ API.

## Chưa đáng merge

| Model | Vì sao |
|---|---|
| `mistral/open-mistral-nemo` | 100% nhưng **2/4 lô vỡ JSON**, lô tối đa chỉ 5 câu. Không ổn định. |
| `cohere/command-r-08-2024` | 1/2 lô vỡ, chỉ chấm được 10/20 câu, 0,9 video/ngày. |
| `gemini/gemini-3.6-flash` | Xem dưới — **không tái lập được**. |

### Gemini: điểm đẹp nhưng số đo không tái lập

Hai lần chạy độc lập cùng seed cho **hai cỡ lô khác nhau**: lần đầu lô 10 sạch
rồi vỡ ở 20; lần sau vỡ ngay ở lô 5 vì mất một câu (`thieu_cau: 1`).

Điểm 100% của nó là thật, nhưng chỉ trên **9/20 câu** ở cỡ lô **1** — 4 đơn
vị/lượt, thấp hơn Mistral 30 lần. Một con mà cỡ lô tốt nhất đổi giữa hai lần đo
thì không có "cỡ lô" nào để ghi vào sổ. Đề nghị: **chưa merge**, đo lại vào hôm
khác khi hạn mức đã reset.

## Cần sếp quyết — không phải việc của task này

| Nhà | Chuyện gì | Cần gì |
|---|---|---|
| **Cerebras** | Cả 2 model trả **HTTP 401 Wrong API Key**. `/v1/models` cũng 401 ⇒ khoá hỏng, không phải model hỏng. | Khoá mới trong `~/.xsgo_secrets/translation_router.env`. Chưa đo được câu nào. |
| **NVIDIA** | Cả 2 model_id trong sổ trả **HTTP 410 Gone**. | Chốt model thay thế. Catalog còn: `nvidia/nemotron-3-super-120b-a12b`, `nvidia/llama-3.1-nemotron-70b-instruct`, `nvidia/nemotron-3-nano-30b-a3b`. |
| **SambaNova** | **HTTP 402 Payment Required**. | Theo lệnh: **DỪNG, không trả tiền**. Đã dừng cả nhà, không thử model thứ hai. `Qwen3-32B` ngoài ra cũng không còn trong catalog. |
| **Gemini** | `gemini-2.0-flash` trả **404 "no longer available"**. | Chốt model thay thế: `gemini-3.5-flash`, `gemini-3.7-flash`, `gemini-flash-lite-latest` đều còn sống. |

Bốn ô này là **model_id trong sổ đã cũ**, không phải nhà cung cấp kém. Đổi
model_id là sửa sổ, không sửa code — nhưng chọn model nào là quyết định của sếp,
nên tôi liệt kê chứ không tự thay.

## Hai lỗi trong bộ đo, đều phạt-cái-đúng

Cả hai đều làm model TỐT bị chấm trượt. Ghi lại vì đây là dạng lỗi nguy hiểm
nhất trong một bộ đo: nó không kêu, nó chỉ âm thầm loại đúng thứ mình đang tìm.

**1. Adapter Cloudflare vỡ khi model trả JSON hợp lệ.**
`_goi_cloudflare` làm `(result['response'] or '').strip()`. Nhưng khi model trả
JSON đúng, Cloudflare **tự parse hộ** và `response` thành list — `.strip()` ném
ngay. Cả hai model Cloudflare bị chấm `REJECTED` trong khi bản dịch nằm sẵn
trong thân trả lời và **hoàn toàn đúng**. Sau khi vá, con llama-70b đạt
`CERTIFIED_FREE` với cỡ lô lớn nhất bảng. Một model tốt suýt mất vì cái vỏ.

**2. Trần token của NGƯỜI ĐO bị tính thành lỗi của model.**
`cohere/command-r` chặn `max_tokens` ở 4096 và trả HTTP 400; bộ đo gửi 6000.
`canary.phan_loai` gộp mọi HTTP < 500 vào `SCHEMA_FAILURE` ⇒ model bị ghi là
trượt chất lượng dù **chưa dịch câu nào**. Đã cho hạ trần rồi thử lại đúng một
lần — sau đó nó đạt cổng.

Lỗi 2 còn có mặt thứ hai, và mặt này rộng hơn: `phan_loai` cũng biến **401**
(khoá hỏng) và **410** (model đã gỡ) thành `REJECTED`. Nếu chạy với `--ghi-so`
lên sổ thật, Cerebras và NVIDIA sẽ bị ghi vĩnh viễn là "trượt chất lượng" trong
khi **chưa hề được gọi**. Đó đúng là cái bẫy §79 đã vấp một lần với 429, chỉ
đổi mã lỗi. Task này thêm bước khám đầu vào để tách `AUTH` / `MODEL_GONE` /
`QUOTA` khỏi `CHAT_LUONG`.

**Đề nghị:** hai bản vá trong `scripts/translation/providers.py` nên được merge
vào production kể cả khi sếp chưa bật nhà nào — worker thật sẽ đâm vào đúng hai
bức tường đó. Còn bước khám đầu vào nên được đưa vào `canary.phan_loai`.

## Một lỗi phương pháp của chính tôi

Vòng đo đầu chọn cỡ lô ở `max_tokens=6000` (`batch_search`) rồi **chứng nhận ở
3000** (`canary.chay` đóng cứng). Chọn trong một điều kiện, chấm trong điều kiện
chật hơn — cái trượt sinh ra ở đó là lỗi của trần token, không phải của model.
Thấy đúng thế ở gemini-3.6: lô 10 leo thang sạch ở 6000 nhưng lô đầu của canary
vỡ JSON ở 3000, làm mẫu tụt từ 20 câu xuống 10.

Đã chạy lại toàn bộ ở cùng một trần. Kết quả đổi thật: Cohere command-a từ lô 10
lên **lô 30**, open-mistral-nemo từ lô 1 lên **lô 5**. Con số trong `BAO_CAO.md`
là của vòng đã sửa.
