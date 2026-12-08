#!/usr/bin/env python3
"""Test hồi quy cho bộ kiểm.

Mỗi test ở đây tương ứng MỘT lỗi đã thật sự xảy ra trong lab này, và cả bốn
đều cùng một kiểu: bộ kiểm phạt model vì model làm ĐÚNG. Kiểu lỗi đó nguy hiểm
hơn lỗi bỏ sót — nó khiến ta loại nhầm provider tốt và không ai biết.

    python3 test_validators.py
"""
from __future__ import annotations

import sys

sys.path.insert(0, '.')
from validators import kiem  # noqa: E402

DAT, TRUOT = 'ĐẠT', 'TRƯỢT'
so_loi = 0


def kt(ten: str, jp: str, vi: str, locale: str, mong: str, vi_sao: str = '') -> None:
    global so_loi
    ok, loi = kiem(jp, vi, locale)
    thuc = DAT if ok else TRUOT
    if thuc != mong:
        so_loi += 1
        print(f'  ✗ {ten}')
        print(f'      mong {mong}, thực {thuc}  {loi}')
        if vi_sao:
            print(f'      {vi_sao}')
    else:
        print(f'  ✓ {ten}')


print('--- LỖI 1: đơn vị số đếm tiếng Nhật (万/千/億) ---')
kt('5万円 → 50.000 là ĐÚNG', '5000円じゃない、5万円だ！',
   'Không phải 5000 yên, mà là 50.000 yên!', 'vi', DAT,
   'model nở đơn vị đúng; bản đầu báo "bịa số 50000"')
kt('2万円 → 20.000 là ĐÚNG', 'で、1泊2万円ぐらい。',
   'Và, khoảng 20.000 yên cho một đêm.', 'vi', DAT)
kt('3千円 → 3.000 là ĐÚNG', '3千円でした。', 'Là 3.000 yên.', 'vi', DAT)
kt('1億 → 100.000.000 là ĐÚNG', '1億円です。', '100.000.000 yên.', 'vi', DAT)

print('--- LỖI 2: chữ số Unicode phi-ASCII ---')
kt('chữ số Miến ၂၅,၀၀၀', '1回のビザに25,000円も取るんですね。',
   'ဗီဇာတစ်ကြိမ်အတွက် ၂၅,၀၀၀ ယန်းအထိယူတာလား။', 'my', DAT,
   'bản đầu chỉ nhận [0-9] nên báo "mất số"; nhóm tiền tiếng Miến hiện 0%')
kt('chữ số Miến + nở đơn vị', '5000円じゃない、5万円だ！',
   '၅၀၀၀ ယန်းမဟုတ်ပါ၊ ၅၀၀၀၀ ယန်းပါ!', 'my', DAT)
kt('chữ số Nepal २५,०००', '25,000円払いました。',
   '२५,००० येन तिरें।', 'ne', DAT)
kt('chữ số Bengal ২৫,০০০', '25,000円払いました。',
   '২৫,০০০ ইয়েন দিয়েছি।', 'bn', DAT,
   'danda । dùng chung cho Bengali lẫn Devanagari — không phải nhiễm chữ')
kt('danda cuối câu Nepal cũng hợp lệ', 'こんにちは。', 'नमस्ते।', 'ne', DAT)

print('--- LỖI 3: số nhỏ viết thành CHỮ ---')
kt('1つ → "một" là ĐÚNG', '自分の家に1つお寺があります。',
   'Trong nhà có một khu thờ cúng.', 'vi', DAT,
   'ngôn ngữ đích viết số nhỏ thành chữ là bình thường')
kt('2人 → "hai người" là ĐÚNG', '2人で行きました。',
   'Hai người đã đi.', 'vi', DAT)

print('--- LỖI 4: từ mượn KHÔNG phải tên riêng ---')
kt('ホテル không làm câu trượt', 'ホテルを予約しました。',
   'Đã đặt khách sạn.', 'vi', DAT)
kt('ウェブサイト không làm câu trượt', 'ウェブサイトを見ました。',
   'Đã xem trang web.', 'vi', DAT)

print('--- LỖI 7: chuyển tự katakana → Latinh ---')
kt('リール → "Reels" là ĐÚNG',
   '日本語のフレーズをリールで教えていました',
   'အစပိုင်းမှာ ဂျပန်စာကို Reels နဲ့ သင်ပေးခဲ့တယ်', 'my', DAT,
   'katakana là hệ chữ tiếng Nhật dùng cho tên nước ngoài')
