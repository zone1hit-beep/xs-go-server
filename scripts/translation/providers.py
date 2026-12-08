#!/usr/bin/env python3
"""Tầng gọi NHÀ CUNG CẤP — một cửa chung cho mọi endpoint miễn phí.

Vì sao phải chung: luồng nghiệp vụ (gộp lô, kiểm, nộp) KHÔNG được biết mình
đang nói chuyện với Groq hay Cloudflare. Groq-hoá luồng nghiệp vụ là cách chắc
chắn nhất để mai không cắm thêm được ai.

Mỗi adapter chịu trách nhiệm đúng ba việc:
  • dựng request theo phương ngữ của nhà đó
  • bóc text + số token + header hạn mức ra dạng chung
  • **chứng minh mình đang ở bậc MIỄN PHÍ** — không chứng minh được thì tắt

Điều cuối là luật cứng của sếp (§3, §21): không chắc còn free thì DISABLE, chứ
không đoán. Ở đây "chứng minh" nghĩa là có bằng chứng lấy từ chính API (loại
khoá, hạn mức trả về, hậu tố `:free`), không phải niềm tin của tôi về bảng giá.
"""
from __future__ import annotations

import json
import signal
import os
import re
import time
import urllib.error
import urllib.request

UA = 'xsgo-translate-worker/1.0'

# Dấu hiệu SẮP MẤT TIỀN, tìm trong KÊNH LỖI của API.
#
# Đo được 30/8: bản đầu quét cả thân trả lời THÀNH CÔNG, và lập tức tắt nhầm
# Groq — vì bộ mẫu có nhóm câu về tiền, nên bản dịch model sinh ra chứa chữ
# "billing". Nội dung model viết ra KHÔNG BAO GIỜ là bằng chứng về hoá đơn của
# ta. Dấu hiệu billing chỉ đến từ kênh lỗi của API, không đến từ văn bản dịch.
DAU_HIEU_TRA_TIEN = (
    'payment required', 'insufficient balance', 'insufficient_quota',
    'insufficient credit', 'add credit', 'top up', 'upgrade your plan',
    'subscription required', 'billing', 'no credit',
)


class KetQua(dict):
    """Kết quả một lượt gọi, dạng chung cho mọi nhà."""


class _TreoQuaLau(Exception):
    """Lượt gọi vượt quá cả đồng hồ báo thức — socket đã kẹt cứng."""


def _bao_thuc(giay: int):
    """Chuông cứng, cắt lượt gọi kể cả khi timeout của socket không nổ.

    Vì sao cần dù `urlopen` ĐÃ có `timeout=180`: timeout đó đặt ở tầng socket,
    và khi máy Mac ngủ rồi thức, socket có thể kẹt ở trạng thái mà `recv` treo
    vĩnh viễn — đồng hồ không chạy tiếp.
    
    Đo 17/9: worker treo 19 GIỜ 6 PHÚT trong `_ssl__SSLSocket_read` trên một
    kết nối tới Gemini. `launchctl` thấy tiến trình còn sống nên `KeepAlive`
    không cứu; log im vì `tail` chỉ xả khi tiến trình thoát. Chết câm suốt một
    ngày, không ai biết — ngay trước đó log đã có DNS hỏng và
    `SSL: UNEXPECTED_EOF`, đúng dấu hiệu ngủ/thức.

    `SIGALRM` do nhân hệ điều hành bắn, không phụ thuộc trạng thái socket. Chỉ
    dùng được ở luồng chính — đúng nơi vòng gọi này chạy.
    """
    def no(signum, frame):                                     # noqa: ARG001
        raise _TreoQuaLau(f'lượt gọi vượt {giay}s — socket kẹt')
    try:
        cu = signal.signal(signal.SIGALRM, no)
        signal.alarm(giay)
        return cu
    except (ValueError, AttributeError):
        # Không ở luồng chính, hoặc nền không có SIGALRM ⇒ chạy như cũ.
        return None


def _tat_bao_thuc(cu) -> None:
    try:
        signal.alarm(0)
        if cu is not None:
            signal.signal(signal.SIGALRM, cu)
    except (ValueError, AttributeError):
        pass


