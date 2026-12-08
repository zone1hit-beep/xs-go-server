#!/usr/bin/env python3
"""Dựng bảng cuối từ KET_QUA_V2.json + TD_*.json. Không gọi API nào.

Quy tắc của bảng này: mỗi ô hoặc là SỐ ĐO ĐƯỢC, hoặc là chữ nói rõ vì sao
không có số. Không có ô nào là phỏng đoán được trình bày như số đo.
"""
from __future__ import annotations

import glob
import json
import os
import sys

TAI = os.path.dirname(os.path.abspath(__file__))
LOC = ['vi', 'my', 'ne', 'id']
DON_VI_MOI_VIDEO = 383 * len(LOC)


def nap() -> tuple[list[dict], list[dict]]:
    kq = []
    p = os.path.join(TAI, 'KET_QUA_V2.json')
    if os.path.exists(p):
        kq = json.load(open(p, encoding='utf-8'))['ket_qua']
    td = []
    for f in sorted(glob.glob(os.path.join(TAI, 'TD_*.json'))):
        td += json.load(open(f, encoding='utf-8'))['ket_qua']
    return kq, td


def o(v) -> str:
    return '—' if v is None else f'{v:.0%}'


def main() -> int:
    kq, td = nap()
    do_duoc = {f"{r['provider']}/{r['model']}" for r in kq}

    print('## Bảng 1 — model ĐÃ ĐO (bước B)\n')
    print('| Nhà | Model ID chính xác | VI | MY | NE | ID | Lô tốt nhất | '
          'Đơn vị/lượt | Trễ TB | Ổn định | Trạng thái |')
    print('|---|---|---|---|---|---|---|---|---|---|---|')
    for r in sorted(kq, key=lambda x: (x['provider'], x['model'])):
        t = r.get('ty_le') or {}
        lo = r.get('lo_tot_nhat') or {}
        print(f"| {r['provider']} | `{r['model']}` | {o(t.get('vi'))} | "
              f"{o(t.get('my'))} | {o(t.get('ne'))} | {o(t.get('id'))} | "
              f"{lo.get('cau', '—')} | {lo.get('don_vi_dat', '—')} | "
              f"{r.get('do_tre_tb') or '—'}ms | {r.get('on_dinh') or '—'} | "
              f"**{r['trang_thai']}** |")

    print('\n## Bảng 2 — model KHÔNG ĐO ĐƯỢC (dừng ở bước A)\n')
    print('| Nhà | Model ID | Loại lỗi | Bằng chứng (nguyên văn từ API) |')
    print('|---|---|---|---|')
    for r in sorted(td, key=lambda x: (x['p'], x['m'])):
        if r['loai'] == 'OK' or f"{r['p']}/{r['m']}" in do_duoc:
            continue
        ct = (r.get('chi_tiet') or '').replace('\n', ' ').replace('|', '/')[:150]
        print(f"| {r['p']} | `{r['m']}` | **{r['loai']}** | {ct} |")

    # ---- công suất MODELED --------------------------------------------------
    #
    # Hai kiểu trần, và trộn chúng là cách tính ra một con số vô nghĩa:
    #   MOI_MODEL  — mỗi model một bể riêng ⇒ cắm thêm model là CỘNG thêm
    #   CHUNG_KHOA — cả khoá một bể        ⇒ cắm thêm model là CHIA nhỏ ra
    print('\n## Công suất miễn phí CÓ THỂ THÊM — **MODELED**, chưa đo một ngày thật\n')
    print('| Nhà | Model | Trần/ngày | Kiểu trần | Đơn vị/lượt | Đơn vị/ngày | '
          'Video/ngày | Nguồn con số |')
    print('|---|---|---|---|---|---|---|---|')
    tong, da_tinh_khoa = 0, set()
    for r in sorted(kq, key=lambda x: (x['provider'], x['model'])):
        if r['trang_thai'] not in ('READY_FOR_INTEGRATION', 'LOCALE_LIMITED'):
            continue
        lo = r.get('lo_tot_nhat') or {}
        dv = lo.get('don_vi_dat')
        rpd, kieu, nguon = TRAN_NGAY.get(r['provider'], (None, '?', 'chưa đo được'))
        if not (dv and rpd):
            print(f"| {r['provider']} | `{r['model']}` | — | {kieu} | "
                  f"{dv or '—'} | **KHÔNG ĐO ĐƯỢC** | — | {nguon} |")
            continue
        ngay = dv * rpd
        # Bể CHUNG KHOÁ chỉ được cộng MỘT lần cho cả nhà — cộng theo từng model
        # là đếm cùng một hạn mức nhiều lần, và bảng sẽ hứa gấp đôi thứ có thật.
        if kieu == 'CHUNG_KHOA':
            if r['provider'] in da_tinh_khoa:
                gc = '↑ đã tính ở dòng trên (chung bể với model kia)'
                print(f"| {r['provider']} | `{r['model']}` | {rpd} | {kieu} | "
                      f"{dv} | _{ngay:,}_ | _{ngay / DON_VI_MOI_VIDEO:.1f}_ | {gc} |")
                continue
            da_tinh_khoa.add(r['provider'])
        tong += ngay
        print(f"| {r['provider']} | `{r['model']}` | {rpd} | {kieu} | {dv} | "
              f"{ngay:,} | {ngay / DON_VI_MOI_VIDEO:.1f} | {nguon} |")
    print(f"\n**Tổng MODELED: {tong:,} đơn vị/ngày "
          f"≈ {tong / DON_VI_MOI_VIDEO:.1f} video/ngày.**")
    print("\nCon số này là TRẦN TRÊN suy từ header/thân lỗi của nhà, **không "
          "phải** đo một ngày thật. Nó bỏ sót hai thứ theo hướng lạc quan: "
          "Cloudflare tính theo Neuron chứ không theo lượt (nên `—`), và "
          "NVIDIA/Mistral không trả trần NGÀY nào. Muốn con số dùng được để "
          "xếp lịch thì phải chạy một ngày thật.")
    return 0


# Trần NGÀY, kiểu trần, và NGUỒN của từng con số — đều lấy từ chính API.
TRAN_NGAY = {
    'gemini': (20, 'MOI_MODEL',
               'thân 429 tự khai: `GenerateRequestsPerDayPerProjectPerModel'
               '-FreeTier` `quotaValue=20` — chữ **PerModel** nghĩa là cắm thêm '
               'model thì CỘNG thêm hạn mức'),
    'openrouter': (50, 'CHUNG_KHOA',
                   '`/api/v1/key` tự khai `is_free_tier: true` ⇒ 50 lượt/ngày '
                   'cho CẢ khoá, mọi model chia nhau'),
    'cohere': (33, 'CHUNG_KHOA',
               'header `x-endpoint-monthly-call-limit: 1000` (lượt/THÁNG) ÷ 30 '
               '— cả khoá chia nhau'),
    'cloudflare': (None, 'NEURON',
                   'thân 429 tự khai "you have used up your daily free '
                   'allocation of 10,000 neurons" — tính theo Neuron, KHÔNG '
                   'theo lượt; đo được 30/8: ~22 lượt cỡ này là hết sạch ngày'),
    'nvidia': (None, 'KHONG_KHAI', 'không trả header hạn mức nào'),
    'mistral': (None, 'CHI_PHUT', 'header chỉ nói về PHÚT, không nói NGÀY'),
}


if __name__ == '__main__':
    sys.exit(main())