kt('クールハーク → "Coolhark" (Kool Herc) là ĐÚNG',
   'そのDJの名前がクールハークという名前',
   'সেই DJ-এর নাম Coolhark', 'bn', DAT)
kt('tên Latinh bịa khi nguồn KHÔNG có katakana vẫn bị bắt',
   '昨日は雨でした。', 'গতকাল Tokyo তে বৃষ্টি হয়েছিল।', 'bn', TRUOT)

print('--- NGUỒN KHÔNG CÓ CHỮ: dấu câu trơ không dịch được ---')
# Đo 20/9: 12 ô đang treo có câu gốc là đúng một dấu `。`. Không có gì để dịch
# nên model trả rỗng, cổng `rỗng` loại, ô vào sổ đen, rồi 7 ngày sau thử lại —
# một ô trong số đó đã bị gọi 932 lần. Vòng lặp đó không bao giờ có kết cục
# khác, và mỗi lượt là một lượt tải lên máy chủ dùng chung.
kt('nguồn chỉ là dấu câu, dịch rỗng → ĐẠT', '。', '', 'si', DAT,
   'không có chữ nào để dịch thì rỗng là câu trả lời đúng')
kt('nguồn chỉ là dấu câu, dịch giữ dấu → ĐẠT', '。', '.', 'bn', DAT)
kt('nguồn CÓ chữ mà dịch rỗng → vẫn TRƯỢT', '今日は寒いです。', '', 'ne', TRUOT,
   'nới cho dấu câu không được nới thành nới mọi câu rỗng')

print('--- SỐ GHÉP: đơn vị + số TRẦN (1万2000 = 12000) ---')
# Đo 24/9: 251/382 ô đang treo là vì đúng lỗi này. Câu
# 「5000円から1万2000円程度」 — `1万2000` là 12.000 yên, và MỌI thứ tiếng đích
# đều viết "12000" hoặc "12.000", cách viết đúng và tự nhiên nhất. Cổng tách
# ra `10000` + `2000` rồi kêu vừa mất số vừa bịa số cùng lúc.
#
# Hàm cộng cụm đã có từ 30/8 nhưng chỉ ghép ĐƠN VỊ với ĐƠN VỊ (`1万2千`);
# `2000` không mang đơn vị nên không bao giờ được cộng vào.
kt('1万2000円 → "12000" là ĐÚNG', '5000円から1万2000円程度になると見られて',
   'Được cho là sẽ ở mức khoảng 5000 yên đến 12.000 yên', 'vi', DAT,
   'đơn vị 万 rồi số trần liền sau là một con số ghép')
kt('1万2000円 → "12000" đúng ở tiếng Indonesia', '1万2000円です',
   'Harganya 12.000 yen', 'id', DAT)
kt('1万5000 → "15000"', '1万5000円かかります',
   'Chi phí 15.000 yên', 'vi', DAT)
kt('2万3000 → "23000"', '2万3000人が来ました',
   '23.000 người đã đến', 'vi', DAT)
kt('vẫn giữ được cách cũ: 1万2千 → "12000"', 'この商品は1万2千円です',
   'Sản phẩm này giá 12.000 yên', 'vi', DAT)
kt('số trần LỚN HƠN đơn vị thì KHÔNG ghép',
   '1万円と20000円', '10.000 yên và 20.000 yên', 'vi', DAT,
   'chỉ ghép khi phần sau nhỏ hơn đơn vị — hai con số rời phải giữ rời')
kt('viết SAI tổng vẫn bị BẮT', '1万2000円です',
   'Giá 13.000 yên', 'vi', TRUOT,
   'nới cách viết không được nới thành nới số')
kt('bỏ hẳn số vẫn bị BẮT', '1万2000円です',
   'Giá vài nghìn yên', 'vi', TRUOT)

