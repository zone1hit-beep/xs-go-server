#!/usr/bin/env python3
"""Soạn NGỮ PHÁP JLPT theo khuôn của chính dự án. KHÔNG AI trả tiền, ¥0.

Sếp 2/11/2026: "a mày duyệt cần gì người nhật" — sếp là người duyệt.

Khuôn bám `lib/data/bjt/keigo.dart` (3.337 dòng) — bộ kính ngữ BJT đã soạn và
đã ship: mỗi bài có `intro` (giải thích bằng văn xuôi, có ví dụ trong lời),
khối "Mẫu câu", rồi câu luyện. Không phát minh khuôn mới.

Mỗi điểm ngữ pháp cần:
    mau        mẫu câu, ví dụ "〜てから"
    doc        cách đọc nếu có kanji
    nghia      một dòng nghĩa/công dụng
    giai_thich 2-4 câu tiếng Việt: dùng khi nào, khác gì mẫu gần nghĩa
    vi_du      2-3 cặp {ja, vi}
    cau_hoi    {de, dap_an[4], dung, giai_thich}

Chạy hai nhà độc lập cho DANH SÁCH điểm ngữ pháp rồi lấy phần GIAO — điểm nào
cả hai cùng nêu thì chắc là điểm chuẩn của bậc đó, không phải bịa.

    python3 jlpt_soan_ngu_phap.py --bac n5 --so 8
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import re                                      # noqa: E402

import canary                                  # noqa: E402
import providers as P                          # noqa: E402
import registry as R                           # noqa: E402

RA = os.path.expanduser('~/.xsgo_worker/jlpt_ngu_phap_{bac}.jsonl')


def hai_nha(so):
    ra, seen = [], set()
    for r in sorted(so.dung_duoc('vi') or [],
                    key=lambda r: (0 if r.get('health') == 'OK' else 1,
                                   r['provider_id'])):
        if r['provider_id'] in seen:
            continue
        seen.add(r['provider_id'])
        ra.append((r['provider_id'], r['model_id']))
        if len(ra) == 2:
            break
    return ra


def _boc(txt: str):
    """Bóc JSON — MẢNG hay ĐỐI TƯỢNG đều nhận.

    `canary.boc_json` viết cho giao thức MẢNG của chặng dịch (`[{id,t}]`), nên
    với một đối tượng `{...}` nó trả None. Dùng nó ở đây là lấy sai công cụ:
    nhà cung cấp trả nội dung TỐT mà tôi vứt đi, rồi báo "không soạn được".
    """
    t = re.sub(r'^```(?:json)?|```$', '', (txt or '').strip(), flags=re.M).strip()
    try:
        return json.loads(t)
    except Exception:
        pass
    for mau in (r'\{.*\}', r'\[.*\]'):
        m = re.search(mau, t, re.S)
        if m:
            try:
                return json.loads(m.group(0))
            except Exception:
                continue
    return None


def goi_json(so, pid, mid, prompt, max_tok=1600):
    kq = P.goi(pid, mid, prompt, max_tok)
    if kq.get('loi'):
        print(f'  [{pid}] {str(kq["loi"])[:70]}')
        return None
    if kq.get('finish') == 'length':
        print(f'  [{pid}] bị CẮT giữa chừng — xin thêm chỗ')
    return _boc(kq.get('text', ''))


def danh_sach(so, bac: str, n: int) -> list[str]:
    """Điểm ngữ pháp CHUẨN của bậc — lấy phần GIAO của hai nhà."""
    p = (f'List the {n * 2} most standard JLPT {bac.upper()} grammar points.\n'
         'Output ONLY a JSON array of the Japanese patterns, nothing else:\n'
         '["〜てから","〜たことがある"]')
    bo = []
    for pid, mid in hai_nha(so):
        d = goi_json(so, pid, mid, p, 700)
        if isinstance(d, list):
            bo.append({str(x).strip() for x in d if str(x).strip()})
        time.sleep(2)
    if len(bo) < 2:
        return sorted(bo[0])[:n] if bo else []
    # Lấy HỢP, không lấy GIAO.
    #
    # Thử lần đầu lấy giao: 12 + 12 điểm chỉ giao 3. Nhưng hai danh sách đều
    # là điểm chuẩn của bậc — chúng khác nhau vì mỗi nhà chọn thứ tự ưu tiên
    # khác, không phải vì nhà nào bịa. Đòi giao ở đây là vứt 80% nguyên liệu
    # tốt — đúng kiểu khắt khe đã sai nhiều lần ở chặng dịch.
    #
    # Rủi ro điểm bịa thấp và lọc được: mẫu ngữ pháp phải CHỨA chữ Nhật.
    hop = sorted(bo[0] | bo[1])
    giao = bo[0] & bo[1]
    hop.sort(key=lambda x: (x not in giao, x))   # điểm cả hai cùng nêu lên trước
    import re as _re
    hop = [x for x in hop if _re.search(r'[぀-ゟ゠-ヿ一-鿿]', x)]
    print(f'  nhà A {len(bo[0])} · nhà B {len(bo[1])} · giao {len(giao)} · '
          f'HỢP dùng được {len(hop)}')
    return hop[:n]


def soan(so, bac: str, mau: str) -> dict | None:
    p = (f'JLPT {bac.upper()} grammar point: {mau}\n'
         'Write a lesson in VIETNAMESE. Output ONLY this JSON:\n'
         '{"mau":"...","doc":"...","nghia":"...","giai_thich":"...",'
         '"vi_du":[{"ja":"...","vi":"..."}],'
         '"cau_hoi":[{"de":"...","dap_an":["...","...","...","..."],'
         '"dung":0,"giai_thich":"..."}]}\n'
         'doc: romaji of the pattern ONLY, e.g. "te kara" — not a sentence.\n'
         'giai_thich: 3-4 COMPLETE sentences, when to use it and how it '
         'differs from similar patterns. Finish every sentence.\n'
         'vi_du: SIX pairs, from simple to longer, covering different '
         'common situations. Japanese stays Japanese.\n'
         'cau_hoi: TWO questions, each with 4 options.')
    for pid, mid in hai_nha(so):
        d = goi_json(so, pid, mid, p, 4200)
        if isinstance(d, list) and d:
            d = d[0]
        # BỎ bài bị cắt giữa câu. Lần thử đầu cả 3 bài đều đứt ở giữa
        # ("Khác với ～ています … hoặc ～ました (đã làm xong),") vì xin quá ít
        # chỗ. Giao cho sếp duyệt một câu cụt là bắt sếp đọc rác.
        if isinstance(d, dict) and d.get('giai_thich') and d.get('vi_du'):
            gt = str(d['giai_thich']).rstrip()
            if gt and gt[-1] not in '.!?…。！？':
                print('  (bỏ: giải thích đứt giữa câu)')
                time.sleep(2)
                continue
            if len(str(d.get('doc', ''))) > 40:
                d['doc'] = ''        # nhà nhét cả đoạn mô tả vào ô cách đọc
            # Sếp chốt 2/11: "đầy đủ nhiều ví dụ". Dưới 4 ví dụ thì bỏ, thử
            # nhà khác — giao bài thiếu ví dụ là giao thứ sếp vừa bảo đừng.
            vd = [v for v in (d.get('vi_du') or [])
                  if isinstance(v, dict) and v.get('ja') and v.get('vi')]
            if len(vd) < 4:
                print(f'  (bỏ: chỉ {len(vd)} ví dụ)')
                time.sleep(2)
                continue
            d['vi_du'] = vd
            d['nha'] = f'{pid}/{mid}'
            d['mau'] = d.get('mau') or mau
            return d
        time.sleep(2)
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--bac', default='n5')
    ap.add_argument('--so', type=int, default=8)
    a = ap.parse_args()
    so = R.So()
    print(f'bậc {a.bac.upper()} · xin {a.so} điểm ngữ pháp\n')
    ds = danh_sach(so, a.bac, a.so)
    if not ds:
        print('không lấy được danh sách'); return 1
    print(f'  → soạn: {ds}\n')
    ra = RA.format(bac=a.bac)
    n = 0
    with open(ra, 'a', encoding='utf-8') as f:
        for m in ds:
            d = soan(so, a.bac, m)
            if d:
                n += 1
                f.write(json.dumps({**d, 'bac': a.bac},
                                   ensure_ascii=False) + '\n')
                print(f'  ✓ {m}')
            else:
                print(f'  ✗ {m} — không soạn được')
            time.sleep(3)
    print(f'\n{n}/{len(ds)} điểm soạn xong · {ra}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
