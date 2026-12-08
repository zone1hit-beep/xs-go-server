#!/usr/bin/env python3
"""Cổng QA xác định cho bản dịch — không dùng AI để chấm AI.

Nguyên tắc: mọi thứ ở đây phải *đo được* và cho cùng kết quả mỗi lần chạy.
Chấm chất lượng bằng một model khác chỉ đẩy vấn đề sang chỗ khác.

Mỗi hàm trả về (đạt, lý_do). Lý do phải nói rõ SAI Ở ĐÂU, vì báo cáo cuối cùng
sẽ được đọc bởi người phải quyết có bật provider đó lên hay không.
"""
from __future__ import annotations

import re
import unicodedata
from collections import Counter

def _ve_ascii(s: str) -> str:
    """Đưa MỌI hệ chữ số Unicode về ASCII trước khi so.

    Miến ၂၅,၀၀၀ · Nepal २५,००० · Bengal ২৫,০০০ đều là 25.000. Bản đầu của tôi
    chỉ bắt `[0-9０-９]`, nên mọi bản dịch sang chữ phi-Latinh bị báo "mất số" —
    nhóm tiền tiếng Miến tụt xuống 0% trong khi model dịch ĐÚNG. Đây là lỗi thứ
    ba cùng loại: bộ kiểm phạt model vì nó làm đúng.
    """
    return ''.join(str(unicodedata.digit(c)) if c.isdigit() and not c.isascii()
                   else c for c in s)


SO = re.compile(r'[0-9]')
# Nhóm chữ số liền nhau, đã bỏ dấu phân cách -> so sánh được giữa các ngôn ngữ.
CUM_SO = re.compile(r'[0-9][0-9,，.．]*')

NHAT = re.compile(r'[぀-ヿ一-鿿]')
# Mỗi locale có vùng chữ riêng. Lẫn chữ của locale khác = hỏng, không phải "phong cách".
CHU_VIET = {
    'vi': re.compile(r'[a-zA-Zàáâãèéêìíòóôõùúýăđĩũơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ]', re.I),
    'id': re.compile(r'[a-zA-Z]'),
    'my': re.compile(r'[က-႟]'),          # Myanmar
    'ne': re.compile(r'[ऀ-ॿ]'),          # Devanagari
    'si': re.compile(r'[඀-෿]'),          # Sinhala
    'bn': re.compile(r'[ঀ-৿]'),          # Bengali
    'fil': re.compile(r'[a-zA-Z]'),
}
# Chữ TUYỆT ĐỐI không được xuất hiện ở locale này (nhiễm chéo).
CAM = {
    'my': [('Tamil', re.compile(r'[஀-௿]')),
           ('Devanagari', re.compile(r'[ऀ-ॿ]')),
           ('Hán', re.compile(r'[一-鿿]'))],
    'ne': [('Myanmar', re.compile(r'[က-႟]')),
           ('Bengali', re.compile(r'[ঀ-৿]')),
           ('Hán', re.compile(r'[一-鿿]'))],
    'si': [('Tamil', re.compile(r'[஀-௿]')),
           ('Devanagari', re.compile(r'[ऀ-ॿ]'))],
    'bn': [('Devanagari', re.compile(r'[ऀ-ॿ]')),
           ('Hán', re.compile(r'[一-鿿]'))],
    'vi': [('Hán', re.compile(r'[一-鿿]')), ('Kana', re.compile(r'[぀-ゟ゠-ヿ]'))],
    'id': [('Hán', re.compile(r'[一-鿿]')), ('Kana', re.compile(r'[぀-ゟ゠-ヿ]'))],
    'fil': [('Hán', re.compile(r'[一-鿿]')), ('Kana', re.compile(r'[぀-ゟ゠-ヿ]'))],
}


# Đơn vị số đếm của tiếng Nhật. `5万円` = 50.000 yên — model dịch thành 50.000
# là ĐÚNG, không phải bịa. Bản đầu của tôi không biết điều này và trừ điểm hàng
# loạt vì model dịch đúng; nhóm "tiền" tụt xuống 0–62% một cách oan uổng.
DON_VI_NHAT = [('億', 100_000_000), ('万', 10_000), ('千', 1_000), ('百', 100)]
_CUM_DON_VI = re.compile(r'([0-9]+(?:[.][0-9]+)?)\s*([億万千百])')
# Số trần đứng NGAY sau một đơn vị: phần cộng thêm của con số ghép kiểu
# `1万2000`. Không cho khoảng trắng — `1万 2000` là hai con số rời.
#
# `(?![0-9]*[億万千百])`: số MANG đơn vị không phải số trần. Thiếu chặn này thì
# `1万2千` ra `10002` — nuốt mất chữ số 2 của `2千` rồi cộng nhầm thành 2.
_SO_TRAN_SAU = re.compile(r'([0-9]+)(?![0-9]*[億万千百])')


# `割` = MỘT PHẦN MƯỜI. `9割` = 90%, `3割引` = giảm 30%. Đây là đơn vị đếm
# thật của tiếng Nhật, và mọi tiếng đích viết nó ra thành phần trăm.
#
# Để RIÊNG, không nhét vào `_CUM_DON_VI`: hàm đó nuôi phép "số bị đơn vị nuốt"
# trong `giu_so`, và `9割` thì chữ số 9 vẫn có quyền xuất hiện nguyên vẹn
# ("chín phần mười"). Gộp vào sẽ nới cổng tiền — chỗ đắt nhất của bộ kiểm.
_PHAN_MUOI = re.compile(r'([0-9]+)\s*割')


