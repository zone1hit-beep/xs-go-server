#!/usr/bin/env python3
"""BƯỚC A — thăm dò 1 lượt/model: con nào GỌI ĐƯỢC hôm nay?

Đây là bước rẻ nhất và có giá trị nhất của cả đợt, vì nó tách hai câu mà v1
từng trộn vào nhau: *chưa đo được* và *đo rồi trượt*. Trộn hai câu đó là cách
mất nhà cung cấp tốt vì một lý do sai.

Với OpenRouter thì bước này còn là bắt buộc về hạn mức: khoá tự khai
`is_free_tier: true`, tức trần **50 lượt/NGÀY cho cả khoá**. Leo thang cỡ lô
cho 6 ứng viên là ~30 lượt — hết sạch ngân sách trước khi chấm được câu nào.
Nên: thăm dò 1 lượt/con trước, rồi dồn phần còn lại cho những con sống.

KHÔNG dịch câu thật, KHÔNG ghi sổ nào, KHÔNG bật gì.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

TAI = os.path.dirname(os.path.abspath(__file__))
GOC = os.path.dirname(os.path.dirname(TAI))
sys.path.insert(0, os.path.join(GOC, 'scripts', 'translation'))
sys.path.insert(0, TAI)

import providers as P            # noqa: E402
from ung_vien import BE, CHAN    # noqa: E402

# Một lượt gọi phải trả lời được hai câu cùng lúc, vì hạn mức đắt:
#   1. đường đi có thông không (auth / model còn sống / hạn mức)
#   2. model có chịu trả JSON không — nếu không thì mọi phép đo sau là vô ích
PROMPT = ('Translate this Japanese line into Vietnamese and Indonesian.\n'
          'Output ONLY a JSON array:\n'
          '[{"id":"t1","t":{"vi":"...","id":"..."}}]\n\n'
          't1\tはい皆さん、こんにちは。')


def phan_loai(kq: dict) -> tuple[str, str]:
    """Phân loại theo §6 — mỗi nhánh là một CÂU CHUYỆN KHÁC, không gộp."""
    ma = kq.get('http') or 0
    than = (kq.get('body') or '')[:220]
    if kq.get('thieu_khoa'):
        return 'AUTH_ERROR', 'thiếu khoá ở env local'
    if kq.get('mui_tra_tien') or ma == 402:
        return 'PAYMENT_BLOCKED', kq.get('mui_tra_tien') or f'HTTP {ma}: {than}'
    if ma == 403 and 'free plan' in than.lower():
        # 403 KHÔNG phải lúc nào cũng là khoá hỏng.
        #
        # Cloudflare trả nguyên văn "Model … is not available on the Workers
        # Free plan" — khoá hoàn toàn hợp lệ, model thì nằm sau cửa trả tiền.
        # Đọc câu đó thành AUTH_ERROR là đi sửa khoá cho một vấn đề không phải
        # của khoá, và bỏ sót câu trả lời thật: nhà này có bán, ta không mua.
        return 'PAYMENT_BLOCKED', f'HTTP {ma}: {than}'
    if ma in (401, 403):
        return 'AUTH_ERROR', f'HTTP {ma}: {than}'
    if ma in (404, 410):
        return 'MODEL_REMOVED', f'HTTP {ma}: {than}'
    if ma == 429:
        return 'INFRA_QUOTA', f'HTTP {ma}: {than}'
    if ma >= 500 or ma == 0:
        return 'INFRA_QUOTA', f'HTTP {ma}: {kq.get("loi") or than}'
    if ma == 400:
        # 400 KHÔNG phải một chuyện. Có thể là tham số của NGƯỜI ĐO (trần
        # token), có thể là model không nhận kiểu request này. Ghi nguyên văn
        # để đọc tay, đừng gộp vào "trượt".
        return 'SCHEMA_ERROR', f'HTTP {ma}: {than}'
    if kq.get('loi'):
        return 'SCHEMA_ERROR', str(kq['loi'])[:220]
    txt = kq.get('text') or ''
    if not txt.strip():
        return 'SCHEMA_ERROR', 'trả 200 nhưng thân rỗng'
    # Model DỊCH thuần dịch cả câu hướng dẫn, kể cả khuôn mẫu trong prompt.
    #
    # Đo được 30/8: `nvidia/riva-translate-4b-instruct-v2` trả lại NGUYÊN VĂN
    # `[{"id":"t1","t":{"vi":"...","id":"..."}}]` — JSON đúng khuôn, parse
    # được, và rỗng nội dung. Nếu chỉ hỏi "có phải JSON không" thì con này đi
    # thẳng vào vòng benchmark và tiêu hạn mức cho 12 lượt nói KHÔNG gì cả.
    #
    # Đây đúng dạng bẫy đã gặp với translategemma (sự cố 22/8): model dịch
    # được câu, nhưng không phân biệt được đâu là câu cần dịch và đâu là lời
    # dặn. Bắt ở đây, một lượt gọi, thay vì ở cuối.
    if '"..."' in txt or re.search(r'"(vi|id)"\s*:\s*"\.\.\."', txt):
        return 'ECHO_TEMPLATE', ('trả lại nguyên khuôn mẫu trong prompt, '
                                 'không dịch: ' + txt[:150].replace('\n', ' '))
    return 'OK', txt[:220].replace('\n', ' ')


def han_muc(kq: dict) -> dict:
    """Header hạn mức — giữ NGUYÊN VĂN tên header, vì tên mang thông tin.

    Bài học v1: `x-trial-endpoint-call-limit` của Cohere nói luôn đây là khoá
    trial. Chuẩn hoá tên header sớm là vứt đi đúng mẩu tin đó.
    """
    h = {k.lower(): str(v) for k, v in (kq.get('headers') or {}).items()}
    return {k: v for k, v in h.items()
            if k.startswith(('x-ratelimit', 'ratelimit', 'x-trial',
                             'x-endpoint', 'retry-after', 'x-request-cost',
                             'cf-ai'))}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--chi', default='', help='lọc theo nhà')
    ap.add_argument('--nghi', type=float, default=2.0)
    ap.add_argument('--ra', default=os.path.join(TAI, 'THAM_DO.json'))
    a = ap.parse_args()

    # Chốt chặn: không token production nào được nạp vào tiến trình đo.
    for x in ('XSGO_WORKER_TOKEN', 'XSGO_ADMIN_TOKEN'):
        os.environ.pop(x, None)

    be = [u for u in BE if not a.chi or u['p'] == a.chi]
    print(f'  thăm dò {len(be)} ứng viên · 1 lượt/con · KHÔNG ghi sổ\n',
          file=sys.stderr)
    ra = []
    for u in be:
        if u['p'] in CHAN:
            ra.append({**u, 'loai': 'CHAN', 'chi_tiet': CHAN[u['p']]})
            continue
        t0 = time.time()
        kq = P.goi(u['p'], u['m'], PROMPT, 400)
        loai, chi_tiet = phan_loai(kq)
        r = {**u, 'loai': loai, 'http': kq.get('http'), 'chi_tiet': chi_tiet,
             'ms': int((time.time() - t0) * 1000), 'han_muc': han_muc(kq),
             'tran_token_da_ha': kq.get('tran_token_da_ha')}
        ra.append(r)
        print(f"  {u['p']:11} {u['m']:52} {loai:16} {r['ms']:>6}ms", file=sys.stderr)
        if loai != 'OK':
            print(f"      └ {chi_tiet[:170]}", file=sys.stderr)
        time.sleep(a.nghi)

    with open(a.ra, 'w', encoding='utf-8') as f:
        json.dump({'luc': int(time.time()), 'ket_qua': ra}, f,
                  ensure_ascii=False, indent=1)
    print(f'\n  ghi: {a.ra}', file=sys.stderr)
    ok = [r for r in ra if r['loai'] == 'OK']
    print(f'  GỌI ĐƯỢC: {len(ok)}/{len(ra)}', file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())
