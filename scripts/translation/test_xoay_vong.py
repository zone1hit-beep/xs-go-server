#!/usr/bin/env python3
"""Xoay vòng nhà miễn phí — điều kiện sếp đặt cho lượt Integration 31/8.

Mục tiêu: Groq hết hạn mức thì nhà miễn phí kế tiếp TỰ nhận, đường ống không
đứng, và tuyệt đối không có đường trả tiền nào.

Mỗi test ở đây tương ứng một dòng trong lệnh của sếp (§8).
"""
from __future__ import annotations

import os
import tempfile
import time

import registry as R
import router as RT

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
          allowed_locales=loc, health='OK', **kw)


print('\nA hết hạn mức → B tự nhận → B hết → C')
s = so_moi()
cn(s, 'a', 'm', ['vi'], quota_limits={'remaining_requests_day': 900},
   batch_policy={'sentences': 15, 'units': 60})
cn(s, 'b', 'm', ['vi'], quota_limits={'remaining_requests_day': 500},
   batch_policy={'sentences': 15, 'units': 60})
cn(s, 'c', 'm', ['vi'], quota_limits={'remaining_requests_day': 100},
   batch_policy={'sentences': 15, 'units': 60})
kt('đầu tiên chọn A', RT.chon(s, 'vi')['provider_id'] == 'a')
RT.ghi_429(s, 'a', 'm', 300)
kt('A hết hạn mức ⇒ B tự nhận', RT.chon(s, 'vi')['provider_id'] == 'b')
RT.ghi_429(s, 'b', 'm', 300)
kt('B hết ⇒ C tự nhận', RT.chon(s, 'vi')['provider_id'] == 'c')
RT.ghi_429(s, 'c', 'm', 300)
kt('hết sạch nhà FREE ⇒ không ai, KHÔNG rơi sang trả tiền',
   RT.chon(s, 'vi') is None)
kt('và nói rõ phải chờ bao lâu, chứ không phải "hỏng"',
   (RT.cho_bao_lau(s, ['vi']) or 0) > 0)

print('\ncooldown tự phục hồi theo đồng hồ')
s = so_moi()
cn(s, 'a', 'm', ['vi'])
s.dat('a', 'm', 'nghỉ đã hết hạn', quota_state='COOLDOWN',
      cooldown_until=int(time.time()) - 10)
kt('hết giờ nghỉ thì quay lại được, không cần ai gỡ tay',
   RT.chon(s, 'vi') is not None)

print('\nbể hạn mức DÙNG CHUNG: 429 một model ⇒ cả bể nghỉ')
# Cloudflare tính theo Neuron cho CẢ tài khoản (10.000/ngày, nhà tự khai trong
# thân 429). Hai model Cloudflare KHÔNG phải hai nguồn công suất — cho model
# thứ hai chạy tiếp sau khi bể cạn là gọi vào chỗ chắc chắn 429.
s = so_moi()
cn(s, 'cloudflare', 'sea-lion', ['vi'], quota_pool='cloudflare')
cn(s, 'cloudflare', 'llama-3.3', ['vi'], quota_pool='cloudflare')
cn(s, 'gemini', 'flash-lite-3.1', ['vi'], quota_pool='gemini:flash-lite-3.1')
cn(s, 'gemini', 'flash-lite-latest', ['vi'], quota_pool='gemini:flash-lite-latest')
RT.ghi_429(s, 'cloudflare', 'sea-lion', 600)
kt('model Cloudflare còn lại CŨNG nghỉ (chung bể Neuron)',
   s.lay('cloudflare', 'llama-3.3')['cooldown_until'] > time.time())
RT.ghi_429(s, 'gemini', 'flash-lite-3.1', 600)
kt('nhưng Gemini thì KHÔNG — hạn mức của nó là per-model',
   s.lay('gemini', 'flash-lite-latest')['cooldown_until'] == 0)

print('\nkhông cộng công suất giả theo số model trong một bể')
s = so_moi()
cn(s, 'cloudflare', 'a', ['vi'], quota_pool='cloudflare',
   quota_limits={'remaining_requests_day': 22}, batch_policy={'units': 120})
cn(s, 'cloudflare', 'b', ['vi'], quota_pool='cloudflare',
   quota_limits={'remaining_requests_day': 22}, batch_policy={'units': 120})
