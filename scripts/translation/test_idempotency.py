#!/usr/bin/env python3
"""opId phai deterministic theo NOI DUNG submission, khong theo so thu tu lo.

Loi that 30/8 (RAMP 1, video 300): opId = f'{job_id}-lo{lo}', ma `lo` dem lai
tu 1 moi luot chay. jobId/sourceRevision/policy deu khong doi, nen moi luot
chay phat lai dung cung bo khoa chong trung. May chu lam DUNG: tu choi ghi lai,
tra duplicate=true kem `written` cua lan truoc. Worker khong doc co `duplicate`
nen cong con so cu nhu vua ghi — bao "548 o" trong khi khong o nao duoc ghi.

Bang chung: bon luot chay doc lap cho ra dung cung day 89,95,81,28,18,...

    python3 test_idempotency.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import translate_worker as w  # noqa: E402

so_loi = 0


def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk:
        so_loi += 1


NOP_A = [
    {'stableId': 'v300-s10-aaa', 'my': 'မြန်မာ ၁', 'ne': 'नेपाली १'},
    {'stableId': 'v300-s11-bbb', 'my': 'မြန်မာ ၂', 'ne': 'नेपाली २'},
]
NOP_B = [
    {'stableId': 'v300-s20-ccc', 'my': 'မြန်မာ ၃', 'ne': 'नेपाली ३'},
]
# Cung stableId + cung locale, nhung BAN DICH khac
NOP_A_KHAC = [
    {'stableId': 'v300-s10-aaa', 'my': 'မြန်မာ ၁ (sua)', 'ne': 'नेपाली १'},
    {'stableId': 'v300-s11-bbb', 'my': 'မြန်မာ ၂', 'ne': 'नेपाली २'},
]

V, P = 'v1', '15x4'


def op(nop, v=V, p=P):
    return w.op_id_cua(nop, v, p)


print('\nA. cung payload => cung opId')
kt('lap lai cho ra cung opId', op(NOP_A) == op(NOP_A))
kt('opId la chuoi hex on dinh',
   isinstance(op(NOP_A), str) and len(op(NOP_A)) >= 16, op(NOP_A))

print('\nB. thu tu cell KHAC nhau van ra cung opId (canonical hoa)')
kt('dao thu tu cau', op(NOP_A) == op(list(reversed(NOP_A))))
kt('dao thu tu locale trong mot cau',
   op([{'stableId': 'v300-s10-aaa', 'my': 'x', 'ne': 'y'}])
   == op([{'stableId': 'v300-s10-aaa', 'ne': 'y', 'my': 'x'}]))

print('\nC. payload KHAC stableId => opId khac')
kt('lo B khac lo A', op(NOP_A) != op(NOP_B))

print('\nD. cung stableId/locale nhung BAN DICH khac => opId khac')
kt('doi mot ban dich la doi opId', op(NOP_A) != op(NOP_A_KHAC),
   'neu giong nhau thi ban sua se bi nuot')

print('\nE. so thu tu lo KHONG con anh huong')
_raw = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                         'translate_worker.py')).read()
# Bo dong ghi chu: chinh cau ghi chu giai thich loi cu co chua `-lo{lo}`.
_src = '\n'.join(l for l in _raw.split('\n')
                 if not l.strip().startswith('#')
                 and not l.strip().startswith('///'))
_src = _src.split('"""')
_src = ''.join(_src[i] for i in range(0, len(_src), 2))
kt("khong con opId = '{job_id}-lo{lo}'", "-lo{lo}" not in _src)
kt('opId sinh tu ham op_id_cua', "'opId': op_id_cua(" in _src
   or 'op_id_cua(nop' in _src)

print('\nF. validator/policy nam trong opId')
kt('doi validator_version => opId khac', op(NOP_A, v='v2') != op(NOP_A))
kt('doi policy => opId khac', op(NOP_A, p='10x4') != op(NOP_A))

print('\nG. worker PHAI doc co duplicate')
kt('co doc truong duplicate', "duplicate" in _src)
_nhanh = '\n'.join(l for l in _src.split('\n') if not l.strip().startswith('#'))
kt('co nhan DUPLICATE_SUBMISSION', 'DUPLICATE_SUBMISSION' in _nhanh)
# Kiem DONG GAN GIA TRI, khong chi kiem ten bien co ton tai: ban truoc chi
# hoi "co chu la_trung khong" nen khi thu pha (bo dieu kien di, cong thang
# written) test van xanh. Mot assertion khong bat duoc loi la mot assertion vo
# dung.
_dong_viet = [l.strip() for l in _nhanh.split('\n')
              if l.strip().startswith('viet =')]
kt('co dong gan viet', len(_dong_viet) == 1, _dong_viet)
kt('duplicate CHAN viec cong written',
   _dong_viet and 'la_trung' in _dong_viet[0] and '0 if' in _dong_viet[0],
   _dong_viet[0] if _dong_viet else 'khong thay')

print('\nH. tien do that lay tu /source, khong tu bo dem worker')
kt('co ham dem o con thieu', hasattr(w, 'dem_o_thieu'))
kt('co so sanh truoc/sau', 'thieu_truoc' in _nhanh and 'thieu_sau' in _nhanh)


print('\nI. bo dem KHONG duoc tra so cut khi doc loi')
_dem = __import__('inspect').getsource(w.dem_o_thieu)
kt('doc loi thi tra None, khong tra dict do dang',
   'return None' in _dem and 'return dem  ' not in _dem)
_bao = __import__('inspect').getsource(w._bao_tien_do)
kt('khong do duoc thi NOI la khong do duoc', 'KHÔNG ĐO ĐƯỢC' in _bao)

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
