## Bảng 1 — model ĐÃ ĐO (bước B)

| Nhà | Model ID chính xác | VI | MY | NE | ID | Lô tốt nhất | Đơn vị/lượt | Trễ TB | Ổn định | Trạng thái |
|---|---|---|---|---|---|---|---|---|---|---|
| cloudflare | `@cf/aisingapore/gemma-sea-lion-v4-27b-it` | 100% | 100% | 100% | 100% | 30 | 120 | 39900ms | 1/1 lô | **READY_FOR_INTEGRATION** |
| cloudflare | `@cf/meta/llama-4-scout-17b-16e-instruct` | — | — | — | — | — | — | —ms | — | **NOT_TESTABLE** |
| cloudflare | `@cf/mistralai/mistral-small-3.1-24b-instruct` | — | — | — | — | — | — | —ms | — | **NOT_TESTABLE** |
| cloudflare | `@cf/qwen/qwen3.8-27b` | 100% | 100% | 100% | 100% | 1 | 4 | 58453ms | 12/14 lô | **READY_FOR_INTEGRATION** |
| cohere | `c4ai-aya-expanse-32b` | — | — | — | — | — | — | —ms | — | **REJECTED** |
| cohere | `command-a-translate-08-2025` | 100% | 90% | 100% | 100% | 20 | 80 | 70898ms | 1/1 lô | **READY_FOR_INTEGRATION** |
| gemini | `gemini-3.1-flash-lite` | 100% | 100% | 100% | 100% | 30 | 120 | 9562ms | 1/1 lô | **READY_FOR_INTEGRATION** |
| gemini | `gemini-3.5-flash-lite` | 100% | 95% | 100% | 100% | 30 | 117 | 9688ms | 1/1 lô | **REJECTED** |
| gemini | `gemini-flash-lite-latest` | 100% | 100% | 100% | 100% | 1 | 4 | 1367ms | 15/15 lô | **READY_FOR_INTEGRATION** |
| mistral | `ministral-8b-latest` | 100% | 100% | 100% | 100% | 1 | 4 | 2192ms | 11/13 lô | **READY_FOR_INTEGRATION** |
| nvidia | `minimaxai/minimax-m3` | 100% | 95% | 100% | 100% | 10 | 39 | 155442ms | 2/2 lô | **READY_FOR_INTEGRATION** |
| nvidia | `nvidia/nemotron-3-super-120b-a12b` | 88% | 62% | 88% | 88% | 1 | 4 | 43551ms | 8/9 lô | **REJECTED** |
| openrouter | `minimax/minimax-m2.7:free` | 95% | 95% | 95% | 95% | 1 | 4 | 32132ms | 20/20 lô | **READY_FOR_INTEGRATION** |
| openrouter | `nvidia/nemotron-3-ultra-550b-a55b:free` | — | — | — | — | — | — | —ms | — | **NOT_TESTABLE** |

## Bảng 2 — model KHÔNG ĐO ĐƯỢC (dừng ở bước A)

