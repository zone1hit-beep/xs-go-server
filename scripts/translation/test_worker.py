#!/usr/bin/env python3
"""Test cho worker dịch miễn phí.

Không gọi mạng: mọi test ở đây nói về QUYẾT ĐỊNH của worker — món nào được nộp,
món nào bị loại, và những đường nào worker tuyệt đối không được có.

    python3 test_worker.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import translate_worker as w  # noqa: E402

so_loi = 0


def kt(ten, dieu_kien, ghi_chu=''):
    global so_loi
    if dieu_kien:
        print(f'  ✓ {ten}')
    else:
        so_loi += 1
        print(f'  ✗ {ten} {ghi_chu}')


CAU = [{'stable_id': 'v9-s0-aaaaaaaaaa', 'jp': '今日は寒いです。',
        'missing': ['vi', 'id', 'ne']}]

print('\nlọc theo TỪNG Ô, không loại cả câu')
nop, truot = w.loc_dat(CAU, {'v9-s0-aaaaaaaaaa': {
    'vi': 'Hôm nay trời lạnh.',
    'id': '今日は寒いです。',          # chép nguyên → phải loại
    'ne': 'आज चिसो छ।',
}})
kt('ô tốt vẫn được nộp', len(nop) == 1 and 'vi' in nop[0] and 'ne' in nop[0], nop)
kt('ô hỏng bị loại riêng', nop and 'id' not in nop[0], nop)
kt('có ghi lý do trượt', len(truot) == 1 and 'id' in truot[0], truot)

print('\nmodel bỏ sót câu thì không bịa')
nop, truot = w.loc_dat(CAU, {})
kt('không nộp gì', nop == [])
kt('báo rõ là model không trả', truot and 'không trả' in truot[0], truot)

print('\ncâu mà mọi ô đều hỏng thì không lọt vào lượt nộp')
nop, _ = w.loc_dat(CAU, {'v9-s0-aaaaaaaaaa': {
    'vi': '   ', 'id': '', 'ne': '今日は寒いです。'}})
kt('bỏ hẳn câu', nop == [])

print('\nchỉ dịch những tiếng máy chủ báo còn THIẾU')
nop, _ = w.loc_dat(
    [{'stable_id': 'v9-s1-bbbbbbbbbb', 'jp': '雨が降る。', 'missing': ['vi']}],
    {'v9-s1-bbbbbbbbbb': {'vi': 'Trời mưa.', 'my': 'မိုးရွာသည်။'}})
kt('không nộp tiếng không được hỏi',
   len(nop) == 1 and set(nop[0]) == {'stableId', 'vi'}, nop)

print('\nnhững đường worker KHÔNG được có')
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        'translate_worker.py')).read()
kt('không có AI trả tiền', 'anthropic' not in src.lower())
# Canh ĐƯỜNG gọi, không canh chữ: ghi chú trong tệp có chữ "publish" đúng ở
# câu nói rằng worker không publish — bắt theo chữ là tự bắt nhầm chính mình.
kt('không gọi route publish', '/publish' not in src)
kt('không gọi route reject/retry của admin',
   '/reject' not in src and '/retry' not in src)
kt('không ghi thẳng DB', 'sqlite' not in src.lower() and '.db' not in src)
kt('không SSH/SFTP', 'ssh' not in src.lower() and 'sftp' not in src.lower())
kt('token đi ở header, không ở URL',
   "'x-worker-token': token" in src and 'token=' not in src)
kt('hết hạn mức thì NHẢ việc, không đổi sang trả tiền',
   'HET_QUOTA_MIEN_PHI' in src and "'retryable': True" in src)
kt('trần lô đúng chính sách đã chứng nhận', w.CHINH_SACH == '20x7')
kt('đủ bảy thứ tiếng', len(w.NGON_NGU) == 7)

print(f'\n  {"tất cả test ĐẠT" if not so_loi else str(so_loi) + " test TRƯỢT"}\n')
raise SystemExit(1 if so_loi else 0)
