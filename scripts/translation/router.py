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
    """Số lượt còn lại, nếu biết. None = không rõ.

    Ưu tiên con số theo NGÀY. Nhà nào không khai trần ngày thì lấy trần
    PHÚT — vẫn là con số nhà tự khai, không phải tôi đoán.

    Vì sao phải có đường lùi này: Mistral khai `50 lượt/phút` nhưng không khai
    trần ngày, nên bản trước tính nó "còn 1 lượt" và dìm xuống áp chót — trong
    khi Cohere (1.000 lượt/THÁNG, tức ~33/ngày, và chậm gấp đôi) leo lên hạng
    nhất. Tức là bộ chọn tiêu bể khan hiếm nhất trước và để con ngựa kéo đứng
    không. Đúng ngược mục tiêu "tối đa video/ngày".

    Lấy trần phút là ước lượng THẬN TRỌNG so với một ngày, và rộng rãi so với
    con số 1 — đủ để xếp hạng đúng mà không bịa ra một trần ngày chưa ai đo.
    """
    q = r.get('quota_limits') or {}
    for k in ('remaining_requests_day', 'rpd_remaining', 'rpd'):
        if q.get(k) is not None:
            return int(q[k])
    for k in ('rpm', 'luot_phut'):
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
    # Xếp hạng theo BỂ, không theo bản ghi: hai model Cohere dùng chung một bể
    # 1.000 lượt/tháng, nên mỗi con KHÔNG được mang cả bể ra khoe. §5.
    theo_be = nang_luc_theo_be(so, locale)

    def khoa(r):
        be = r.get('quota_pool') or f"{r['provider_id']}/{r['model_id']}"
        return (
            -theo_be.get(be, nang_luc_con_lai(r)),       # thông lượng trước hết
            0 if r.get('health') == 'OK' else 1,
            {'AVAILABLE': 0, 'NEAR_LIMIT': 1}.get(r.get('quota_state'), 2),
            (r.get('quota_limits') or {}).get('latency_ms') or 10**9,
            -int(r.get('priority') or 0),
            r['provider_id'], r['model_id'],             # phá hoà cố định
        )
    return sorted(ung_vien, key=khoa)[0]


def cung_be(so: R.So, p: str, m: str) -> list[dict]:
    """Mọi bản ghi DÙNG CHUNG bể hạn mức với (p, m), kể cả chính nó.

    `quota_pool` là ĐƠN VỊ TÍNH hạn mức, không phải tên nhà. Cloudflare tính
    theo Neuron cho cả tài khoản (10.000/ngày, nhà tự khai trong thân 429) nên
    mọi model Cloudflare chung một bể. Gemini thì ngược lại — nhà ghi rõ
    `...PerProjectPerModel...`, nên mỗi model một bể riêng và tên bể mang theo
    tên model.
    """
    be = (so.lay(p, m) or {}).get('quota_pool')
    if not be:
        return [r for r in so.ban_ghi.values()
                if r['provider_id'] == p and r['model_id'] == m]
    return [r for r in so.ban_ghi.values() if r.get('quota_pool') == be]


def nang_luc_theo_be(so: R.So, locale: str) -> dict[str, float]:
    """Công suất còn lại hôm nay, gộp theo BỂ — mỗi bể đếm đúng MỘT lần.

    §5 của sếp: không được cộng capacity giả theo số model. Cắm thêm model
    Cloudflare KHÔNG thêm Neuron nào; cắm thêm model Gemini thì CÓ thêm 20
    lượt, vì trần của nó là per-model. Khác biệt đó nằm ở tên bể, nên chỗ này
    chỉ cần gộp theo bể là ra đúng cả hai ca.
    """
    ra: dict[str, float] = {}
    for r in so.dung_duoc(locale):
        be = r.get('quota_pool') or f"{r['provider_id']}/{r['model_id']}"
        ra[be] = max(ra.get(be, 0.0), nang_luc_con_lai(r))
    return ra


def ghi_loi_tam(so: R.So, p: str, m: str, kieu: str, chi_tiet: str = '') -> None:
    """Nhà lỗi TẠM (5xx, timeout, JSON hỏng) — KHÔNG phải hết hạn mức.

    Hai chiều khác nhau: hạn mức nói "còn lượt không", sức khoẻ nói "gọi có ăn
    thua không". Gộp chúng lại chính là lỗi 1/9: một 503 bị đọc thành hết hạn
    mức, Admin hiện "CHỜ QUOTA" cho 64 video trong khi bể còn đầy.

    Một lỗi lẻ chỉ ghi điểm. Đủ `NGUONG_HA_TAM` lỗi LIÊN TIẾP mới hạ tạm, và
    chỉ hạ ĐÚNG model đó — anh em cùng bể không liên can, vì đây là sự cố của
    model chứ không phải của bể hạn mức.

    KHÔNG hạ cấp chứng nhận chất lượng, KHÔNG tắt nhà: 503 là chuyện của mạng.
    """
    r = so.lay(p, m)
    if r is None:
        return
    n = int(r.get('loi_lien_tiep') or 0) + 1
    truong = {'loi_lien_tiep': n, 'loi_cuoi_luc': int(time.time()),
              'loi_cuoi_kieu': kieu}
    if n >= R.NGUONG_HA_TAM:
        truong['health'] = 'TEMP_DEGRADED'
        truong['cooldown_until'] = int(time.time() + R.NGHI_HA_TAM_GIAY)
    so.dat(p, m, f'lỗi tạm {kieu} ({n} lần liên tiếp): {chi_tiet}'[:200],
           **truong)
    so.luu()


def ghi_thanh_cong(so: R.So, p: str, m: str) -> None:
    """Gọi được là quên chuyện cũ: xoá điểm lỗi và trả sức khoẻ về OK.

    Không giảm dần mà xoá hẳn — `loi_lien_tiep` đo chuỗi LIÊN TIẾP, một lần
    thành công là chuỗi đó đứt.
    """
    r = so.lay(p, m)
    if r is None or (not r.get('loi_lien_tiep') and r.get('health') == 'OK'):
        return
    so.dat(p, m, 'gọi thành công — xoá điểm lỗi tạm',
           loi_lien_tiep=0, health='OK')
    so.luu()


def ghi_429(so: R.So, p: str, m: str, nghi_giay: float = 60) -> None:
    """429 ⇒ COOLDOWN, KHÔNG phải trượt chất lượng (§13).

    `nghi_giay` nên lấy từ `providers.nghi_bao_lau(kq)` — chính nhà cung cấp
    nói bao lâu thì hồi. Mặc định 60 giây (một cửa sổ phút), KHÔNG phải một
    tiếng: 429 vì token/phút hồi sau vài giây, cho nghỉ một tiếng nghĩa là mỗi
    giờ chỉ dịch được một mẻ.

    Nghỉ áp cho CẢ BỂ, không riêng model bị chạm. Bể cạn rồi mà vẫn cho model
    anh em trong cùng bể chạy tiếp là gọi vào chỗ chắc chắn 429: tốn lượt, và
    mỗi lần chạm lại đẩy giờ nghỉ xa thêm.
    """
    den = int(time.time() + nghi_giay)
    for r in cung_be(so, p, m):
        cu = int(r.get('cooldown_until') or 0)
        so.dat(r['provider_id'], r['model_id'],
               '429 — hết hạn mức, chuyển nhà khác'
               + ('' if (r['provider_id'], r['model_id']) == (p, m)
                  else f' (chung bể với {p}/{m})'),
               quota_state='COOLDOWN', last_429=int(time.time()),
               cooldown_until=max(cu, den))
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