| Nhà | Model ID | Loại lỗi | Bằng chứng (nguyên văn từ API) |
|---|---|---|---|
| cloudflare | `@cf/zai-org/glm-5.3-flash` | **PAYMENT_BLOCKED** | HTTP 403: {"errors":[{"message":"AiError: Model @cf/zai-org/glm-5.3-flash is not available on the Workers Free plan: Model @cf/zai-org/glm-5.3-flash i |
| gemini | `gemma-4-26b-a4b-it` | **ECHO_TEMPLATE** | trả lại nguyên khuôn mẫu trong prompt, không dịch: *   Source text: "はい皆さん、こんにちは。" (Japanese)     *   Target languages: Vietnamese (vi), Indonesian (i |
| nvidia | `google/gemma-4-31b-it` | **INFRA_QUOTA** | HTTP 500: HTTP 500: {"type":"urn:inference-connection:problem-details:internal-server-error","title":"Internal Server Error","status":500,"detail":"In |
| nvidia | `nvidia/riva-translate-4b-instruct-v2` | **ECHO_TEMPLATE** | trả lại nguyên khuôn mẫu trong prompt, không dịch: [{"id":"t1","t":{"vi":"...","id":"..."}}] |
| openrouter | `google/gemma-4-31b-it:free` | **INFRA_QUOTA** | HTTP 429: {"error":{"message":"Provider returned error","code":429,"metadata":{"raw":"google/gemma-4-31b-it:free is temporarily rate-limited upstream. |
| openrouter | `nvidia/nemotron-3.5-lightning:free` | **ECHO_TEMPLATE** | trả lại nguyên khuôn mẫu trong prompt, không dịch: Here's a thinking process:  1.  **Analyze the Input:**    - Input line: `t1	はい皆さん、こんにちは。`    - Stru |
| openrouter | `thinkingmachines/inkling:free` | **POLICY_BLOCKED** | HTTP 403: {"error":{"message":"thinkingmachines/inkling:free is only available on agentic harnesses. Try plugging it into a coding agent or productivi |
| openrouter | `z-ai/glm-5.2:free` | **INFRA_QUOTA** | HTTP 429: {"error":{"message":"Provider returned error","code":429,"metadata":{"raw":"z-ai/glm-5.2:free is temporarily rate-limited upstream. Please r |

## Công suất miễn phí CÓ THỂ THÊM — **MODELED**, chưa đo một ngày thật

| Nhà | Model | Trần/ngày | Kiểu trần | Đơn vị/lượt | Đơn vị/ngày | Video/ngày | Nguồn con số |
|---|---|---|---|---|---|---|---|
| cloudflare | `@cf/aisingapore/gemma-sea-lion-v4-27b-it` | — | NEURON | 120 | **KHÔNG ĐO ĐƯỢC** | — | thân 429 tự khai "you have used up your daily free allocation of 10,000 neurons" — tính theo Neuron, KHÔNG theo lượt; đo được 30/8: ~22 lượt cỡ này là hết sạch ngày |
| cloudflare | `@cf/qwen/qwen3.8-27b` | — | NEURON | 4 | **KHÔNG ĐO ĐƯỢC** | — | thân 429 tự khai "you have used up your daily free allocation of 10,000 neurons" — tính theo Neuron, KHÔNG theo lượt; đo được 30/8: ~22 lượt cỡ này là hết sạch ngày |
| cohere | `command-a-translate-08-2025` | 33 | CHUNG_KHOA | 80 | 2,640 | 1.7 | header `x-endpoint-monthly-call-limit: 1000` (lượt/THÁNG) ÷ 30 — cả khoá chia nhau |
| gemini | `gemini-3.1-flash-lite` | 20 | MOI_MODEL | 120 | 2,400 | 1.6 | thân 429 tự khai: `GenerateRequestsPerDayPerProjectPerModel-FreeTier` `quotaValue=20` — chữ **PerModel** nghĩa là cắm thêm model thì CỘNG thêm hạn mức |
| gemini | `gemini-flash-lite-latest` | 20 | MOI_MODEL | 4 | 80 | 0.1 | thân 429 tự khai: `GenerateRequestsPerDayPerProjectPerModel-FreeTier` `quotaValue=20` — chữ **PerModel** nghĩa là cắm thêm model thì CỘNG thêm hạn mức |
| mistral | `ministral-8b-latest` | — | CHI_PHUT | 4 | **KHÔNG ĐO ĐƯỢC** | — | header chỉ nói về PHÚT, không nói NGÀY |
| nvidia | `minimaxai/minimax-m3` | — | KHONG_KHAI | 39 | **KHÔNG ĐO ĐƯỢC** | — | không trả header hạn mức nào |
| openrouter | `minimax/minimax-m2.7:free` | 50 | CHUNG_KHOA | 4 | 200 | 0.1 | `/api/v1/key` tự khai `is_free_tier: true` ⇒ 50 lượt/ngày cho CẢ khoá, mọi model chia nhau |

**Tổng MODELED: 5,320 đơn vị/ngày ≈ 3.5 video/ngày.**

Con số này là TRẦN TRÊN suy từ header/thân lỗi của nhà, **không phải** đo một ngày thật. Nó bỏ sót hai thứ theo hướng lạc quan: Cloudflare tính theo Neuron chứ không theo lượt (nên `—`), và NVIDIA/Mistral không trả trần NGÀY nào. Muốn con số dùng được để xếp lịch thì phải chạy một ngày thật.