print('--- TÊN LATINH: so KHÔNG phân biệt hoa/thường ---')
# Đo 20/9 trên 1.206 ô đang treo: 113 ô bị loại vì "bịa JLPT" trong khi câu
# gốc CÓ chữ `jlpt` — chỉ khác hoa/thường. ASR viết thường, bản dịch viết hoa
# đúng theo cách gọi phổ biến, và cổng so từng ký tự nên kết luận là bịa.
# Đây là cổng LOẠI ĐÚNG BẢN DỊCH TỐT, và nó đứng đầu danh sách nguyên nhân
# làm ô treo.
kt('gốc viết jlpt thường, dịch viết JLPT hoa → ĐÚNG',
   '皆さんはいjlptに出るかもしれません',
   'सम्भवतः यो JLPT मा देखा पर्न सक्छ।', 'ne', DAT,
   'khác hoa/thường không phải bịa fact')
kt('gốc viết JLPT hoa, dịch viết jlpt thường → ĐÚNG',
   'JLPTに出るかもしれません',
   'সম্ভবত এটি jlpt তে আসতে পারে।', 'bn', DAT)
kt('gốc KHÔNG có jlpt dạng nào → vẫn BẮT là bịa',
   'えー、独会問題ですね。',
   'အို၊ JLPT မေးခွန်းများ ဖြစ်ပါတယ်။', 'my', TRUOT,
   'nới hoa/thường không được nới thành nới hẳn')

print('--- KATAKANA: chuyển tự phải theo NGUỒN, không nới toàn cục ---')
kt('nguồn CÓ katakana → tên Latinh được chấp nhận',
   'そのDJの名前がクールハークという名前',
   'সেই DJ-এর নাম Coolhark', 'bn', DAT)
kt('nguồn CÓ katakana → Kool Herc cũng được',
   'そのDJの名前がクールハークという名前',
   'सो DJ को नाम Kool Herc हो।', 'ne', DAT)
kt('nguồn KHÔNG katakana → tên Latinh lạ vẫn bị BẮT',
   '昨日は雨でした。', 'গতকাল Tokyo তে বৃষ্টি হয়েছিল।', 'bn', TRUOT,
   'đây là ranh giới: không nới cổng toàn cục để Groq qua')
kt('nguồn KHÔNG katakana → tên người lạ vẫn bị BẮT',
   '今日は寒いです。', 'आज Yamada लाई चिसो छ।', 'ne', TRUOT)
kt('nguồn có katakana nhưng bịa SỐ thì vẫn BẮT',
   'リールで教えていました', 'Reels নিয়ে ৭৭ বার শিখিয়েছি', 'bn', TRUOT,
   'nới ở tên riêng không được nới lây sang số')

print('--- VẪN PHẢI BẮT ĐƯỢC: hỏng THẬT ---')
kt('25.000 → 2.000 là SAI', '25,000円払いました。',
   'Đã trả 2.000 yên.', 'vi', TRUOT, 'mất tiền — ca nguy hiểm nhất')
kt('bịa số không có trong nguồn', 'オンラインで買うことにしました。',
   'මුළු 123 ක් මිලදී ගැනීමට', 'si', TRUOT)
kt('nhiễm chữ Tamil trong tiếng Miến', 'オーストラリアにいました。',
   'အေسترေးலியမှာ ရှိခဲ့တယ်။', 'my', TRUOT)
kt('chép nguyên câu gốc', '25,000円払いました。',
   '25,000円払いました。', 'vi', TRUOT)
kt('bản dịch rỗng', 'こんにちは。', '', 'vi', TRUOT)
kt('lặp vô hạn', 'あ。', 'a a a a a a a a a a a a a a a a', 'vi', TRUOT)
kt('nguồn ASR lặp tiếng đệm → dịch lặp là ĐÚNG',
   'の。え。調査です。ね。今年調べたものです。はい。で。何人に聞いたんですか。',
   'हो। हे। अनुसन्धान हो। हे। यस वर्ष गरिएको हो। हो। र। कति जनासँग सोध्नुभयो।',
   'ne', DAT, 'câu gốc nói はい/え nhiều lần; bản dịch bám sát nguồn')
kt('sót chữ Nhật', 'こんにちは。', 'Xin chào 日本', 'vi', TRUOT)

