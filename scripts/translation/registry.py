#!/usr/bin/env python3
"""Sổ đăng ký nhà cung cấp — nguồn sự thật DUY NHẤT về "được dùng cái gì".

Sổ này là **cấu hình lúc chạy**, không phải schema DB (§22). Tự phong cấp cho
một model chỉ được sửa file này; không đụng bảng, không deploy, không đổi hành
vi học viên, không publish.

Mỗi lần đổi đều ghi vào nhật ký kiểm toán bên cạnh — câu hỏi "vì sao con này
được cho vào production, lúc nào, dựa trên bằng chứng gì" phải có người trả lời
được sau ba tháng.
"""
from __future__ import annotations

import json
import os
import time

THU_MUC = os.path.expanduser('~/.xsgo_worker')
DUONG_SO = os.path.join(THU_MUC, 'provider_registry.json')
DUONG_VET = os.path.join(THU_MUC, 'registry_audit.jsonl')

# BỐN tiếng đang chạy. Sếp THU si/bn/fil ngày 27/9/2026 ("7 ngôn ngữ lâu quá")
# — ba tiếng ấy chiếm 86% khối lượng dịch còn lại và giữ 47 video đã xong cả
# bốn tiếng chính ở lại trong hàng đợi.
LOCALES = ['vi', 'my', 'ne', 'id']

# Bốn tiếng phòng thử canary ĐÃ ĐO — dùng cho việc CHỨNG NHẬN nhà cung cấp.
#
# Từ 27/9 danh sách này TRÙNG `LOCALES`. Trước đó chúng khác nhau, và chỗ đó
# từng là điểm dễ hiểu nhầm nhất trong tệp: đọc lướt "đang bật" thì tưởng
# si/bn/fil bị tắt, trong khi thật ra chúng chỉ chưa có số đo canary. Nay trùng
# thì hết hiểu nhầm, nhưng GIỮ hai tên riêng: chúng trả lời hai câu hỏi khác
# nhau ("nhà nào được chứng nhận" vs "worker xin tiếng nào"), và lần sau mở
# thêm một tiếng thì tiếng đó có `LOCALES` trước khi có số đo canary.
TIENG_DANG_BAT = ['vi', 'my', 'ne', 'id']

LOAI_CAU = ['binh_thuong', 'tien', 'so_luong', 'ngay_gio', 'manh_cut',
            'ten_rieng', 'cau_dai', 'tung_hong']

# Trạng thái chứng nhận. Thứ tự ở đây KHÔNG phải thứ tự ưu tiên — đọc §12.
TRANG_THAI = {
    'TESTING',                  # mới cắm, chưa chạy canary
    'CANARY_RUNNING',           # đang chạy canary bóng
    'CERTIFIED_FREE',           # đạt cả 7 tiếng
    'LOCALE_LIMITED',           # chỉ đạt một số tiếng
    'SENTENCE_TYPE_LIMITED',    # chỉ mạnh một số loại câu
    'COOLDOWN',                 # dính 429, nghỉ
    'DISABLED',                 # tắt: thiếu khoá, hoặc CÓ MÙI TRẢ TIỀN
    'REJECTED',                 # trượt nặng, không dùng
    # Đạt cổng chất lượng NHƯNG chỉ ở lô 1 câu = 4 đơn vị/lượt. Với trần
    # 20–50 lượt/ngày thì cả nhóm này cộng lại không gánh nổi MỘT video, mà
    # lại chen chỗ trong hàng đợi chính. Giữ ngoài, chờ sếp bật (§6).
    'EMERGENCY_RESERVE',
}

DUOC_DUNG = {'CERTIFIED_FREE', 'LOCALE_LIMITED', 'SENTENCE_TYPE_LIMITED'}

TRANG_THAI_QUOTA = {'AVAILABLE', 'NEAR_LIMIT', 'RATE_LIMITED', 'COOLDOWN',
                    'DISABLED'}

# Sức khoẻ nhà cung cấp — chiều ĐỘC LẬP với hạn mức.
#
# Lỗi 1/9 trên production: 503 và JSON hỏng không chạm vào sổ, nên Mistral giữ
# `health=OK` và LUÔN đứng hạng nhất; mỗi vòng lại đâm vào đúng nhà đang hỏng,
# và cả job bị hoãn dưới nhãn "hết hạn mức" trong khi sáu nhà khoẻ ngồi không.
#
# Một 503 lẻ là chuyện thường của mạng — không được vì thế mà tắt nhà. Nhưng
# lỗi LẶP LẠI trong cửa sổ ngắn thì phải nhường chỗ một lúc.
SUC_KHOE = {'OK', 'TEMP_DEGRADED', 'UNKNOWN'}

# Bao nhiêu lỗi TẠM liên tiếp thì hạ tạm.
NGUONG_HA_TAM = 3
# Hạ tạm bao lâu. Đủ để một sự cố ngắn của nhà trôi qua, đủ ngắn để không mất
# một nhà tốt cả buổi.
NGHI_HA_TAM_GIAY = 300


def _now() -> int:
    return int(time.time())


