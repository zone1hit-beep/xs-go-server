#!/usr/bin/env python3
"""Dịch bài NGỮ PHÁP sang my/ne/id. ¥0.

Sếp 2/11/2026: "nhớ là 4 ngôn ngữ nha e". Bản soạn chỉ có tiếng Việt — thiếu
đúng ba tiếng còn lại đang bán.

Vì sao DỊCH chứ không soạn thẳng 4 tiếng trong một lượt: payload ×4 thì gần
như chắc chắn bị cắt giữa chừng (lượt thử đầu đã đứt câu ngay cả với MỘT
tiếng). Tách ra thì mỗi lượt ngắn, và quan trọng hơn: dịch xong còn cho qua
`validators.kiem` — cổng đang canh bản dịch video — chứ soạn thẳng thì không
có gì chấm.

Dịch TỪNG TRƯỜNG, giữ nguyên tiếng Nhật: câu ví dụ `ja` KHÔNG dịch, chỉ dịch
phần nghĩa. Mẫu ngữ pháp `mau` cũng giữ nguyên.

    python3 jlpt_dich_ngu_phap.py --bac n5
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import providers as P                          # noqa: E402
import registry as R                           # noqa: E402
from validators import kiem                    # noqa: E402

NHAP = os.path.expanduser('~/.xsgo_worker/jlpt_ngu_phap_{bac}.jsonl')
RA = os.path.expanduser('~/.xsgo_worker/jlpt_ngu_phap_{bac}_4tieng.jsonl')
LOC = ['my', 'ne', 'id']
TEN = {'my': 'Burmese', 'ne': 'Nepali', 'id': 'Indonesian'}


def nha(so, bo_qua=()):
    for r in sorted(so.dung_duoc('vi') or [],
                    key=lambda r: (0 if r.get('health') == 'OK' else 1,
                                   r['provider_id'])):
        if r['provider_id'] not in bo_qua:
            return r['provider_id'], r['model_id']
    return None


def boc(txt):
    t = re.sub(r'^```(?:json)?|```$', '', (txt or '').strip(), flags=re.M).strip()
    try:
        return json.loads(t)
    except Exception:
        m = re.search(r'\{.*\}', t, re.S)
        if m:
            try:
                return json.loads(m.group(0))
            except Exception:
                return None
    return None


def dich(so, dong: list[str], loc: str) -> list[str] | None:
    """Dịch một loạt dòng tiếng Việt sang `loc`. Giữ thứ tự."""
    ds = '\n'.join(f'{i}\t{t}' for i, t in enumerate(dong))
    p = (f'Translate each numbered Vietnamese line into {TEN[loc]}.\n'
         'Keep Japanese text unchanged. Keep all numbers exactly.\n'
         'Output ONLY JSON: {"0":"...","1":"..."}\n\n' + ds)
    bo = ()
    for _ in range(2):
        n = nha(so, bo)
        if not n:
            return None
        pid, mid = n
        bo = bo + (pid,)
        kq = P.goi(pid, mid, p, 3000)
        if kq.get('loi'):
            print(f'    [{pid}] {str(kq["loi"])[:60]}')
            time.sleep(3)
            continue
        d = boc(kq.get('text', ''))
        if not isinstance(d, dict):
            continue
        ra = [str(d.get(str(i), '')).strip() for i in range(len(dong))]
        if all(ra):
            return ra
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--bac', default='n5')
    a = ap.parse_args()
    nhap, ra_p = NHAP.format(bac=a.bac), RA.format(bac=a.bac)
    if not os.path.exists(nhap):
        print(f'chưa có {nhap}'); return 1
    ds = [json.loads(l) for l in open(nhap, encoding='utf-8')]
    xong = set()
    if os.path.exists(ra_p):
        for l in open(ra_p, encoding='utf-8'):
            try:
                xong.add(json.loads(l)['mau'])
            except Exception:
                pass
    con = [d for d in ds if d['mau'] not in xong]
    print(f'{a.bac.upper()}: {len(ds)} bài · đã dịch {len(xong)} · còn {len(con)}\n')

    so = R.So()
    f = open(ra_p, 'a', encoding='utf-8')
    ok = 0
    for d in con:
        # Gom MỌI chuỗi tiếng Việt của bài thành một danh sách có thứ tự.
        dong = [d.get('nghia', ''), d.get('giai_thich', '')]
        vd = d.get('vi_du') or []
        dong += [v.get('vi', '') for v in vd]
        ch = d.get('cau_hoi')
        ch = ch if isinstance(ch, list) else ([ch] if ch else [])
        for q in ch:
            dong.append(q.get('de', ''))
            dong += [str(x) for x in (q.get('dap_an') or [])]
            dong.append(q.get('giai_thich', ''))
        # Dòng nào là TIẾNG NHẬT thì GIỮ NGUYÊN, không gửi đi dịch.
        #
        # Đề bài và đáp án của bài luyện ngữ pháp viết bằng tiếng Nhật —
        # `正しい文を選んでください。`, `A. 食べてから、本を読みます。` — dịch ra là
        # HỎNG BÀI: học viên phải chọn giữa các câu tiếng Nhật.
        #
        # Lượt đầu tôi gửi hết đi dịch rồi chấm bằng `kiem`, và 12/13 ca trượt
        # là "còn chữ Nhật" — cổng đòi dịch hết, trong khi nội dung này cố ý
        # giữ tiếng Nhật. Đem luật của phụ đề video áp lên bài ngữ pháp là sai
        # công cụ, lần thứ sáu tôi mắc kiểu này.
        la_nhat = [bool(re.search(r'[぀-ゟ゠-ヿ一-鿿]', t)) and
                   not re.search(r'[àáâãèéêìíòóôõùúăđĩũơưăạảấầẩậắằẳẵặẹẻẽềế]',
                                 t.lower())
                   for t in dong]
        can_dich = [t for t, n in zip(dong, la_nhat) if not n]
        i18n = {}
        for loc in LOC:
            ra_ng = dich(so, can_dich, loc) if can_dich else []
            if can_dich and not ra_ng:
                print(f'  ✗ {d["mau"]} · {loc} không dịch được')
                break
            # Ghép lại ĐÚNG thứ tự: dòng tiếng Nhật giữ nguyên.
            it = iter(ra_ng)
            ra = [t if n else next(it) for t, n in zip(dong, la_nhat)]
            truot = [i for i, (g, t, n) in enumerate(zip(dong, ra, la_nhat))
                     if not n and g.strip() and not kiem(g, t, loc)[0]]
            if can_dich and len(truot) > max(1, len(can_dich) // 3):
                print(f'  ✗ {d["mau"]} · {loc} trượt {len(truot)}/{len(can_dich)}')
                break
            i18n[loc] = ra
            time.sleep(2)
        if len(i18n) == len(LOC):
            ok += 1
            f.write(json.dumps({**d, 'i18n': i18n, 'so_dong': len(dong)},
                               ensure_ascii=False) + '\n')
            f.flush()
            print(f'  ✓ {d["mau"]} · {len(dong)} dòng × 3 tiếng')
        time.sleep(2)
    f.close()
    print(f'\n{ok}/{len(con)} bài đủ 4 tiếng · {ra_p}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
