#!/usr/bin/env python3
"""A hết hạn mức GIỮA LÔ thì B phải gánh ngay, không hoãn cả việc.

Trước bản vá: `dich_lo` gom tiếng theo nhà đúng MỘT lần ở đầu. Nhà A chạm
429 giữa chừng ⇒ cả nhóm tiếng của A bị trả về `HET_QUOTA` ⇒ worker hoãn cả
job — dù nhà B đang rảnh và thừa sức làm. Đó chính là cảnh đường ống đứng mà
sếp yêu cầu chấm dứt.
"""
from __future__ import annotations

import os
import tempfile

import registry as R
import router as RT
import translate_worker as W

so_loi = 0


def kt(t, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {t}' + ('' if dk else f'   {gc}'))
    if not dk:
        so_loi += 1


def so_moi():
    return R.So(os.path.join(tempfile.mkdtemp(), 's.json'))


def cn(s, p, m, loc, **kw):
    s.them(p, m)
    s.dat(p, m, 'test', enabled=True, certification_status='CERTIFIED_FREE',
          allowed_locales=loc, health='OK',
          batch_policy={'sentences': 15, 'units': 60}, **kw)


CAU = [{'stableId': 't1', 'jp': 'こんにちは。',
        'missing': ['vi', 'my', 'ne', 'id']}]




print('\nA hết hạn mức giữa lô ⇒ B gánh, KHÔNG hoãn việc')
s = so_moi()
cn(s, 'a', 'm', ['vi', 'my', 'ne', 'id'],
   quota_limits={'remaining_requests_day': 900})
cn(s, 'b', 'm', ['vi', 'my', 'ne', 'id'],
   quota_limits={'remaining_requests_day': 100})

goi_that = W._goi_mot_nha
da_goi = []


def gia(so, p, m, cau, loc, dieu_tiet):
    da_goi.append((p, tuple(sorted(loc))))
    if p == 'a':
        RT.ghi_429(so, p, m, 600)
        return {}, 'HET_QUOTA', 'a hết hạn mức'
    return ({'t1': {l: f'[{p}] {l}' for l in loc}}, None, '')


W._goi_mot_nha = gia
try:
    ra, ma, mo_ta = W.dich_lo(CAU, W.DieuTietToken(), s)
finally:
    W._goi_mot_nha = goi_that

kt('A được gọi trước (còn nhiều lượt hơn)', da_goi and da_goi[0][0] == 'a',
   da_goi)
kt('B ĐƯỢC GỌI sau khi A hết — không bỏ mặc',
   any(p == 'b' for p, _ in da_goi), da_goi)
kt('đủ cả bốn tiếng trong kết quả',
   sorted((ra.get('t1') or {}).keys()) == ['id', 'my', 'ne', 'vi'], ra)
kt('KHÔNG trả về HET_QUOTA khi vẫn còn nhà làm được', ma is None, (ma, mo_ta))

print('\nhết SẠCH nhà free ⇒ mới được báo HET_QUOTA')
s = so_moi()
cn(s, 'a', 'm', ['vi', 'my', 'ne', 'id'])
W._goi_mot_nha = gia
try:
    ra, ma, mo_ta = W.dich_lo(CAU, W.DieuTietToken(), s)
finally:
    W._goi_mot_nha = goi_that
kt('không còn ai ⇒ HET_QUOTA (đường chờ, không phải đường hỏng)',
   ma == 'HET_QUOTA', (ma, mo_ta))

print('\nmùi trả tiền thì DỪNG NGAY, không thử nhà khác')
s = so_moi()
cn(s, 'a', 'm', ['vi', 'my', 'ne', 'id'],
   quota_limits={'remaining_requests_day': 900})
cn(s, 'b', 'm', ['vi', 'my', 'ne', 'id'])
dem = []


def gia2(so, p, m, cau, loc, dieu_tiet):
    dem.append(p)
    return {}, 'MUI_TRA_TIEN', 'nhà đòi tiền'


W._goi_mot_nha = gia2
try:
    ra, ma, mo_ta = W.dich_lo(CAU, W.DieuTietToken(), s)
finally:
    W._goi_mot_nha = goi_that
kt('dừng ngay ở nhà đầu tiên', dem == ['a'], dem)
kt('trả đúng mã MUI_TRA_TIEN', ma == 'MUI_TRA_TIEN', ma)

if so_loi:
    print(f'\n  {so_loi} test TRƯỢT\n')
    raise SystemExit(1)
print('\n  tất cả test chuyển nhà giữa lô ĐẠT\n')
