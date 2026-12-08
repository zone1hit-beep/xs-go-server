#!/usr/bin/env python3
"""Thu chang dich ve BON tieng — 27/9/2026, sep: "7 ngon ngu lau qua".

So do tren ban sao KNOWN_GOOD 26/9 (91.570 cau) TRUOC khi sua:

    con thieu 4 tieng:  5.191 o
    con thieu 7 tieng: 38.035 o   => si/bn/fil = 86% phan con lai
    139 video con treo, trong do 47 da xong ca bon tieng chinh

Lich su cua chinh sach nay, giu lai vi no la bai hoc:

  30/8  si/bn/fil TAT HAN. Khong co cong tac bat lai — "muon bat thi phai sua
        file, va luc do co diff de nhin".
  4/9   Sep bat lai ca ba. Canh bao viet ngay tai dong do: khong nha nao duoc
        chung nhan cho ba tieng nay, nen san luong se rat thap.
  27/9  Thu lai. Canh bao 4/9 da thanh so do: 86% hang doi la ba tieng do.

    python3 test_thu_ve_bon_tieng.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import registry as R  # noqa: E402
import translate_worker as w  # noqa: E402

so_loi = 0
BON = ['vi', 'my', 'ne', 'id']
THU = ['si', 'bn', 'fil']


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk:
        so_loi += 1


print('\nworker chi con XIN bon tieng')
kt('LOC_CHINH ve bon', w.LOC_CHINH == BON, w.LOC_CHINH)
kt('NGON_NGU (payload nop) ve bon', w.NGON_NGU == BON, w.NGON_NGU)
kt('payload va LOC_CHINH khong lech nhau', w.NGON_NGU == w.LOC_CHINH)
kt('so dang ky LOCALES ve bon', R.LOCALES == BON, R.LOCALES)
for l in THU:
    kt(f'{l} khong con trong LOC_CHINH', l not in w.LOC_CHINH)
    kt(f'{l} khong con trong R.LOCALES', l not in R.LOCALES)

print('\nKHONG dung LOC_TAT_THEO_LENH de thu')
# Co tuy chon "tat theo lenh" san, va CO Y khong dung no: mot co luc chay thi
# khong de lai diff, va lan truoc chinh no da nuot mot ban va (ban cai chay ma
# cu trong khi repo da sua). Thu bang cach sua chinh danh sach thi co diff de
# nhin va co test de canh.
kt('van rong — thu bang cach sua danh sach, khong bang co luc chay',
   w.LOC_TAT_THEO_LENH == [], w.LOC_TAT_THEO_LENH)

print('\nco lo TRA VE moc da CHUNG NHAN cho bon tieng')
# Day la phan thu hai cua viec "lau qua", va no khong phai suy dien: cỡ lô cho
# BON tieng da duoc DO ngay 30/8 va ghi trong chinh tep worker —
#
#   20x4 -> model bo sot 2/20 cau (lech anh xa)   => TRUOT
#   15x4 -> 0 cau sot, 100% ca bon tieng          => DAT
#   10x4 -> 0 cau sot, 100%                       => DAT
#
# Con 9 la con so THAN TRONG dat ra cho BAY tieng (9x7 = 63 don vi, sat moc 60
# da chung nhan). Chay bon tieng ma giu 9 la tu bo 40% thong luong khong vi ly
# do nao: 15x4 = 60 don vi, dung moc DA DO SACH.
kt('cau moi lo tro lai 15 — moc da chung nhan cho 4 tieng',
   w.CAU_MOI_LO_CHINH == 15, w.CAU_MOI_LO_CHINH)
kt('don vi moi lo dung bang moc 60 da chung nhan',
   w.CAU_MOI_LO_CHINH * len(w.LOC_CHINH) == 60,
   w.CAU_MOI_LO_CHINH * len(w.LOC_CHINH))
kt('KHONG vuot moc 20x4 da do la TRUOT',
   w.CAU_MOI_LO_CHINH * len(w.LOC_CHINH) < 80)

print('\nba tieng da thu VAN giu duoc du lieu cu')
# 80.665 o si da dich nam nguyen trong DB. Cua GHI phia may chu giu bay
# (`kNgonNguChoPhep`), va so dang ky van biet ten ba tieng nay de doc lai duoc.
import batch as _b  # noqa: E402
for l in THU:
    kt(f'{l} van co ten trong bang ten ngon ngu', l in _b.TEN,
       'thu hoi khong duoc xoa kha nang doc lai du lieu cu')

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