def _http(url: str, *, headers: dict, body: dict | None = None,
          method: str = 'POST', timeout: int = 180) -> KetQua:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={'user-agent': UA, **headers})
    t0 = time.time()
    # Rộng hơn timeout socket một nhịp: để socket tự hết giờ trước nếu nó còn
    # hoạt động, chuông chỉ nổ khi chính socket đã hỏng.
    cu_alarm = _bao_thuc(timeout + 30)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return KetQua(http=r.status, headers=dict(r.headers),
                          body=raw.decode('utf-8', 'replace'),
                          latency_ms=int((time.time() - t0) * 1000))
    except urllib.error.HTTPError as e:
        raw = e.read().decode('utf-8', 'replace')
        # Kèm THÂN trả lời vào câu lỗi: "HTTP 400" một mình không nói được
        # điều gì, và lúc gỡ lỗi thì phải gọi lại mới biết — tốn hạn mức.
        return KetQua(http=e.code, headers=dict(e.headers or {}), body=raw,
                      latency_ms=int((time.time() - t0) * 1000),
                      loi=f'HTTP {e.code}: {raw[:200]}', het_quota=e.code == 429)
    except _TreoQuaLau as e:
        # Ghi RÕ là treo, đừng lẫn vào lỗi mạng thường. Hai thứ này khác nhau:
        # lỗi mạng thì thử lại được, còn socket kẹt thì phải bỏ hẳn lượt đó.
        return KetQua(http=0, headers={}, body='', loi=f'TREO: {e}',
                      latency_ms=int((time.time() - t0) * 1000))
    except Exception as e:
        return KetQua(http=0, headers={}, body='', loi=str(e)[:150],
                      latency_ms=int((time.time() - t0) * 1000))
    finally:
        _tat_bao_thuc(cu_alarm)


def co_mui_tra_tien(kq: KetQua) -> str | None:
    """Lý do nếu lượt gọi này có mùi sắp tính tiền — chỉ xét KÊNH LỖI.

    Lượt 2xx thành công thì thân trả lời là **văn bản do model viết**, không
    phải thông báo của nhà cung cấp. Quét chữ ở đó là tự bắn vào chân: một
    video nói về hoá đơn sẽ làm ta tắt nhà cung cấp đang chạy tốt.
    """
    ma = kq.get('http') or 0
    if ma == 402:
        return 'HTTP 402 Payment Required'
    if 200 <= ma < 300:
        return None
    # 429 là HẾT HẠN MỨC, không bao giờ là hoá đơn. Thân 429 hay kèm quảng cáo
    # nâng gói ("Add 10 credits to unlock…") — đọc câu đó thành "sắp bị tính
    # tiền" là tự tắt nhà cung cấp miễn phí đang chạy đúng.
    if ma == 429:
        return None
    than = (kq.get('body') or '').lower()
    for d in DAU_HIEU_TRA_TIEN:
        if d in than:
            return f'lỗi HTTP {ma} nhắc "{d}"'
    return None


def doc_thoi_gian(v: str) -> float | None:
    """Đọc kiểu thời gian Groq trả về: `105ms`, `7.66s`, `5h42m43.2s`, `2m30s`.

    Trả số GIÂY. Không đọc được thì None.
    """
    if not v:
        return None
    v = v.strip()
    try:                       # `retry-after` thuần số giây
        return float(v)
    except ValueError:
        pass
    tong, thay = 0.0, False
    for so, don_vi in re.findall(r'([0-9]*\.?[0-9]+)\s*(ms|s|m|h|d)', v):
        n = float(so)
        tong += n * {'ms': 0.001, 's': 1, 'm': 60, 'h': 3600, 'd': 86400}[don_vi]
        thay = True
    return tong if thay else None


def nghi_bao_lau(kq: KetQua, mac_dinh: float = 60.0) -> float:
    """429 thì nghỉ bao lâu — HỎI nhà cung cấp, đừng tự đoán.

    Lỗi 30/8: mọi 429 đều bị cho nghỉ 3600 giây. Nhưng 429 vì token/PHÚT hồi
    sau vài giây, còn 429 vì hết lượt/NGÀY mới cần nghỉ lâu. Cho nghỉ một tiếng
    sau mỗi lần chạm trần phút nghĩa là mỗi giờ chỉ dịch được đúng một mẻ.

    Đo được: sau lô 1 (100 ô), Groq trả 429 token/phút; bản cũ cho nghỉ 3600s
    trong khi `x-ratelimit-reset-tokens` nói `105ms`.
    """
    h = {k.lower(): str(v) for k, v in (kq.get('headers') or {}).items()}
    if (t := doc_thoi_gian(h.get('retry-after', ''))) is not None:
        return max(1.0, t)
    # Hết lượt NGÀY thì phải chờ tới lúc reset lượt; hết token/phút thì chỉ chờ
    # cửa sổ phút trôi qua. Phân biệt bằng số lượt còn lại.
    con_luot = h.get('x-ratelimit-remaining-requests')
    het_ngay = con_luot is not None and con_luot.strip() in ('0', '0.0')
    khoa = 'x-ratelimit-reset-requests' if het_ngay else 'x-ratelimit-reset-tokens'
    if (t := doc_thoi_gian(h.get(khoa, ''))) is not None:
        return max(1.0, t)
    return mac_dinh


