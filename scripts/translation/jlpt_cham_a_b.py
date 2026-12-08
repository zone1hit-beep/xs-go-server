#!/usr/bin/env python3
"""Chấm A/B: nghĩa CŨ hay nghĩa MỚI mới đúng?

Vì sao phải có bước này — và vì sao hai cách trước đều sai:

  1. "Hai nhà cùng ra một chuỗi" → quá khắt khe: 936/1.872 bị gọi là lệch trong
     khi chỉ khác cách diễn đạt.
  2. "Nghĩa mới phải CHUNG TỪ với nghĩa cũ" → SAI HẲN, và sai ngược: nghĩa cũ
     sai NẶNG NHẤT lại là nghĩa không chung từ nào với nghĩa đúng —
         主婦 nội trợ   cũ "người yêu"   mới "người nội trợ"
         俳優 diễn viên cũ "cầu thủ"     mới "diễn viên"
         範囲 phạm vi   cũ "mặt cầu"     mới "phạm vi"   (sphere → mặt cầu)
         緊張 căng thẳng cũ "điện áp"    mới "căng thẳng" (tension → điện áp)
     Luật đó chặn đúng những bản sửa quý nhất.

Nên hỏi thẳng câu cần trả lời: với từ tiếng Nhật này, A hay B mới là nghĩa
đúng? Model trả lời câu HỎI CHỌN dễ hơn hẳn câu dịch, và nó phân biệt được ca
thật sự đa nghĩa:

    ベスト  A="gi-lê" B="tốt nhất"  → BOTH  ⇒ giữ cũ, đánh dấu
    主婦    A="người yêu" B="người nội trợ" → B  ⇒ áp

Hai nhà cùng chấm; chỉ tin khi hai nhà cùng kết luận.

    python3 jlpt_cham_a_b.py --so 40
    python3 jlpt_cham_a_b.py --tat-ca
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import canary                                  # noqa: E402
import providers as P                          # noqa: E402
import registry as R                           # noqa: E402

CHOT = os.path.expanduser(os.environ.get('XSGO_JLPT_CHOT',
                        '~/.xsgo_worker/jlpt_nghia_chot.jsonl'))
RA = os.path.expanduser(os.environ.get('XSGO_JLPT_AB',
                      '~/.xsgo_worker/jlpt_cham_ab.jsonl'))
MOI_LO = 10
NGHI_LO = int(os.environ.get('XSGO_NGHI_LO', '45'))


def prompt(lo: list[dict]) -> str:
    ds = '\n'.join(
        f"{x['vocab_id']}\t{x['ja']}（{x.get('reading','')}）\tA={x['cu_vi']}\tB={x['moi_vi']}"
        for x in lo)
    return ('For each Japanese word below, two candidate meanings are given.\n'
            'Which is a CORRECT meaning of the Japanese word?\n'
            'Answer A, B, BOTH (both correct), or NEITHER.\n'
            'Output ONLY a JSON array: [{"id":"<id>","v":"A"}]\n\n' + ds)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--so', type=int, default=0)
    ap.add_argument('--tat-ca', action='store_true')
    a = ap.parse_args()

    ds = []
    for line in open(CHOT, encoding='utf-8'):
        d = json.loads(line)
        cu = ((d.get('cu') or {}).get('vi') or '').strip()
        mo = (d['moi'].get('vi') or '').strip()
        if cu and mo and cu != mo:
            ds.append({'vocab_id': d['vocab_id'], 'ja': d['ja'],
                       'reading': d.get('reading', ''), 'bac': d['bac'],
                       'cu_vi': cu, 'moi_vi': mo})
    print(f'từ cần chấm A/B: {len(ds):,}')
    if not (a.tat_ca or a.so):
        return 0
    if a.so:
        ds = ds[:a.so]

    xong = set()
    if os.path.exists(RA):
        for line in open(RA, encoding='utf-8'):
            try:
                xong.add(json.loads(line)['vocab_id'])
            except Exception:
                pass
    ds = [x for x in ds if x['vocab_id'] not in xong]
    print(f'đã chấm trước: {len(xong):,} · còn {len(ds):,}\n')

    so = R.So()
    f = open(RA, 'a', encoding='utf-8')
    dem = {'A': 0, 'B': 0, 'BOTH': 0, 'NEITHER': 0, 'lech': 0}
    i = 0
    while i < len(ds):
        lo = ds[i:i + MOI_LO]
        ung = so.dung_duoc('vi') or []
        hai, seen = [], set()
        for r in sorted(ung, key=lambda r: (
                0 if r.get('health') == 'OK' else 1, r['provider_id'])):
            if r['provider_id'] in seen:
                continue
            seen.add(r['provider_id'])
            hai.append((r['provider_id'], r['model_id']))
            if len(hai) == 2:
                break
        if not hai:
            print(f'  hết nhà rảnh — chờ {NGHI_LO*4}s'); time.sleep(NGHI_LO*4); continue
        ket = {}
        for pid, mid in hai:
            kq = P.goi(pid, mid, prompt(lo), 700)
            if kq.get('loi'):
                print(f'  [{pid}] {str(kq["loi"])[:60]}'); continue
            it = canary.boc_json(kq.get('text', '')) or []
            ket[pid] = {str(x.get('id')): str(x.get('v', '')).upper() for x in it}
        if not ket:
            time.sleep(NGHI_LO); continue
        for x in lo:
            vs = [m.get(x['vocab_id']) for m in ket.values()]
            vs = [v for v in vs if v in dem]
            if len(vs) >= 2 and len(set(vs)) == 1:
                kl = vs[0]
            elif len(vs) == 1:
                kl = 'lech'      # một nhà ⇒ chưa đủ tin
            else:
                kl = 'lech'
            dem[kl] = dem.get(kl, 0) + 1
            f.write(json.dumps({**x, 'cham': kl, 'tho': vs},
                               ensure_ascii=False) + '\n')
        f.flush()
        i += MOI_LO
        print(f'  {i}/{len(ds)} · ' + ' '.join(f'{k}={v}' for k, v in dem.items()))
        time.sleep(NGHI_LO)
    f.close()
    print('\n' + ' · '.join(f'{k}={v}' for k, v in dem.items()))
    print(f'tệp: {RA}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