def _no_phan_muoi(s: str) -> list[str]:
    """`9割` → `90`. Chỉ dùng cho câu NGUỒN tiếng Nhật."""
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    ra = []
    for m in _PHAN_MUOI.finditer(s):
        try:
            ra.append(str(int(m.group(1)) * 10))
        except ValueError:
            continue
    return ra


def _no_don_vi(s: str) -> list[str]:
    """Trả các giá trị đã nhân đơn vị: `5万` → `50000`, `1億` → `100000000`."""
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    ra = []
    for m in _CUM_DON_VI.finditer(s):
        try:
            n = float(unicodedata.normalize('NFKC', m.group(1)).replace('．', '.'))
        except ValueError:
            continue
        for ky, he in DON_VI_NHAT:
            if m.group(2) == ky:
                ra.append(str(int(n * he)))
                break
    return ra


def _ghep_don_vi(s: str) -> list[str]:
    """Cộng các cụm đơn vị đứng LIỀN NHAU: `1万2千` → `12000`.

    Vì sao cần: `_no_don_vi` tách ra `10000` và `2000`, nên bản dịch viết
    `12.000` — cách viết ĐÚNG và tự nhiên nhất ở mọi tiếng đích — bị báo vừa
    "mất số" vừa "bịa số" cùng lúc. Đo được 30/8 trên câu
    「この商品は1万2千円です」: ba thứ tiếng bị loại oan vì đúng lỗi này.

    Trả các TỔNG của từng chuỗi cụm liền nhau, không trả tổng của cả câu — hai
    con số ở hai mệnh đề khác nhau thì cộng lại là vô nghĩa.
    """
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    ra, tong, cuoi = [], 0, None
    for m in _CUM_DON_VI.finditer(s):
        try:
            n = float(unicodedata.normalize('NFKC', m.group(1)).replace('．', '.'))
        except ValueError:
            continue
        he = next((h for k, h in DON_VI_NHAT if m.group(2) == k), None)
        if he is None:
            continue
        # Liền nhau = cụm này bắt đầu ngay chỗ cụm trước kết thúc, và đơn vị
        # NHỎ DẦN (万 rồi 千 rồi 百). 二千 sau 一万 là ghép; 3千 ở câu sau thì không.
        if cuoi is not None and m.start() == cuoi and he < truoc_he:
            tong += int(n * he)
        else:
            if tong:
                ra.append(str(tong))
            tong = int(n * he)
        cuoi, truoc_he = m.end(), he
        # Số TRẦN ngay sau đơn vị cũng là phần của con số ghép.
        #
        # `1万2000円` = 12.000 yên. Bản trước chỉ ghép ĐƠN VỊ với ĐƠN VỊ
        # (`1万2千`), nên `2000` — không mang đơn vị — không bao giờ được cộng
        # vào, và mọi bản dịch viết "12.000" (cách viết đúng và tự nhiên nhất
        # ở mọi tiếng đích) bị báo VỪA mất số VỪA bịa số cùng lúc. Đo 24/9:
        # 251 trong 382 ô đang treo là vì đúng lỗi này.
        sau = _SO_TRAN_SAU.match(s, m.end())
        if sau:
            try:
                phan = int(_ve_ascii(unicodedata.normalize('NFKC',
                                                           sau.group(1))))
            except ValueError:
                phan = None
            # Chỉ ghép khi phần sau NHỎ HƠN đơn vị: `1万 20000` là hai con số
            # rời, không phải một con số ghép.
            if phan is not None and 0 < phan < he:
                tong += phan
                cuoi, truoc_he = sau.end(), 1
    if tong:
        ra.append(str(tong))
    return [x for x in ra if x not in _no_don_vi(s)]


def _so_tran_bi_nuot(s: str) -> list[str]:
    """Số TRẦN đã bị nuốt vào một con số ghép: `2000` trong `1万2000`.

    Cần riêng vì `_no_don_vi` chỉ biết những số CÓ đơn vị. Khi bản dịch viết
    tổng (`12000`), cổng bỏ phần `10000` nhưng vẫn đòi `2000` — con số đã nằm
    sẵn trong cái tổng đó. Đo 24/9: 251 trong 382 ô treo là vì đúng chỗ này.
    """
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    ra = []
    for m in _CUM_DON_VI.finditer(s):
        he = next((h for k, h in DON_VI_NHAT if m.group(2) == k), None)
        if he is None:
            continue
        sau = _SO_TRAN_SAU.match(s, m.end())
        if not sau:
            continue
        try:
            phan = int(sau.group(1))
        except ValueError:
            continue
        if 0 < phan < he:
            ra.append(sau.group(1))
    return ra


