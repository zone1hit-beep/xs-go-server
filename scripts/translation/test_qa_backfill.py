#!/usr/bin/env python3
"""Test cho worker đóng dấu vết QA.

Không gọi mạng: mọi test ở đây nói về QUYẾT ĐỊNH của worker — ô nào được khai
ĐẠT, ô nào bị xếp vào diện dịch lại, và những đường nào worker tuyệt đối không
được có.

    python3 test_qa_backfill.py
"""
from __future__ import annotations

import ast
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import qa_backfill as q  # noqa: E402

so_loi = 0


def kt(ten, dieu_kien, ghi_chu=''):
    global so_loi
    if dieu_kien:
        print(f'  ✓ {ten}')
    else:
        so_loi += 1
        print(f'  ✗ {ten} {ghi_chu}')


print('\nbăm phải KHỚP `Db.bamBanDich` bên máy chủ')
# Ba mốc cố định. Lệch cách băm thì máy chủ từ chối SẠCH mọi ô — nên hai đầu
# phải ghim vào cùng một hằng số, không phải cùng một câu mô tả.
# Bên Dart: test/qa_backfill_test.dart canh đúng ba giá trị này.
kt('chuỗi Việt', q.bam('vi-bản dịch cũ') == '97ab5d09d3be1285', q.bam('vi-bản dịch cũ'))
kt('chuỗi Nhật', q.bam('文0。') == 'e8591a6e9a52e439', q.bam('文0。'))
kt('chuỗi rỗng', q.bam('') == 'e3b0c44298fc1c14', q.bam(''))
kt('băm dài đúng 16', len(q.bam('bất kỳ')) == 16)

print('\nchấm ô: ĐẠT thì khai ĐẠT, TRƯỢT thì KHÔNG khai ĐẠT')
CAU = [{
    'stableId': 'v9-s0-aaaaaaaaaa',
    'ord': 0,
    'jp': '今日は寒いです。',
    'cells': {
        'vi': 'Hôm nay trời lạnh.',
        'id': '今日は寒いです。',        # chép nguyên → TRƯỢT
        'ne': 'आज चिसो छ।',
        'my': 'ဒီနေ့အေးတယ်။',
    },
}]
dat, truot, vi_sao = q.cham(CAU, ['vi', 'my', 'ne', 'id'])
kt('ô tốt vào nhóm ĐẠT', {o['locale'] for o in dat} == {'vi', 'ne', 'my'}, dat)
kt('ô chép nguyên vào nhóm TRƯỢT',
   [o['locale'] for o in truot] == ['id'], truot)
kt('ô TRƯỢT có kèm lý do', truot and truot[0].get('reasons'), truot)
kt('có thống kê lý do', 'chép nguyên bản' in vi_sao, vi_sao)
kt('mọi ô đều mang băm của ĐÚNG chuỗi đã chấm',
   all(o['textSha'] == q.bam(CAU[0]['cells'][o['locale']])
       for o in dat + truot))

print('\nsi/bn/fil: TẮT hoàn toàn, worker không đụng dù dữ liệu có')
CAU_TAT = [{**CAU[0], 'cells': {**CAU[0]['cells'],
                                'si': 'අද සීතලයි.', 'bn': 'আজ ঠান্ডা।',
                                'fil': 'Malamig ngayon.'}}]
d2, t2, _ = q.cham(CAU_TAT, ['vi', 'my', 'ne', 'id'])
kt('không ô si/bn/fil nào lọt ra',
   not ({o['locale'] for o in d2 + t2} & {'si', 'bn', 'fil'}),
   {o['locale'] for o in d2 + t2})

print('\nmã HTTP khác 200 phải BÁO LỖI, không được thành "0 thiếu"')
try:
    q._phai_200(409, {'code': 'STALE_SOURCE'}, 'nộp video 301')
    kt('409 ném lỗi', False)
except q.LoiMayChu as e:
    kt('409 ném lỗi', 'STALE_SOURCE' in str(e), e)
try:
    q._phai_200(500, {'error': 'x'}, 'đọc ô')
    kt('500 ném lỗi', False)
except q.LoiMayChu:
    kt('500 ném lỗi', True)
kt('200 đi tiếp bình thường', q._phai_200(200, {'stamped': 3}, 'x') == {'stamped': 3})

print('\ntiến độ đếm theo CON SỐ MÁY CHỦ BÁO, không theo số mình gửi')
goi: list[dict] = []


def gia_lap(duong, method='GET', than=None):
    goi.append(than)
    # Máy chủ nhận 5 ô nhưng chỉ ghi được 2 — đúng cảnh đã trả giá ở §84/§88.
    return 200, {'ok': True, 'stamped': 2, 'alreadyStamped': 1,
                 'quarantined': 0, 'rejected': 2,
                 'rejectReasons': ['x/vi: bản dịch đã đổi']}


_that = q._api
q._api = gia_lap
try:
    kq = q.nop(301, 'rev1', [{'stableId': 'a', 'locale': 'vi', 'textSha': 'b'}] * 5, [])
finally:
    q._api = _that
kt('lấy `stamped` của máy chủ, không lấy 5', kq['stamped'] == 2, kq)
kt('giữ cả số bị từ chối', kq['rejected'] == 2, kq)
kt('giữ lý do từ chối để in ra', kq['rejectReasons'], kq)
kt('gửi kèm vân tay nguồn', goi and goi[0]['sourceRevision'] == 'rev1', goi)
kt('gửi kèm phiên bản bộ kiểm',
   goi and goi[0]['validatorVersion'] == q.BO_KIEM, goi)

print('\nlỗi giữa chừng KHÔNG được nuốt thành số đẹp')
def gia_lap_hong(duong, method='GET', than=None):
    return 409, {'code': 'STALE_SOURCE'}


q._api = gia_lap_hong
try:
    q.nop(301, 'rev-cu', [{'stableId': 'a', 'locale': 'vi', 'textSha': 'b'}], [])
    kt('nộp gặp 409 thì ném lỗi', False)
except q.LoiMayChu:
    kt('nộp gặp 409 thì ném lỗi', True)
finally:
    q._api = _that

print('\nKHÔNG có đường nào tới AI trả tiền')
_cay = ast.parse(open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                   'qa_backfill.py'), encoding='utf-8').read())
_mods = set()
for n in ast.walk(_cay):
    if isinstance(n, ast.Import):
        _mods.update(a.name for a in n.names)
    if isinstance(n, ast.ImportFrom) and n.module:
        _mods.add(n.module)
kt('không import nhà cung cấp / router / batch',
   not (_mods & {'providers', 'router', 'batch', 'canary', 'registry',
                 'translate_worker', 'anthropic', 'openai'}), _mods)
_src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                         'qa_backfill.py'), encoding='utf-8').read()
kt('không nhắc tới khoá của nhà cung cấp nào',
   not any(k in _src for k in ('GROQ_API_KEY', 'ANTHROPIC_API_KEY', 'OPENAI')))
# Không phải "có nhưng chặn": tệp này không chứa MỘT đường dẫn publish nào cả.
kt('không có đường dẫn publish nào trong mã',
   '/publish' not in _src and 'publishVideo' not in _src)

print('\nchế độ dry-run phải TỒN TẠI (đo trước, ghi sau)')
kt('có cờ --dry-run', '--dry-run' in _src)
kt('dry-run không gọi `nop`', 'if n_o and not a.dry_run' in _src)

print(f'\n  {"tất cả test ĐẠT" if not so_loi else str(so_loi) + " test TRƯỢT"}\n')
raise SystemExit(1 if so_loi else 0)
