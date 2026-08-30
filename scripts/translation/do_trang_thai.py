#!/usr/bin/env python3
"""Đếm trạng thái THẬT của một video từ production, không tốn hạn mức dịch.

Đi qua cửa /source của worker (chỉ đọc), lần lượt bằng `afterOrd`, gom lại xem
còn thiếu bao nhiêu ô ở BỐN tiếng đang bật. Không gọi nhà cung cấp nào.
"""
from __future__ import annotations

import json
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from translate_worker import _api, LOC_CHINH, LOC_TAT_THEO_LENH  # noqa: E402

VIDEO = int(sys.argv[1])
# Cho phép chỉ định chủ lease: việc có thể đang PROCESSING dưới tên worker khác,
# và ta chỉ ĐỌC nên không cần cướp lease.
WID = sys.argv[2] if len(sys.argv) > 2 else 'do-trang-thai'
JOB = int(sys.argv[3]) if len(sys.argv) > 3 else None

giu: list[int] = []
if JOB is not None:
    ma, job = 200, {'id': JOB, 'videoId': VIDEO, 'attempt': '?', 'maxAttempts': '?'}
else:
    ma, job = _api('/worker/jobs/claim', 'POST',
                   {'workerId': WID, 'leaseSeconds': 900})
while JOB is None and ma == 200 and job.get('videoId') != VIDEO:
    giu.append(job['id'])
    ma, job = _api('/worker/jobs/claim', 'POST', {'workerId': WID, 'leaseSeconds': 900})

if ma != 200:
    print(f'  KHÔNG có việc đang chờ cho video {VIDEO} (HTTP {ma})')
    for j in giu:
        _api(f'/worker/jobs/{j}/defer', 'POST',
             {'workerId': WID, 'reason': 'chi do trang thai'})
    print(f'  đã trả lại {len(giu)} việc của video khác')
    raise SystemExit(0)

jid = job['id']
print(f"  việc #{jid} · video {VIDEO} · attempt {job['attempt']}/{job['maxAttempts']}")

thieu = Counter()
cau_con_thieu = set()
cau_thay: set[int] = set()
tat = Counter()
sau = None
vong = 0
while vong < 200:
    vong += 1
    q = f'?workerId={WID}' + (f'&afterOrd={sau}' if sau is not None else '')
    ma, src = _api(f'/worker/video-jobs/{jid}/source{q}')
    # KHÔNG được nuốt lỗi. Bản trước dùng `src.get('sentences', [])`, nên một
    # phản hồi 409 (không phải chủ lease) bị đọc thành "không thiếu gì" — và
    # công cụ đo báo 0 ô thiếu trong khi thực tế còn hàng trăm. Số đo sai còn
    # nguy hơn không đo.
    if ma != 200:
        raise SystemExit(f'  LỖI đọc /source: HTTP {ma} · {src}')
    ds = src['sentences']
    if not ds:
        break
    cau_thay.update(s['ord'] for s in ds)
    for s in ds:
        for l in s['missing']:
            if l in LOC_CHINH:
                thieu[l] += 1
                cau_con_thieu.add(s['ord'])
            elif l in LOC_TAT_THEO_LENH:
                tat[l] += 1
    sau = max(s['ord'] for s in ds)

print(f"  NGUỒN: production LIVE ({os.environ.get('XSGO_SERVER_URL','?')})")
print(f"  HTTP cuối cùng: {ma}")
print(f"  vân tay nguồn: {src.get('sourceRevision')}")
print(f"  số câu cửa /source trả về (còn thiếu ÍT NHẤT 1 trong 7 tiếng): {len(cau_thay)}")
print(f"  số cửa sổ đã duyệt: {vong}")
print()
print(f"  {'tiếng':6} {'còn thiếu':>10}")
for l in LOC_CHINH:
    print(f"  {l:6} {thieu.get(l, 0):>10}")
print(f"  --- TỔNG ô 4 tiếng còn thiếu: {sum(thieu.values())}")
print(f"  --- câu còn thiếu ít nhất 1 tiếng chính: {len(cau_con_thieu)}")
print()
print(f"  (tiếng ĐÃ TẮT, chỉ để tham khảo — KHÔNG dịch): "
      f"{ {l: tat.get(l, 0) for l in LOC_TAT_THEO_LENH} }")

if JOB is None:
    _api(f'/worker/jobs/{jid}/defer', 'POST',
         {'workerId': WID, 'reason': 'chi do trang thai, tra lai ngay'})
for j in giu:
    _api(f'/worker/jobs/{j}/defer', 'POST',
         {'workerId': WID, 'reason': 'chi do trang thai'})
print(f"  (chỉ đọc, không đụng lease)" if JOB is not None
      else f"  đã trả việc #{jid} về hàng đợi (+{len(giu)} việc khác)")
