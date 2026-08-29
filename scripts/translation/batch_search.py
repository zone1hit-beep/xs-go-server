#!/usr/bin/env python3
"""Tìm cỡ lô TỐT NHẤT cho từng nhà — không bê chính sách của nhà khác sang.

Vì sao cấm sao chép (§10): 20 câu × 7 tiếng là con số đo được của
Groq/qwen3.8-27b, phụ thuộc cửa sổ ngữ cảnh, trần token/phút, và khả năng giữ
đúng JSON của RIÊNG model đó. Bê nguyên sang model khác thì hoặc lãng phí hạn
mức (lô quá nhỏ), hoặc mất dữ liệu âm thầm — model trả thiếu id mà vẫn đúng
JSON, nhìn vào tưởng xong.

Đi lên từng bậc, DỪNG ở bậc đầu tiên hỏng. Thứ tự đó quan trọng: hỏng ở bậc
lớn không nói gì về bậc nhỏ, nên phải leo chứ không nhảy.

    python3 batch_search.py --provider groq --model x --locales vi,id
"""
from __future__ import annotations

import argparse
import json
import sys
import time

import canary
import registry as R

# Bậc thang cỡ lô. Bắt đầu 1×1 làm mốc: model không dịch nổi MỘT câu thì gộp lô
# chỉ làm hỏng nhanh hơn.
BAC_CAU = [1, 5, 10, 20, 30]


def do_mot_bac(provider: str, model: str, n_cau: int, locales: list[str],
               seed: int) -> dict:
    mau = canary.nap_mau(max(n_cau, 5), seed)[:n_cau]
    r = canary.do_mot_luot(provider, model, mau, locales, max_tokens=6000)
    dat = sum(v['dat'] for v in r['theo_locale'].values())
    truot = sum(v['truot'] for v in r['theo_locale'].values())
    tong_o = len(mau) * len(locales)
    return {
        'cau': n_cau, 'tieng': len(locales), 'o_yeu_cau': tong_o,
        'dat': dat, 'truot': truot, 'thieu_cau': r['thieu_cau'],
        'van_de': r['van_de'], 'loi': r.get('loi'),
        'latency_ms': r.get('latency_ms'),
        'ty_le': (dat / tong_o) if tong_o else 0.0,
        # Đây mới là con số cần tối đa hoá: số ĐƠN VỊ DỊCH ĐẠT trong MỘT lượt
        # gọi. Hạn mức miễn phí tính theo lượt, nên đơn vị/lượt là tất cả.
        'don_vi_dat': dat,
    }


def tim(provider: str, model: str, locales: list[str], nguong: float = 0.90,
        seed: int = 20260829, nghi: float = 3.0) -> dict:
    bac, tot_nhat = [], None
    for n in BAC_CAU:
        r = do_mot_bac(provider, model, n, locales, seed)
        bac.append(r)
        if r['van_de'] in ('INFRA_QUOTA', 'PAID_SIGNAL'):
            r['ghi_chu'] = 'dừng: hết hạn mức / tín hiệu tính tiền'
            break
        # Thiếu id là hỏng ÁNH XẠ — nguy hiểm hơn điểm thấp, vì câu A có thể
        # nhận bản dịch của câu B. Dừng ngay, không leo tiếp.
        if r['thieu_cau'] or r['van_de'] == 'SCHEMA_FAILURE':
            r['ghi_chu'] = 'dừng: mất ánh xạ id hoặc vỡ JSON'
            break
        if r['ty_le'] < nguong:
            r['ghi_chu'] = f'dừng: chất lượng tụt dưới {int(nguong*100)}%'
            break
        if tot_nhat is None or r['don_vi_dat'] > tot_nhat['don_vi_dat']:
            tot_nhat = r
        time.sleep(nghi)
    return {'provider': provider, 'model': model, 'locales': locales,
            'bac': bac, 'tot_nhat': tot_nhat}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--provider', required=True)
    ap.add_argument('--model', required=True)
    ap.add_argument('--locales', default='vi,my,ne,id,si,bn,fil')
    ap.add_argument('--ghi-so', action='store_true')
    a = ap.parse_args()
    loc = [x for x in a.locales.split(',') if x]
    kq = tim(a.provider, a.model, loc)
    print(json.dumps(kq, ensure_ascii=False, indent=1))
    if a.ghi_so and kq['tot_nhat']:
        t = kq['tot_nhat']
        so = R.So()
        so.them(a.provider, a.model)
        so.dat(a.provider, a.model,
               f'tìm cỡ lô: {t["cau"]}×{t["tieng"]} = {t["don_vi_dat"]} đơn vị/lượt',
               batch_policy={'sentences': t['cau'], 'locales': t['tieng'],
                             'units': t['don_vi_dat']})
        so.luu()
    return 0


if __name__ == '__main__':
    sys.exit(main())