print()
# --- 31/8: số gắn đơn vị đếm, nở ra thì KHÔNG được đòi lại chữ số gốc --------
# Worker dịch kẹt cứng 40 vòng ở đúng một ô (v299-s929/id, /my): câu
# 「20万円もらって今月私は30万円使いました。」 dịch thành 200000/300000 là ĐÚNG,
# nhưng bộ kiểm vẫn đòi thấy "20" và "30" nên không ô nào đạt, không ghi được
# ô nào, và video mới không bao giờ tới lượt. Lỗi thứ năm cùng kiểu.
kt('nở đơn vị rồi thì khỏi đòi chữ số gốc',
   '20万円もらって今月私は30万円使いました。',
   'Saya menerima 200000 yen dan bulan ini saya menghabiskan 300000 yen.',
   'id', DAT)
kt('dịch sai số tiền vẫn phải TRƯỢT',
   '20万円もらって今月私は30万円使いました。',
   'Saya menerima 20000 yen dan bulan ini saya menghabiskan 300000 yen.',
   'id', TRUOT)
kt('số KHÔNG gắn đơn vị đếm vẫn phải còn nguyên',
   '20人が30万円払いました。',
   'Mereka membayar 300000 yen.', 'id', TRUOT)
kt('cùng con số vừa gắn đơn vị vừa đứng riêng thì vẫn đòi',
   '20人が20万円払いました。',
   'Mereka membayar 200000 yen.', 'id', TRUOT)

print('--- LỖI 5: hai kiểu LOẠI OAN đo 13/9 trên 8.615 ô bị loại thật ---')
# 231 ô oan vì TÊN THÁNG. Mọi tiếng đích viết tháng bằng TÊN, nên chữ số
# tháng biến mất là đúng. Worker không bao giờ dịch nổi những ô này nên nó
# thử lại mãi — một ô lặp tới 138 lần — và ăn hạn mức của ô còn cứu được.
kt('10月 → "अक्टोबर" là ĐÚNG', '値上げ10月から手紙1円',
   'मूल्यवृद्धि अक्टोबरबाट, चिठ्ठी १ येन', 'ne', DAT,
   'tháng thành tên, không còn chữ số 10')
kt('12月31日 → "ဒီဇင်ဘာ ၃၁" là ĐÚNG', '12月31日のことです。',
   'ဒီဇင်ဘာ ၃၁ ရက်နေ့ ဖြစ်ပါသည်။', 'my', DAT)
kt('nhưng dịch SAI tháng vẫn TRƯỢT', '10月31日です。',
   'Ngày 31 tháng 12.', 'vi', TRUOT,
   'bỏ qua chữ số tháng KHÔNG có nghĩa là thôi canh tháng')

# 400 ô oan vì ĐƠN VỊ VIẾT THÀNH CHỮ. Tiếng đích dùng thang riêng:
# `ribu` = nghìn, `लाख` = 100 nghìn, `triệu` = 10^6. Model viết phần định trị
# rồi để chữ mang phần thang — cách viết tự nhiên nhất ở tiếng đó.
kt('15万人 → "150 ribu" là ĐÚNG', '半年ぐらいで15万人ぐらい増えた',
   'meningkat sekitar 150 ribu orang', 'id', DAT)
kt('100万円 → "१० लाख" là ĐÚNG', '100万円で作ったもの',
   '१० लाख येनमा बनाइएको', 'ne', DAT,
   'thang Nam Á: 10 lakh = 1.000.000')
kt('800万人 → "8 triệu" là ĐÚNG', '過去最多の800万人に登って',
   'đã lên tới 8 triệu người', 'vi', DAT)
kt('nhưng 20万円 → "2.000" vẫn TRƯỢT', '20万円もらいました。',
   'Tôi nhận được 2.000 yên.', 'vi', TRUOT,
   'đúng kiểu sai cổng này sinh ra để chặn: học viên đọc nhầm tiền')
kt('và 20万円 → "20.000" vẫn TRƯỢT', '20万円もらいました。',
   'Tôi nhận được 20.000 yên.', 'vi', TRUOT)

if so_loi:
    print(f'  {so_loi} TEST TRƯỢT')
    sys.exit(1)

# ---- LỖI 7 & 8, bắt được 30/8 khi chạy thử vòng đời với Groq thật ----
#
# Cả hai đều cùng họ với 6 lỗi trước: bộ kiểm phạt model vì model làm ĐÚNG.
# Trên một video 8 câu, hai lỗi này một mình loại oan 9/16 ô — tức là vứt hơn
# nửa công việc đã trả bằng hạn mức miễn phí.

