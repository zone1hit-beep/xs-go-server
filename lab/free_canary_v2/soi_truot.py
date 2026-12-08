#!/usr/bin/env python3
"""Soi TỪNG câu trượt: lỗi của MODEL hay lỗi của BỘ KIỂM?

Bắt buộc theo §6: điểm thấp bất thường phải được soi trước khi kết luận. Bốn
lần trước ở lab này, phần lớn "model sai" hoá ra là bộ kiểm phạt model vì model
làm ĐÚNG — và mỗi lần như thế ta suýt mất một nhà cung cấp tốt.

File này KHÔNG sửa điểm và KHÔNG sửa bộ kiểm. Nó chỉ dán nhãn, để phần "vì sao"
nằm cạnh con số thay vì nằm trong đầu tôi.
"""
from __future__ import annotations

import json
import os
import re
import sys
import unicodedata
from collections import Counter

TAI = os.path.dirname(os.path.abspath(__file__))

# Đơn vị "vạn/lakh" của CHÍNH tiếng đích.
#
# Bộ kiểm nở đơn vị Nhật (万 = 10.000) ở phía NGUỒN, nhưng phía ĐÍCH thì chỉ
# đọc chữ số. Vấn đề: my/ne/id/vi đều có đơn vị đếm bậc cao riêng, và dùng nó
# là cách viết TỰ NHIÊN NHẤT ở tiếng đó.
#
#   JP  5万円          → 50000
#   MY  ၅ သောင်း       → bộ kiểm đọc ra 5  ⇒ báo "mất số 50000"
#
# ၅ သောင်း ĐÚNG là 50.000. Đây là cùng một cơ chế mà bộ kiểm đã xử lý đúng cho
# tiếng Nhật, chỉ thiếu ở phía đích.
DON_VI_DICH = {
    'my': [('ကုဋေ', 10_000_000), ('သိန်း', 100_000), ('သောင်း', 10_000),
           ('ထောင်', 1_000), ('ရာ', 100)],
    'ne': [('करोड', 10_000_000), ('लाख', 100_000), ('हजार', 1_000)],
    'id': [('miliar', 1_000_000_000), ('juta', 1_000_000), ('ribu', 1_000)],
    'vi': [('tỷ', 1_000_000_000), ('tỉ', 1_000_000_000),
           ('triệu', 1_000_000), ('vạn', 10_000),
           ('nghìn', 1_000), ('ngàn', 1_000)],
}

# Chữ số Miến / Devanagari → ASCII, để so được với con số của nguồn.
_CHU_SO = {**{chr(0x1040 + i): str(i) for i in range(10)},      # my
           **{chr(0x0966 + i): str(i) for i in range(10)}}      # ne


def _ascii_so(s: str) -> str:
    s = unicodedata.normalize('NFKC', s)
    return ''.join(_CHU_SO.get(c, c) for c in s)


def no_don_vi_dich(txt: str, locale: str) -> set[str]:
    """Giá trị suy ra được nếu ĐỌC ĐÚNG đơn vị đếm của tiếng đích."""
    t = _ascii_so(txt)
    ra = set()
    for tu, he in DON_VI_DICH.get(locale, []):
        for m in re.finditer(r'([0-9]+(?:[.,][0-9]+)?)\s*' + re.escape(tu), t,
                             re.I):
            try:
                ra.add(str(int(float(m.group(1).replace(',', '.')) * he)))
            except ValueError:
                continue
    return ra


def phan_loai_truot(loc: str, ly_do: str, jp: str, ra: str) -> tuple[str, str]:
    """(nhãn, giải thích). Chỉ dán nhãn cho thứ CHỨNG MINH được."""
    if 'mất số' in ly_do or 'bịa' in ly_do:
        thieu = re.findall(r"\['?([0-9]+)'?", ly_do)
        suy = no_don_vi_dich(ra, loc)
        khop = [x for x in thieu if x in suy]
        if khop:
            don_vi = ', '.join(f'{t}={h:,}' for t, h in DON_VI_DICH.get(loc, []))
            return ('VALIDATOR_FALSE_POSITIVE',
                    f'bản dịch viết {khop[0]} bằng đơn vị đếm của tiếng {loc} '
                    f'({don_vi}) — bộ kiểm chỉ đọc chữ số nên không thấy')
    if 'dài bất thường' in ly_do:
        # Cổng độ dài là HEURISTIC (`len > max(len(jp)*5, 80)`), và tiếng Miến
        # dùng rất nhiều dấu phụ — mỗi dấu là một codepoint — nên nó nở ký tự
        # nhanh hơn mọi tiếng khác trong bộ. Chỉ "dài" thôi thì CHƯA đủ để kết
        # tội model.
        #
        # Thứ đủ để kết tội là LẶP: bản dịch trung thực dài ra thì dài đều, còn
        # model hỏng thì nhai lại một cụm cho tới hết token. Đo cụm 4 âm tiết
        # trùng nhau, vì đó là dấu vân tay của kiểu hỏng đó.
        cum = [ra[i:i + 12] for i in range(0, max(0, len(ra) - 12), 6)]
        lap = 1 - len(set(cum)) / len(cum) if len(cum) >= 3 else 0.0
        if lap >= 0.15:
            return ('REAL_MODEL_ERROR',
                    f'dài BẤT THƯỜNG và có lặp cụm ({lap:.0%} cụm trùng) — '
                    f'đúng dấu hiệu nhai lại tới hết token')
        return ('CAN_NGUOI_DOC',
                f'dài nhưng KHÔNG thấy lặp ({lap:.0%}) — cổng độ dài là '
                f'heuristic, tiếng my nở ký tự vì dấu phụ; cần người đọc xác '
                f'nhận trước khi tính là lỗi model')
    if ly_do == 'trống':
        return 'REAL_MODEL_ERROR', 'model trả ô rỗng'
    if 'sai hệ chữ' in ly_do or 'nhiễm chữ' in ly_do:
        return 'REAL_MODEL_ERROR', 'sai/nhiễm hệ chữ — đúng thứ cổng này để bắt'
    return 'CHUA_PHAN_LOAI', ly_do


def main() -> int:
    p = os.path.join(TAI, 'KET_QUA_V2.json')
    if not os.path.exists(p):
        print('chưa có KET_QUA_V2.json', file=sys.stderr)
        return 1
    d = json.load(open(p, encoding='utf-8'))
    tong = Counter()
    for r in d['ket_qua']:
        mau = r.get('truot_mau') or []
        if not mau:
            continue
        print(f"\n### {r['provider']}/{r['model']} — {r['trang_thai']} "
              f"({len(mau)} câu trượt được lưu)")
        dem = Counter()
        for sid, loc, ly_do, jp, ra in mau:
            nhan, vi_sao = phan_loai_truot(loc, ly_do, jp, ra)
            dem[nhan] += 1
            tong[nhan] += 1
            print(f"  [{nhan}] {loc} · {sid}")
            print(f"      JP : {jp[:70]}")
            print(f"      RA : {ra[:70]}")
            print(f"      BỘ KIỂM: {ly_do[:100]}")
            print(f"      ĐỌC   : {vi_sao}")
        print(f"  → {dict(dem)}")
    print(f"\n## TỔNG: {dict(tong)}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
