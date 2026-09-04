#!/usr/bin/env python3
"""Chinh sach locale: BAY tieng duoc DICH, BON tieng duoc CONG XUAT BAN doi.

Lich su, giu lai vi no giai thich vi sao tep nay ton tai:

  30/8/2026  si/bn/fil = DISABLED_BY_OWNER. Tep nay khi do ten la
             `test_locale_disabled.py` va canh dieu NGUOC LAI: worker chi duoc
             biet bon tieng, khong duoc co cong tac nao de bat lai.
  4/9/2026   Sep BAT LAI ca ba. Tep doi ten va dao noi dung.

Bat biet QUAN TRONG NHAT o day khong phai con so bay hay bon, ma la: HAI DANH
SACH DO PHAI TACH NHAU. Gop lai thi "bat them mot tieng de dich" dong nghia voi
"chan xuat ban cho toi khi tieng do xong ca kho" — khong ai muon the, va cung
khong ai nhan ra cho toi luc nhin so.

    python3 test_locale_policy.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import registry as R  # noqa: E402
import router as RT  # noqa: E402
import translate_worker as w  # noqa: E402

so_loi = 0
BAY = ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']
CONG_DOI = ['vi', 'my', 'ne', 'id']


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk:
        so_loi += 1


print('\nworker dich CA BAY tieng (sep bat lai 4/9/2026)')
kt('LOC_CHINH du bay', w.LOC_CHINH == BAY, w.LOC_CHINH)
kt('NGON_NGU (payload nop) du bay', w.NGON_NGU == BAY, w.NGON_NGU)
kt('khong con tieng nao bi tat theo lenh', w.LOC_TAT_THEO_LENH == [], w.LOC_TAT_THEO_LENH)

print('\nCONG XUAT BAN van chi doi BON — day la bat bien phai giu')
_db = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        '..', '..', 'lib', 'db.dart'), encoding='utf-8').read()
kt('kTiengDangBat (cong doi) van bon tieng',
   "static const kTiengDangBat = ['vi', 'my', 'ne', 'id'];" in _db)
kt('kTiengDich (dem di dich) la danh sach RIENG',
   'static const kTiengDich' in _db)
kt('cong xuat ban KHONG doc kTiengDich',
   'kTiengDich' not in _db.split('congXuatBan')[1][:4000] if 'congXuatBan' in _db else False)

print('\nco lo lo lai voi bay tieng, khong be nguyen mo cua bon tieng')
# 15 cau x 7 tieng = 105 don vi, gan gap doi moc 60 da chung nhan — dung vung ma
# 20x4 bat dau bo sot cau. Chua do thi phai lay so THAN TRONG.
kt('cau moi lo <= 10 khi chay bay tieng', w.CAU_MOI_LO_CHINH <= 10,
   w.CAU_MOI_LO_CHINH)
kt('don vi moi lo khong vuot moc da chung nhan nhieu',
   w.CAU_MOI_LO_CHINH * len(w.LOC_CHINH) <= 70,
   w.CAU_MOI_LO_CHINH * len(w.LOC_CHINH))

# CO Y KHONG kiem so dang ky o day.
#
# `provider_registry.json` la TRANG THAI CHAY, do worker ghi lai sau MOI luot
# goi nha cung cap. Mot test cong deploy ma doc no thi ket qua phu thuoc vao
# worker vua lam gi trong ba giay truoc — dat/truot ngau nhien, va roi se bi bo
# qua nhu moi test hay do oan.
#
# Phep kiem "moi tieng phai co it nhat mot nha" van CAN, nhung no la kiem VAN
# HANH chu khong phai kiem MA NGUON: xem `kiem_phu_locale.py`.

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