print('\nsố ghép kiểu Nhật: 1万2千 = 12.000')
kt('1万2千 → 12.000 là ĐÚNG', 'この商品は1万2千円です。',
   'Sản phẩm này giá 12.000 yên.', 'vi', DAT)
kt('viết 12,000 cũng đúng', 'この商品は1万2千円です。',
   'Ang produktong ito ay 12,000 yen.', 'fil', DAT)
kt('viết tách 10.000 + 2.000 vẫn đúng', 'この商品は1万2千円です。',
   'Giá là 10.000 cộng 2.000 yên.', 'vi', DAT)
kt('nhưng 1.200 thì SAI thật', 'この商品は1万2千円です。',
   'Sản phẩm này giá 1.200 yên.', 'vi', TRUOT)

print('\ngiờ đồng hồ: 3時 và "3:00" là một')
kt('3時 → 3:00 PM là ĐÚNG', '会議は午後3時から始まります。',
   'Ang pulong ay magsisimula sa 3:00 PM.', 'fil', DAT)
kt('viết giờ bằng chữ cũng đúng', '会議は午後3時から始まります。',
   'Cuộc họp bắt đầu lúc ba giờ chiều.', 'vi', DAT)
kt('3時30分 → 3:30 đúng', '会議は午後3時30分から始まります。',
   'Cuộc họp bắt đầu lúc 3:30 chiều.', 'vi', DAT)
# Lỗ hổng này TRƯỚC ĐÂY bị che bởi chính lỗi trên: "4:00" bị chặn vì số "00"
# bị coi là bịa. Một lý do sai cho ra kết quả đúng — gỡ lý do sai ra thì lỗ
# hổng lộ nguyên hình, nên phải có cổng giờ riêng.
kt('3時 → 4:00 là SAI GIỜ', '会議は午後3時から始まります。',
   'Cuộc họp bắt đầu lúc 4:00 chiều.', 'vi', TRUOT,
   'trước đây bị che bởi lỗi "số 00 là bịa" — một lý do sai cho kết quả đúng')
kt('3時 → 4 giờ cũng SAI', '会議は午後3時から始まります。',
   'Cuộc họp bắt đầu lúc 4 giờ chiều.', 'vi', TRUOT)

# Bản trước in dòng này VÔ ĐIỀU KIỆN và thoát 0 — nghĩa là tệp test luôn báo
# "đạt" kể cả khi có test trượt, và cổng trước deploy gọi nó cũng không kiểm
# được gì. Một test luôn xanh còn tệ hơn không có test: nó tạo cảm giác an toàn.

# ---- SU CO 30/8, video 300 ramp 1: 20 o `si` bi loai trong mot lo ----
#
# Sep quan sat: "output si chua Walang / Latin token bat thuong" va "validator
# bao khong co Sinhala script". Cau hoi song con: bo kiem sai, hay model sai?
#
# Bang chung tu bang sao luu production:
#   - 20 o si cua lo 1 DA GHI, va tat ca deu la chu Sinhala that
#   - lo 2: moi tieng khac deu ghi duoc, RIENG si truot ca 20
#   - "walang" co that trong du lieu -- nhung nam duoi `fil`, va DUNG
#     ("Ano man ang tanong, walang problema." = "Hoi gi cung khong sao")
#
# => model do noi dung tieng Philippines vao o si. Bo kiem lam DUNG viec cua no.
#    Khong duoc noi bo kiem de "sua" chuyen nay.
print('\nnhiem cheo locale: tieng Philippines lot vao o Sinhala')

_SINHALA_THAT = 'ඔව්, මම හොඳින් සිටිමි.'          # o ord 3, da ghi that
_FIL_THAT = 'Ano man ang tanong, walang problema.'  # o ord 21 fil, da ghi that

kt('chu Sinhala THAT phai DAT — bo kiem khong bat oan',
   'はい、元気です。', _SINHALA_THAT, 'si', DAT,
   'chung minh khong phai validator false positive')
kt('cung chuoi Philippines do, o o fil thi DAT',
   'どんな質問でも、問題ありません。', _FIL_THAT, 'fil', DAT)
kt('nhung o o si thi phai TRUOT — day la nhiem cheo locale',
   'どんな質問でも、問題ありません。', _FIL_THAT, 'si', TRUOT,
   'khong duoc noi cong nay: mot bai hoc tieng Sinhala hien chu Tagalog')
