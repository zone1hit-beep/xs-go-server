#!/usr/bin/env python3
"""Dò từng nhà cung cấp: cắm được không, và có THẬT sự đang ở bậc miễn phí không.

Luật §3 của sếp: không chắc còn free thì TẮT, chứ không đoán. Nên chỗ này cố ý
không hỏi "bảng giá nhà này thế nào" (tôi trả lời được nhưng câu trả lời có thể
sai và sẽ mất tiền). Nó hỏi một câu hẹp hơn, kiểm được:

    Tài khoản NÀY có đang ở diện tính tiền không?

Tài khoản chưa gắn phương thức thanh toán thì không thể bị trừ tiền — hết hạn
mức là bị từ chối (429/402), không phải bị tính. Nên bằng chứng cần tìm là dấu
vết billing/credit lấy TỪ API, không phải kiến thức chung.

Nhà nào không có đường nào để hỏi ⇒ ghi rõ là KHÔNG KIỂM ĐƯỢC và để sếp quyết,
chứ không tự bật.

    python3 probe.py            # dò, ghi vào sổ
    python3 probe.py --show     # chỉ in sổ hiện có
"""
from __future__ import annotations

import argparse
import json
import sys

import providers as P
import registry as R

# Model ứng viên cho mỗi nhà. Cố ý ÍT: mục tiêu là cắm được đường ống, còn
# chọn model nào tốt là việc của canary.
UNG_VIEN = {
    'groq':       ['qwen/qwen3.8-27b', 'llama-3.3-70b-versatile'],
    'cerebras':   ['llama-3.3-70b', 'qwen-3-32b'],
    'sambanova':  ['Meta-Llama-3.3-70B-Instruct', 'Qwen3-32B'],
    'nvidia':     ['meta/llama-3.3-70b-instruct', 'qwen/qwen3-next-80b-a3b-instruct'],
    'mistral':    ['mistral-small-latest', 'open-mistral-nemo'],
    'openrouter': [],   # điền từ /models, CHỈ lấy con có hậu tố ':free'
    'gemini':     ['gemini-3.6-flash', 'gemini-2.0-flash'],
    'cohere':     ['command-r-08-2024', 'command-a-03-2025'],
    'cloudflare': ['@cf/meta/llama-3.3-70b-instruct-fp8-fast',
                   '@cf/qwen/qwen2.5-coder-32b-instruct'],
    'deepseek':   ['deepseek-chat'],
}

THU = 'Translate to Vietnamese. Output only the translation.\n今日は晴れです。'


def _json(kq) -> dict | list | None:
    try:
        return json.loads(kq.get('body') or '')
    except Exception:
        return None


