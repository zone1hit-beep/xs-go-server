#!/usr/bin/env python3
"""KIEM VAN HANH: moi tieng dang dich co nha phuc vu duoc khong?

KHONG nam trong cong truoc deploy. `provider_registry.json` la TRANG THAI CHAY —
worker ghi lai sau moi luot goi nha cung cap — nen mot test cong ma doc no se
dat/truot ngau nhien theo viec worker vua lam gi.

Nhung phep kiem nay van can: bat mot tieng de dich MA KHONG co nha nao phuc vu
duoc thi tieng do vao hang doi mai mai va khong bao gio xong. Chay no sau khi
doi danh sach locale, va sau khi bat/tat nha.

    python3 kiem_phu_locale.py          # ma thoat 1 neu co tieng khong ai phuc vu
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import registry as R  # noqa: E402
import router as RT  # noqa: E402
from translate_worker import LOC_CHINH  # noqa: E402

so = R.So()
thieu = []
print(f'\nSo dang ky: {R.DUONG_SO}')
print(f'Tieng dang dich: {LOC_CHINH}\n')
for l in LOC_CHINH:
    nha = sorted(k for k, r in so.ban_ghi.items()
                 if r['enabled'] and r['free_only']
                 and r['certification_status'] in R.DUOC_DUNG
                 and l in (r['allowed_locales'] or []))
    chon = RT.chon(so, l)
    ok = bool(nha) and chon is not None
    if not ok:
        thieu.append(l)
    print(f"  {'OK ' if ok else 'HONG'}  {l:4} · {len(nha)} nha co chung nhan"
          f" · bo chon: {'co' if chon is not None else 'KHONG AI'}")
    for k in nha[:4]:
        bp = so.ban_ghi[k].get('batch_policy')
        print(f"          {k}{'  (chua do co lo)' if not bp else ''}")

if thieu:
    print(f"\n  ⚠ {len(thieu)} tieng KHONG CO NHA PHUC VU: {thieu}")
    print('    Tieng nay se vao hang doi mai mai va khong bao gio xong.')
else:
    print('\n  Moi tieng dang dich deu co nha phuc vu duoc.')
raise SystemExit(1 if thieu else 0)
