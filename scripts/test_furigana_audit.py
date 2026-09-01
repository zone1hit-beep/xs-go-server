#!/usr/bin/env python3
"""Test cho công cụ kiểm toán furigana.

Không gọi mạng: mọi test ở đây nói về ĐỊNH NGHĨA — câu nào tính là thiếu, câu
nào không. Định nghĩa phải khớp từng chữ với `Db.doPhuFurigana` bên máy chủ;
lệch một chỗ là hai bên báo hai con số và không ai biết bên nào đúng.

Bộ ca mẫu dưới đây được GHIM ở CẢ HAI đầu:
`test/furigana_coverage_test.dart` canh đúng những ca này bằng Dart.

    python3 scripts/test_furigana_audit.py
"""
from __future__ import annotations

import ast
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import furigana_audit as F  # noqa: E402

so_loi = 0


def kt(ten, dieu_kien, ghi_chu=''):
    global so_loi
    if dieu_kien:
        print(f'  ✓ {ten}')
    else:
        so_loi += 1
        print(f'  ✗ {ten} {ghi_chu}')


def cau(jp, tokens=None):
    return {'textJp': jp, 'tokens': tokens if tokens is not None else []}


CO = {'surface': '日本語', 'reading': 'にほんご'}
KHONG = {'surface': '日本語'}
DUOI = {'surface': 'です。'}

print('\nCÂU THUẦN KANA không bao giờ tính là thiếu')
r = F.do_phu([cau('こんにちは。'), cau('ありがとう。')])
kt('can = 0', r['sentences_need_ruby'] == 0, r)
kt('thiếu = 0', r['sentences_missing_required_reading'] == 0, r)
kt('loại = NOT_APPLICABLE', r['loai'] == F.NA, r)
kt('NOT_APPLICABLE được coi là ĐẠT', F.dat(r['loai']))

print('\nTOKEN có kanji mà reading rỗng ⇒ MISSING')
r = F.do_phu([cau('日本語です。', [KHONG, DUOI])])
kt('can = 1', r['sentences_need_ruby'] == 1, r)
kt('thiếu = 1', r['sentences_missing_required_reading'] == 1, r)
kt('token thiếu = 1', r['tokens_missing_reading'] == 1, r)
kt('loại = MISSING', r['loai'] == F.MISSING, r)

print('\nĐỦ reading ⇒ COMPLETE')
r = F.do_phu([cau('日本語です。', [CO, DUOI]), cau('こんにちは。')])
kt('can = 1 (câu kana không tính)', r['sentences_need_ruby'] == 1, r)
kt('đủ phủ = 1', r['sentences_with_required_reading'] == 1, r)
kt('loại = COMPLETE', r['loai'] == F.COMPLETE, r)
kt('COMPLETE được coi là ĐẠT', F.dat(r['loai']))

print('\n1/500 câu có ruby ⇒ PARTIAL, KHÔNG phải COMPLETE')
ds = [cau('日本語です。', [CO, DUOI])] + [cau('日本語です。', [KHONG, DUOI])] * 499
r = F.do_phu(ds)
kt('loại = PARTIAL', r['loai'] == F.PARTIAL, r['loai'])
kt('đủ phủ = 1', r['sentences_with_required_reading'] == 1, r)
kt('thiếu = 499', r['sentences_missing_required_reading'] == 499, r)
kt('PARTIAL KHÔNG đạt', not F.dat(r['loai']))

print('\nord 0–30 có ruby, 31–499 thiếu — đúng dấu vân tay RC-1')
ds = [cau('日本語です。', [CO if i <= 30 else KHONG, DUOI]) for i in range(500)]
r = F.do_phu(ds)
kt('đủ phủ = 31', r['sentences_with_required_reading'] == 31, r)
kt('thiếu = 469', r['sentences_missing_required_reading'] == 469, r)

print('\nCÂU CHƯA TỪNG TÁCH TOKEN vẫn tính là thiếu')
# `[].any(...)` là False — không xử lý riêng thì câu trắng trơn trông y hệt câu
# hoàn hảo. Đây đúng là hình dạng của lỗi đã trả giá.
r = F.do_phu([cau('日本語です。', [])])
kt('thiếu = 1', r['sentences_missing_required_reading'] == 1, r)
kt('loại = MISSING', r['loai'] == F.MISSING, r)