def _khoa(ten: str) -> str:
    v = os.environ.get(ten, '')
    if not v:
        raise LookupError(f'thiếu {ten}')
    return v


# ---------------------------------------------------------------- adapters
#
# Mỗi adapter là một dict:
#   goi(model, prompt, max_tokens) -> KetQua đã chuẩn hoá
#   kiem_free() -> (bool, "bằng chứng")

def _openai_chat(url_fn, khoa_ten, *, header_fn=None, extra_body=None):
    """Khuôn cho mọi nhà nói phương ngữ OpenAI /chat/completions.

    Phần lớn nhà miễn phí đều nói phương ngữ này — viết một lần, cắm nhiều nhà,
    và mỗi nhà chỉ khai phần KHÁC của mình.
    """
    def goi(model: str, prompt: str, max_tokens: int) -> KetQua:
        k = _khoa(khoa_ten)
        h = header_fn(k) if header_fn else {'authorization': f'Bearer {k}'}
        kq = _http(url_fn(model), headers={'content-type': 'application/json', **h},
                   body={'model': model,
                         'messages': [{'role': 'user', 'content': prompt}],
                         'temperature': 0, 'max_tokens': max_tokens,
                         **(extra_body or {})})
        return _boc_openai(kq)
    return goi


def _boc_openai(kq: KetQua) -> KetQua:
    if kq.get('loi'):
        return kq
    try:
        d = json.loads(kq['body'])
    except Exception:
        kq['loi'] = 'thân trả lời không phải JSON'
        return kq
    try:
        kq['text'] = (d['choices'][0]['message']['content'] or '').strip()
        kq['finish'] = d['choices'][0].get('finish_reason')
    except Exception:
        kq['loi'] = 'thiếu choices[0].message.content'
        return kq
    u = d.get('usage') or {}
    kq['in_tok'] = u.get('prompt_tokens', 0)
    kq['out_tok'] = u.get('completion_tokens', 0)
    kq['quota'] = {k: v for k, v in kq['headers'].items()
                   if k.lower().startswith(('x-ratelimit', 'ratelimit'))}
    return kq


def _goi_gemini(model: str, prompt: str, max_tokens: int) -> KetQua:
    k = _khoa('GEMINI_API_KEY')
    url = (f'https://generativelanguage.googleapis.com/v1beta/models/'
           f'{model}:generateContent')
    kq = _http(url, headers={'content-type': 'application/json',
                             'x-goog-api-key': k},
               body={'contents': [{'parts': [{'text': prompt}]}],
                     'generationConfig': {'temperature': 0,
                                          'maxOutputTokens': max_tokens}})
    if kq.get('loi'):
        return kq
    try:
        d = json.loads(kq['body'])
        kq['text'] = ''.join(
            p.get('text', '') for p in d['candidates'][0]['content']['parts']).strip()
        u = d.get('usageMetadata') or {}
        kq['in_tok'] = u.get('promptTokenCount', 0)
        kq['out_tok'] = u.get('candidatesTokenCount', 0)
    except Exception:
        kq['loi'] = 'thân trả lời Gemini không đọc được'
    return kq


def _goi_cohere(model: str, prompt: str, max_tokens: int) -> KetQua:
    k = _khoa('COHERE_API_KEY')
    kq = _http('https://api.cohere.com/v2/chat',
               headers={'content-type': 'application/json',
                        'authorization': f'Bearer {k}'},
               body={'model': model,
                     'messages': [{'role': 'user', 'content': prompt}],
                     'temperature': 0, 'max_tokens': max_tokens})
    if kq.get('loi'):
        return kq
    try:
        d = json.loads(kq['body'])
        kq['text'] = ''.join(c.get('text', '')
                             for c in d['message']['content']).strip()
        u = (d.get('usage') or {}).get('tokens') or {}
        kq['in_tok'] = int(u.get('input_tokens') or 0)
        kq['out_tok'] = int(u.get('output_tokens') or 0)
    except Exception:
        kq['loi'] = 'thân trả lời Cohere không đọc được'
    return kq


