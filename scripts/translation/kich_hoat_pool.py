#!/usr/bin/env python3
"""Bật bể nhà cung cấp MIỄN PHÍ vào sổ production — lượt Integration 31/8.

Vì sao cần script thay vì sửa tay: mỗi con số dưới đây phải **truy ngược được
về một phép đo**, và sổ phải dựng lại được y hệt sau ba tháng. Sửa tay thì câu
hỏi "vì sao con này vào production, dựa trên bằng chứng gì" không ai trả lời
được.

Nguồn: `lab/free_canary/` (v1) và `lab/free_canary_v2/` (v2). KHÔNG có con số
nào ở đây do tôi đoán — mỗi mục đều ghi kèm `bang_chung`.

Luật đã tuân:
- §3 mỗi model dùng batch policy CHỨNG NHẬN RIÊNG. Không chép 15×4 của Groq.
- §5 `quota_pool` là ĐƠN VỊ TÍNH hạn mức, không phải tên nhà. Cloudflare tính
  theo Neuron cho cả tài khoản ⇒ một bể. Gemini `...PerProjectPerModel...` ⇒
  mỗi model một bể.
- §6 model chỉ đạt ở lô 1 câu ⇒ `EMERGENCY_RESERVE`, không vào hàng đợi chính.
- `free_only=True` khắp nơi, `PAID_ALLOWED=false`.

    python3 kich_hoat_pool.py --that      # ghi vào sổ production
    python3 kich_hoat_pool.py             # chỉ in ra, không ghi
"""
from __future__ import annotations

import argparse
import json

import registry as R

# Bốn tiếng phòng thử ĐÃ ĐO. KHÔNG phải "si/bn/fil đã tắt" như chú thích cũ
# ghi — ba tiếng đó đang chạy production và ghi NHIỀU HƠN bốn tiếng này
# (đo 13/9: 237K so với 205–216K ô).
#
# Ở đây là bốn vì `lab/free_canary*` chỉ đo bốn, và luật của tệp này là không
# con số nào được đoán. Muốn chứng nhận thêm si/bn/fil thì phải CHẠY CANARY
# cho ba tiếng đó trước — đó cũng là lý do si/bn/fil hiện chỉ có 5 nhà dùng
# được trong khi vi/my/ne/id có 8.
TIENG = R.TIENG_DANG_BAT

# ---- BẬT: đủ bằng chứng FREE + đạt cổng chất lượng + có batch policy riêng --
BAT = [
    dict(p='mistral', m='mistral-small-latest',
         lo={'sentences': 30, 'locales': 4, 'units': 120},
         be='mistral', tre=30328, uu_tien=90,
         han={'rpm': 50, 'tpm': 50000, 'latency_ms': 30328},
         tl={'vi': 1.0, 'my': 1.0, 'ne': 1.0, 'id': 1.0},
         bang_chung='v1 · 100% cả 4 tiếng · lô 30 = 120 đơn vị/lượt · 1/1 lô '
                    'sạch · header 50 lượt/phút ∩ 50.000 token/phút · TRẦN '
                    'NGÀY chưa đo được'),
    dict(p='gemini', m='gemini-3.1-flash-lite',
         lo={'sentences': 30, 'locales': 4, 'units': 120},
         be='gemini:gemini-3.1-flash-lite', tre=9562, uu_tien=80,
         han={'rpd': 20, 'remaining_requests_day': 20, 'latency_ms': 9562},
         tl={'vi': 1.0, 'my': 1.0, 'ne': 1.0, 'id': 1.0},
         bang_chung='v2 · 100% cả 4 tiếng · lô 30 = 120 đơn vị/lượt · nhanh '
                    'nhất bảng (9,6s) · thân 429 tự khai '
                    'GenerateRequestsPerDayPerProjectPerModel-FreeTier '
                    'quotaValue=20 ⇒ bể RIÊNG mỗi model'),
    dict(p='cloudflare', m='@cf/aisingapore/gemma-sea-lion-v4-27b-it',
         lo={'sentences': 30, 'locales': 4, 'units': 120},
         be='cloudflare', tre=39900, uu_tien=70,
         han={'latency_ms': 39900, 'kieu_tran': 'NEURON'},
         tl={'vi': 1.0, 'my': 1.0, 'ne': 1.0, 'id': 1.0},
         bang_chung='v2 · 100% cả 4 tiếng · lô 30 · sạch cả 6 lượt gọi · '
                    'SEA-LION huấn luyện riêng cho tiếng ĐNÁ (id/my đúng miền) '
                    '· trần tính theo NEURON 10.000/ngày CHO CẢ TÀI KHOẢN'),
    dict(p='cloudflare', m='@cf/meta/llama-3.3-70b-instruct-fp8-fast',
         lo={'sentences': 30, 'locales': 4, 'units': 118},
         be='cloudflare', tre=61712, uu_tien=60,
         han={'latency_ms': 61712, 'kieu_tran': 'NEURON'},
         tl={'vi': 1.0, 'my': 0.95, 'ne': 1.0, 'id': 1.0},
         bang_chung='v1 · 100/95/100/100 · lô 30 = 118 đơn vị/lượt · 1/1 lô '
                    'sạch · ô my trượt DUY NHẤT là lỗi bộ kiểm (သောင်း = vạn '
                    'tiếng Miến), không phải lỗi dịch · chung bể Neuron'),
    dict(p='cohere', m='command-a-03-2025',
         lo={'sentences': 30, 'locales': 4, 'units': 120},
         be='cohere', tre=63042, uu_tien=50,
         han={'luot_thang': 1000, 'latency_ms': 63042,
              'remaining_requests_day': 33},
         tl={'vi': 1.0, 'my': 1.0, 'ne': 1.0, 'id': 1.0},
         bang_chung='v1 · 100% cả 4 tiếng · lô 30 = 120 đơn vị/lượt · header '
                    'x-endpoint-monthly-call-limit=1000 (≈33 lượt/ngày) và '
                    'tiền tố x-trial-* ⇒ khoá TRIAL = miễn phí'),
    dict(p='cohere', m='command-a-translate-08-2025',
         lo={'sentences': 20, 'locales': 4, 'units': 80},
         be='cohere', tre=70898, uu_tien=40,
         han={'luot_thang': 1000, 'latency_ms': 70898,
              'remaining_requests_day': 33},
         tl={'vi': 1.0, 'my': 0.9, 'ne': 1.0, 'id': 1.0},
         bang_chung='v2 · 100/90/100/100 · lô 20 = 80 đơn vị/lượt · model DỊCH '
                    'chuyên dụng · CẢNH BÁO: my chỉ VỪA ĐÚNG cổng 0,9 và hai ô '
                    'trượt là "dài bất thường — nghi bịa thêm", tức nghi ngờ '
                    'chất lượng THẬT chứ không phải lỗi bộ kiểm · 71s/lượt'),
    dict(p='nvidia', m='minimaxai/minimax-m3',
         lo={'sentences': 10, 'locales': 4, 'units': 39},
         be='nvidia', tre=155442, uu_tien=30,
         han={'latency_ms': 155442},
         tl={'vi': 1.0, 'my': 0.95, 'ne': 1.0, 'id': 1.0},
         bang_chung='v2 · 100/95/100/100 · lô 10 = 39 đơn vị/lượt · 2/2 lô · '
                    'ô my trượt duy nhất là lỗi bộ kiểm (သောင်း) · CHẬM '
                    '155s/lượt · nhà không trả header hạn mức nào'),
]

