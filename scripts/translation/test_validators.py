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
if so_loi:
    print(f'  {so_loi} TEST TRƯỢT')
    sys.exit(1)
print('  tất cả test hồi quy ĐẠT')
