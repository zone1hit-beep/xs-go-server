#!/usr/bin/env python3
"""Ten Nhat PHIEN AM sang chu Latinh khong phai "bia fact".

Do production 12/10/2026 tren 369 ca `bia fact` trong 7 ngay:

    335  nguon co CHU HAN   — can cach doc, KHONG kiem duoc bang regex
     43  nguon CHI HIRAGANA — kiem duoc CHAC CHAN

Ca hiragana that:
    こんにちは、さおりです。  → "Saori"   phien am DUNG
    おーこー                → "Oko"     phien am DUNG

Voi my/ne/si/bn (chu khong Latinh), ten nguoi Nhat BUOC PHAI phien am — de
nguyen chu Nhat con te hon. Cong dang phat dung viec lam dung.

Nhung nhom CHU HAN thi khong noi: trong do co loi THAT —
    千冬 → "Chidori"   (doc dung la Chifuyu)
nen noi theo chu Han la tha lot loi that. Ban va nay CHI nhan token nao
PHIEN AM DUNG mot doan kana CO THAT trong cau goc. Khong doan, khong noi bua.

Day la NOI LONG mot chieu: khong them mot phep loai nao, nen khong the sinh
ra loai oan moi.

    python3 test_phien_am_kana.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from validators import kiem, romaji_kana  # noqa: E402

so_loi = 0
DAT, TRUOT = True, False


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  →  {gc}'))
    if not dk:
        so_loi += 1


def kv(ten, jp, dich, loc, mong):
    ok, loi = kiem(jp, dich, loc)
    kt(ten, ok == mong, f'ok={ok} {loi}')


print('\nbang phien am kana')
for kana, mong in [('さおり', 'saori'), ('おーこー', 'oko'),
                   ('かちゃん', 'kachan'), ('まんじろう', 'manjiro'),
                   ('ゆず', 'yuzu'), ('サノ', 'sano'),
                   ('しんいちろう', 'shinichiro'), ('きっかわ', 'kikkawa')]:
    ra = romaji_kana(kana)
    kt(f'{kana} → {mong}', mong in ra, f'ra={sorted(ra)[:6]}')

print('\nten phien am tu HIRAGANA khong bi goi la bia')
kv('さおり → Saori (my)', 'こんにちは、さおりです。',
   'မင်္ဂလာပါ၊ Saori ပါ။', 'my', DAT)
# SUA ca test cua chinh toi: ban dich tieng Nepal chi co chu "Oko" thi bi cong
# HE CHU loai (khong co ky tu Devanagari nao) — dung, va khong lien quan den
# cong "bia fact". Dua them chu Nepal vao cho dung hinh ban dich that.
kv('おーこー → Oko (ne)', 'おーこー、元気？',
   'ओको, कसो छ?'.replace('ओको', 'Oko'), 'ne', DAT)
kv('かちゃん → Kachan (my)', 'かちゃん本当は', 'အမှန်တရားက Kachan...', 'my', DAT)

print('\nRANH GIOI: ten KHONG co trong cau goc van phai bi bat')
kv('bia "Izana" khi cau goc khong co ten',
   '容赦なく病院を上にしやがっ',
   'သူတို့သည် Izana ကို ဆေးရုံသို့ စေလွှတ်ကြသည်။', 'my', TRUOT)
kv('bia "Google" khi cau goc khong co',
   'あしたは晴れます。', 'မနက်ဖန် Google သည် ကောင်းမည်။', 'my', TRUOT)
kv('phien am SAI mot doan kana co that van bi bat',
   'さおりです。', 'Yamada ပါ။', 'my', TRUOT)

print('\ncac ca cu khong duoc hong')
kv('locale chu Latinh khong bi cong nay xet',
   'こんにちは、さおりです。', 'Xin chào, tôi là Saori.', 'vi', DAT)
kv('cau goc co katakana van duoc bo qua nhu truoc',
   'リールを見た。', 'Reels ကို ကြည့်သည်။', 'my', DAT)

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