cn(s, 'gemini', 'x', ['vi'], quota_pool='gemini:x',
   quota_limits={'remaining_requests_day': 20}, batch_policy={'units': 120})
cn(s, 'gemini', 'y', ['vi'], quota_pool='gemini:y',
   quota_limits={'remaining_requests_day': 20}, batch_policy={'units': 120})
tong = RT.nang_luc_theo_be(s, 'vi')
kt('hai model chung bể chỉ tính MỘT lần', tong['cloudflare'] == 22 * 120,
   tong)
kt('hai bể Gemini riêng thì cộng được',
   tong['gemini:x'] == 20 * 120 and tong['gemini:y'] == 20 * 120, tong)

print('\nmodel chỉ certify lô 1 câu KHÔNG được vào hàng đợi chính')
s = so_moi()
s.them('or', 'minimax-m2.7')
s.dat('or', 'minimax-m2.7', 'lô 1 câu — dự phòng khẩn cấp',
      enabled=False, certification_status='EMERGENCY_RESERVE',
      allowed_locales=['vi'], health='OK')
kt('EMERGENCY_RESERVE không được bộ chọn nhặt', RT.chon(s, 'vi') is None)
kt('và KHÔNG bị nhầm là trạng thái lạ',
   'EMERGENCY_RESERVE' in R.TRANG_THAI)
kt('nhưng cũng KHÔNG nằm trong nhóm được dùng',
   'EMERGENCY_RESERVE' not in R.DUOC_DUNG)

print('\ntiếng đã TẮT thì không nhà nào được nhận')
s = so_moi()
cn(s, 'a', 'm', ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil'])
for l in ('si', 'bn', 'fil'):
    kt(f'{l} bị sếp tắt ⇒ không có trong danh sách tiếng đang bật',
       l not in R.TIENG_DANG_BAT)

print('\nkhông có đường trả tiền')
s = so_moi()
s.them('anthropic', 'claude')
s.dat('anthropic', 'claude', 'trả tiền', enabled=True,
      certification_status='CERTIFIED_FREE', allowed_locales=['vi'],
      free_only=False, health='OK')
kt('model không phải free_only thì bộ chọn KHÔNG nhặt, dù đã bật',
   RT.chon(s, 'vi') is None)

print('\nxếp hạng theo BỂ, và không dìm nhà chỉ vì nhà không khai trần NGÀY')
# Sự cố 31/8 ngay sau khi bật bể: Cohere leo lên hạng nhất (33 lượt/ngày suy
# từ 1.000 lượt/THÁNG, 63s/lượt) còn Mistral rơi xuống áp chót (50 lượt/PHÚT,
# 30s/lượt) — vì Mistral không khai trần NGÀY nên bị tính là còn đúng 1 lượt.
# Kết quả: tiêu sạch bể tháng khan hiếm nhất trước, để con ngựa kéo đứng không.
s = so_moi()
cn(s, 'cohere', 'a', ['vi'], quota_pool='cohere',
   quota_limits={'remaining_requests_day': 33}, batch_policy={'units': 120})
cn(s, 'cohere', 'b', ['vi'], quota_pool='cohere',
   quota_limits={'remaining_requests_day': 33}, batch_policy={'units': 80})
cn(s, 'mistral', 'm', ['vi'], quota_pool='mistral',
   quota_limits={'rpm': 50, 'tpm': 50000}, batch_policy={'units': 120})
kt('nhà khai 50 lượt/PHÚT không bị coi như còn 1 lượt',
   RT.nang_luc_con_lai(s.lay('mistral', 'm')) > 120,
   RT.nang_luc_con_lai(s.lay('mistral', 'm')))
kt('con ngựa kéo được chọn trước bể tháng khan hiếm',
   RT.chon(s, 'vi')['provider_id'] == 'mistral',
   RT.chon(s, 'vi')['provider_id'])
kt('hai model Cohere KHÔNG cộng dồn thành bể to gấp đôi',
   RT.nang_luc_theo_be(s, 'vi')['cohere'] == 33 * 120,
   RT.nang_luc_theo_be(s, 'vi'))

if so_loi:
    print(f'\n  {so_loi} test TRƯỢT\n')
    raise SystemExit(1)
print('\n  tất cả test xoay vòng ĐẠT\n')