def bang_chung_free(p: str) -> tuple[bool, str]:
    """(có bằng chứng miễn phí?, mô tả bằng chứng)"""
    if p == 'groq':
        # Sếp đã chốt ở §4: Groq/qwen3.8-27b là CERTIFIED_FREE. Không dò lại.
        return True, 'sếp chốt §4 (đã chứng nhận, đang dùng)'

    if p == 'deepseek':
        return False, 'DeepSeek là dịch vụ trả tiền — §1 bảo TẮT'

    if p == 'openrouter':
        kq = P._http('https://openrouter.ai/api/v1/key', method='GET',
                     headers={'authorization': f'Bearer {P._khoa("OPENROUTER_API_KEY")}'})
        d = (_json(kq) or {}).get('data') or {}
        # `is_free_tier` là câu trả lời trực tiếp của chính OpenRouter.
        if d.get('is_free_tier') is True:
            return True, f'/api/v1/key báo is_free_tier=true, đã tiêu ${d.get("usage", 0)}'
        if d.get('is_free_tier') is False:
            return False, 'tài khoản KHÔNG ở bậc free — có thể bị tính tiền'
        return False, f'/api/v1/key không trả lời được (HTTP {kq.get("http")})'

    if p == 'cohere':
        kq = P._http('https://api.cohere.com/v1/check-api-key', method='POST',
                     headers={'content-type': 'application/json',
                              'authorization': f'Bearer {P._khoa("COHERE_API_KEY")}'},
                     body={})
        d = _json(kq) or {}
        # Đo được 30/8: check-api-key CHỈ trả {valid, owner_id, organization_id}
        # — không có trường nào nói khoá là trial hay production. Nên câu trả
        # lời trung thực là "không kiểm được", KHÔNG phải "khoá trả tiền".
        # Phân biệt hai câu đó rất quan trọng: một câu làm mất nhà cung cấp
        # tốt, câu kia làm mất tiền.
        if d.get('valid'):
            return False, ('khoá hợp lệ nhưng Cohere không cho biết trial hay '
                           'production — không kiểm được, chờ sếp xác nhận')
        return False, f'check-api-key không xác nhận được (HTTP {kq.get("http")})'

    if p == 'cloudflare':
        acc = P._khoa('CLOUDFLARE_ACCOUNT_ID')
        kq = P._http(f'https://api.cloudflare.com/client/v4/accounts/{acc}/subscriptions',
                     method='GET',
                     headers={'authorization': f'Bearer {P._khoa("CLOUDFLARE_API_TOKEN")}'})
        d = _json(kq) or {}
        if kq.get('http') == 200 and d.get('success'):
            tra_phi = [s for s in (d.get('result') or [])
                       if (s.get('price') or 0) > 0]
            if not tra_phi:
                return True, 'tài khoản không có gói trả phí nào (Workers AI free allocation)'
            return False, f'tài khoản có {len(tra_phi)} gói trả phí — có thể bị tính'
        # Đo được 30/8: token hợp lệ (user/tokens/verify → 200) nhưng
        # /subscriptions trả 403. Đó là THIẾU QUYỀN của token, không phải bằng
        # chứng tài khoản trả phí. Vẫn không bật — nhưng lý do phải ghi đúng.
        return False, (f'token thiếu quyền đọc subscriptions (HTTP {kq.get("http")}) '
                       '— không kiểm được, chờ sếp xác nhận')

    if p == 'mistral':
        # Mistral không có endpoint hỏi "tôi có đang trả tiền không". Bậc free
        # phải TỰ opt-in và bậc trả tiền cũng phải tự bật — nhưng ta không kiểm
        # được, nên theo §3: không tự bật.
        return False, 'không có đường hỏi trạng thái billing — §3 bảo tắt, chờ sếp xác nhận'

    if p in ('cerebras', 'sambanova', 'nvidia', 'gemini'):
        return False, 'không có đường hỏi trạng thái billing — §3 bảo tắt, chờ sếp xác nhận'

    return False, 'chưa biết cách kiểm'


def liet_ke_model(p: str) -> list[str]:
    """Với OpenRouter thì lọc đúng con `:free`; nhà khác dùng danh sách ứng viên."""
    if p != 'openrouter':
        return UNG_VIEN.get(p, [])
    kq = P._http('https://openrouter.ai/api/v1/models', method='GET', headers={})
    d = _json(kq) or {}
    ra = []
    for m in (d.get('data') or []):
        mid = m.get('id', '')
        gia = m.get('pricing') or {}
        # Hai điều kiện, không phải một: tên có ':free' VÀ bảng giá bằng 0.
        # Chỉ tin cái tên là có ngày OpenRouter đổi quy ước rồi ta trả tiền.
        if mid.endswith(':free') and \
                all(float(gia.get(k, 0) or 0) == 0 for k in ('prompt', 'completion')):
            ra.append(mid)
    return sorted(ra)[:40]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--show', action='store_true')
    a = ap.parse_args()
    so = R.So()
    if a.show:
        for k, r in sorted(so.ban_ghi.items()):
            print(f"  {k:56} {r['certification_status']:22} "
                  f"enabled={r['enabled']} {r['free_evidence'] or ''}")
        return 0

    print(f"  {'NHÀ':12} {'KHOÁ':5} {'BẰNG CHỨNG MIỄN PHÍ':6} MÔ TẢ")
    for p in sorted(P.GOI):
        if not P.co_khoa(p):
            print(f'  {p:12} {"✗":5} {"—":6} thiếu khoá')
            continue
        try:
            free, vi_sao = bang_chung_free(p)
        except Exception as e:
            free, vi_sao = False, f'lỗi khi dò: {str(e)[:80]}'
        print(f'  {p:12} {"✓":5} {"✓" if free else "✗":6} {vi_sao}')

        models = liet_ke_model(p) if free else UNG_VIEN.get(p, [])
        for m in models:
            so.them(p, m)
            if free:
                so.dat(p, m, f'dò: {vi_sao}', free_evidence=vi_sao,
                       health='UNKNOWN')
            else:
                so.tat(p, m, vi_sao)
        if free and models:
            print(f'  {"":12} {"":5} {"":6} → ghi {len(models)} model vào sổ')
    so.luu()
    print(f'\n  sổ: {R.DUONG_SO} ({len(so.ban_ghi)} bản ghi)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
