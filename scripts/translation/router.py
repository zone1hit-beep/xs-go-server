#!/usr/bin/env python3
"""Bộ chọn nhà cung cấp cho production.

Mục tiêu của sếp KHÔNG phải "chọn model điểm cao nhất" mà là **tối đa số video
HOÀN CHỈNH mỗi ngày với chi phí ¥0** (§12, §14). Hai mục tiêu đó khác nhau: một
model 99% nhưng còn 3 lượt/ngày thua xa model 92% còn 900 lượt.

Bộ chọn chỉ đọc sổ đăng ký. Nó KHÔNG tự phong cấp cho ai — phong cấp là việc
của canary, và chỉ trong phạm vi đã chứng nhận.
"""
from __future__ import annotations

import time

import registry as R


def _con_luot(r: dict) -> int | None:
    """Số lượt còn lại hôm nay, nếu biết. None = không rõ."""
    q = r.get('quota_limits') or {}
    for k in ('remaining_requests_day', 'rpd_remaining'):
        if q.get(k) is not None:
            return int(q[k])
    return None


def nang_luc_con_lai(r: dict) -> float:
    """Ước số ĐƠN VỊ DỊCH còn làm được hôm nay = lượt còn × đơn vị mỗi lượt.

    Đây là con số quyết định, không phải điểm chất lượng: một nhà đạt 100%
    nhưng còn 3 lượt thì đóng góp gần như bằng không cho "video/ngày".
    """
    bp = r.get('batch_policy') or {}
    moi_luot = int(bp.get('units') or 0)
    if not moi_luot:
        moi_luot = int(bp.get('sentences', 0)) * max(1, len(r.get('allowed_locales') or []))
    con = _con_luot(r)
    if con is None:
        # Không biết thì coi như còn một mẻ — đủ để không bị loại oan, nhưng
        # không đủ để chen lên trước nhà có bằng chứng còn nhiều.
        con = 1
    return con * max(1, moi_luot)


def chon(so: R.So, locale: str, loai_cau: str | None = None) -> dict | None:
    """Chọn một nhà cho (tiếng, loại câu). None = hôm nay không còn ai.

    Thứ tự đúng theo §12: phạm vi chứng nhận → miễn phí → hợp tiếng → hợp loại
    câu → còn hạn mức → THÔNG LƯỢNG cao nhất → sức khoẻ → độ trễ.
    """
    ung_vien = so.dung_duoc(locale, loai_cau)
    if not ung_vien:
        return None
    def khoa(r):
        return (
            -nang_luc_con_lai(r),                        # thông lượng trước hết
            0 if r.get('health') == 'OK' else 1,
            {'AVAILABLE': 0, 'NEAR_LIMIT': 1}.get(r.get('quota_state'), 2),
            (r.get('quota_limits') or {}).get('latency_ms') or 10**9,
            -int(r.get('priority') or 0),
            r['provider_id'], r['model_id'],             # phá hoà cố định
        )
    return sorted(ung_vien, key=khoa)[0]


def ghi_429(so: R.So, p: str, m: str, nghi_giay: float = 60) -> None:
    """429 ⇒ COOLDOWN, KHÔNG phải trượt chất lượng (§13).

    `nghi_giay` nên lấy từ `providers.nghi_bao_lau(kq)` — chính nhà cung cấp
    nói bao lâu thì hồi. Mặc định 60 giây (một cửa sổ phút), KHÔNG phải một
    tiếng: 429 vì token/phút hồi sau vài giây, cho nghỉ một tiếng nghĩa là mỗi
    giờ chỉ dịch được một mẻ.
    """
    so.dat(p, m, '429 — hết hạn mức, chuyển nhà khác',
           quota_state='COOLDOWN', last_429=int(time.time()),
           cooldown_until=int(time.time() + nghi_giay))
    so.luu()


def ghi_mui_tra_tien(so: R.So, p: str, m: str, ly_do: str) -> None:
    """§21: có tín hiệu tính tiền ⇒ TẮT, ghi lý do, không thử tiếp."""
    so.tat(p, m, f'TÍN HIỆU TÍNH TIỀN: {ly_do}')
    so.luu()


def cho_bao_lau(so: R.So, locales: list[str]) -> float | None:
    """Bao lâu nữa thì có nhà dùng được cho các tiếng này.

    `0` = có ngay. `None` = không có ai, chờ cũng vô ích (chưa chứng nhận, bị
    tắt, hoặc không hỗ trợ tiếng đó).

    Vì sao cần: nghỉ vì chạm trần token/PHÚT chỉ vài giây. Bản trước, hễ mọi
    nhà đang nghỉ là worker bỏ về ngay và hoãn cả việc — nên mỗi lượt chạy chỉ
    dịch được đúng MỘT mẻ rồi dừng, dù chỉ cần đợi một nhịp. Nghỉ nghĩa là
    ĐỢI, không phải bỏ cuộc.
    """
    now = _now()
    som_nhat: float | None = None
    for l in locales:
        if so.dung_duoc(l):
            return 0.0
        tot = None
        for r in so.ban_ghi.values():
            if (not r['enabled'] or not r['free_only']
                    or r['certification_status'] not in R.DUOC_DUNG
                    or l not in (r['allowed_locales'] or [])
                    or r['quota_state'] == 'DISABLED'):
                continue
            cho = max(0, r['cooldown_until'] - now)
            tot = cho if tot is None else min(tot, cho)
        if tot is not None:
            som_nhat = tot if som_nhat is None else min(som_nhat, tot)
    return som_nhat


def _now() -> int:
    return int(time.time())


def bo_con_lai(so: R.So, locale: str) -> list[dict]:
    """Danh sách nhà còn dùng được cho tiếng này, đã xếp hạng — để thử lại có
    chọn lọc (§15) qua nhà khác thay vì dịch lại toàn bộ."""
    return sorted(so.dung_duoc(locale), key=lambda r: -nang_luc_con_lai(r))