def _chuan_so(s: str, nhat: bool = False) -> list[str]:
    """Rút các con số, bỏ dấu phân cách và đưa chữ số toàn rộng về ASCII.

    `25,000` và `25000` là một. `２５` và `25` cũng vậy. Không chuẩn hoá thì
    validator sẽ báo sai hàng loạt vì khác cách viết chứ không phải khác số.
    """
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    # Giờ đồng hồ: `3:00` và `3` là CÙNG một giờ, còn `3:30` là giờ 3 phút 30.
    # Không chuẩn hoá thì `3時` dịch thành "3:00" bị báo là bịa ra số "00" —
    # tức là phạt model vì viết giờ đúng quy ước của tiếng đích.
    s = re.sub(r'\b(\d{1,2}):00\b', r'\1', s)
    s = re.sub(r'\b(\d{1,2}):(\d{2})\b', r'\1 \2', s)
    # Tiếng Indonesia viết giờ bằng DẤU CHẤM: "pukul 11.30" = 11 giờ 30.
    #
    # Ca thật trong dữ liệu bị loại 12/10: `11時半` → "sekitar pukul 11.30".
    # Không tách thì `11.30` bị đọc là MỘT số thập phân, nên vừa báo mất `30`
    # vừa báo bịa `11.30`.
    #
    # `[0-5]\d` chặn ở phút hợp lệ, nên `1.75` hay `3.99` vẫn là số thập phân.
    # Vẫn còn một vùng mờ thật: `1.50` có thể là "một rưỡi" mà cũng có thể là
    # một giờ rưỡi. Chọn đọc thành giờ vì ca giờ đo được trên production, còn
    # ca thập phân `.50` thì chưa gặp lần nào — và test dưới canh để nếu nó
    # xuất hiện thì vỡ ngay chứ không âm thầm.
    s = re.sub(r'\b(\d{1,2})\.([0-5]\d)\b', r'\1 \2', s)
    # `N時半` = N giờ 30 phút. Mọi tiếng đích viết ra chữ số 30, nên không nở
    # `半` ở đây là phạt model vì nó quy đổi ĐÚNG.
    #
    # Đo 12/10/2026: 111 ô "bịa số" vì `11時半` dịch thành "11 giờ 30" —
    # cổng không thấy `30` trong câu gốc nên gọi nó là số bịa.
    s = re.sub(r'(?<![0-9])([0-9]{1,2})\s*時半', r'\1 30', s)
    # `N時間半` = N tiếng rưỡi — cũng ra "30 phút" ở nhiều bản dịch.
    s = re.sub(r'(?<![0-9])([0-9]{1,2})\s*時間半', r'\1 30', s)
    ra = _so_tho(s, nhat=nhat)
    # Cộng thêm giá trị đã nở đơn vị, để `5万` khớp được với `50000`,
    # và tổng của các cụm liền nhau, để `1万2千` khớp được với `12000`.
    ra.extend(_no_don_vi(s))
    ra.extend(_ghep_don_vi(s))
    if nhat:
        ra.extend(_no_phan_muoi(s))
    return ra


def _so_tho(s: str, nhat: bool = False) -> list[str]:
    """Các cụm chữ số VIẾT THẲNG trong câu, chưa nở đơn vị. Giữ cả trùng lặp:
    `20人が20万円` có HAI lần "20", và đếm được mới phân biệt được lần nào bị
    đơn vị nuốt."""
    ra = []
    for m in CUM_SO.findall(s):
        t = unicodedata.normalize('NFKC', m)
        t = re.sub(r'[,，.．](?=\d{3}\b)', '', t)   # bỏ dấu phân cách hàng nghìn
        # Dấu PHẨY thập phân = dấu CHẤM thập phân.
        #
        # Đo production 12/10/2026: 159 ô bị báo "mất số" + 111 ô "bịa số" vì
        # `1.5tから2tの間` dịch thành "1,5t dan 2t" (Indo) / "1,5t và 2t" (Việt)
        # — cả hai ĐÚNG, vì hai tiếng đó dùng dấu phẩy làm dấu thập phân. Cổng
        # so mặt chữ nên thấy `1.5` ở gốc, `1,5` ở dịch rồi phạt HAI lần cùng
        # một cách viết đúng.
        #
        # Chạy SAU bước bỏ phân cách hàng nghìn, nên `1,500` đã thành `1500`
        # trước khi tới đây — không có đường nào biến hàng nghìn thành thập phân.
        #
        # …nhưng CHỈ ở phía BẢN DỊCH. Tiếng Nhật không dùng phẩy làm dấu thập
        # phân (nó dùng dấu chấm), nên `２，３か月` là "hai, ba tháng" — phẩy
        # toàn phần ở đó là dấu LIỆT KÊ.
        #
        # Đo production 7/12/2026 (job #1684, ô v592-s97-ad0210da97): câu
        # `２，３か月ぐらい前` làm cổng đòi bản dịch phải có "2.3". Cả ba bản
        # vi/my/ne đều viết "2, 3" — ĐÚNG — và đều bị loại. Ô trượt ≥6 lần nên
        # bị TREO; worker quay vòng hàng giờ mà không giảm được ô nào, nhìn log
        # thì vẫn "đang chạy".
        if nhat:
            # Tiếng Nhật nhóm chữ số theo BỐN (hàng 万), không chỉ theo ba:
            # `1,0000円` = 10.000 yên. Đo production 7/12/2026 (video 379 ord
            # 65): luật bỏ phân cách chỉ nhận `\d{3}` nên con số đó không bao
            # giờ ghép lại được, và ô kẹt đủ 6 lần để bị treo.
            t = re.sub(r'[,，](?=\d{4}\b)', '', t)
            phan = [x for x in re.split(r'[,，、]', t) if x]
        else:
            phan = [re.sub(r'(?<=\d)[,，](?=\d)', '.', t)]
        for x in phan:
            x = x.rstrip('.,，．')
            if x:
                ra.append(x)
    return ra