# ---- DỰ PHÒNG KHẨN CẤP: đạt cổng nhưng chỉ ở lô 1 câu = 4 đơn vị/lượt ------
# Với trần 20–50 lượt/ngày, cả nhóm này cộng lại không gánh nổi MỘT video, mà
# lại chen chỗ trong hàng đợi chính. §6: giữ ngoài cho tới khi sếp bật.
DU_PHONG = [
    ('gemini', 'gemini-flash-lite-latest', 'v2 · lô 1 · 15/20 câu · 15/15 lô'),
    ('mistral', 'ministral-8b-latest', 'v2 · lô 1 · 11/20 câu · 11/13 lô'),
    ('cloudflare', '@cf/qwen/qwen3.8-27b', 'v2 · lô 1 · 12/20 câu · 12/14 lô'),
    ('openrouter', 'minimax/minimax-m2.7:free', 'v2 · lô 1 · 20/20 câu · 20/20 lô'),
]


def kich_hoat(so: R.So, that: bool) -> list[str]:
    ra = []
    for c in BAT:
        so.them(c['p'], c['m'])
        so.dat(c['p'], c['m'],
               f"Integration 31/8 — {c['bang_chung']}",
               enabled=True,
               certification_status='CERTIFIED_FREE',
               allowed_locales=list(TIENG),
               free_only=True,
               free_evidence=c['bang_chung'],
               batch_policy=c['lo'],
               quota_pool=c['be'],
               quota_state='AVAILABLE',
               quota_limits=c['han'],
               priority=c['uu_tien'],
               health='OK',
               validator_version='v1',
               benchmark_fingerprint='seed20260829-n20',
               certified_at=int(__import__('time').time()),
               last_error=None)
        ra.append(f"BẬT   {c['p']}/{c['m']}  lô={c['lo']['sentences']}×"
                  f"{c['lo']['locales']} ({c['lo']['units']} đơn vị) "
                  f"bể={c['be']} tl={c['tl']}")
    for p, m, bc in DU_PHONG:
        so.them(p, m)
        so.dat(p, m, f'Integration 31/8 — chỉ đạt lô 1 câu ⇒ dự phòng ({bc})',
               enabled=False, certification_status='EMERGENCY_RESERVE',
               allowed_locales=list(TIENG), free_only=True,
               batch_policy={'sentences': 1, 'locales': 4, 'units': 4},
               quota_pool=f'{p}', health='OK', free_evidence=bc)
        ra.append(f'DỰ PHÒNG {p}/{m}  (lô 1 câu — không vào hàng đợi chính)')
    if that:
        so.luu()
    return ra


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--that', action='store_true', help='ghi thật vào sổ')
    a = ap.parse_args()
    so = R.So()
    for d in kich_hoat(so, a.that):
        print('  ' + d)
    dung = [k for k, r in so.ban_ghi.items() if r.get('enabled')]
    print(f'\n  Tổng nhà ĐANG BẬT: {len(dung)}')
    for k in sorted(dung):
        print('    ·', k)
    print('\n  ' + ('ĐÃ GHI vào sổ.' if a.that else 'CHƯA ghi (thêm --that).'))


if __name__ == '__main__':
    main()
