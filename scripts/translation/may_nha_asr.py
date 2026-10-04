#!/usr/bin/env python3
"""Bóc tiếng Nhật ở MÁY NHÀ bằng whisper.cpp — ¥0, không dịch vụ trả tiền.

Tách khỏi worker để phần THUẦN (dựng json3, kiểm kết quả) test được mà không
cần mạng, không cần model, không cần YouTube.
"""
from __future__ import annotations

import re

# Ngưỡng tin cậy ngôn ngữ. Dưới ngưỡng thì KHÔNG kết luận "không phải tiếng
# Nhật" — chỉ nói là chưa chắc, để người quyết. Kết án nhầm là vứt nguyên liệu.
NGUONG_TIN = 0.60

_DET = re.compile(r'auto-detected language:\s*([a-z]{2,3})\s*\(p\s*=\s*([0-9.]+)\)')


def doc_ngon_ngu(stderr: str) -> tuple[str | None, float]:
    """Bóc `(mã tiếng, độ tin)` từ nhật ký whisper. (None, 0) nếu không có."""
    m = _DET.search(stderr or '')
    if not m:
        return None, 0.0
    return m.group(1), float(m.group(2))


def sang_json3(doan: list[dict]) -> dict:
    """Đổi `transcription` của whisper sang json3 — ĐÚNG dạng máy chủ đã nhận
    từ YouTube, để dùng lại nguyên đường ngắt câu / Stable-ID / vân nguồn.

    Không tự ngắt câu ở đây: máy chủ ngắt theo nhịp đọc, và hai chỗ cùng ngắt
    thì Stable-ID hai bên lệch nhau.
    """
    ev = []
    for d in doan:
        t = (d.get('text') or '').strip()
        if not t:
            continue
        o = d.get('offsets') or {}
        b, k = int(o.get('from', 0)), int(o.get('to', 0))
        ev.append({'tStartMs': b, 'dDurationMs': max(1, k - b),
                   'segs': [{'utf8': t}]})
    return {'events': ev}


def kiem_ket_qua(doan: list[dict], tieng: str | None, tin: float,
                 giay_audio: float) -> tuple[bool, str]:
    """Cổng chất lượng sau ASR. Trả `(đạt, lý do)`.

    Sếp yêu cầu (§6): kiểm ngôn ngữ, bằng chứng tiếng Nhật, transcript không
    rỗng, thời lượng hợp lý, không cắt cụt bất thường.
    """
    if not doan:
        return False, 'ASR không ra chữ nào'
    if tieng is None:
        return False, 'không đọc được ngôn ngữ whisper nhận ra'
    if tieng != 'ja':
        return False, (f'NON_JAPANESE_SOURCE: whisper nhận ra tiếng '
                       f'"{tieng}" (p={tin:.2f}), không phải tiếng Nhật')
    if tin < NGUONG_TIN:
        return False, (f'độ tin ngôn ngữ chỉ {tin:.2f} < {NGUONG_TIN} — '
                       f'chưa đủ chắc để nhận là tiếng Nhật')

    chu = ''.join((d.get('text') or '') for d in doan)
    if not re.search(r'[぀-ゟ゠-ヿ一-鿿]', chu):
        return False, 'không có ký tự tiếng Nhật nào trong bản bóc'

    cuoi = max((int((d.get('offsets') or {}).get('to', 0)) for d in doan),
               default=0) / 1000.0
    # Cắt cụt: bản bóc dừng sớm hơn nhiều so với độ dài âm thanh. 15% là chỗ
    # phân biệt được "video kết thúc bằng nhạc nền" với "ASR chết giữa chừng".
    if giay_audio > 60 and cuoi < giay_audio * 0.85:
        return False, (f'nghi cắt cụt: bản bóc dừng ở {cuoi:.0f}s trong khi '
                       f'âm thanh dài {giay_audio:.0f}s')
    return True, f'{len(doan)} đoạn · tiếng ja p={tin:.2f} · phủ {cuoi:.0f}s'
