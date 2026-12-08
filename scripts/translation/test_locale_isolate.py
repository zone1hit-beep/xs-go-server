#!/usr/bin/env python3
"""Mot locale hong hang loat KHONG duoc keo ca lo di theo.

Ca that, ramp 1 video 300 (30/8): mot lo 20 cau x 7 tieng, sau tieng DAT, rieng
`si` truot 20/20 vi model do noi dung tieng Philippines vao o Sinhala.

Neu cu gui lai nguyen 20x7 thi:
  - sau tieng kia da ghi roi -> lan sau khong ghi them duoc gi
  - `si` van hong -> `nop` rong -> worker goi /fail -> dot mot luot thu
  - ba lan nhu vay la job chet, du 6/7 tieng da xong

    python3 test_locale_isolate.py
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


print('\nca that: 20 SI truot, 6 locale DAT')
# 20 cau, moi cau thieu ca 7 tieng
CAU = [{'stable_id': f'v300-s{i}-x', 'jp': f'文{i}。',
        'missing': ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']}
       for i in range(20)]
# Model tra: 6 tieng tot, `si` la tieng Philippines (nhiem cheo)
RA = {c['stable_id']: {
        'vi': f'Câu {i}.', 'my': 'ကျေးဇူးတင်ပါတယ်။', 'ne': 'धन्यवाद।',
        'id': f'Kalimat {i}.', 'bn': 'আপনাকে ধন্যবাদ।',
        'fil': 'Walang problema.',
        'si': 'Walang problema.',          # <- sai: tieng Philippines o o si
      } for i, c in enumerate(CAU)}

nop, truot = w.loc_dat(CAU, RA)
kt('6 tieng tot van duoc nop', len(nop) == 20 and 'vi' in nop[0])
kt('si bi loai khoi lo nop', all('si' not in m for m in nop))
kt('dung 20 o si bi loai', sum(1 for t in truot if '/si:' in t) == 20,
   sum(1 for t in truot if '/si:' in t))

print('\nchinh sach: locale hong hang loat thi TACH RA va THU NHO')
tk = w.thong_ke_locale(CAU, RA)
kt('thong ke dem dung theo tung tieng',
   tk['si'] == (0, 20) and tk['vi'] == (20, 0), tk)

kt('si bi coi la hong HE THONG (>= nua so o)', w.hong_he_thong('si', tk))
kt('vi KHONG bi coi la hong', not w.hong_he_thong('vi', tk))

# Lan 1 hong -> tach ra chay rieng, co nho hon
kt('lan hong thu 1 -> thu nho con 10', w.co_lo_cho_locale(1) == 10)
kt('lan hong thu 2 -> thu nho con 5', w.co_lo_cho_locale(2) == 5)
kt('lan hong thu 3 -> BO locale do khoi luot nay',
   w.co_lo_cho_locale(3) is None)

print('\nkhong bao gio dich lai o da ghi')
CAU2 = [{'stable_id': 'v300-s0-x', 'jp': '文0。', 'missing': ['si']}]
nop2, _ = w.loc_dat(CAU2, {'v300-s0-x': {
    'si': 'ඔව්.', 'vi': 'KHONG DUOC XIN CAI NAY'}})
kt('chi nop dung tieng con thieu',
   len(nop2) == 1 and set(nop2[0]) == {'stableId', 'si'}, nop2)

print('\nkhong con o nao dat thi HOAN, khong giet job')
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        'translate_worker.py')).read()
_nhanh = src.split('if not nop:')[1].split('if kho:')[0]
_nhanh = '\n'.join(l for l in _nhanh.split('\n')
                   if not l.strip().startswith('#'))
kt('nhanh "khong mon nao dat" KHONG goi /fail', '/fail' not in _nhanh, _nhanh[:120])
kt('nhanh do bo qua cua so va di tiep', 'sau_ord' in _nhanh)

kt('khong co duong nao toi AI tra tien', 'anthropic' not in src.lower())


print('\nJSON hong cung phai THU NHO, khong bo cuoc')
_g = __import__('inspect').getsource(w._goi_mot_nha)
_khoi = _g.split("if items is None:")[1].split("return {}, 'JSON_HONG'")[0]
kt('nhanh JSON hong co chia doi lo', 'chia' in _khoi or 'len(cau) // 2' in _khoi)
kt('chi bo cuoc khi con MOT cau', 'len(cau) > 1' in _khoi)
kt('cau loi mang theo finish/out_tok de lan sau khoi doan',
   'out_tok' in _g and 'finish' in _g)


print('\nboc JSON: mot mon tra ve tran cung phai nhan')
import canary as _c  # noqa: E402
kt('object don {id,t} -> mang mot phan tu',
   _c.boc_json('{"id":"v1-s0-x","t":{"my":"a"}}') == [{'id':'v1-s0-x','t':{'my':'a'}}])
kt('mang binh thuong van chay',
   _c.boc_json('[{"id":"a","t":{"vi":"x"}}]') == [{'id':'a','t':{'vi':'x'}}])
kt('object khong co id/t thi VAN tu choi', _c.boc_json('{"foo":1}') is None)
kt('rac thi tu choi', _c.boc_json('khong phai json') is None)

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
