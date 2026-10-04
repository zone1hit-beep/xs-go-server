#!/usr/bin/env python3
"""Phân loại KẾT THÚC cho chặng lấy nguồn, từ siêu dữ liệu YouTube.

Sếp ra lệnh 31/8 sau khi hai video quay vòng vô hạn trong hàng chờ. `THU_LAI_SAU`
đúng ở nhịp trước mắt (không mất video) nhưng SAI ở kết cục: thử lại thêm một
nghìn lần cũng không làm track `ja` xuất hiện.

Khoá của bài toán nằm ở **hậu tố** của caption tự động. YouTube đặt tên
`<đích>-<nguồn>`: `ja-en` nghĩa là *tiếng Nhật DỊCH MÁY TỪ TIẾNG ANH* — tức là
ASR của YouTube nghe ra tiếng Anh. Nạp thứ đó vào app học tiếng Nhật rồi dịch
tiếp sang bốn thứ tiếng là nhân bản sai sót hai tầng, đúng cái bẫy
translategemma ngày 22/8. Ngược lại, `ja` trần (không hậu tố) là ASR tiếng Nhật
của chính YouTube — dùng được.

Luật:
    có `ja` thật (phụ đề tay) hoặc `ja` trần (tự động)  → CAPTION
    bằng chứng nói AUDIO không phải tiếng Nhật          → SOURCE_PERMANENT
    còn lại                                             → NEEDS_ASR

"Bằng chứng về AUDIO" hẹp hơn vẻ ngoài, và đây là chỗ bản cũ sai (xem khối
`ngoai` bên dưới): hậu tố của một track DỊCH nói ngôn ngữ của TRACK NGUỒN. Nếu
track nguồn là phụ đề kênh TỰ TẢI LÊN thì nó không nói gì về audio cả.

Vì sao "còn lại" là NEEDS_ASR chứ không phải SOURCE_PERMANENT: không chứng minh
được là tiếng Nhật thì cũng CHƯA chứng minh được là không phải. Bóc tiếng ở máy
nhà miễn phí và Whisper tự nhận diện ngôn ngữ — để nó trả lời bằng bằng chứng,
thay vì tôi đoán bây giờ rồi vứt nhầm nguyên liệu tốt.
"""
from __future__ import annotations

import re

CAPTION, NEEDS_ASR, SOURCE_PERMANENT = 'CAPTION', 'NEEDS_ASR', 'SOURCE_PERMANENT'

# `ja-en` → ('ja', 'en');  `ja` → ('ja', None);  `zh-Hant-en` → ('zh-Hant', 'en')
_KHOA = re.compile(r'^(?P<dich>[a-z]{2,3}(?:-[A-Z][a-z]{3})?)'
                   r'(?:-(?P<nguon>[a-z]{2,3}))?$')


def _tach(khoa: str) -> tuple[str, str | None]:
    m = _KHOA.match(khoa.strip())
    if not m:
        return khoa.strip(), None
    return m.group('dich'), m.group('nguon')


def phan_loai(phu_de_that: list[str], tu_dong: list[str],
              ngon_ngu_meta: str | None) -> tuple[str, str]:
    """Trả `(kết luận, lý do)`. Lý do LÀ bằng chứng, không phải lời giải thích.

    `phu_de_that` — khoá của "Available subtitles" (do người đăng tải lên).
    `tu_dong`     — khoá của "Available automatic captions".
    `ngon_ngu_meta` — trường `language` của yt-dlp, có thể None/'NA'.
    """
    that = [k.strip() for k in phu_de_that if k.strip()]
    tu = [k.strip() for k in tu_dong if k.strip()]

    if any(_tach(k)[0] == 'ja' for k in that):
        return CAPTION, 'có phụ đề ja do người đăng tải lên'
    # `ja` TRẦN trong caption tự động = ASR tiếng Nhật của YouTube. `ja-xx` thì
    # không: đó là bản dịch máy từ tiếng xx.
    if any(_tach(k) == ('ja', None) for k in tu):
        return CAPTION, 'có caption tự động ja (ASR tiếng Nhật của YouTube)'

    meta = (ngon_ngu_meta or '').strip().lower()
    if meta.startswith('ja'):
        return NEEDS_ASR, f'không có track ja nào; siêu dữ liệu language={meta}'

    # Hậu tố của caption tự động cho biết YouTube dịch TỪ track nào — và chỉ
    # là bằng chứng về AUDIO khi track đó là ASR của YouTube, chứ không phải
    # khi nó là phụ đề người đăng tự tải lên.
    #
    # Lỗi đo được 5/10/2026 (sếp: "phụ đề đang chặn đó e"): BẢY video của một
    # kênh Nhật — `土くれプリンセス さおりの暮らし`, chị nông dân Nhật làm vlog,
    # tiêu đề tiếng Nhật hoàn toàn — bị gắn SOURCE_PERMANENT và vứt hẳn.
    # `videoCanAsr()` lọc `LIKE 'NEEDS_ASR%'` nên whisper ở máy nhà KHÔNG BAO
    # GIỜ chạm tới chúng.
    #
    # Số đo trên video 481 (`lKxaIoyx-uY`):
    #
    #   phụ đề TAY : 14 tiếng — ar de en es fr hi id it ko pt ru th vi zh-TW
    #                (KHÔNG có ja: người Nhật xem video Nhật đâu cần)
    #   auto       : 2.210 khoá, phần lớn là `<đích>-<nguồn>`
    #   nguon       : 13 tiếng — và `nguon - phụ_đề_tay` = **RỖNG**
    #
    # Mọi "nguồn" suy ra được giải thích HẾT bằng phụ đề kênh tự tải lên. Không
    # một track nào đến từ ASR. Tức là KHÔNG có dòng nào nói về audio — mà bản
    # cũ lại đọc nó thành "audio không phải tiếng Nhật" và vứt nguyên liệu tốt.
    #
    # Đây đúng điều tệp này tuyên bố ở đầu: không chứng minh được là tiếng Nhật
    # thì cũng CHƯA chứng minh được là không phải. Bản cũ vi phạm chính nguyên
    # tắc nó viết ra.
    #
    # Nên chỉ chặn khi có nguồn KHÔNG giải thích được bằng phụ đề tay: một
    # track ASR mà kênh không hề tải lên thì chỉ có thể đến từ audio.
    ma_that = {_tach(k)[0] for k in that}
    nguon = {n for _, n in map(_tach, tu) if n}
    ngoai = nguon - ma_that
    if ngoai and 'ja' not in ngoai:
        return (SOURCE_PERMANENT,
                f'NON_JAPANESE_SOURCE: có track ASR {"/".join(sorted(ngoai))} '
                f'mà kênh KHÔNG tự tải lên ⇒ YouTube nghe ra '
                f'{"/".join(sorted(ngoai))}, không phải tiếng Nhật')
    if meta and meta not in ('na', 'none') and not meta.startswith('ja'):
        return (SOURCE_PERMANENT,
                f'NON_JAPANESE_SOURCE: siêu dữ liệu language={meta}')

    return (NEEDS_ASR,
            'không có track ja nào và không có bằng chứng nào nói audio KHÔNG '
            'phải tiếng Nhật — để Whisper ở máy nhà tự nhận diện')
