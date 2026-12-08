#!/usr/bin/env python3
"""Đo CỔNG XUẤT BẢN CỨNG trên production LIVE — chỉ ĐỌC, không publish gì.

Trả lời hai câu:

  1. Cả kho đang vướng những lý do gì, mỗi lý do bao nhiêu video.
  2. Video nào chỉ còn vướng ĐÚNG `QA_THIEU:*` — tức là đóng dấu vết xong thì
     nó ĐẠT cổng ngay. Con số này phải biết TRƯỚC khi ghi dấu, vì bộ tự xuất
     bản đang chạy 7 phút một vòng trên production: video ĐẠT cổng sẽ được nó
     đưa ra trước mặt học viên, và chuyện đó không lùi lại được.

    python3 do_cong_xuat_ban.py
"""
from __future__ import annotations

import json
import os
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from qa_backfill import LoiMayChu, _api, _phai_200  # noqa: E402

CHI_QA = '--chi-qa' in sys.argv

ra = []
sau = 0
while True:
    than = _phai_200(*_api(f'/worker/publish-gate?limit=25&afterVideoId={sau}'),
                     'đọc cổng xuất bản')
    trang = than['videos']
    if not trang:
        break
    ra.extend(trang)
    sau = max(v['videoId'] for v in trang)

ly_do = Counter()
chi_qa, dat, khac = [], [], []
for v in ra:
    for l in v['thieu']:
        ly_do[l.split(':')[0]] += 1
    if v['ok']:
        dat.append(v['videoId'])
    elif v['thieu'] and all(l.startswith('QA_THIEU:') for l in v['thieu']):
        chi_qa.append(v['videoId'])
    else:
        khac.append(v)

print(f"NGUỒN: {os.environ.get('XSGO_SERVER_URL', '?')} (LIVE) · HTTP 200")
print(f'Video đã quét: {len(ra)}\n')
print(f'  ĐẠT cổng ngay bây giờ                 : {len(dat)} {dat[:20]}')
print(f'  CHỈ vướng dấu vết QA (đóng dấu ⇒ ĐẠT) : {len(chi_qa)} {chi_qa[:40]}')
print(f'  vướng thứ khác nữa                    : {len(khac)}')
print(f'\n  lý do trượt (đếm theo video):')
for k, n in ly_do.most_common():
    print(f'    {k:22} {n:>4}')

if CHI_QA:
    print(json.dumps({'dat': dat, 'chiQa': chi_qa,
                      'khac': [v['videoId'] for v in khac]}, ensure_ascii=False))
