#!/usr/bin/env python3
"""Phan loai nguon: hau to caption noi ve PHU DE, khong noi ve AUDIO.

Loi do duoc 4-5/10/2026. Sep: "phu de dang chan do e".

Bay video cua MOT kenh Nhat — `土くれプリンセス さおりの暮らし`, mot chi nong dan
Nhat lam vlog, tieu de tieng Nhat hoan toan — bi gan SOURCE_PERMANENT:
NON_JAPANESE_SOURCE va bi vut hoan toan. `videoCanAsr()` loc
`LIKE 'NEEDS_ASR%'` nen whisper o may nha KHONG BAO GIO cham tới chung.

So do that, so sanh hai ca:

  video 481 (bi vut)   phu de TAY 14 tieng (ar zh-TW en fr de hi id it ko pt
                       ru es th vi), KHONG co ja
                       auto 2017 khoa, chi 28 TRAN — va 28 cai do dung bang
                       bo phu de tay. KHONG co track ASR nao.
  video 461 (nhan)     phu de TAY 0
                       auto 158 khoa, 157 TRAN — ca danh sach dich cua YouTube,
                       CO `ja` tran = ASR tieng Nhat cua YouTube.

Kenh do tu dang phu de 14 thu tieng cho nguoi nuoc ngoai, va KHONG dang tieng
Nhat — nguoi Nhat khong can. YouTube bay ban dich cua TUNG track tay do thanh
`<dich>-<nguon>`, nen `nguon` = 14 tieng ay. Bo phan loai doc "nguon phu de tay
khong co ja" thanh "audio khong phai tieng Nhat".

Hau to cua mot track DICH noi ngon ngu cua TRACK NGUON, khong noi ngon ngu cua
AUDIO. Day dung la dieu chinh tep `phan_loai_nguon.py` tuyen bo o dau no:

    "khong chung minh duoc la tieng Nhat thi cung CHUA chung minh duoc la
     khong phai. Boc tieng o may nha mien phi va Whisper tu nhan dien ngon
     ngu — de no tra loi bang bang chung, thay vi toi doan bay gio roi vut
     nham nguyen lieu tot."

Bo phan loai vi pham chinh nguyen tac no viet ra.

    python3 test_phan_loai_nguon.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from phan_loai_nguon import (CAPTION, NEEDS_ASR, SOURCE_PERMANENT,  # noqa: E402
                             phan_loai)

so_loi = 0


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  →  {gc}'))
    if not dk:
        so_loi += 1


# Hinh dang THAT cua video 481 (lKxaIoyx-uY), do 5/10/2026.
TAY_481 = ['ar', 'zh-TW', 'en', 'fr', 'de', 'hi', 'id', 'it', 'ko', 'pt',
           'ru', 'es', 'th', 'vi']
# 28 ma TRAN = dung bo phu de tay (them vai bien the), roi 2017 ban dich
# `<dich>-<nguon>` sinh ra tu chung.
AUTO_481 = TAY_481 + [f'{d}-{n}' for n in TAY_481 for d in ('ja', 'en', 'ko')]

print('\nvideo Nhat co phu de TAY nhieu tieng nhung KHONG co ja')
kl, ly = phan_loai(TAY_481, AUTO_481, None)
kt('phai la NEEDS_ASR, KHONG duoc vut', kl == NEEDS_ASR, f'{kl}: {ly[:70]}')
kt('va KHONG duoc nhan bua la CAPTION', kl != CAPTION, kl)

print('\nRANH GIOI phai giu — bang chung THAT ve audio van phai chan')
# Video tieng Anh that: KHONG co phu de tay, YouTube ASR nghe ra `en` (ma TRAN),
# roi dich sang moi tieng. `nguon` = {en} va KHONG giai thich duoc bang phu de
# tay (rong) ⇒ day la bang chung ve AUDIO ⇒ van phai SOURCE_PERMANENT.
AUTO_ANH = ['en'] + [f'{d}-en' for d in ('ja', 'vi', 'ko', 'fr')]
kl2, ly2 = phan_loai([], AUTO_ANH, None)
kt('video tieng Anh that van bi chan', kl2 == SOURCE_PERMANENT, f'{kl2}: {ly2[:60]}')

kl3, _ = phan_loai([], [], 'en')
kt('sieu du lieu language=en van bi chan', kl3 == SOURCE_PERMANENT, kl3)

print('\nCAC CA CU khong duoc hong')
kt('co phu de tay ja ⇒ CAPTION',
   phan_loai(['ja', 'en'], [], None)[0] == CAPTION)
kt('co caption tu dong ja TRAN ⇒ CAPTION',
   phan_loai([], ['ja', 'en', 'fr'], None)[0] == CAPTION)
kt('sieu du lieu language=ja ⇒ NEEDS_ASR',
   phan_loai([], ['en'], 'ja')[0] == NEEDS_ASR)
kt('khong co gi ca ⇒ NEEDS_ASR (de whisper tra loi)',
   phan_loai([], [], None)[0] == NEEDS_ASR)
kt('language=NA cung ⇒ NEEDS_ASR',
   phan_loai([], [], 'NA')[0] == NEEDS_ASR)

print('\nca hon hop — SUA LAI assertion cua chinh toi')
# Ban dau toi viet ca nay va khang dinh SOURCE_PERMANENT. SAI, va toi sua theo
# SO DO THAT chu khong theo y muon cho code xanh:
#
# Do tren video 481: `nguon` = 13 tieng, va `nguon - phu_de_tay` = RONG. Nghia
# la moi "nguon" suy ra duoc giai thich HET bang phu de kenh tu dang. Shape
# duoi day cung vay: `ja-en` chi noi rang YouTube dich track `en` DA UPLOAD
# sang tieng Nhat. Khong co dong nao noi ve AUDIO.
#
# Nen ca nay phai la NEEDS_ASR — de whisper tra loi bang bang chung, mien phi.
kl4, ly4 = phan_loai(['en', 'fr', 'de'], ['en', 'fr', 'de', 'ja-en'], None)
kt('nguon giai thich HET bang phu de tay ⇒ NEEDS_ASR', kl4 == NEEDS_ASR,
   f'{kl4}: {ly4[:60]}')

print('\nRANH GIOI THAT: nguon KHONG giai thich duoc bang phu de tay')
# Kenh dang phu de tay en/fr/de, NHUNG YouTube con co ASR tieng Han (`ko` tran
# + ban dich `xx-ko`). `ko` khong nam trong bo phu de tay ⇒ no chi co the den
# tu ASR cua AUDIO ⇒ day la bang chung that ⇒ van phai chan.
kl5, ly5 = phan_loai(['en', 'fr', 'de'],
                     ['en', 'fr', 'de', 'ko', 'ja-ko', 'en-ko'], None)
kt('ASR non-ja NGOAI bo phu de tay van bi chan', kl5 == SOURCE_PERMANENT,
   f'{kl5}: {ly5[:60]}')

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