def _goi_cloudflare(model: str, prompt: str, max_tokens: int) -> KetQua:
    acc = _khoa('CLOUDFLARE_ACCOUNT_ID')
    kq = _http(f'https://api.cloudflare.com/client/v4/accounts/{acc}/ai/run/{model}',
               headers={'content-type': 'application/json',
                        'authorization': f'Bearer {_khoa("CLOUDFLARE_API_TOKEN")}'},
               body={'messages': [{'role': 'user', 'content': prompt}],
                     'temperature': 0, 'max_tokens': max_tokens})
    if kq.get('loi'):
        return kq
    try:
        d = json.loads(kq['body'])
        r = d['result']
        # `result.response` KHÔNG phải lúc nào cũng là chuỗi.
        #
        # Đo được 30/8 khi canary bảy nhà: khi model trả về JSON hợp lệ,
        # Cloudflare **tự parse hộ** và `response` thành list/dict Python. Bản
        # cũ làm `(… or '').strip()` nên ném ngay ở đó, và cả hai model
        # Cloudflare bị chấm REJECTED — trong khi bản dịch nằm sẵn trong thân
        # trả lời và HOÀN TOÀN đúng. Một model tốt bị loại vì cái vỏ.
        #
        # Ba dạng đã thấy thật, theo thứ tự ưu tiên: chuỗi · JSON đã parse ·
        # dạng OpenAI-compatible mà Cloudflare cũng trả kèm.
        raw = r.get('response')
        if isinstance(raw, str):
            kq['text'] = raw.strip()
        elif raw is not None:
            kq['text'] = json.dumps(raw, ensure_ascii=False)
        else:
            kq['text'] = (r['choices'][0]['message']['content'] or '').strip()
        u = (r.get('usage') or {})
        kq['in_tok'] = u.get('prompt_tokens', 0)
        kq['out_tok'] = u.get('completion_tokens', 0)
    except Exception:
        kq['loi'] = 'thân trả lời Cloudflare không đọc được'
    return kq


GOI = {
    'groq': _openai_chat(
        lambda m: 'https://api.groq.com/openai/v1/chat/completions', 'GROQ_API_KEY',
        extra_body={'response_format': {'type': 'json_object'}}),
    'cerebras': _openai_chat(
        lambda m: 'https://api.cerebras.ai/v1/chat/completions', 'CEREBRAS_API_KEY'),
    'sambanova': _openai_chat(
        lambda m: 'https://api.sambanova.ai/v1/chat/completions', 'SAMBANOVA_API_KEY'),
    'nvidia': _openai_chat(
        lambda m: 'https://integrate.api.nvidia.com/v1/chat/completions',
        'NVIDIA_API_KEY'),
    'mistral': _openai_chat(
        lambda m: 'https://api.mistral.ai/v1/chat/completions', 'MISTRAL_API_KEY'),
    'openrouter': _openai_chat(
        lambda m: 'https://openrouter.ai/api/v1/chat/completions',
        'OPENROUTER_API_KEY'),
    'deepseek': _openai_chat(
        lambda m: 'https://api.deepseek.com/chat/completions', 'DEEPSEEK_API_KEY'),
    'gemini': _goi_gemini,
    'cohere': _goi_cohere,
    'cloudflare': _goi_cloudflare,
}


# "max_tokens của anh quá lớn" — trần ĐẦU RA của model, không phải lỗi prompt.
#
# Cohere command-r chặn ở 4096 và trả HTTP 400. Bản cũ đọc 400 thành
# SCHEMA_FAILURE ⇒ model bị chấm trượt vì một tham số của NGƯỜI ĐO. Trần token
# là thuộc tính của model, và ta biết được nó từ chính câu lỗi — nên hạ xuống
# rồi thử lại đúng một lần, thay vì kết án.
_TRAN_TOKEN = re.compile(r'less than or equal to (\d+)', re.I)


def _xin_ha_tran(kq: KetQua) -> int | None:
    if (kq.get('http') or 0) != 400:
        return None
    than = (kq.get('body') or '')
    if 'token' not in than.lower():
        return None
    m = _TRAN_TOKEN.search(than)
    if m:
        return int(m.group(1))
    return 4096 if 'max' in than.lower() else None


def goi(provider_id: str, model_id: str, prompt: str, max_tokens: int) -> KetQua:
    f = GOI.get(provider_id)
    if f is None:
        return KetQua(loi=f'chưa có adapter cho {provider_id}', http=0)
    try:
        kq = f(model_id, prompt, max_tokens)
        tran = _xin_ha_tran(kq)
        if tran and tran < max_tokens:
            kq = f(model_id, prompt, tran)
            kq['tran_token_da_ha'] = tran
    except LookupError as e:
        return KetQua(loi=str(e), http=0, thieu_khoa=True)
    mui = co_mui_tra_tien(kq)
    if mui:
        kq['mui_tra_tien'] = mui
    return kq


def co_khoa(provider_id: str) -> bool:
    """Có đủ khoá để gọi nhà này không — chỉ trả đúng/sai, không đụng giá trị."""
    can = {'cloudflare': ['CLOUDFLARE_ACCOUNT_ID', 'CLOUDFLARE_API_TOKEN']}.get(
        provider_id, [f'{provider_id.upper()}_API_KEY'])
    return all(os.environ.get(x) for x in can)
