#!/usr/bin/env python3
"""Dịch theo LÔ — nhiều câu, nhiều locale trong một lượt gọi.

Vì sao cần: Groq free trần **1.000 lượt/ngày**, mà mỗi lượt một câu chỉ dùng
71/8.000 token mỗi phút. Nút thắt là SỐ LƯỢT, nên gộp câu là cách duy nhất để
$0 mà vẫn chạy nổi 1.000 video.

Rủi ro đi kèm — phải đo chứ không được giả định:
  • lệch ánh xạ stable_id (câu A nhận bản dịch của câu B)
  • rò ngữ cảnh giữa các câu (số/thực thể của câu trước lọt sang câu sau)
  • rò giữa các locale trong cùng một lượt
"""
from __future__ import annotations

import json
import os
import re
import time
import urllib.error
import urllib.request

UA = 'xsgo-router-lab/1.0'
URL = 'https://api.groq.com/openai/v1/chat/completions'
MODEL = 'qwen/qwen3.8-27b'

TEN = {'vi': 'Vietnamese', 'my': 'Burmese', 'ne': 'Nepali', 'id': 'Indonesian',
       'si': 'Sinhala', 'bn': 'Bengali', 'fil': 'Filipino'}


def dung_prompt(cau: list[dict], locales: list[str]) -> str:
    """Prompt ngắn, chỉ thị rõ, ví dụ đầu ra tối thiểu.

    Giữ ngắn có chủ ý: prompt dài từng làm model dịch nhầm chính câu hướng dẫn
    (xem sự cố 22/8 với TranslateGemma).
    """
    ds = '\n'.join(f'{c["stable_id"]}\t{c["jp"]}' for c in cau)
    ng = ', '.join(f'{k}={TEN[k]}' for k in locales)
    return (
        f'Translate each Japanese line into: {ng}.\n'
        'Each line is INDEPENDENT. Do not use context from other lines.\n'
        'Keep all numbers exactly. Output ONLY a JSON array, one object per line:\n'
        '[{"id":"<id>","t":{' +
        ','.join(f'"{k}":"..."' for k in locales) + '}}]\n\n' + ds)


# Trần token/phút của bậc free là 8.000, và Groq tính CẢ input lẫn max_tokens
# vào một lượt. Xin 8.000 output là bị 413 ngay. Chừa biên an toàn.
TRAN_TPM = 8000
BIEN_AN_TOAN = 0.85


def goi(cau: list[dict], locales: list[str], max_tokens: int | None = None) -> dict:
    if max_tokens is None:
        vao, ra = uoc_token(cau, locales)
        max_tokens = max(256, min(int(TRAN_TPM * BIEN_AN_TOAN) - vao, ra * 2))
    key = os.environ.get('GROQ_API_KEY', '')
    body = json.dumps({
        'model': MODEL,
        'messages': [{'role': 'user', 'content': dung_prompt(cau, locales)}],
        'temperature': 0,
        'max_tokens': max_tokens,
        'response_format': {'type': 'json_object'},
    }).encode()
    r = urllib.request.Request(URL, data=body, headers={
        'content-type': 'application/json', 'user-agent': UA,
        'authorization': f'Bearer {key}'})
    t0 = time.time()
    try:
        with urllib.request.urlopen(r, timeout=180) as x:
            hdr = dict(x.headers)
            d = json.loads(x.read())
    except urllib.error.HTTPError as e:
        return {'loi': f'HTTP {e.code}', 'het_quota': e.code == 429,
                'latency_ms': int((time.time() - t0) * 1000)}
    except Exception as e:
        return {'loi': str(e)[:120], 'latency_ms': int((time.time() - t0) * 1000)}
    ms = int((time.time() - t0) * 1000)
    txt = (d['choices'][0]['message']['content'] or '').strip()
    u = d.get('usage') or {}
    return {'text': txt, 'latency_ms': ms,
            'in_tok': u.get('prompt_tokens', 0), 'out_tok': u.get('completion_tokens', 0),
            'finish': d['choices'][0].get('finish_reason'),
            'quota': {k: v for k, v in hdr.items() if k.lower().startswith('x-ratelimit')}}


def boc_json(txt: str) -> list[dict] | None:
    """Bóc mảng JSON. KHÔNG sửa JSON mù để ép PASS — hỏng thì trả None."""
    t = txt.strip()
    t = re.sub(r'^```(?:json)?|```$', '', t, flags=re.M).strip()
    try:
        d = json.loads(t)
    except Exception:
        m = re.search(r'\[.*\]', t, re.S)
        if not m:
            return None
        try:
            d = json.loads(m.group(0))
        except Exception:
            return None
    if isinstance(d, dict):
        for k in ('items', 'results', 'translations', 'data'):
            if isinstance(d.get(k), list):
                d = d[k]
                break
        else:
            return None
    return d if isinstance(d, list) else None


def uoc_token(cau: list[dict], locales: list[str]) -> tuple[int, int]:
    """Ước token trước khi gọi, để bộ gộp tự chọn cỡ lô.

    Đo được ở lab: ~43 token vào cho một câu đơn lẻ; trong lô thì phần chỉ thị
    được chia đều nên rẻ hơn. Ước hơi dư còn hơn tràn trần token.
    """
    ky_tu = sum(len(c['jp']) for c in cau)
    vao = 120 + len(cau) * 22 + ky_tu             # chỉ thị + id + câu
    ra = int(ky_tu * 1.6 * len(locales)) + len(cau) * 12 * len(locales)
    return vao, ra