print('\nCÂU GIỮ CHỖ không phải câu nguồn')
r = F.do_phu([cau(F.GIU_CHO), cau('日本語です。', [CO, DUOI])])
kt('câu nguồn = 1', r['source_sentences'] == 1, r)
kt('loại = COMPLETE', r['loai'] == F.COMPLETE, r)

print('\nMỘT PHẦN token của câu thiếu ⇒ CẢ CÂU tính là thiếu')
r = F.do_phu([cau('日本語の会議です。',
                  [CO, {'surface': 'の'}, {'surface': '会議'}, DUOI])])
kt('thiếu = 1', r['sentences_missing_required_reading'] == 1, r)
kt('token cần = 2', r['tokens_need_reading'] == 2, r)
kt('token thiếu = 1', r['tokens_missing_reading'] == 1, r)
kt('loại = PARTIAL (có reading, nhưng chưa đủ)', r['loai'] == F.PARTIAL, r)

print('\nreading TOÀN KHOẢNG TRẮNG không tính là có reading')
r = F.do_phu([cau('日本語です。', [{'surface': '日本語', 'reading': '  '}, DUOI])])
kt('thiếu = 1', r['sentences_missing_required_reading'] == 1, r)

print('\nvideo rỗng: không đo được gì, và không được đoán là xong')
r = F.do_phu([])
kt('câu nguồn = 0', r['source_sentences'] == 0, r)
kt('loại = NOT_APPLICABLE', r['loai'] == F.NA, r)

print('\nmã HTTP khác 200 phải BÁO LỖI, không thành "không thiếu gì"')
try:
    F.phai200(500, {'error': 'x'}, 'đọc video 1')
    kt('500 ném lỗi', False)
except F.LoiMayChu:
    kt('500 ném lỗi', True)
try:
    F.phai200(403, {}, 'liệt kê')
    kt('403 ném lỗi', False)
except F.LoiMayChu:
    kt('403 ném lỗi', True)
kt('200 đi tiếp', F.phai200(200, {'a': 1}, 'x') == {'a': 1})

print('\nđứt đường truyền: thử lại, hết lượt thì BÁO LỖI (không im lặng)')
os.environ.setdefault('XSGO_SERVER_URL', 'https://vi-du-khong-goi-that')
_that_urlopen = F.urllib.request.urlopen
_dem = {'n': 0}


def _luon_dut(*_a, **_k):
    _dem['n'] += 1
    raise OSError('giả lập rớt TLS')


F.urllib.request.urlopen = _luon_dut
try:
    ma, than = F._api('/videos/1', lan=3)
finally:
    F.urllib.request.urlopen = _that_urlopen
kt('thử đúng 3 lượt', _dem['n'] == 3, _dem)
kt('hết lượt ⇒ mã 0, KHÔNG phải 200', ma == 0, ma)
kt('kèm lý do thật', 'không gọi được' in (than.get('error') or ''), than)
try:
    F.phai200(ma, than, 'đọc video 1')
    kt('mã 0 vẫn ném lỗi', False)
except F.LoiMayChu:
    kt('mã 0 vẫn ném lỗi', True)

print('\nKHÔNG có đường nào tới AI trả tiền, không có đường ghi nào')
_src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                         'furigana_audit.py'), encoding='utf-8').read()
_cay = ast.parse(_src)
_mods = set()
for n in ast.walk(_cay):
    if isinstance(n, ast.Import):
        _mods.update(a.name for a in n.names)
    if isinstance(n, ast.ImportFrom) and n.module:
        _mods.add(n.module)
kt('chỉ dùng thư viện chuẩn',
   not (_mods - {'__future__', 'argparse', 'json', 'os', 're', 'sys', 'time',
                 'urllib.error', 'urllib.request'}), _mods)
kt('không có lượt POST/PUT/DELETE nào',
   not any(k in _src for k in ("method='POST'", "'POST'", '"POST"')))
kt('không nhắc khoá nhà cung cấp nào',
   not any(k in _src for k in ('ANTHROPIC', 'GROQ_API_KEY', 'OPENAI')))

print(f'\n  {"tất cả test ĐẠT" if not so_loi else str(so_loi) + " test TRƯỢT"}\n')
raise SystemExit(1 if so_loi else 0)
