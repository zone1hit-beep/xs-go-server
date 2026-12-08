#!/usr/bin/env python3
"""Sếp xác nhận một nhà cung cấp CHƯA gắn phương thức thanh toán → mở van.

Vì sao cần lệnh riêng thay vì tôi tự bật: API của 7 nhà này không có đường nào
hỏi "tài khoản tôi có đang bị tính tiền không". Tôi trả lời được theo kiến thức
chung về bảng giá, nhưng câu trả lời đó có thể sai và cái sai thì mất tiền
thật. Người DUY NHẤT biết chắc là người mở tài khoản.

Nên bằng chứng ghi vào sổ là "sếp xác nhận ngày X", không phải "tôi cho rằng".
Ba tháng sau đọc lại nhật ký vẫn biết ai chịu trách nhiệm cho quyết định nào.

    python3 confirm_free.py --list                 # xem cần kiểm gì ở đâu
    python3 confirm_free.py cerebras cloudflare    # sếp đã kiểm, mở van
    python3 confirm_free.py --thu-hoi mistral      # đổi ý, đóng lại
"""
from __future__ import annotations

import argparse
import sys
import time

import registry as R

# Chỗ kiểm + kiểm CÁI GÌ. Cố ý ghi rõ "nhìn thấy gì thì coi là an toàn", chứ
# không chỉ đưa link — link không nói cho ai biết phải tìm gì.
CHO_KIEM = {
    'cerebras': (
        'https://cloud.cerebras.ai  →  Billing / Usage',
        'KHÔNG có thẻ nào trong Payment methods; gói đang là Free'),
    'cloudflare': (
        'https://dash.cloudflare.com  →  Manage Account  →  Billing  →  Subscriptions',
        'KHÔNG có "Workers Paid" ($5/tháng); chỉ có Free plan'),
    'cohere': (
        'https://dashboard.cohere.com/api-keys',
        'khoá đang dùng nằm ở mục TRIAL keys, KHÔNG phải Production keys'),
    'gemini': (
        'https://aistudio.google.com/apikey',
        'dự án của khoá hiển thị "Free tier"; KHÔNG có "Billing enabled"'),
    'mistral': (
        'https://console.mistral.ai  →  Billing / Plan',
        'gói đang là "Experiment" (free); chưa kích hoạt trả tiền'),
    'nvidia': (
        'https://build.nvidia.com  →  góc phải trên  →  credits',
        'đang dùng credit miễn phí; KHÔNG gắn thẻ / không phải Enterprise'),
    'sambanova': (
        'https://cloud.sambanova.ai  →  Account / Billing',
        'gói Free; KHÔNG có phương thức thanh toán'),
}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('nha', nargs='*')
    ap.add_argument('--list', action='store_true')
    ap.add_argument('--thu-hoi', nargs='*', default=[])
    a = ap.parse_args()

    if a.list or (not a.nha and not a.thu_hoi):
        print('\n  Mở từng trang, tìm đúng dòng ở cột bên phải. Thấy ĐÚNG thì'
              '\n  chạy lệnh ở dòng cuối với tên những nhà đã kiểm.\n')
        for k, (o, gi) in CHO_KIEM.items():
            print(f'  {k}')
            print(f'      xem : {o}')
            print(f'      tìm : {gi}\n')
        print('  python3 confirm_free.py ' + ' '.join(CHO_KIEM) + '\n')
        return 0

    so = R.So()
    ngay = time.strftime('%Y-%m-%d')
    for p in a.thu_hoi:
        n = 0
        for r in list(so.ban_ghi.values()):
            if r['provider_id'] == p:
                so.tat(p, r['model_id'], 'sếp thu hồi xác nhận miễn phí')
                n += 1
        print(f'  ⛔ {p}: đóng lại {n} model')

    for p in a.nha:
        if p not in CHO_KIEM:
            print(f'  ✗ không biết nhà "{p}" — xem --list')
            continue
        bc = f'sếp xác nhận {ngay}: tài khoản chưa gắn phương thức thanh toán'
        n = 0
        for r in list(so.ban_ghi.values()):
            if r['provider_id'] != p:
                continue
            # Mở van KHÔNG có nghĩa là cho chạy production ngay: vẫn phải qua
            # canary bóng rồi đo cỡ lô riêng. Chỉ là cho phép ĐO.
            so.dat(p, r['model_id'], bc, free_only=True, free_evidence=bc,
                   certification_status='TESTING', quota_state='AVAILABLE',
                   enabled=False, last_error=None)
            n += 1
        print(f'  ✓ {p}: {n} model được phép ĐO (canary bóng). Chưa vào production.')
    so.luu()
    if a.nha:
        print('\n  Bước tiếp: python3 sweep_canary.sh <nhà> <model…>'
              '\n  Con nào đạt cổng §8 + có cỡ lô đo riêng thì tự vào production.\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())
