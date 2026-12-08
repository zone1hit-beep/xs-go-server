# Canary bóng — 7 nhà miễn phí · 30/08/2026

Tiếng đo **vi · my · ne · id** · ngưỡng **90% từng tiếng** · `PAID_ALLOWED=false` · si/bn/fil **KHÔNG đo**

**Không nhà nào được bật.** Bảng này là ĐỀ XUẤT để sếp quyết; sổ production không bị đụng.

| provider/model                                        | VI   | MY   | NE   | ID   | lô tốt nhất   | hạn mức                         | đv dịch/ngày | video/ngày | trạng thái         |
|-------------------------------------------------------|------|------|------|------|---------------|---------------------------------|--------------|------------|--------------------|
| `cerebras/llama-3.3-70b`                              | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `cerebras/qwen-3-32b`                                 | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast` | 100% | 95%  | 100% | 100% | 30×4 = 118 đv | không trả header                | —            | —          | **CERTIFIED_FREE** |
| `cloudflare/@cf/qwen/qwen2.5-coder-32b-instruct`      | —    | —    | —    | —    | —             | —                               | —            | —          | **REJECTED**       |
| `cohere/command-a-03-2025`                            | 100% | 100% | 100% | 100% | 30×4 = 120 đv | 1000 lượt/tháng · 20/phút       | 4.000        | 2,6        | **CERTIFIED_FREE** |
| `cohere/command-r-08-2024`                            | 100% | 90%  | 100% | 100% | 10×4 = 40 đv  | 1000 lượt/tháng · 20/phút       | 1.333        | 0,9        | **CERTIFIED_FREE** |
| `gemini/gemini-2.0-flash`                             | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `gemini/gemini-3.6-flash`                             | 100% | 100% | 100% | 100% | 1×4 = 4 đv    | không trả header                | —            | —          | **CERTIFIED_FREE** |
| `mistral/mistral-small-latest`                        | 100% | 100% | 100% | 100% | 30×4 = 120 đv | 50 lượt/phút · 50000 tok/phút   | 2.616.596    | >87 ⚠      | **CERTIFIED_FREE** |
| `mistral/open-mistral-nemo`                           | 100% | 100% | 100% | 100% | 5×4 = 20 đv   | 188 lượt/phút · 625000 tok/phút | 5.414.400    | >87 ⚠      | **CERTIFIED_FREE** |
| `nvidia/meta/llama-3.3-70b-instruct`                  | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `nvidia/qwen/qwen3-next-80b-a3b-instruct`             | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `sambanova/Meta-Llama-3.3-70B-Instruct`               | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |
| `sambanova/Qwen3-32B`                                 | —    | —    | —    | —    | —             | —                               | —            | —          | **DISABLED**       |

## Vì sao trượt / chưa đo được

- `cerebras/llama-3.3-70b` — khoá hỏng (401) — CHƯA ĐO · khoá không dùng được (HTTP 401) — CHƯA ĐO, không phải trượt chất lượng
- `cerebras/qwen-3-32b` — khoá hỏng (401) — CHƯA ĐO · khoá không dùng được (HTTP 401) — CHƯA ĐO, không phải trượt chất lượng
- `cloudflare/@cf/qwen/qwen2.5-coder-32b-instruct` — ĐO RỒI, chất lượng dưới ngưỡng · không có bậc lô nào qua được — xem bac_lo · 
- `gemini/gemini-2.0-flash` — nhà đã gỡ model (404/410) — CHƯA ĐO · nhà đã gỡ model này (HTTP 404) — model_id trong sổ đã cũ, cần sếp chốt model thay thế
- `nvidia/meta/llama-3.3-70b-instruct` — nhà đã gỡ model (404/410) — CHƯA ĐO · nhà đã gỡ model này (HTTP 410) — model_id trong sổ đã cũ, cần sếp chốt model thay thế
- `nvidia/qwen/qwen3-next-80b-a3b-instruct` — nhà đã gỡ model (404/410) — CHƯA ĐO · nhà đã gỡ model này (HTTP 410) — model_id trong sổ đã cũ, cần sếp chốt model thay thế
- `sambanova/Meta-Llama-3.3-70B-Instruct` — đòi tiền (402) — DỪNG NHÀ · tín hiệu tính tiền: HTTP 402 Payment Required
- `sambanova/Qwen3-32B` — đòi tiền (402) — DỪNG NHÀ · BỎ QUA — nhà sambanova đã dừng vì HTTP 402 ở model kia; ngoài ra model_id này cũng không còn trong catalog (410)

## Cảnh báo trên các model ĐẠT cổng

- `cohere/command-r-08-2024` — chỉ chấm được 10/20 câu · 1/2 lô vỡ JSON — model không ổn định
- `gemini/gemini-3.6-flash` — chỉ chấm được 9/20 câu · cỡ lô 1 câu — thông lượng quá thấp để gánh hàng đợi
- `mistral/open-mistral-nemo` — chỉ chấm được 10/20 câu · 2/4 lô vỡ JSON — model không ổn định

## Căn cứ thông lượng

- `cloudflare/@cf/meta/llama-3.3-70b-instruct-fp8-fast` — nhà không trả header hạn mức — KHÔNG ĐO ĐƯỢC
- `cohere/command-a-03-2025` — 1000 lượt/tháng (header) ÷ 30
- `cohere/command-r-08-2024` — 1000 lượt/tháng (header) ÷ 30
- `gemini/gemini-3.6-flash` — nhà không trả header hạn mức — KHÔNG ĐO ĐƯỢC
- `mistral/mistral-small-latest` — 50 lượt/phút ∩ 50000 token/phút ÷ 3302 token/lượt — CHƯA biết trần ngày/tháng, đây là TRẦN TRÊN
- `mistral/open-mistral-nemo` — 188 lượt/phút ∩ 625000 token/phút ÷ 949 token/lượt — CHƯA biết trần ngày/tháng, đây là TRẦN TRÊN

**Đạt cổng: 6/14 model · 4 nhà**