def ban_ghi_moi(provider_id: str, model_id: str, **kw) -> dict:
    """Một bản ghi mặc định — TẮT hết cho tới khi có bằng chứng.

    Mặc định `free_only=True` và `enabled=False`: chưa chứng minh được là miễn
    phí thì không ai được gọi. Đây là chỗ luật "không chắc thì tắt" (§3) nằm.
    """
    return {
        'provider_id': provider_id,
        'model_id': model_id,
        'enabled': False,
        'certification_status': 'TESTING',
        'allowed_locales': [],
        'allowed_sentence_types': [],
        'free_only': True,
        'free_evidence': None,      # bằng chứng LẤY TỪ API, không phải tôi tin
        'quota_state': 'AVAILABLE',
        'quota_limits': {},         # {rpd, tpm, rpm, ...} đọc từ header
        'batch_policy': None,       # {sentences, locales, units} — RIÊNG mỗi nhà
        'token_budget': None,
        'priority': 0,
        'health': 'UNKNOWN',
        'last_error': None,
        'last_429': None,
        'cooldown_until': 0,
        'certified_at': None,
        'benchmark_fingerprint': None,
        'validator_version': None,
        'quota_pool': f'{provider_id}',   # §11: cùng model khác nhà = khác bể
        # Sức khoẻ TẠM — đếm riêng, không dính vào hạn mức và không dính vào
        # chứng nhận chất lượng.
        'loi_lien_tiep': 0,
        'loi_cuoi_luc': None,
        'loi_cuoi_kieu': None,
        **kw,
    }


class So:
    def __init__(self, duong: str = DUONG_SO):
        self.duong = duong
        self.ban_ghi: dict[str, dict] = {}
        self.nap()

    # ---- lưu / nạp ----
    def khoa(self, p: str, m: str) -> str:
        return f'{p}/{m}'

    def nap(self) -> None:
        if os.path.exists(self.duong):
            with open(self.duong, encoding='utf-8') as f:
                self.ban_ghi = json.load(f)

    def luu(self) -> None:
        os.makedirs(THU_MUC, exist_ok=True)
        tam = self.duong + '.tmp'
        with open(tam, 'w', encoding='utf-8') as f:
            json.dump(self.ban_ghi, f, ensure_ascii=False, indent=2, sort_keys=True)
        # Ghi qua file tạm rồi đổi tên: mất điện giữa chừng thì sổ cũ còn
        # nguyên, chứ không thành file cụt.
        os.replace(tam, self.duong)

    def vet(self, hanh_dong: str, **chi_tiet) -> None:
        # Nhật ký đi THEO SỔ, không phải một đường cố định: sổ tạm dùng trong
        # test mà vẫn ghi vào nhật ký thật thì lịch sử production bị trộn lẫn
        # với dữ liệu giả, và câu hỏi "vì sao con này vào production" mất giá
        # trị. Đã thấy điều đó xảy ra ngày 30/8.
        duong = (DUONG_VET if self.duong == DUONG_SO
                 else os.path.join(os.path.dirname(self.duong),
                                   'registry_audit.jsonl'))
        os.makedirs(os.path.dirname(duong), exist_ok=True)
        with open(duong, 'a', encoding='utf-8') as f:
            f.write(json.dumps({'luc': _now(), 'hanh_dong': hanh_dong,
                                **chi_tiet}, ensure_ascii=False) + '\n')

    # ---- đọc / ghi bản ghi ----
    def lay(self, p: str, m: str) -> dict | None:
        return self.ban_ghi.get(self.khoa(p, m))

    def them(self, p: str, m: str, **kw) -> dict:
        k = self.khoa(p, m)
        if k not in self.ban_ghi:
            self.ban_ghi[k] = ban_ghi_moi(p, m, **kw)
            self.vet('them_model', provider=p, model=m)
        return self.ban_ghi[k]

    def dat(self, p: str, m: str, ly_do: str, **truong) -> dict:
        """Đổi bản ghi + ghi vết. Không có đường đổi mà không để lại dấu."""
        r = self.ban_ghi[self.khoa(p, m)]
        cu = {k: r.get(k) for k in truong}
        r.update(truong)
        if truong.get('certification_status') and \
                truong['certification_status'] not in TRANG_THAI:
            raise ValueError(f'trạng thái lạ: {truong["certification_status"]}')
        self.vet('doi_ban_ghi', provider=p, model=m, ly_do=ly_do,
                 tu=cu, sang=truong)
        return r

    def tat(self, p: str, m: str, ly_do: str) -> None:
        self.dat(p, m, ly_do, enabled=False, certification_status='DISABLED',
                 quota_state='DISABLED', last_error=ly_do[:200])

    # ---- truy vấn cho router ----
    def dung_duoc(self, locale: str, loai_cau: str | None = None) -> list[dict]:
        ra = []
        for r in self.ban_ghi.values():
            if not r['enabled'] or not r['free_only']:
                continue
            if r['certification_status'] not in DUOC_DUNG:
                continue
            if locale not in r['allowed_locales']:
                continue
            # Trạng thái hạn mức phải SUY RA từ đồng hồ, không tin vào một
            # chữ đã cũ.
            #
            # Lỗi 30/8: `ghi_429` đặt cả `quota_state='COOLDOWN'` lẫn
            # `cooldown_until`, nhưng không có gì gỡ chữ COOLDOWN khi hết giờ
            # nghỉ — mà chỗ lọc lại nhìn đúng chữ đó. Nên MỘT lần 429 tắt nhà
            # cung cấp vĩnh viễn. Khi resume video 300, giờ nghỉ đã trôi qua 8
            # tiếng và tài khoản còn 762/1000 lượt, mà bộ chọn vẫn trả "không
            # có ai" cho cả bảy thứ tiếng.
            if r['cooldown_until'] > _now():
                continue
            if r['quota_state'] == 'DISABLED':
                continue
            # RATE_LIMITED / COOLDOWN mà đã qua giờ nghỉ ⇒ coi như tỉnh lại.
            if r['quota_state'] in ('RATE_LIMITED', 'COOLDOWN') \
                    and r['cooldown_until'] == 0:
                continue
            if loai_cau and r['allowed_sentence_types'] \
                    and loai_cau not in r['allowed_sentence_types']:
                continue
            ra.append(r)
        return ra
