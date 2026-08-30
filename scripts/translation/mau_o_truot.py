#!/usr/bin/env python3
"""Xuất MẪU những ô đã trượt bộ kiểm, để sếp soi bộ kiểm có chấm oan không.

Vì sao cần: bộ kiểm đã sáu lần phạt model vì nó làm ĐÚNG (§74–75) — chữ số
Miến/Nepal/Bengal bị đọc là "mất số", `5万円` → 50.000 bị đọc là "bịa số".
Chấm oan mà bật đường dịch lại thì bản dịch TỐT bị đè mất. Nên trước khi bật
`TRANSLATION_QA_REQUEUE_ENABLED`, phải có người đọc mẫu thật.

Chỉ ĐỌC. Không ghi gì lên máy chủ, không gọi nhà cung cấp nào.

    python3 mau_o_truot.py --moi-loai 6 --out /tmp/mau_o_truot.md
"""
from __future__ import annotations

import argparse
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from qa_backfill import _api, _phai_200, doc_o  # noqa: E402
from validators import CONG, kiem  # noqa: E402

TIENG = {'vi': 'Việt', 'my': 'Miến', 'ne': 'Nepal', 'id': 'Indonesia'}


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument('--moi-loai', type=int, default=6,
                   help='số ví dụ giữ lại cho MỖI loại lỗi × MỖI tiếng')
    p.add_argument('--out', default='/tmp/mau_o_truot.md')
    a = p.parse_args()

    ds, sau = [], 0
    while True:
        t = _phai_200(*_api(f'/worker/qa-backfill/videos?limit=200&afterVideoId={sau}'),
                      'liệt kê video')
        if not t['videos']:
            break
        ds += [v['videoId'] for v in t['videos'] if v['cells'] > 0]
        sau = max(v['videoId'] for v in t['videos'])

    mau: dict[tuple[str, str], list] = defaultdict(list)
    dem: dict[tuple[str, str], int] = defaultdict(int)
    for vid in ds:
        _, cau = doc_o(vid)
        for s in cau:
            for l, t in s['cells'].items():
                ok, loi = kiem(s['jp'], t, l)
                if ok:
                    continue
                for x in loi:
                    k = (x.split(':')[0], l)
                    dem[k] += 1
                    if len(mau[k]) < a.moi_loai:
                        mau[k].append((vid, s['ord'], s['jp'], t, x))

    with open(a.out, 'w', encoding='utf-8') as f:
        f.write('# Mẫu ô TRƯỢT bộ kiểm — để soi bộ kiểm có chấm oan không\n\n')
        f.write(f'Nguồn: {os.environ.get("XSGO_SERVER_URL", "?")} (LIVE) · '
                f'{len(ds)} video còn ô chưa đóng dấu\n\n')
        f.write('Cách đọc: nếu bản dịch bên dưới THẬT SỰ tốt mà vẫn bị chấm '
                'trượt, thì lỗi ở BỘ KIỂM, không phải ở bản dịch — và **không '
                'được bật đường dịch lại** cho tới khi sửa bộ kiểm. Đã có sáu '
                'lần như thế (§74–75).\n\n')
        f.write('| loại lỗi | tổng ô |\n|---|---|\n')
        tong: dict[str, int] = defaultdict(int)
        for (loai, _l), n in dem.items():
            tong[loai] += n
        for loai, n in sorted(tong.items(), key=lambda x: -x[1]):
            f.write(f'| {loai} | {n} |\n')
        for (loai, l), vd in sorted(mau.items(), key=lambda x: -dem[x[0]]):
            f.write(f'\n## {loai} — tiếng {TIENG.get(l, l)} '
                    f'({dem[(loai, l)]} ô)\n\n')
            for vid, ord_, jp, t, x in vd:
                f.write(f'- **video {vid} · câu {ord_}**\n')
                f.write(f'  - Nhật : `{jp}`\n')
                f.write(f'  - dịch : `{t}`\n')
                f.write(f'  - bộ kiểm nói: {x}\n')
    print(f'  {sum(dem.values())} lượt trượt · {len(mau)} nhóm (loại × tiếng)')
    print(f'  mẫu: {a.out}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
