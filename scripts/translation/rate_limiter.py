#!/usr/bin/env python3
"""Bộ điều tiết mức production cho Groq — theo NGÂN SÁCH TOKEN, không theo giây.

Ba bài học đã trả giá trong lab:
  1. Ngủ theo giây vẫn dính 429: trần thật là token/PHÚT, và một lô 25 câu ngốn
     6.469 token — hai lô trong cùng một phút là vượt.
  2. Xin `max_tokens: 8000` bị **413**: Groq tính CẢ input lẫn max_tokens vào
     một lượt.
  3. **429 là tín hiệu quota, không phải bản dịch sai.** Gộp hai thứ này thì
     router sẽ loại một provider tốt chỉ vì nó đang bận.

Trần được đọc từ header `x-ratelimit-*` của chính phản hồi, không lấy từ tài liệu.
"""
from __future__ import annotations

import threading
import time
from dataclasses import dataclass, field


@dataclass
class TranQuota:
    """Trần quan sát được. Cập nhật mỗi phản hồi."""
    rpd: int | None = 1000          # lượt/ngày   (đo 29/8: 1000)
    tpm: int | None = 8000          # token/phút  (đo 29/8: 8000)
    rpm: int | None = None          # Groq không trả header này
    con_lai_rpd: int | None = None
    reset_rpd_s: float | None = None

    def nap_tu_header(self, h: dict) -> None:
        def lay(k):
            for kk, v in h.items():
                if kk.lower() == k:
                    return v
            return None
        for ten, thuoc in (('x-ratelimit-limit-requests', 'rpd'),
                           ('x-ratelimit-limit-tokens', 'tpm')):
            v = lay(ten)
            if v and str(v).isdigit():
                setattr(self, thuoc, int(v))
        v = lay('x-ratelimit-remaining-requests')
        if v and str(v).isdigit():
            self.con_lai_rpd = int(v)


class DieuTietToken:
    """Cửa sổ trượt 60 giây cho token + đếm lượt theo ngày.

    An toàn khi nhiều luồng cùng dùng: bộ gộp lô production sẽ chạy song song.
    """

    def __init__(self, quota: TranQuota | None = None, bien_an_toan: float = 0.85):
        self.q = quota or TranQuota()
        self.bien = bien_an_toan
        self._lich: list[tuple[float, int]] = []
        self._luot_ngay = 0
        self._moc_ngay = time.time()
        self._khoa = threading.Lock()
        self.nghi_den = 0.0

    # --- ngân sách ---
    def _don_cua_so(self) -> int:
        moc = time.time() - 60
        self._lich = [(t, n) for t, n in self._lich if t > moc]
        return sum(n for _, n in self._lich)

    def max_tokens_cho_phep(self, uoc_input: int) -> int:
        """`max_tokens` an toàn cho một lượt — tránh 413."""
        tran = int((self.q.tpm or 8000) * self.bien)
        return max(256, tran - uoc_input)

    def con_luot_hom_nay(self) -> int | None:
        if self.q.con_lai_rpd is not None:
            return self.q.con_lai_rpd
        if self.q.rpd is None:
            return None
        return max(0, self.q.rpd - self._luot_ngay)

    # --- điều tiết ---
    def xin_phep(self, uoc_token: int, cho_toi_da: float = 300) -> bool:
        """Chờ tới khi đủ ngân sách. False = hết lượt ngày hoặc chờ quá lâu."""
        het = time.time() + cho_toi_da
        while True:
            with self._khoa:
                if time.time() < self.nghi_den:
                    ngu = min(self.nghi_den - time.time(), 5)
                else:
                    con = self.con_luot_hom_nay()
                    if con is not None and con <= 0:
                        return False
                    if self._don_cua_so() + uoc_token <= (self.q.tpm or 8000) * self.bien:
                        self._lich.append((time.time(), uoc_token))
                        self._luot_ngay += 1
                        return True
                    ngu = max(1.0, 61 - (time.time() - self._lich[0][0])) \
                        if self._lich else 1.0
            if time.time() + ngu > het:
                return False
            time.sleep(ngu)

    def ghi_thuc_te(self, token_thuc: int, uoc_token: int, headers: dict) -> None:
        """Chỉnh lại cửa sổ theo số token THẬT, và cập nhật trần từ header."""
        with self._khoa:
            self.q.nap_tu_header(headers)
            if self._lich:
                t, _ = self._lich[-1]
                self._lich[-1] = (t, token_thuc or uoc_token)

    def bao_429(self, retry_after_s: float | None = None) -> None:
        """429 = nghỉ, KHÔNG phải lỗi chất lượng."""
        with self._khoa:
            self.nghi_den = time.time() + (retry_after_s or 60)

    def tinh_trang(self) -> str:
        con = self.con_luot_hom_nay()
        if time.time() < self.nghi_den:
            return 'COOLDOWN'
        if con is not None and con <= 0:
            return 'RATE_LIMITED'
        if con is not None and self.q.rpd and con < self.q.rpd * 0.1:
            return 'NEAR_LIMIT'
        return 'AVAILABLE'
