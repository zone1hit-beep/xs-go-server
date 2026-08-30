#!/usr/bin/env python3
"""si / bn / fil = DISABLED_BY_OWNER (30/8/2026).

Khong phai "chay nen", khong phai "de danh quota du", khong phai P2. Ba thu
tieng nay KHONG duoc dich o production duoi bat ky hinh thuc nao cho toi khi
sep ra lenh ro rang.

Test nay canh bang MA NGUON va bang SO DANG KY, vi mot cai co "chi dung khi
duoc phep" la cai co som muon co nguoi gat nham.

    python3 test_locale_disabled.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import registry as R  # noqa: E402
import router as RT  # noqa: E402
import translate_worker as w  # noqa: E402

so_loi = 0
TAT = ['si', 'bn', 'fil']


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk:
        so_loi += 1


print('\nworker chi biet BON tieng production')
kt('LOC_CHINH dung bon tieng', w.LOC_CHINH == ['vi', 'my', 'ne', 'id'], w.LOC_CHINH)
kt('NGON_NGU (payload nop) cung chi bon tieng',
   w.NGON_NGU == ['vi', 'my', 'ne', 'id'], w.NGON_NGU)
kt('co ghi ro ba tieng bi tat', set(w.LOC_TAT_THEO_LENH) == set(TAT))

src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        'translate_worker.py')).read()
print('\nkhong con CONG TAC nao de bat lai')
kt('khong con co --nen', '--nen' not in src)
kt('khong con tham so cho_nen', 'cho_nen' not in src)
kt('khong con LOC_NEN', 'LOC_NEN' not in src)
kt('khong con nhanh che do "nen"', "che_do = 'nen'" not in src
   and "che_do = 'nền'" not in src)

print('\nbo chon KHONG bao gio tra nha cho tieng bi tat')
so = R.So()
for l in TAT:
    kt(f'{l} -> khong co nha nao', RT.chon(so, l) is None)
for l in w.LOC_CHINH:
    kt(f'{l} -> van co nha', RT.chon(so, l) is not None)

print('\nso dang ky khong cho phep tieng bi tat')
for k, r in so.ban_ghi.items():
    if not r['enabled']:
        continue
    xau = set(r['allowed_locales'] or []) & set(TAT)
    kt(f'{k} khong mo tieng bi tat', not xau, xau)

print('\nco lo da chung nhan duoc giu')
r = so.lay('groq', 'qwen/qwen3.8-27b')
bp = r['batch_policy'] or {}
kt('chinh: 15x4', bp.get('sentences') == 15 and bp.get('locales') == 4, bp)
kt('du phong: 10x4', (bp.get('du_phong') or {}).get('sentences') == 10, bp)

print('\ncanary cung khong dich tieng bi tat theo mac dinh')
csrc = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                         'canary.py')).read()
kt("mac dinh --locales la bon tieng",
   "default='vi,my,ne,id'" in csrc, 'khong shadow production translation')

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