# Chữ số đứng ngay trước `月` = SỐ THÁNG. Mọi tiếng đích viết tháng bằng TÊN
# (October · अक्टोबर · ဒီဇင်ဘာ), nên chữ số ấy biến mất là ĐÚNG.
#
# `12ヶ月`/`12か月` là "12 tháng" (khoảng thời gian) — số đó PHẢI còn. Chúng
# không khớp mẫu này vì `ヶ`/`か` chen giữa chữ số và `月`.
THANG_NHAT = re.compile(r'(?<![0-9])([0-9]{1,2})月')

# Thang đếm của các tiếng đích. `800万` = 8.000.000 viết thành "8 triệu": chữ
# số là phần ĐỊNH TRỊ, chữ mang phần thang. Không có 10^4 vì `万` không phải
# thang của tiếng nào trong bảy tiếng đích — để nó vào là mở cổng cho
# `20万円` → "20 yên".
THANG_DICH = (1_000, 100_000, 1_000_000, 10_000_000, 1_000_000_000)


def _dinh_tri(gia_tri: str, dich: set[str]) -> bool:
    """Bản dịch có viết `gia_tri` bằng định-trị-cộng-chữ không?

    `150000` → "150 ribu" (150 × 10³) · `1000000` → "१० लाख" (10 × 10⁵) ·
    `8000000` → "8 triệu" (8 × 10⁶). Chỉ nhận khi phép chia CHIA HẾT, nên
    `200000` không bao giờ khớp được với `2000`.
    """
    try:
        v = int(gia_tri)
    except ValueError:
        return False
    for t in THANG_DICH:
        if v % t == 0 and str(v // t) in dich:
            return True
        # Định trị có PHẦN THẬP PHÂN cũng là định trị: `514万人` = 5.140.000,
        # và "5,14 triệu" là cách viết tự nhiên nhất ở tiếng Việt lẫn Indo.
        #
        # Đo production 7/12/2026 (video 308 ord 828/842): phép chia hết bỏ
        # mất đúng những con số có phần lẻ, nên ô bị phạt HAI lần — vừa "mất
        # 5140000" vừa "bịa 5.14" — cho cùng một cách dịch đúng.
        #
        # Chặn ở `>= 1`: dưới mức đó định trị không còn là số người ta đọc
        # thành lời, và mở ra thì mỗi con số sẽ khớp được với hàng loạt chuỗi
        # lẻ khác. Giữ `196人` ≠ `196万人`: 1.960.000 không sinh ra được "196".
        thuong = v / t
        if thuong >= 1:
            if f'{thuong:.6f}'.rstrip('0').rstrip('.') in dich:
                return True
    return False


def _so_gan_don_vi(s: str) -> list[str]:
    """Chữ số ĐỨNG NGAY TRƯỚC một đơn vị đếm Nhật: `20万` → `20`."""
    s = _ve_ascii(unicodedata.normalize('NFKC', s))
    return [unicodedata.normalize('NFKC', m.group(1)).replace('．', '.')
            for m in _CUM_DON_VI.finditer(s)]


# --- từng cổng ---------------------------------------------------------------

def rong(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    return (bool(vi.strip()), '' if vi.strip() else 'bản dịch rỗng')


def con_chu_nhat(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Sót chữ Nhật trong bản dịch = model bỏ dở, hoặc chép lại câu gốc."""
    if NHAT.search(vi):
        return False, f'còn chữ Nhật: {NHAT.findall(vi)[:5]}'
    return True, ''


def chep_nguyen(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    return (vi.strip() != jp.strip(), '' if vi.strip() != jp.strip()
            else 'chép nguyên câu gốc, không dịch')


def dung_chu_viet(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    r = CHU_VIET.get(locale)
    if r and not r.search(vi):
        return False, f'không có ký tự nào thuộc hệ chữ của {locale}'
    return True, ''


# Dấu câu DÙNG CHUNG giữa các hệ chữ Ấn Độ. `।` (danda) và `॥` nằm trong khối
# Unicode Devanagari nhưng được cả Bengali, Assamese, Nepali… dùng làm dấu chấm.
# Không loại ra thì một câu Bengali viết đúng sẽ bị báo "nhiễm chữ Devanagari".
DAU_CHUNG_AN = '।॥'


def nhiem_chu_khac(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    sach = ''.join(c for c in vi if c not in DAU_CHUNG_AN)
    for ten, r in CAM.get(locale, []):
        if r.search(sach):
            return False, f'nhiễm chữ {ten}: {r.findall(sach)[:5]}'
    return True, ''


def giu_so(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Con số trong câu gốc phải còn nguyên trong bản dịch.

    Đây là cổng quan trọng nhất với XS GO: 20.000 yên biến thành 2.000 là
    học viên hiểu sai tiền, và không ai phát hiện được bằng mắt thường khi
    duyệt hàng nghìn câu.

    Chỉ xét số từ 2 chữ số: số nhỏ được viết thành chữ ("một", "hai") là bình
    thường ở mọi ngôn ngữ đích.
    """
    goc = [s for s in _chuan_so(jp, nhat=True) if len(s) >= 2]
    if not goc:
        return True, ''
    dich = set(_chuan_so(vi))
    # `20万円` dịch thành `200000` là ĐÚNG — và là cách viết tự nhiên nhất ở mọi
    # tiếng đích: chữ số gốc "20" biến mất theo đúng phép nở đơn vị. Đòi lại
    # "20" là phạt model vì nó dịch đúng; worker từng kẹt 40 vòng ở đúng một ô
    # vì lỗi này, nên video mới không bao giờ tới lượt.
    #
    # Chỉ bỏ khi MỌI lần xuất hiện của con số đó đều gắn đơn vị: ở `20人が20万円`
    # thì "20" của "20人" vẫn phải còn trong bản dịch. Giá trị đã nở
    # (`200000`) vẫn nằm trong `goc`, nên cổng không hề lỏng đi.
    tho = Counter(_so_tho(_ve_ascii(unicodedata.normalize('NFKC', jp)), nhat=True))
    gan = Counter(_so_gan_don_vi(jp))
    nuot = {t for t, n in tho.items() if gan.get(t, 0) >= n}
    goc = [s for s in goc if s not in nuot]
    if not goc:
        return True, ''
    # `1万2千` viết được thành `12000`, hoặc thành `10000` + `2000`. Cả hai cách
    # đều đúng, nên hai bên TƯƠNG ĐƯƠNG: có bên nào cũng coi như đủ.
    ghep = set(_ghep_don_vi(jp))
    phan = set(_no_don_vi(jp))
    if ghep & dich:
        # Có tổng ⇒ khỏi đòi phần. Kể cả phần TRẦN (`2000` trong `1万2000`):
        # nó đã nằm sẵn trong cái tổng, đòi lại là phạt model vì viết đúng.
        bo = phan | set(_so_tran_bi_nuot(jp))
        goc = [s for s in goc if s not in bo]
    elif phan and phan <= dich:
        goc = [s for s in goc if s not in ghep]      # có đủ phần ⇒ khỏi đòi tổng
    # Chữ số THÁNG được phép vắng mặt — tiếng đích viết tháng bằng tên.
    thang = set(THANG_NHAT.findall(jp))
    goc = [s for s in goc if s not in thang]
    # Giá trị đã nở có thể được viết bằng định trị + chữ thang của tiếng đích.
    goc = [s for s in goc if not _dinh_tri(s, dich)]
    thieu = [s for s in goc if s not in dich]
    if thieu:
        return False, f'mất/sai số: {thieu} (bản dịch có {sorted(dich) or "không có số"})'
    return True, ''


def khong_bia_so(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Bản dịch KHÔNG được chứa con số mà câu gốc không có.

    Thiếu cổng này thì `giu_so` chỉ canh một chiều: nó bắt được 25.000 → 2.000
    nhưng bỏ lọt việc model tự đẻ ra một con số.

    Bắt được thật ở pilot Sinhala: 「オンラインで買うことにしました」(không có số
    nào) ra thành `මුළු 123 ක් …` — model bịa "123". Với app học, một con số bịa
    còn nguy hơn một câu dịch vụng: học viên không có cách nào biết nó sai.
    """
    goc = set(_chuan_so(jp, nhat=True))
    # Cổng này phải nới ĐỐI XỨNG với `giu_so`, nếu không thì vá một bên là
    # bên kia chặn: `15万人` → "150 ribu" vừa bị báo mất `150000` vừa bị báo
    # bịa `150`. Cùng một cách viết đúng, hai cổng cùng phạt.
    them = [s for s in _chuan_so(vi)
            if len(s) >= 2 and s not in goc
            and not any(_dinh_tri(g, {s}) for g in goc)]
    if them:
        return False, f'bịa thêm số không có trong câu gốc: {them}'
    return True, ''


# `時` là GIỜ ĐỒNG HỒ, nhưng `時間` là KHOẢNG thời gian — hai thứ khác nhau.
#
# Đo 12/10/2026: 20 ô bị báo "sai giờ" vì `1時間あたり23件` ("khoảng 23 ca mỗi
# giờ") bị đọc thành "1 giờ", rồi cổng thấy bản dịch có `23` và kết luận dịch
# sai giờ. Bản dịch "Tapi rata-rata sekitar 23 kasus per jam." hoàn toàn đúng.
#
# `(?!間)` là cả bản vá: `11時半` vẫn là giờ, `1時間` thì không.
GIO_NHAT = re.compile(r'([0-9]{1,2})\s*時(?!間)')


def gio_dung(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Giờ trong câu gốc phải đúng giờ trong bản dịch.

    Cổng riêng vì `giu_so` cố ý bỏ qua số MỘT chữ số — số nhỏ hay được viết
    thành chữ ("ba giờ") ở tiếng đích, và bắt chúng thì báo sai hàng loạt.
    Nhưng đúng vì thế mà `3時` dịch thành `4:00` lọt lưới: cả 3 lẫn 4 đều một
    chữ số.

    Cách bắt hẹp: CHỈ xét khi bản dịch có viết giờ bằng SỐ. Viết bằng chữ thì
    bỏ qua — đó là cách viết hợp lệ, không phải lỗi.

    Đo được 30/8: lỗ này trước đây bị che bởi một lỗi khác (số "00" trong
    "4:00" bị coi là bịa số). Gỡ lỗi kia ra thì lỗ hổng lộ nguyên hình — một lý
    do sai đang cho ra kết quả đúng.
    """
    gio_goc = {str(int(g)) for g in GIO_NHAT.findall(_ve_ascii(
        unicodedata.normalize('NFKC', jp)))}
    if not gio_goc:
        return True, ''
    so_dich = set(_chuan_so(vi))
    if not so_dich:
        return True, ''       # viết giờ bằng chữ — hợp lệ
    if gio_goc & so_dich:
        return True, ''
    return False, f'sai giờ: câu gốc {sorted(gio_goc)} giờ, bản dịch có {sorted(so_dich)}'


PHAN_TRAM = re.compile(r'[0-9]+\s*[%％]')
# Chữ Latinh viết hoa giữa câu — dấu hiệu tên riêng ở bản dịch chữ phi-Latinh.
# --- PHIÊN ÂM KANA → CHỮ LATINH -------------------------------------------
#
# Vì sao cần: 369 ô bị loại "bịa fact" trong 7 ngày (đo 12/10/2026), và 43 ô
# trong đó có câu gốc CHỈ HIRAGANA — tức phiên âm kiểm được CHẮC CHẮN:
#
#     こんにちは、さおりです。 → "Saori"   phiên âm ĐÚNG
#     おーこー               → "Oko"     phiên âm ĐÚNG
#
# Với my/ne/si/bn (chữ không Latinh), tên người Nhật BUỘC PHẢI phiên âm — để
# nguyên chữ Nhật còn tệ hơn. Cổng đang phạt đúng việc làm đúng.
#
# 335 ô còn lại có CHỮ HÁN và KHÔNG kiểm được bằng cách này — cố ý không nới,
# vì trong đó có lỗi THẬT: `千冬` → "Chidori" (đọc đúng là Chifuyu). Nới theo
# chữ Hán là thả lọt lỗi thật.
_ROMAJI = {
    'きゃ': 'kya', 'きゅ': 'kyu', 'きょ': 'kyo', 'しゃ': 'sha', 'しゅ': 'shu',
    'しょ': 'sho', 'ちゃ': 'cha', 'ちゅ': 'chu', 'ちょ': 'cho', 'にゃ': 'nya',
    'にゅ': 'nyu', 'にょ': 'nyo', 'ひゃ': 'hya', 'ひゅ': 'hyu', 'ひょ': 'hyo',
    'みゃ': 'mya', 'みゅ': 'myu', 'みょ': 'myo', 'りゃ': 'rya', 'りゅ': 'ryu',
    'りょ': 'ryo', 'ぎゃ': 'gya', 'ぎゅ': 'gyu', 'ぎょ': 'gyo', 'じゃ': 'ja',
    'じゅ': 'ju', 'じょ': 'jo', 'びゃ': 'bya', 'びゅ': 'byu', 'びょ': 'byo',
    'ぴゃ': 'pya', 'ぴゅ': 'pyu', 'ぴょ': 'pyo',
    'あ': 'a', 'い': 'i', 'う': 'u', 'え': 'e', 'お': 'o',
    'か': 'ka', 'き': 'ki', 'く': 'ku', 'け': 'ke', 'こ': 'ko',
    'さ': 'sa', 'し': 'shi', 'す': 'su', 'せ': 'se', 'そ': 'so',
    'た': 'ta', 'ち': 'chi', 'つ': 'tsu', 'て': 'te', 'と': 'to',
    'な': 'na', 'に': 'ni', 'ぬ': 'nu', 'ね': 'ne', 'の': 'no',
    'は': 'ha', 'ひ': 'hi', 'ふ': 'fu', 'へ': 'he', 'ほ': 'ho',
    'ま': 'ma', 'み': 'mi', 'む': 'mu', 'め': 'me', 'も': 'mo',
    'や': 'ya', 'ゆ': 'yu', 'よ': 'yo',
    'ら': 'ra', 'り': 'ri', 'る': 'ru', 'れ': 're', 'ろ': 'ro',
    'わ': 'wa', 'ゐ': 'i', 'ゑ': 'e', 'を': 'o', 'ん': 'n',
    'が': 'ga', 'ぎ': 'gi', 'ぐ': 'gu', 'げ': 'ge', 'ご': 'go',
    'ざ': 'za', 'じ': 'ji', 'ず': 'zu', 'ぜ': 'ze', 'ぞ': 'zo',
    'だ': 'da', 'ぢ': 'ji', 'づ': 'zu', 'で': 'de', 'ど': 'do',
    'ば': 'ba', 'び': 'bi', 'ぶ': 'bu', 'べ': 'be', 'ぼ': 'bo',
    'ぱ': 'pa', 'ぴ': 'pi', 'ぷ': 'pu', 'ぺ': 'pe', 'ぽ': 'po',
    'ぁ': 'a', 'ぃ': 'i', 'ぅ': 'u', 'ぇ': 'e', 'ぉ': 'o',
    'ゃ': 'ya', 'ゅ': 'yu', 'ょ': 'yo', 'ー': '-', '・': '',
}
_CUM_KANA = re.compile(r'[ぁ-ゟ゠-ヿー]{2,}')


def _kata_sang_hira(s: str) -> str:
    return ''.join(chr(ord(c) - 0x60) if '\u30a1' <= c <= '\u30f6' else c
                   for c in s)


def romaji_kana(kana: str) -> set[str]:
    """Mọi cách viết Latinh HỢP LÝ của một đoạn kana.

    Trả về một TẬP vì nguyên âm dài có nhiều quy ước cùng đúng: `おーこー` viết
    được là "oko", "ooko", "okoo", "ōkō"… Không chọn một quy ước rồi bắt model
    theo — đó chính là kiểu khắt khe đã loại oan bốn lần trước.
    """
    h = _kata_sang_hira(kana)
    ra, i = [], 0
    while i < len(h):
        hai = h[i:i + 2]
        if hai in _ROMAJI:
            ra.append(_ROMAJI[hai]); i += 2; continue
        c = h[i]
        if c == 'っ':                      # phụ âm đôi
            nxt = h[i + 1:i + 3]
            am = _ROMAJI.get(nxt) or _ROMAJI.get(h[i + 1:i + 2]) or ''
            if am:
                ra.append(am[0])
            i += 1; continue
        ra.append(_ROMAJI.get(c, ''))
        i += 1
    tho = ''.join(ra)
    bien = {tho, tho.replace('-', ''), re.sub(r'(.)-', r'\1\1', tho),
            tho.replace('-', 'u'), tho.replace('-', 'h')}
    # Nguyên âm dài viết bằng kana (`ろう`, `ゅう`) thường RÚT khi sang chữ
    # Latinh: 万次郎 = まんじろう → "Manjiro", 新一郎 → "Shinichiro". Không nhận
    # cả hai dạng thì chính cách viết phổ biến nhất bị gọi là bịa.
    bien |= {re.sub(r'ou\b', 'o', b) for b in list(bien)}
    bien |= {b.replace('ou', 'o') for b in list(bien)}
    bien |= {b.replace('uu', 'u') for b in list(bien)}
    # `ん` trước phụ âm hay được viết `m`; `shinichiro`/`shin'ichiro` đều gặp.
    bien |= {b.replace("'", '') for b in bien}
    bien |= {b.replace('n', 'm', 1) for b in bien if 'n' in b}
    return {b for b in bien if b}


TEN_LATINH = re.compile(r'\b[A-Z][a-zA-Z]{2,}\b')
LATINH_DICH = {'my', 'ne', 'si', 'bn'}   # locale KHÔNG dùng chữ Latinh


def khong_bia_fact(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Chặn model tự bịa thêm dữ kiện.

    PHẠM VI — nói rõ để không ai tưởng cổng này bắt được mọi thứ:
      • BẮT ĐƯỢC: phần trăm mới; tên riêng chữ Latinh mới ở locale dùng chữ
        phi-Latinh (my/ne/si/bn).
      • Số bịa thêm do `khong_bia_so` lo.
      • KHÔNG BẮT ĐƯỢC: thực thể bịa viết bằng chính chữ của locale đích
        (ví dụ model thêm một địa danh viết bằng chữ Miến). Việc đó cần NER
        đa ngữ, không phải regex — ghi thành việc còn thiếu.

    Diễn giải lại câu (paraphrase) KHÔNG bị coi là vi phạm: cổng chỉ xét dữ
    kiện đo được, không xét cách diễn đạt.
    """
    # `9割` là phần trăm viết bằng đơn vị đếm Nhật — bản dịch ghi "90%" không
    # bịa thêm dữ kiện nào, nó chỉ đổi cách viết.
    goc_pt = (len(PHAN_TRAM.findall(_ve_ascii(jp)))
              + len(_PHAN_MUOI.findall(_ve_ascii(jp))))
    if len(PHAN_TRAM.findall(_ve_ascii(vi))) > goc_pt:
        return False, 'bịa thêm phần trăm không có trong câu gốc'
    if locale in LATINH_DICH:
        # Katakana là hệ chữ tiếng Nhật dùng cho tên riêng/từ nước ngoài.
        # `リール` → "Reels", `クールハーク` → "Coolhark" (Kool Herc) là chuyển
        # tự NGƯỢC về nguyên gốc — đúng, không phải bịa. Câu gốc có katakana
        # thì không kết luận tên Latinh là bịa được.
        #
        # ĐÁNH ĐỔI: cổng yếu đi ở những câu vốn có katakana — nếu model bịa
        # thêm một tên Latinh ở đó thì lọt. Bắt đúng cần so chuyển tự
        # katakana↔Latinh, không phải regex. Ghi thành việc còn thiếu.
        if not re.search(r'[゠-ヿ]{2,}', jp):
            # So KHÔNG phân biệt hoa/thường.
            #
            # Đo 20/9 trên 1.206 ô đang treo: 113 ô — nguyên nhân ĐỨNG ĐẦU —
            # bị loại vì "bịa JLPT" trong khi câu gốc CÓ `jlpt`, chỉ khác
            # hoa/thường. ASR viết thường, bản dịch viết hoa theo cách gọi phổ
            # biến, và phép so từng ký tự kết luận là bịa. Cổng loại đúng bản
            # dịch tốt thì tệ hơn cổng bỏ sót: ô đó treo 7 ngày, và học viên
            # thấy tiếng Việt ở đúng chỗ đó.
            jp_thuong = jp.lower()
            # Thêm MỘT đường tha: token nào PHIÊN ÂM ĐÚNG một đoạn kana CÓ
            # THẬT trong câu gốc thì không phải bịa. Chỉ nới một chiều — không
            # thêm phép loại nào — nên không thể sinh ra loại oan mới.
            am = set()
            for cum in _CUM_KANA.findall(jp):
                am |= romaji_kana(cum)
                # Tên thường là một PHẦN của đoạn kana: `こんにちは、さおりです`
                # cho đoạn `さおりです`, mà tên chỉ là `さおり`.
                h = _kata_sang_hira(cum)
                for a in range(len(h)):
                    for b in range(a + 2, min(a + 9, len(h)) + 1):
                        am |= romaji_kana(h[a:b])
            moi = [t for t in set(TEN_LATINH.findall(vi))
                   if t.lower() not in jp_thuong and t.lower() not in am]
            if moi:
                return False, f'tên Latinh không có trong câu gốc: {moi[:4]}'
    return True, ''


def do_dai_hop_ly(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Bản dịch dài gấp bội câu gốc = dấu hiệu bịa thêm nội dung."""
    if len(vi) > max(len(jp) * 5, 80):
        return False, f'dài bất thường ({len(vi)} so với {len(jp)} ký tự) — nghi bịa thêm'
    return True, ''


def _do_lap(t: str) -> float:
    """Mức lặp của một đoạn: 0 = không đoạn nào trùng, →1 = lặp nhiều."""
    khuc = [x.strip() for x in re.split(r'[。．.!?！？]', t) if x.strip()]
    if len(khuc) < 3:
        return 0.0
    return 1 - len(set(khuc)) / len(khuc)


def khong_lap_vo_han(jp: str, vi: str, locale: str) -> tuple[bool, str]:
    """Model hỏng hay lặp một cụm tới hết token.

    NHƯNG phải so với câu GỐC. Phụ đề ASR của XS GO đầy tiếng đệm lặp:
    「の。え。調査です。ね。…はい。で。」 — bản dịch trung thực sẽ có "Ya." năm
    lần, và đó là DỊCH ĐÚNG chứ không phải model kẹt.

    Bản đầu chỉ đếm lặp ở đầu ra và đánh trượt cả 5 câu dài của Groq ở
    bn/ne/si/id — trong khi model dịch chuẩn. Cùng kiểu lỗi với bốn cái trước:
    phạt model vì nó bám sát nguồn.
    """
    lap_ra, lap_vao = _do_lap(vi), _do_lap(jp)
    # Chỉ báo khi đầu ra lặp NHIỀU HƠN HẲN đầu vào.
    if lap_ra > 0.5 and lap_ra > lap_vao + 0.25:
        return False, (f'lặp bất thường: mức lặp đầu ra {lap_ra:.2f} '
                       f'so với câu gốc {lap_vao:.2f}')
    # Cụm ngắn lặp nhiều lần VÀ đầu ra phình ra so với câu gốc.
    #
    # Điều kiện độ dài là thứ tách được hai ca: bản dịch trung thực dài xấp xỉ
    # câu gốc, còn model kẹt vòng lặp thì đẻ ra dài gấp bội từ một câu ngắn.
    t = vi.strip()
    if len(t) > max(len(jp) * 3, 24):
        for n in (2, 4, 6):
            if len(t) >= n * 4:
                cum = t[:n]
                if t.count(cum) >= 6:
                    return False, (f'lặp cụm {cum!r} {t.count(cum)} lần '
                                   f'và dài gấp {len(t)/max(len(jp),1):.1f}× câu gốc')
    return True, ''


CONG = [
    ('rỗng', rong),
    ('còn chữ Nhật', con_chu_nhat),
    ('chép nguyên bản', chep_nguyen),
    ('sai hệ chữ', dung_chu_viet),
    ('nhiễm chữ khác', nhiem_chu_khac),
    ('mất số', giu_so),
    ('bịa số', khong_bia_so),
    ('sai giờ', gio_dung),
    ('bịa fact', khong_bia_fact),
    ('dài bất thường', do_dai_hop_ly),
    ('lặp vô hạn', khong_lap_vo_han),
]


def co_chu(s: str) -> bool:
    """Câu nguồn có ký tự MANG NGHĨA (chữ hoặc số) nào không.

    Dấu câu, khoảng trắng, ký hiệu không tính.
    """
    return any(unicodedata.category(c)[0] in 'LN' for c in s)


def kiem(jp: str, vi: str, locale: str) -> tuple[bool, list[str]]:
    """Chạy hết mọi cổng. Trả (đạt, danh sách lý do trượt)."""
    # Nguồn không có chữ nào thì không có gì để dịch.
    #
    # Đo 20/9: 12 ô đang treo có câu gốc là đúng một dấu `。`. Model trả rỗng
    # (đúng), cổng `rỗng` loại, ô vào sổ đen, 7 ngày sau thử lại — một ô trong
    # số đó đã bị gọi 932 lần. Vòng lặp đó không bao giờ có kết cục khác, và
    # mỗi lượt là một lượt tải lên máy chủ dùng chung.
    #
    # Chỉ nới cho NGUỒN trơ, không nới cho bản dịch rỗng: câu có chữ mà dịch
    # ra rỗng vẫn phải trượt.
    if not co_chu(jp):
        return True, []
    loi = []
    for ten, f in CONG:
        ok, vi_sao = f(jp, vi, locale)
        if not ok:
            loi.append(f'{ten}: {vi_sao}')
    return (not loi), loi
