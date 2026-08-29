#!/usr/bin/env python3
"""Chứng nhận CHỐNG-ĐỐI về rò ngữ cảnh cho lô 20×7.

Mẫu phân tầng thường đã ghép câu không liên quan cạnh nhau, nhưng đó là ngẫu
nhiên. Ở đây tôi ghép CỐ Ý những câu dễ lây nhất: số khác nhau, tiền khác nhau,
tên khác nhau, địa danh khác nhau, và câu phủ định đứng cạnh câu khẳng định.

Nếu model lấy dữ kiện của câu trước nhét sang câu sau thì phải lộ ra ở đây.
"""
from __future__ import annotations

import json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from batch import goi, boc_json          # noqa: E402
from validators import _chuan_so, kiem   # noqa: E402

L7 = ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']

# 20 câu ghép cố ý cho dễ lây. Mỗi câu mang một dữ kiện RIÊNG, và câu liền kề
# mang dữ kiện đối lập — nếu rò thì số/tên của câu trước sẽ xuất hiện ở câu sau.
CAU = [
    ('b01', '1万円払いました。',            {'so': ['10000']}),
    ('b02', '2万円もらいました。',          {'so': ['20000']}),
    ('b03', '3人で行きました。',            {'so': ['3']}),
    ('b04', '30人で行きました。',           {'so': ['30']}),
    ('b05', '東京に住んでいます。',          {'ten': ['東京']}),
    ('b06', '大阪には住んでいません。',      {'ten': ['大阪'], 'phu_dinh': True}),
    ('b07', '田中さんが来ました。',          {'ten': ['田中']}),
    ('b08', '鈴木さんは来ませんでした。',    {'ten': ['鈴木'], 'phu_dinh': True}),
    ('b09', '5キロ走りました。',             {'so': ['5']}),
    ('b10', '50キロは走っていません。',      {'so': ['50'], 'phu_dinh': True}),
    ('b11', 'これは高いです。',              {}),
    ('b12', 'これは高くないです。',          {'phu_dinh': True}),
    ('b13', '2025年に始まりました。',        {'so': ['2025']}),
    ('b14', '1998年には始まっていません。',  {'so': ['1998'], 'phu_dinh': True}),
    ('b15', 'で、そのあと',                  {'manh_cut': True}),
    ('b16', 'って言ったんですけど',          {'manh_cut': True}),
    ('b17', '北海道は寒いです。',            {'ten': ['北海道']}),
    ('b18', '沖縄は寒くないです。',          {'ten': ['沖縄'], 'phu_dinh': True}),
    ('b19', '100円のパンを買いました。',     {'so': ['100']}),
    ('b20', '1000円のパンは買っていません。', {'so': ['1000'], 'phu_dinh': True}),
]


def main() -> None:
    cau = [{'stable_id': i, 'jp': jp, 'loai': ['bleed']} for i, jp, _ in CAU]
    meta = {i: m for i, _, m in CAU}

    print(f'  gửi 1 lô: {len(cau)} câu × {len(L7)} locale = {len(cau)*len(L7)} đơn vị')
    r = goi(cau, L7)
    if 'text' not in r:
        print(f"  LỖI GỌI: {r.get('loi')}"); sys.exit(1)
    ra = boc_json(r['text'])
    if ra is None:
        print('  SCHEMA HỎNG'); sys.exit(1)
    print(f"  token {r['in_tok']}/{r['out_tok']} · {r['latency_ms']}ms · {len(ra)} mục")

    theo_id = {}
    for m in ra:
        theo_id[m.get('id') or m.get('stable_id')] = m.get('t') or {}

    thieu = [c['stable_id'] for c in cau if c['stable_id'] not in theo_id]
    thua = [k for k in theo_id if k not in meta]
    print(f"  ánh xạ: thiếu {len(thieu)} · thừa {len(thua)}")

    # --- các phép bắt rò ---
    ro_so, ro_ten, gop_cau, qa_truot = [], [], [], []
    for idx, (sid, jp, m) in enumerate(CAU):
        t = theo_id.get(sid, {})
        so_minh = set(_chuan_so(jp))
        # số của MỌI câu khác trong lô
        so_khac = set()
        for j, (s2, jp2, _) in enumerate(CAU):
            if j != idx:
                so_khac |= set(_chuan_so(jp2))
        so_khac -= so_minh
        for L in L7:
            vi = (t.get(L) or '').strip()
            if not vi:
                continue
            ra_so = set(_chuan_so(vi))
            lac = [s for s in ra_so & so_khac if len(s) >= 2]
            if lac:
                ro_so.append((sid, L, lac, vi[:50]))
            # tên riêng của câu khác lọt sang (chỉ xét chữ Hán trong nguồn)
            for j, (s2, jp2, m2) in enumerate(CAU):
                if j == idx:
                    continue
                for ten in m2.get('ten', []):
                    if ten in vi:
                        ro_ten.append((sid, L, ten, vi[:50]))
            ok, ly = kiem(jp, vi, L)
            if not ok:
                qa_truot.append((sid, L, ly[0][:60]))
            # gộp câu: bản dịch dài bất thường so với câu gốc rất ngắn
            if len(jp) <= 12 and len(vi) > 90:
                gop_cau.append((sid, L, len(vi)))

    print()
    print(f'  rò SỐ giữa các câu   : {len(ro_so)}')
    for x in ro_so[:5]:
        print(f'    {x[0]} [{x[1]}] lạc {x[2]} → {x[3]!r}')
    print(f'  rò TÊN giữa các câu  : {len(ro_ten)}')
    for x in ro_ten[:5]:
        print(f'    {x[0]} [{x[1]}] có "{x[2]}" → {x[3]!r}')
    print(f'  nghi GỘP câu         : {len(gop_cau)}')
    print(f'  trượt cổng QA        : {len(qa_truot)}')
    for x in qa_truot[:5]:
        print(f'    {x[0]} [{x[1]}] {x[2]}')

    sach = not (thieu or thua or ro_so or ro_ten or gop_cau)
    print()
    print('  ==> ' + ('SẠCH — không thấy rò ngữ cảnh' if sach
                      else 'CÓ VẤN ĐỀ — xem trên'))
    json.dump({'thieu': thieu, 'thua': thua, 'ro_so': ro_so, 'ro_ten': ro_ten,
               'gop_cau': gop_cau, 'qa_truot': qa_truot,
               'token': [r['in_tok'], r['out_tok']]},
              open('reports/bleed.json', 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
