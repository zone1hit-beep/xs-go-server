#!/usr/bin/env python3
"""Bể ứng viên v2 — chọn TỪ DANH MỤC ĐANG SỐNG, không từ sổ cũ.

Vì sao không lấy từ sổ: canary v1 mất 4 ô đo vì đúng lý do đó. NVIDIA trả 410
Gone và Gemini trả 404 "no longer available" — sổ là ảnh chụp của một ngày,
model_id thì nhà cung cấp gỡ lúc nào tuỳ họ. Ứng viên ở đây lấy từ
`kham_pha.py` chạy CÙNG NGÀY.

Mỗi ứng viên phải nêu LÝ DO nó đáng tốn hạn mức. "Có trong danh mục" không phải
lý do — danh mục có 396 model và phần lớn là model viết code, model an toàn,
model nhạc.
"""

# ly_do: vì sao model này đáng đo cho việc dịch JA → vi/my/ne/id.
# Bỏ hẳn khỏi bể: model code, model an toàn/kiểm duyệt, model nhạc/ảnh,
# model chuyên ngành hẹp (tài chính, y), model router tự động.

BE = [
    # ---------------- NVIDIA NIM — thay cho 2 model_id đã 410 ----------------
    dict(p='nvidia', m='nvidia/riva-translate-4b-instruct-v2',
         ly_do='model DỊCH chuyên dụng của NVIDIA — ưu tiên số 1 của sếp',
         nhom='dich_chuyen_dung'),
    dict(p='nvidia', m='minimaxai/minimax-m3',
         ly_do='MiniMax đa ngữ; bản :free trên OpenRouter đã đạt cổng ở v1',
         nhom='da_ngu'),
    dict(p='nvidia', m='nvidia/nemotron-3-super-120b-a12b',
         ly_do='Nemotron đa ngữ, cỡ lớn nhất còn gọi được không trả phí',
         nhom='da_ngu'),
    dict(p='nvidia', m='moonshotai/kimi-k3',
         ly_do='Kimi đa ngữ, cửa sổ ngữ cảnh rộng — hợp lô lớn',
         nhom='da_ngu'),
    dict(p='nvidia', m='google/gemma-4-31b-it',
         ly_do='Gemma 4 đa ngữ; đối chứng với cùng model trên Gemini/OpenRouter',
         nhom='da_ngu'),

    # ---------------- GEMINI — đo lại TOÀN BỘ, sổ cũ sai hai lần -----------
    # Hạn mức Gemini là **20 lượt/NGÀY cho MỖI model** — nhà tự khai nguyên văn
    # trong thân 429: `GenerateRequestsPerDayPerProjectPerModel-FreeTier
    # quotaValue=20`. Chữ `PerModel` là mấu chốt: mỗi model có bể RIÊNG, nên
    # cắm thêm model là cộng thêm hạn mức, không phải chia nhau một bể.
    #
    # Nó cũng giải thích câu hỏi treo của v1 — "gemini cỡ lô không tái lập
    # được". Không phải model bất ổn: v1 đo hết 20 lượt của ngày hôm đó rồi
    # những lượt sau trả 429, nên lần chạy thứ hai thấy cỡ lô nhỏ hơn.
    #
    # `gemini-2.5-flash` và `-flash-lite` CÓ trong ListModels nhưng gọi thì 404
    # "no longer available to new users" — danh mục liệt kê rộng hơn quyền của
    # khoá này. Đó là lý do phải thăm dò bằng một lượt gọi thật, không tin
    # danh mục.
    dict(p='gemini', m='gemini-3.5-flash-lite',
         ly_do='bậc lite mới nhất còn gọi được bằng khoá này; bể 20 lượt/ngày '
               'riêng',
         nhom='free_tier'),
    dict(p='gemini', m='gemini-3.1-flash-lite',
         ly_do='bể 20 lượt/ngày RIÊNG — cộng thêm chứ không chia với 3.5',
         nhom='free_tier'),
    dict(p='gemini', m='gemini-flash-lite-latest',
         ly_do='bí danh `latest` tính là model riêng ở phía hạn mức ⇒ thêm 20 '
               'lượt/ngày nữa',
         nhom='free_tier'),
    dict(p='gemini', m='gemma-4-26b-a4b-it',
         ly_do='Gemma chạy trên hạ tầng Gemini, bể hạn mức tách khỏi gemini-*',
         nhom='free_tier'),

    # ---------------- OPENROUTER — thử lại các con từng 429 -----------------
    # Trần 50 lượt/NGÀY cho CẢ khoá (nhà tự khai: is_free_tier=true). Mỗi lượt
    # tiêu ở đây là một lượt không còn để đo con khác — nên bể này phải hẹp.
    dict(p='openrouter', m='z-ai/glm-5.2:free',
         ly_do='GLM đa ngữ, sếp nêu đích danh; v1 dừng ở COOLDOWN chưa đo được',
         nhom='thu_lai_429'),
    dict(p='openrouter', m='google/gemma-4-31b-it:free',
         ly_do='v1 COOLDOWN chưa đo được; đối chứng với bản trên Gemini',
         nhom='thu_lai_429'),
    dict(p='openrouter', m='nvidia/nemotron-3-ultra-550b-a55b:free',
         ly_do='v1 COOLDOWN; model lớn nhất trong bể free',
         nhom='thu_lai_429'),
    dict(p='openrouter', m='minimax/minimax-m2.7:free',
         ly_do='MiniMax bản trước m3; v1 mới TESTING, chưa có số',
         nhom='chua_do'),
    dict(p='openrouter', m='thinkingmachines/inkling:free',
         ly_do='ngữ cảnh 1M, v1 chưa đo',
         nhom='chua_do'),
    dict(p='openrouter', m='nvidia/nemotron-3.5-lightning:free',
         ly_do='Nemotron bản nhanh, v1 chưa đo',
         nhom='chua_do'),

    # ---------------- CLOUDFLARE — bể mới, v1 chỉ đo 2/31 ------------------
    dict(p='cloudflare', m='@cf/aisingapore/gemma-sea-lion-v4-27b-it',
         ly_do='SEA-LION huấn luyện RIÊNG cho tiếng Đông Nam Á — id và my nằm '
               'đúng trong miền của nó; đây là ứng viên đáng nhất cả đợt',
         nhom='chuyen_dong_nam_a'),
    dict(p='cloudflare', m='@cf/qwen/qwen3.8-27b',
         ly_do='CÙNG HỌ với model đang chạy production trên Groq — nếu đạt thì '
               'có nhà thứ hai cho đúng con đã tin dùng',
         nhom='da_ngu'),
    dict(p='cloudflare', m='@cf/zai-org/glm-5.3-flash',
         ly_do='GLM bản nhanh, sếp nêu đích danh',
         nhom='da_ngu'),
    dict(p='cloudflare', m='@cf/mistralai/mistral-small-3.1-24b-instruct',
         ly_do='mistral-small đã đạt cổng ở nhà Mistral — bản Cloudflare cho '
               'thêm hạn mức cho cùng chất lượng đã biết',
         nhom='da_ngu'),
    dict(p='cloudflare', m='@cf/meta/llama-4-scout-17b-16e-instruct',
         ly_do='Llama 4 đa ngữ, mới hơn llama-3.3 đã đạt cổng ở v1',
         nhom='da_ngu'),

    # ---------------- COHERE — hai con v1 chưa chạm ------------------------
    # Trần 1.000 lượt/THÁNG cho cả khoá (header x-endpoint-monthly-call-limit).
    dict(p='cohere', m='command-a-translate-08-2025',
         ly_do='model DỊCH chuyên dụng của Cohere — v1 không hề thử',
         nhom='dich_chuyen_dung'),
    dict(p='cohere', m='c4ai-aya-expanse-32b',
         ly_do='Aya là dòng ĐA NGỮ của Cohere, làm ra để phủ tiếng ít tài nguyên '
               '— my và ne đúng là chỗ đó',
         nhom='da_ngu'),

    # ---------------- MISTRAL — thêm bậc thông lượng -----------------------
    dict(p='mistral', m='ministral-8b-latest',
         ly_do='rẻ token hơn mistral-small đã đạt cổng ⇒ lô to hơn trong cùng '
               'trần token/phút',
         nhom='thong_luong'),
]

# Nhà bị chặn cứng ở v2, KHÔNG đưa vào bể:
#   cerebras  — HTTP 401 "wrong_api_key", cần sếp cấp khoá mới (xem BAO_CAO)
#   sambanova — HTTP 402, và danh mục tự khai giá > 0 ⇒ PAYMENT_BLOCKED
CHAN = {
    'cerebras': 'AUTH_BLOCKED — khoá bị nhà từ chối, cần Owner cấp khoá mới',
    'sambanova': 'PAYMENT_BLOCKED — 402 + bảng giá tự khai > 0',
}
