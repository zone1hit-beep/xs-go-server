#!/usr/bin/env python3
"""Lấy mẫu PHÂN TẦNG có seed — mọi model nhận đúng cùng một bộ câu.

Vì sao phải có file này: bản trước dùng `--limit N` = lấy N câu ĐẦU. Hard-set
xếp theo nhóm, nên 50 câu đầu toàn `binh_thuong` + `tung_hong`. Kết quả là mọi
lượt đo provider đám mây **chưa hề chạm** mảnh cụt ASR, tiền, hay tên riêng —
tức là chưa đo đúng những chỗ khó nhất, mà lại báo "100%".

Sampler này chia đều theo nhóm, seed cố định, và ghi lại danh sách `stable_id`
để lần chạy sau tái lập được y hệt.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
from collections import defaultdict

# Nhóm phải có mặt. Thứ tự ưu tiên khi phải cắt bớt cho vừa cỡ mẫu.
NHOM = ['manh_cut', 'tien', 'ten_rieng', 'tung_hong', 'cau_dai',
        'so_luong', 'ngay_gio', 'binh_thuong']


def lay_mau(cau: list[dict], co_mau: int, seed: int = 20260829) -> list[dict]:
    """Chia đều cho các nhóm; nhóm thiếu thì phần dư chia lại cho nhóm còn hàng."""
    theo_nhom = defaultdict(list)
    for c in cau:
        # Mỗi câu vào ĐÚNG MỘT nhóm — nhóm hiếm nhất mà nó thuộc về, để nhóm
        # hiếm không bị nhóm phổ biến nuốt mất suất.
        chinh = min((L for L in c['loai'] if L in NHOM),
                    key=lambda L: NHOM.index(L), default='binh_thuong')
        theo_nhom[chinh].append(c)

    rnd = random.Random(seed)
    for v in theo_nhom.values():
        v.sort(key=lambda x: x['stable_id'])      # ổn định trước khi xáo
        rnd.shuffle(v)

    con = [n for n in NHOM if theo_nhom[n]]
    ra: list[dict] = []
    while len(ra) < co_mau and con:
        moi_nhom = max(1, (co_mau - len(ra)) // len(con))
        het = []
        for n in con:
            lay = theo_nhom[n][:moi_nhom]
            theo_nhom[n] = theo_nhom[n][moi_nhom:]
            ra.extend(lay)
            if not theo_nhom[n]:
                het.append(n)
            if len(ra) >= co_mau:
                break
        con = [n for n in con if n not in het]
    return ra[:co_mau]


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument('--dataset', default='dataset/hardset.json')
    p.add_argument('--size', type=int, default=50)
    p.add_argument('--seed', type=int, default=20260829)
    p.add_argument('-o', '--out', required=True)
    a = p.parse_args()

    ds = json.load(open(a.dataset, encoding='utf-8'))
    mau = lay_mau(ds['cau'], a.size, a.seed)

    phan_bo = defaultdict(int)
    for c in mau:
        chinh = min((L for L in c['loai'] if L in NHOM),
                    key=lambda L: NHOM.index(L), default='binh_thuong')
        phan_bo[chinh] += 1

    ids = [c['stable_id'] for c in mau]
    out = {
        'seed': a.seed,
        'co_mau': len(mau),
        'phan_bo': dict(sorted(phan_bo.items())),
        # Vân tay để đối chiếu: hai lần chạy khác vân tay = khác bộ câu.
        'van_tay': hashlib.sha256(''.join(sorted(ids)).encode()).hexdigest()[:16],
        'stable_ids': ids,
        'cau': mau,
    }
    os.makedirs(os.path.dirname(a.out) or '.', exist_ok=True)
    json.dump(out, open(a.out, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'  mẫu {len(mau)} câu · seed {a.seed} · vân tay {out["van_tay"]}')
    for k, v in out['phan_bo'].items():
        print(f'    {k:14} {v}')
    print(f'  ghi: {a.out}')


if __name__ == '__main__':
    main()
