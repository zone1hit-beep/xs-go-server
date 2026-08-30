#!/usr/bin/env python3
"""KHÁM PHÁ CATALOG — hỏi CHÍNH nhà cung cấp xem hôm nay họ còn model nào.

Canary v1 sai ở đúng một chỗ có thể sửa bằng công cụ: nó lấy model_id từ SỔ,
mà sổ là ảnh chụp của một ngày nào đó. NVIDIA trả 410 Gone, gemini-2.0-flash
trả 404 "no longer available" — cả hai đều là sổ cũ, không phải model kém.

File này KHÔNG dịch câu nào và KHÔNG ghi vào sổ nào. Nó chỉ GET danh mục và in
ra, để bước sau chọn ứng viên từ danh sách ĐANG SỐNG.

Không in khoá. Không tạo khoá. Không bật billing.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

UA = 'xsgo-canary-v2/1.0'


def get(url: str, headers: dict | None = None, timeout: int = 60) -> dict:
    req = urllib.request.Request(url, method='GET',
                                 headers={'user-agent': UA, **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return {'http': r.status, 'headers': dict(r.headers),
                    'body': r.read().decode('utf-8', 'replace')}
    except urllib.error.HTTPError as e:
        return {'http': e.code, 'headers': dict(e.headers or {}),
                'body': e.read().decode('utf-8', 'replace')}
    except Exception as e:                                    # noqa: BLE001
        return {'http': 0, 'headers': {}, 'body': '', 'loi': str(e)[:200]}


def khoa(ten: str) -> str | None:
    return os.environ.get(ten) or None


def van_tay(v: str | None) -> str:
    """Vân tay khoá để so sánh giữa các lần chạy — KHÔNG lộ giá trị."""
    if not v:
        return 'THIEU'
    import hashlib
    return f'len={len(v)} sha256[:8]={hashlib.sha256(v.encode()).hexdigest()[:8]}'


# ---------------------------------------------------------------- từng nhà

def cerebras() -> dict:
    """Chẩn đoán 401 của v1: khoá hỏng, hay ta gọi sai chỗ?

    Ba phép thử tách ba giả thuyết:
      A. base URL / đường dẫn sai  → thử cả /v1/models và gốc khác
      B. kiểu header sai            → thử Bearer và x-api-key
      C. khoá thật sự hỏng          → cả hai đều 401 với cùng thông điệp
    """
    k = khoa('CEREBRAS_API_KEY')
    ra = {'van_tay_khoa': van_tay(k), 'phep_thu': []}
    if not k:
        ra['ket_luan'] = 'THIEU_KHOA'
        return ra
    for ten, url, h in (
        ('models · Bearer', 'https://api.cerebras.ai/v1/models',
         {'authorization': f'Bearer {k}'}),
        ('models · x-api-key', 'https://api.cerebras.ai/v1/models',
         {'x-api-key': k}),
        ('models · không auth', 'https://api.cerebras.ai/v1/models', {}),
    ):
        r = get(url, h)
        ra['phep_thu'].append({'ten': ten, 'http': r['http'],
                               'than': r['body'][:400],
                               'loi': r.get('loi'),
                               'www_auth': r['headers'].get('WWW-Authenticate')})
    return ra


def nvidia() -> dict:
    k = khoa('NVIDIA_API_KEY')
    ra = {'van_tay_khoa': van_tay(k)}
    r = get('https://integrate.api.nvidia.com/v1/models',
            {'authorization': f'Bearer {k}'} if k else {})
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    ra['so_model'] = len(d.get('data', []))
    ra['model'] = sorted(m['id'] for m in d.get('data', []))
    return ra


def gemini() -> dict:
    k = khoa('GEMINI_API_KEY')
    ra = {'van_tay_khoa': van_tay(k)}
    r = get('https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000',
            {'x-goog-api-key': k} if k else {})
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    ms = d.get('models', [])
    ra['so_model'] = len(ms)
    ra['model'] = [
        {'id': m['name'].replace('models/', ''),
         'ho_tro': m.get('supportedGenerationMethods', []),
         'in_tok': m.get('inputTokenLimit'), 'out_tok': m.get('outputTokenLimit')}
        for m in ms
        if 'generateContent' in (m.get('supportedGenerationMethods') or [])]
    return ra


def openrouter() -> dict:
    """Danh mục OpenRouter là CÔNG KHAI — lọc `:free` từ chính bảng giá của họ.

    Quan trọng: `pricing.prompt == "0"` là bằng chứng lấy từ API, không phải
    niềm tin của tôi về gói cước.
    """
    ra = {'van_tay_khoa': van_tay(khoa('OPENROUTER_API_KEY'))}
    r = get('https://openrouter.ai/api/v1/models')
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    free = []
    for m in d.get('data', []):
        p = m.get('pricing') or {}
        gia_vao, gia_ra = str(p.get('prompt', '')), str(p.get('completion', ''))
        try:
            mien_phi = float(gia_vao) == 0 and float(gia_ra) == 0
        except ValueError:
            mien_phi = False
        if mien_phi or m['id'].endswith(':free'):
            free.append({'id': m['id'], 'ten': m.get('name'),
                         'ctx': m.get('context_length'),
                         'gia_vao': gia_vao, 'gia_ra': gia_ra,
                         'max_ra': (m.get('top_provider') or {}).get(
                             'max_completion_tokens')})
    ra['tong_model'] = len(d.get('data', []))
    ra['so_free'] = len(free)
    ra['free'] = sorted(free, key=lambda x: x['id'])
    # Hạn mức của CHÍNH khoá này — nhà tự khai, không phải tôi đoán.
    k = khoa('OPENROUTER_API_KEY')
    if k:
        rk = get('https://openrouter.ai/api/v1/key', {'authorization': f'Bearer {k}'})
        ra['khoa_http'] = rk['http']
        ra['khoa_info'] = rk['body'][:600]
    return ra


def mistral() -> dict:
    k = khoa('MISTRAL_API_KEY')
    ra = {'van_tay_khoa': van_tay(k)}
    r = get('https://api.mistral.ai/v1/models',
            {'authorization': f'Bearer {k}'} if k else {})
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    ra['so_model'] = len(d.get('data', []))
    ra['model'] = sorted(m['id'] for m in d.get('data', []))
    return ra


def cohere() -> dict:
    k = khoa('COHERE_API_KEY')
    ra = {'van_tay_khoa': van_tay(k)}
    r = get('https://api.cohere.com/v1/models?page_size=200',
            {'authorization': f'Bearer {k}'} if k else {})
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    ra['model'] = sorted(m['name'] for m in d.get('models', [])
                         if 'chat' in (m.get('endpoints') or []))
    ra['so_model'] = len(ra['model'])
    return ra


def cloudflare() -> dict:
    acc, tok = khoa('CLOUDFLARE_ACCOUNT_ID'), khoa('CLOUDFLARE_API_TOKEN')
    ra = {'van_tay_khoa': van_tay(tok)}
    if not (acc and tok):
        ra['ket_luan'] = 'THIEU_KHOA'
        return ra
    r = get(f'https://api.cloudflare.com/client/v4/accounts/{acc}/ai/models/search'
            f'?task=Text%20Generation&per_page=200',
            {'authorization': f'Bearer {tok}'})
    ra['http'] = r['http']
    if r['http'] != 200:
        ra['than'] = r['body'][:400]
        return ra
    d = json.loads(r['body'])
    ms = []
    for m in d.get('result', []):
        gia = [p for p in (m.get('properties') or [])
               if 'price' in (p.get('property_id') or '').lower()]
        ms.append({'id': m['name'], 'mo_ta': (m.get('description') or '')[:110],
                   'beta': any(p.get('property_id') == 'beta' and
                               p.get('value') == 'true'
                               for p in (m.get('properties') or [])),
                   'co_gia': bool(gia)})
    ra['so_model'] = len(ms)
    ra['model'] = sorted(ms, key=lambda x: x['id'])
    return ra


def sambanova() -> dict:
    """v1 = HTTP 402. CHỈ đọc danh mục để xác nhận trạng thái, không trả tiền."""
    k = khoa('SAMBANOVA_API_KEY')
    ra = {'van_tay_khoa': van_tay(k)}
    r = get('https://api.sambanova.ai/v1/models',
            {'authorization': f'Bearer {k}'} if k else {})
    ra['http'] = r['http']
    ra['than'] = r['body'][:400]
    return ra


NHA = {'cerebras': cerebras, 'nvidia': nvidia, 'gemini': gemini,
       'openrouter': openrouter, 'mistral': mistral, 'cohere': cohere,
       'cloudflare': cloudflare, 'sambanova': sambanova}


def main() -> int:
    chon = sys.argv[1:] or list(NHA)
    ra = {}
    for ten in chon:
        if ten not in NHA:
            print(f'  bỏ qua {ten}: chưa có hàm khám phá', file=sys.stderr)
            continue
        print(f'  … {ten}', file=sys.stderr)
        try:
            ra[ten] = NHA[ten]()
        except Exception as e:                                # noqa: BLE001
            ra[ten] = {'loi': f'{type(e).__name__}: {e}'[:300]}
    print(json.dumps(ra, ensure_ascii=False, indent=1))
    return 0


if __name__ == '__main__':
    sys.exit(main())
