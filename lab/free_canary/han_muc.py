#!/usr/bin/env python3
"""Đo hạn mức + suy ra thông lượng, GẮN vào RESULTS.json đã có.

Tách khỏi `sweep_free.py` vì hai việc có giá khác nhau: đo chất lượng tốn hàng
chục lượt gọi, còn đọc header chỉ tốn một lượt rất ngắn. Trộn chung thì mỗi lần
muốn xem lại hạn mức lại phải chạy lại cả bài đo.

Không gọi lại model nào đã bị chặn (401 / 410 / 402) — chặn rồi thì không có
hạn mức để đọc, và với 402 thì gọi thêm là đi ngược lệnh "không trả tiền".
"""
from __future__ import annotations

import json
import os
import sys
import time

TAI = os.path.dirname(os.path.abspath(__file__))
GOC = os.path.dirname(os.path.dirname(TAI))
sys.path.insert(0, os.path.join(GOC, 'scripts', 'translation'))
sys.path.insert(0, TAI)

import providers as P          # noqa: E402
from sweep_free import DON_VI_MOI_VIDEO, doc_han_muc   # noqa: E402


def suy_thong_luong(hm: dict, don_vi_luot: int, token_luot: int | None) -> dict:
    """Đơn vị dịch/ngày. Chỉ trả số khi CÓ header làm căn cứ.

    Ba căn cứ, theo thứ tự tin cậy giảm dần. Nói rõ căn cứ nào đã dùng, vì một
    con số không kèm căn cứ thì không kiểm lại được — và số không kiểm lại được
    là số không dùng để xếp lịch được.
    """
    if not don_vi_luot:
        return {'don_vi_ngay': None, 'video_ngay': None, 'can_cu': '—'}

    if hm.get('luot_thang'):
        thang = int(float(hm['luot_thang']))
        ngay = thang / 30.0
        dv = ngay * don_vi_luot
        return {'don_vi_ngay': int(dv),
                'video_ngay': round(dv / DON_VI_MOI_VIDEO, 2),
                'can_cu': f'{thang} lượt/tháng (header) ÷ 30'}

    if hm.get('luot_phut'):
        phut = float(hm['luot_phut'])
        # Trần token/phút thường siết chặt hơn trần lượt/phút. Lấy cái NHỎ hơn:
        # cái nào chạm trước thì cái đó là trần thật.
        if hm.get('token_phut') and token_luot:
            phut = min(phut, float(hm['token_phut']) / token_luot)
        dv_phut = phut * don_vi_luot
        return {'don_vi_ngay': int(dv_phut * 60 * 24),
                'video_ngay': round(dv_phut * 60 * 24 / DON_VI_MOI_VIDEO, 1),
                'can_cu': (f"{hm['luot_phut']} lượt/phút"
                           + (f" ∩ {hm['token_phut']} token/phút ÷ {token_luot} "
                              f"token/lượt" if hm.get('token_phut') and token_luot
                              else '')
                           + ' — CHƯA biết trần ngày/tháng, đây là TRẦN TRÊN')}

    return {'don_vi_ngay': None, 'video_ngay': None,
            'can_cu': 'nhà không trả header hạn mức — KHÔNG ĐO ĐƯỢC'}


def main() -> int:
    duong = os.path.join(TAI, 'RESULTS.json')
    d = json.load(open(duong, encoding='utf-8'))
    for r in d['ket_qua']:
        if r.get('chan_do') in ('AUTH', 'MODEL_GONE', 'PAID_SIGNAL', 'THIEU_KHOA') \
                or not r.get('lo_tot_nhat'):
            continue
        p, m = r['provider'], r['model']
        kq = P.goi(p, m, 'Reply with the single word: ok', 64)
        hm = doc_han_muc(kq.get('headers') or {})
        if (kq.get('http') or 0) == 429:
            hm['ghi_chu'] = 'lượt đọc header dính 429 — nhà đang chặn vì canary'
        r['han_muc'] = hm
        c = r.get('canary') or {}
        tok_luot = (int(c['token'] / c['lo_dat'])
                    if c.get('token') and c.get('lo_dat') else None)
        r['token_moi_luot'] = tok_luot
        r['thong_luong'] = suy_thong_luong(
            hm, r['lo_tot_nhat']['don_vi_moi_luot'], tok_luot)
        print(f"  {p}/{m:46} {json.dumps(hm, ensure_ascii=False)}")
        print(f"      {r['thong_luong']}")
        time.sleep(2)
    d['luc'] = int(time.time())
    json.dump(d, open(duong, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'\n  cập nhật: {duong}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