kt('tieng Miet Dien that van DAT', 'ありがとうございます。',
   'ကျေးဇူးတင်ပါတယ်။', 'my', DAT)
kt('tieng Bengali that van DAT', 'ありがとうございます。',
   'আপনাকে ধন্যবাদ।', 'bn', DAT)
kt('tieng Nepal that van DAT', 'ありがとうございます।'.replace('।','。'),
   'धन्यवाद।', 'ne', DAT)

print('\n--- LỖI: dấu PHẨY TOÀN PHẦN trong câu Nhật là dấu LIỆT KÊ, không phải thập phân ---')
# Ca thật, production 7/12/2026 (~/.xsgo_worker/rejected.jsonl, job #1684,
# stableId v592-s97-ad0210da97): `２，３か月` = "hai, ba tháng". Bộ kiểm NFKC ra
# `2，3` rồi đổi phẩy-giữa-chữ-số thành dấu thập phân → đòi bản dịch phải có
# "2.3". Cả ba bản dịch vi/my/ne đều ĐÚNG và đều bị loại; ô trượt ≥6 lần nên
# bị TREO, và worker quay vòng không giảm được ô nào.
#
# Tiếng Nhật KHÔNG dùng phẩy làm dấu thập phân (nó dùng dấu chấm), nên phép
# đổi đó chỉ đúng cho PHÍA BẢN DỊCH (Việt/Indo dùng phẩy thập phân thật).
_JP_2_3 = '最近って言っても、２，３か月ぐらい前なんだけどね、買ったの。'
kt('２，３か月 → "2, 3 tháng" là ĐÚNG', _JP_2_3,
   'Nói là gần đây, nhưng thực ra là khoảng 2, 3 tháng trước, tôi đã mua nó.',
   'vi', DAT, 'phẩy toàn phần giữa hai chữ số Nhật = liệt kê, không phải 2.3')
kt('cùng câu, tiếng Nepal', _JP_2_3,
   'भन्ने हो भने, २, ३ महिना अगाडिको कुरा हो, तर मैले किनेको हो।',
   'ne', DAT)
kt('cùng câu, tiếng Miến', _JP_2_3,
   'နောက်ဆုံးဆိုရင်လည်း ၂၊ ၃ လခန့်အကြာက ဖြစ်ပေမယ့် ဝယ်ခဲ့တာပါ။',
   'my', DAT)
# Và cổng KHÔNG được lỏng đi: phẩy thập phân thật ở PHÍA DỊCH vẫn phải khớp.
kt('1.5t ở gốc, "1,5t" ở bản dịch vẫn ĐẠT', '1.5tから2tの間です。',
   'Khoảng giữa 1,5t và 2t.', 'vi', DAT,
   'phía dịch vẫn được coi phẩy là dấu thập phân')
kt('mất số thật thì vẫn TRƯỢT', '25,000円払いました。',
   'Tôi đã trả 2.500 yên.', 'vi', TRUOT,
   'không được nới cổng tới mức bỏ lọt sai tiền')

print('\n--- LỖI: tiếng Nhật nhóm chữ số theo 4 (vạn), không chỉ theo 3 ---')
# Ca thật, production 7/12/2026 (video 379 ord 65, ô v379-s65-d5d56a98b6):
# `1,0000円` = 10.000 yên — tiếng Nhật nhóm theo 万 nên dấu phẩy đứng trước
# BỐN chữ số. Luật bỏ phân cách chỉ nhận đúng ba chữ số, nên bản cũ đọc ra
# "1.0000" và bản vá liệt-kê đọc ra "0000"; cả hai cùng trượt một bản dịch
# ĐÚNG, và ô này đã kẹt đủ 6 lần để bị treo.
_JP_VAN = 'お金ですそれが大体、5,000円とか1,0000円ぐらいですね'
kt('1,0000円 → 10.000 là ĐÚNG', _JP_VAN,
   'Là tiền, khoảng 5.000 yên hoặc 10.000 yên.', 'vi', DAT,
   'phẩy trước BỐN chữ số = phân cách hàng vạn, không phải liệt kê')
kt('cùng câu, tiếng Indonesia', _JP_VAN,
   'Uang, sekitar 5.000 yen atau 10.000 yen.', 'id', DAT)
