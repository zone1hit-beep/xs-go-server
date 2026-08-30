#!/usr/bin/env python3
"""Cong cu do KHONG duoc bien loi thanh "khong thieu gi".

Loi that 30/8: `do_trang_thai.py` doc `src.get('sentences', [])`, nen mot phan
hoi 409 (khong phai chu lease) bi doc thanh danh sach rong, vong lap dung ngay,
va cong cu bao "0 o thieu" trong khi thuc te con 528. Tren co so con so do toi
da bao voi sep rang video 300 da du bon tieng — SAI.

Mot cong cu do bao sai con nguy hon khong do: no dung de ra quyet dinh.

    python3 test_do_trang_thai.py
"""
from __future__ import annotations

import os
import re
import sys

so_loi = 0


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk:
        so_loi += 1


_raw = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                         'do_trang_thai.py')).read()
# Bo dong ghi chu truoc khi kiem: chinh cau ghi chu giai thich loi cu co chua
# `src.get('sentences', [])`, va dem ca ghi chu la tu bat nham minh — day la
# lan thu tu trong phien nay mac dung mot cai bay.
src = '\n'.join(l for l in _raw.split('\n') if not l.strip().startswith('#'))

print('\nphan hoi khac 200 phai BAO LOI, khong duoc nuot')
kt('co kiem ma HTTP truoc khi doc du lieu', "if ma != 200:" in src)
# Kiem MOI cho `if ma != 200:` deu thoat, khong chi cho dau tien: file co hai
# cho kiem ma (luc nhan viec va luc doc /source), va chi kiem mot cho la de lot
# dung cho con lai.
_khoi = src.split('if ma != 200:')[1:]
kt('moi nhanh khac-200 deu thoat, khong tra rong',
   all(('raise SystemExit' in k[:300] or 'SystemExit' in k[:300]) for k in _khoi),
   f'{len(_khoi)} nhanh')
kt('khong con .get("sentences", []) nuot loi',
   "src.get('sentences', [])" not in src and 'src.get("sentences", [])' not in src)
kt('doc thang src["sentences"] sau khi da kiem ma', "src['sentences']" in src)

print('\ncong cu phai noi ro no dang doc gi')
kt('in NGUON live', 'production LIVE' in _raw)
kt('in ma HTTP', 'HTTP cuối cùng' in _raw)
kt('in van tay nguon', 'sourceRevision' in _raw)

print('\nkhong duoc dung ban sao luu de ket luan trang thai live')
kt('khong doc file backup', 'xs_go_backups' not in _raw)
kt('khong mo sqlite truc tiep', 'sqlite3' not in _raw)

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
