#!/usr/bin/env python3
"""Test bộ chọn nhà cung cấp."""
from __future__ import annotations
import os, tempfile, time
import registry as R, router as RT

so_loi = 0
def kt(t, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {t}' + ('' if dk else f'  {gc}'))
    if not dk: so_loi += 1

def so_moi():
    return R.So(os.path.join(tempfile.mkdtemp(), 's.json'))

def cn(s, p, m, loc, **kw):
    s.them(p, m)
    s.dat(p, m, 'test', enabled=True, certification_status='CERTIFIED_FREE',
          allowed_locales=loc, health='OK', **kw)

print('\nchỉ chọn trong phạm vi đã chứng nhận')
s = so_moi()
cn(s, 'a', 'm1', ['vi', 'id'])
kt('tiếng ngoài phạm vi thì không chọn', RT.chon(s, 'my') is None)
kt('tiếng trong phạm vi thì chọn được', RT.chon(s, 'vi')['model_id'] == 'm1')

print('\nchọn theo THÔNG LƯỢNG, không theo điểm')
s = so_moi()
cn(s, 'a', 'gioi-nhung-het-luot', ['vi'],
   batch_policy={'sentences': 20, 'units': 140},
   quota_limits={'remaining_requests_day': 3})
cn(s, 'b', 'kem-hon-nhung-con-nhieu', ['vi'],
   batch_policy={'sentences': 10, 'units': 70},
   quota_limits={'remaining_requests_day': 900})
kt('nhà còn nhiều lượt thắng nhà sắp hết',
   RT.chon(s, 'vi')['model_id'] == 'kem-hon-nhung-con-nhieu',
   RT.chon(s, 'vi')['model_id'])

print('\n429 là hạn mức, không phải bản án')
s = so_moi(); cn(s, 'a', 'm1', ['vi']); cn(s, 'b', 'm2', ['vi'])
RT.ghi_429(s, 'a', 'm1')
kt('nhà dính 429 bị bỏ qua', RT.chon(s, 'vi')['provider_id'] == 'b')
kt('nhưng KHÔNG bị hạ trạng thái chứng nhận',
   s.lay('a', 'm1')['certification_status'] == 'CERTIFIED_FREE')
kt('hết cooldown thì quay lại được',
   (s.dat('a', 'm1', 'hết nghỉ', cooldown_until=0, quota_state='AVAILABLE'),
    len(s.dung_duoc('vi')) == 2)[1])

print('\ntín hiệu tính tiền là bản án (§21)')
s = so_moi(); cn(s, 'a', 'm1', ['vi'])
RT.ghi_mui_tra_tien(s, 'a', 'm1', 'HTTP 402')
kt('bị tắt hẳn', RT.chon(s, 'vi') is None)
kt('trạng thái là DISABLED', s.lay('a', 'm1')['certification_status'] == 'DISABLED')
kt('có ghi lý do', 'TÍN HIỆU TÍNH TIỀN' in (s.lay('a', 'm1')['last_error'] or ''))

print('\nkhông bao giờ chọn nhà không miễn phí')
s = so_moi(); cn(s, 'a', 'm1', ['vi'], free_only=False)
kt('free_only=False thì bị loại dù đã chứng nhận', RT.chon(s, 'vi') is None)

print('\nLOCALE_LIMITED chỉ được dùng đúng tiếng đã đạt (§9)')
s = so_moi()
s.them('a', 'm1')
s.dat('a', 'm1', 'test', enabled=True, certification_status='LOCALE_LIMITED',
      allowed_locales=['vi', 'id'], health='OK')
kt('vi được', RT.chon(s, 'vi') is not None)
kt('my không được', RT.chon(s, 'my') is None)

print('\nhết sạch nhà thì trả None, KHÔNG rơi sang trả tiền')
kt('không có ai thì None', RT.chon(so_moi(), 'vi') is None)

# §10: đạt chất lượng nhưng chưa có cỡ lô đo riêng thì KHÔNG được xếp lịch.
# Lỗi thật 30/8: minimax-m3 đạt cổng §8 và được bật ngay, trong khi chưa ai đo
# nó chịu được lô bao nhiêu — tức là sẽ chạy bằng cỡ lô của nhà khác.
print('\nchứng nhận chất lượng CHƯA đủ để xếp lịch (§10)')
s = so_moi()
s.them('a','m1')
s.dat('a','m1','đạt cổng nhưng chưa đo lô', enabled=False,
      certification_status='CERTIFIED_FREE', allowed_locales=['vi'],
      health='OK', batch_policy=None)
kt('chưa có cỡ lô ⇒ bộ chọn không thấy', RT.chon(s,'vi') is None)
s.dat('a','m1','đã đo lô', enabled=True,
      batch_policy={'sentences':10,'locales':1,'units':10})
kt('có cỡ lô rồi ⇒ chọn được', RT.chon(s,'vi') is not None)

print(f'\n  {"tất cả test ĐẠT" if not so_loi else f"{so_loi} TRƯỢT"}\n')
raise SystemExit(1 if so_loi else 0)