# Vẫn phải phân biệt được với dấu liệt kê thật (một chữ số bên phải).
kt('２，３ vẫn là liệt kê, không phải nhóm số',
   '２，３か月前です。', 'Khoảng 2, 3 tháng trước.', 'vi', DAT)
kt('5,000 ba chữ số vẫn chạy như cũ', '5,000円です。',
   'Là 5.000 yên.', 'vi', DAT)

print('\n--- LỖI: 割 là MỘT PHẦN MƯỜI, nên `9割` = 90% ---')
# Ca thật, production 7/12/2026 (video 515 ord 142, ô v515-s142-fc74819538):
# `もう9割は潰れんだからね。` = "chín phần mười đã dẹp rồi". Mọi tiếng đích
# viết thành "90%" — ĐÚNG — nhưng câu gốc chỉ có chữ số 9, nên cổng gọi "90"
# là số bịa VÀ gọi dấu % là fact bịa, phạt hai lần cùng một cách dịch đúng.
# Cả bốn tiếng vi/my/ne/id cùng trượt, ô kẹt đủ 6 lần nên bị treo.
_JP_WARI = 'もう9割は潰れんだからね。'
kt('9割 → "90%" là ĐÚNG', _JP_WARI,
   'Chín phần mười, tức 90%, đã dẹp tiệm rồi.', 'vi', DAT,
   '割 = 1/10; cổng phải nở đơn vị này như 万/千')
kt('9割 → "90 phần trăm" (không dấu %) cũng ĐÚNG', _JP_WARI,
   'Khoảng 90 phần trăm đã đóng cửa rồi.', 'vi', DAT)
kt('cùng câu, tiếng Indonesia', _JP_WARI,
   'Sekitar 90% sudah bangkrut.', 'id', DAT)
kt('3割引 → "giảm 30%" là ĐÚNG', '3割引で買いました。',
   'Tôi mua được giảm 30%.', 'vi', DAT)
# Cổng KHÔNG được lỏng: phần trăm bịa thật vẫn phải trượt.
kt('phần trăm BỊA thật vẫn TRƯỢT', '多くの店が潰れました。',
   'Có tới 90% cửa hàng đã đóng cửa.', 'vi', TRUOT,
   'câu gốc không hề có con số nào — không được nới cổng tới mức bỏ lọt')

print('\n--- LỖI: định trị THẬP PHÂN — `514万` = "5,14 triệu" ---')
# Ca thật, production 7/12/2026 (video 308 ord 828/842, ô v308-s828-ce06a08a64):
# `514万人` = 5.140.000 người. Tiếng Việt và Indonesia viết "5,14 triệu" —
# cách viết TỰ NHIÊN NHẤT — nhưng `_dinh_tri` chỉ nhận khi phép chia CHIA HẾT,
# nên 5.140.000 ÷ 10⁶ = 5,14 bị bỏ. Ô bị phạt hai lần: vừa "mất 5140000" vừa
# "bịa 5.14".
kt('514万人 → "5,14 triệu" là ĐÚNG', '514万人、大体514万人いると去年ね。',
   'Có khoảng 5,14 triệu người, năm ngoái đấy.', 'vi', DAT,
   'định trị có phần thập phân vẫn là định trị')
kt('196万人 → "1,96 triệu" là ĐÚNG', 'これ196万人です。',
   'Cái này là 1,96 triệu người.', 'vi', DAT)
kt('cùng câu, tiếng Indonesia', 'これ196万人です。',
   'Ini 1,96 juta orang.', 'id', DAT)
kt('nguyên vẫn chạy như cũ: 800万 → "8 triệu"', '800万円です。',
   'Là 8 triệu yên.', 'vi', DAT)
# Cổng KHÔNG được lỏng: bỏ mất chữ số thang vẫn phải trượt.
kt('viết trụi "514" mà bỏ mất thang thì vẫn TRƯỢT',
   'これ196万人です。', 'Cái này là 196 người.', 'vi', TRUOT,
   '196 người ≠ 1,96 triệu người — đúng kiểu sai mà mắt thường không bắt được')

if so_loi:
    print(f'\n  {so_loi} test hồi quy TRƯỢT\n')
    raise SystemExit(1)
print('\n  tất cả test hồi quy ĐẠT\n')
