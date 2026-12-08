#!/usr/bin/env python3
"""Worker dịch MIỄN PHÍ chạy ở máy nhà.

Vòng đời một việc:

    /worker/jobs/claim            nhận việc, có hạn thuê
    /worker/video-jobs/<id>/source   đọc câu còn thiếu + vân tay nguồn
    (Groq free, lô 20 câu × 7 tiếng — đúng chính sách đã chứng nhận)
    bộ kiểm tất định                 loại từng món hỏng, KHÔNG nới để điểm đẹp
    /worker/video-jobs/<id>/translations   nộp phần ĐẠT
    /worker/jobs/<id>/heartbeat      giữ hạn thuê trong lúc chạy
    /worker/jobs/<id>/complete       đẩy sang CHỜ DUYỆT — KHÔNG publish

Ba điều cố ý KHÔNG có trong tệp này:

  • Không có đường nào tới AI trả tiền. Groq hết hạn mức thì việc dừng và trả
    về hàng đợi, chứ không âm thầm rơi sang Claude — tự động rơi về đường trả
    tiền nghĩa là tiền trôi mà không ai bấm nút nào cả.
  • Không publish. Worker dừng ở CHỜ DUYỆT; đưa video ra cho học viên là quyết
    định của sếp.
  • Không ghi thẳng vào DB. Mọi thứ đi qua API chính thức, để máy chủ còn kiểm
    lại được — worker là máy ở nhà, không phải nguồn tin cậy.

Chạy:

    export XSGO_SERVER_URL=https://xs-go-server.fly.dev
    source ~/.xsgo_secrets/translation_router.env   # GROQ_API_KEY
    export XSGO_WORKER_TOKEN=...                    # token worker
    python3 translate_worker.py --max-jobs 1        # bậc đầu của §15
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import batch  # noqa: E402
import canary  # noqa: E402
import providers as P  # noqa: E402
import registry as R  # noqa: E402
import router as RT  # noqa: E402
from rate_limiter import DieuTietToken, TranQuota  # noqa: E402
from validators import kiem  # noqa: E402

CHINH_SACH = '20x7'
# Nghỉ ngắn thì ĐỢI; nghỉ dài (hết lượt ngày) thì hoãn việc cho lượt sau.
CHO_TOI_DA_GIAY = 180
BO_KIEM = 'v1'
NGON_NGU = ['vi', 'my', 'ne', 'id']

# BỐN thứ tiếng production. Sếp THU si/bn/fil ngày 27/9/2026: "7 ngôn ngữ lâu
# quá".
#
# Ba lần đổi, và lần nào cũng sửa đúng dòng này thay vì bật/tắt bằng cờ lúc
# chạy — để luôn có diff nhìn được:
#
#   30/8  bốn tiếng. "KHÔNG có cờ để bật lại: muốn bật thì phải sửa file này."
#   4/9   bảy tiếng. Kèm cảnh báo: không nhà nào được chứng nhận cho ba tiếng
#         mới, nên sản lượng sẽ rất thấp.
#   27/9  bốn tiếng. Cảnh báo 4/9 đã thành số đo — trên bản sao KNOWN_GOOD
#         26/9: còn thiếu 38.035 ô cho bảy tiếng, mà 32.844 (86%) là si/bn/fil,
#         và 47/139 video còn treo đã xong cả bốn tiếng chính.
#
# Ô si/bn/fil đã dịch (80.665 ô) KHÔNG bị xoá. Cửa ghi phía máy chủ vẫn nhận cả
# bảy, nên mở lại là sửa đúng dòng này rồi khởi động lại.
LOC_CHINH = ['vi', 'my', 'ne', 'id']

# Không còn tiếng nào bị tắt theo lệnh. GIỮ danh sách rỗng thay vì xoá biến:
# `do_trang_thai.py` và test đang đọc nó, và một danh sách rỗng nói đúng sự
# thật hiện tại rõ hơn là một biến biến mất.
LOC_TAT_THEO_LENH: list[str] = []

# Cỡ lô. Đo ngày 30/8/2026 cho BỐN tiếng:
#   20×4 → model bỏ sót 2/20 câu (lệch ánh xạ) ⇒ TRƯỢT cổng §8
#   15×4 → 0 câu sót, 100% cả bốn tiếng, 2.989 token  ⇒ ĐẠT
#   10×4 → 0 câu sót, 100%, 2.053 token               ⇒ ĐẠT
#
# TRỞ LẠI 15 ngày 27/9 cùng lúc với việc thu về bốn tiếng.
#
# Con 9 là số THẬN TRỌNG đặt cho BẢY tiếng: đơn vị dịch mỗi mẻ là câu × tiếng,
# nên 15×7 = 105 đơn vị, gần gấp đôi mốc 60 đã chứng nhận — đúng vùng mà 20×4
# bắt đầu bỏ sót câu. 9×7 = 63 là mốc sát bằng chứng sạch nhất lúc ấy.
#
# Chạy bốn tiếng mà giữ 9 là tự bỏ 40% thông lượng không vì lý do nào: 15×4 =
# 60 đơn vị, ĐÚNG mốc đã đo sạch ngày 30/8. Đây là con số CÓ BẰNG CHỨNG, không
# phải con số lạc quan — và nó là phần thứ hai của việc sếp nói "lâu quá".
CAU_MOI_LO_CHINH = 15


# Nhịp tim: dấu thời gian + việc đang làm, ghi ra tệp cho bộ canh ngoài đọc.
#
# Vì sao cần dù đã có `KeepAlive` và chuông SIGALRM:
#
#   `KeepAlive` chỉ biết tiến trình CÒN hay MẤT. Ngày 16–17/9 worker treo 19
#   giờ 6 phút trong `_ssl__SSLSocket_read` — tiến trình còn sống nguyên, nên
#   launchd không đụng tới. Log cũng im vì `tail` chỉ xả khi tiến trình thoát.
#
#   Chuông SIGALRM vá được ca treo Ở LƯỢT GỌI MẠNG. Nhưng treo ở chỗ khác —
#   khoá tệp, vòng lặp không thoát, đĩa đầy — thì vẫn câm y như cũ.
#
# Nhịp tim ghi VIỆC ĐANG LÀM chứ không chỉ "còn sống": một tiến trình kẹt vẫn
# "còn sống", nên dấu hiệu duy nhất đáng tin là dấu thời gian CÓ TIẾN LÊN.
NHIP_TIM = os.path.expanduser('~/.xsgo_worker/dich_nhiptim')


def nhip_tim(dang_lam: str) -> None:
    """Đập một nhịp. Gọi ở mọi chỗ chứng minh có tiến triển."""
    try:
        with open(NHIP_TIM, 'w', encoding='utf-8') as f:
            json.dump({'luc': time.time(), 'pid': os.getpid(),
                       'dang_lam': dang_lam[:120]}, f)
    except Exception:                                          # noqa: BLE001
        pass   # Nhịp tim hỏng KHÔNG được làm chết việc dịch.


def _api(duong: str, method: str = 'GET', than: dict | None = None) -> tuple[int, dict]:
    goc = os.environ.get('XSGO_SERVER_URL', '').rstrip('/')
    token = os.environ.get('XSGO_WORKER_TOKEN', '')
    if not goc or not token:
        raise SystemExit('Thiếu XSGO_SERVER_URL hoặc XSGO_WORKER_TOKEN')
    data = json.dumps(than).encode() if than is not None else None
    req = urllib.request.Request(goc + duong, data=data, method=method, headers={
        'content-type': 'application/json',
        # Token đi ở header, KHÔNG bao giờ ở URL: URL lọt vào log truy cập,
        # log proxy, và lịch sử shell.
        'x-worker-token': token,
        'user-agent': 'xsgo-translate-worker/1.0',
    })
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {'error': raw[:200].decode('utf-8', 'replace')}


def chia_vua_tran(cau: list[dict], loc: list[str], tran: int) -> list[list[dict]]:
    """Chia lô sao cho MỖI mẻ vừa trần token/phút.

    Vì sao cần (sự cố 30/8, video 300): bộ điều tiết xin phép theo ƯỚC TÍNH
    token cho cả 7 tiếng. Với câu dài, ước tính một lô 20 câu là ~7.700 token,
    trong khi trần Groq free là 8.000/phút × biên 0.85 = 6.800. Điều kiện
    `ước tính ≤ trần` KHÔNG BAO GIỜ thoả, dù cửa sổ rỗng — bộ điều tiết chờ
    300 giây rồi báo "hết hạn mức", trong khi tài khoản còn 762/1000 lượt.

    Đo trên video 300: 2/47 lô rơi vào cảnh đó. Lô nào cũng đủ để chặn đứng cả
    video, vì worker dừng ngay tại lô đầu tiên không xin được.

    Lô quá to thì phải CHIA NHỎ, không phải bỏ cuộc. Trả danh sách các mẻ; mẻ
    một-câu-vẫn-quá-to thì vẫn trả (chỗ gọi tự quyết), vì chia nữa là vô nghĩa.
    """
    if not cau:
        return []
    ra: list[list[dict]] = []
    con = list(cau)
    while con:
        n = len(con)
        while n > 1:
            vao, out = batch.uoc_token(con[:n], loc)
            if vao + out <= tran:
                break
            # Giảm theo tỉ lệ thay vì bớt từng câu: câu dài gấp đôi thì phải
            # bớt gấp đôi, dò từng câu một là tốn vòng lặp vô ích.
            n = max(1, min(n - 1, int(n * tran / max(1, vao + out))))
        ra.append(con[:n])
        con = con[n:]
    return ra


# Lỗi THỬ-LẠI-ĐƯỢC: đổi nhà là có cơ may xong, nên KHÔNG được hoãn cả job.
#
# Sự cố production 1/9: chỉ `HET_QUOTA` mới chuyển nhà. Mistral trả 503 và JSON
# hỏng thì nhóm tiếng của nó bị bỏ mặc, cả job bị hoãn, và SÁU nhà khoẻ không
# được hỏi lần nào. `MUI_TRA_TIEN` cố ý KHÔNG nằm đây: có mùi tính tiền thì
# dừng hẳn, không thử tiếp.
MA_THU_NHA_KHAC = ('HET_QUOTA', 'LOI_NHA_CUNG_CAP', 'JSON_HONG')

# Bao nhiêu NHÀ được thử cho cùng một lô trước khi chịu thua. Bằng số nhà đang
# bật là đủ; đặt trần để một sổ cấu hình sai không thành vòng lặp vô tận.
SO_NHA_THU_TOI_DA = 6


def _nhom_theo_nha(so: R.So, locales: list[str],
                   da_thu: set | None = None) -> dict[tuple, list[str]]:
    """Gom các thứ tiếng theo nhà cung cấp mà bộ chọn chỉ định.

    Không giả định một nhà làm được cả bảy tiếng. Model đạt vi/id nhưng trượt
    my thì chỉ nhận vi/id (§9) — phần my đi nhà khác, hoặc chờ.

    `da_thu` = những nhà ĐÃ thử trong lượt này. Bỏ qua chúng và lấy nhà TỐT
    NHẤT CÒN LẠI, chứ không bỏ luôn cả nhóm tiếng.

    Vì sao quan trọng: bản trước chỉ hỏi `RT.chon()` — nó luôn trả nhà hạng
    nhất. Nhà đó vừa lỗi và đã nằm trong `da_thu` thì nhóm tiếng bị loại sạch,
    vòng lặp chuyển-nhà thoát ngay, và sáu nhà khoẻ phía sau không ai hỏi tới.
    Đó chính là lý do 64 video đứng im ngày 1/9.
    """
    da_thu = da_thu or set()
    nhom: dict[tuple, list[str]] = {}
    for l in locales:
        for r in RT.bo_con_lai(so, l):
            khoa = (r['provider_id'], r['model_id'])
            if khoa in da_thu:
                continue
            nhom.setdefault(khoa, []).append(l)
            break
    return nhom


def _goi_mot_nha(so: R.So, p: str, m: str, cau: list[dict], loc: list[str],
                 dieu_tiet: DieuTietToken) -> tuple[dict, str | None, str]:
    """Goi mot nha cho mot nhom tieng.

    Tra `(anh xa, MA dung, mo ta)`. Ma la thu de MAY quyet dinh; mo ta la thu
    cho NGUOI doc. Hai thu do phai tach nhau.

    Su co 30/8: ban truoc tra ve MOT chuoi, va cho goi so `dung == 'HET_QUOTA'`.
    Khi gop nhieu nha, chuoi bi them tien to `groq/qwen3.8-27b: ` nen phep so
    khong bao gio khop - het han muc bi xep nham thanh loi dich, va an mat mot
    luot trong ba luot thu. Quyet dinh dieu khien KHONG duoc dua vao cau chu.
    """
    r = so.lay(p, m) or {}
    bp = r.get('batch_policy') or {}
    vao, ra_uoc = batch.uoc_token(cau, loc)
    tran = int((dieu_tiet.q.tpm or 8000) * dieu_tiet.bien)
    if p == 'groq' and vao + ra_uoc > tran and len(cau) > 1:
        # Lô quá to so với trần token/phút ⇒ CHIA NHỎ, không báo hết hạn mức.
        # Đây là chỗ sự cố 30/8 dừng cả video 300.
        gop: dict[str, dict[str, str]] = {}
        for me in chia_vua_tran(cau, loc, tran):
            out, ma, ct = _goi_mot_nha(so, p, m, me, loc, dieu_tiet)
            if ma:
                # Đã ghi được mẻ nào thì giữ mẻ đó; phần còn lại để vòng sau.
                return (gop, ma, ct) if not gop else (gop, None, '')
            gop.update(out)
        return gop, None, ''
    if p == 'groq' and not dieu_tiet.xin_phep(vao + ra_uoc):
        return {}, 'HET_QUOTA', f'{p}/{m}: ngan sach token can'
    max_tok = bp.get('max_tokens') or dieu_tiet.max_tokens_cho_phep(vao)
    kq = P.goi(p, m, canary.dung_prompt(cau, loc), max_tok)

    if kq.get('mui_tra_tien'):
        # §21: dừng ngay, tắt nhà đó, báo. Không thử lại.
        RT.ghi_mui_tra_tien(so, p, m, kq['mui_tra_tien'])
        return {}, 'MUI_TRA_TIEN', f'{p}/{m}: {kq["mui_tra_tien"]}'
    if kq.get('het_quota') or kq.get('http') == 429:
        # HỎI nhà cung cấp nghỉ bao lâu, đừng đoán.
        RT.ghi_429(so, p, m, nghi_giay=P.nghi_bao_lau(kq))
        return {}, 'HET_QUOTA', f'{p}/{m}: 429 het han muc'
    if kq.get('loi'):
        # Chế độ JSON của Groq thỉnh thoảng trả 400 "Failed to generate JSON"
        # cho đúng cỡ lô mà lần khác lại chạy được. Đây là vấn đề CỠ LÔ, không
        # phải hỏng việc: thu nhỏ rồi thử lại, giống nhánh vượt trần token.
        if 'generate JSON' in str(kq.get('loi', '')) and len(cau) > 1:
            gop: dict[str, dict[str, str]] = {}
            for me in [cau[:len(cau) // 2], cau[len(cau) // 2:]]:
                out, ma, ct = _goi_mot_nha(so, p, m, me, loc, dieu_tiet)
                if ma:
                    return (gop, ma, ct) if not gop else (gop, None, '')
                gop.update(out)
            return gop, None, ''
        return {}, 'LOI_NHA_CUNG_CAP', f'{p}/{m}: {kq["loi"]} (lô {len(cau)}×{len(loc)}, max_tokens={max_tok})'
    if p == 'groq':
        dieu_tiet.ghi_thuc_te(kq.get('in_tok', 0) + kq.get('out_tok', 0),
                              vao + ra_uoc, kq.get('quota') or {})

    items = canary.boc_json(kq.get('text', ''))
    if items is None:
        # JSON hỏng ⇒ bỏ cả mẻ. KHÔNG chắp vá để cứu vài món: chắp vá là lúc
        # câu A nhận bản dịch của câu B.
        #
        # Nhưng lô nhỏ hơn thì thử lại được: JSON hỏng thường là output dài quá
        # nên model mất cấu trúc giữa chừng. Cùng một loại vấn đề với 400
        # "Failed to generate JSON" — xử lý giống nhau.
        #
        # Đo 30/8: hai lượt liên tiếp của video 300 dừng vì JSON_HONG mà không
        # ghi được ô nào, trong khi còn 528 ô cần dịch.
        if len(cau) > 1:
            gop: dict[str, dict[str, str]] = {}
            for me in [cau[:len(cau) // 2], cau[len(cau) // 2:]]:
                out, ma, ct = _goi_mot_nha(so, p, m, me, loc, dieu_tiet)
                if ma:
                    return (gop, ma, ct) if not gop else (gop, None, '')
                gop.update(out)
            return gop, None, ''
        return {}, 'JSON_HONG', (f'{p}/{m}: model tra JSON khong doc duoc '
                                 f'(1 cau, finish={kq.get("finish")}, '
                                 f'out_tok={kq.get("out_tok")})')
    out: dict[str, dict[str, str]] = {}
    for it in items:
        if not isinstance(it, dict):
            continue
        sid, t = str(it.get('id', '')), it.get('t')
        if sid and isinstance(t, dict):
            out.setdefault(sid, {}).update(
                {k: str(v) for k, v in t.items() if isinstance(v, str) and k in loc})
    return out, None, ''


def dich_lo(cau: list[dict], dieu_tiet: DieuTietToken,
            so: R.So | None = None,
            tach: dict[str, int] | None = None) -> tuple[dict, str | None, str]:
    """Dịch một lô qua BỘ CHỌN, không gọi thẳng một nhà nào.

    Đây là chỗ luật §2 nằm: luồng nghiệp vụ không biết mình đang nói chuyện với
    ai. Thay nhà cung cấp là sửa sổ đăng ký, không sửa file này.
    """
    so = so or R.So()
    tach = tach or {}
    can = sorted({l for c in cau for l in c['missing']} - set(tach))
    nhom = _nhom_theo_nha(so, can)
    if not nhom:
        # Mọi nhà đang NGHỈ ⇒ đợi, đừng bỏ về. Nghỉ vì chạm trần token/phút chỉ
        # vài giây; bỏ về nghĩa là mỗi lượt chạy chỉ dịch được một mẻ.
        cho = RT.cho_bao_lau(so, can)
        if cho is not None and 0 < cho <= CHO_TOI_DA_GIAY:
            print(f'    (mọi nhà đang nghỉ, đợi {cho:.0f}s rồi chạy tiếp)')
            time.sleep(cho + 1)
            so.nap()
            nhom = _nhom_theo_nha(so, can)
    if not nhom:
        # §16: het sach nha mien phi => xep vao hang cho, KHONG roi sang tra tien.
        return {}, 'HET_QUOTA', 'khong con nha mien phi nao dung duoc'

    gop: dict[str, dict[str, str]] = {}
    ma_dung, mo_ta = None, ''
    # Nhà hết hạn mức GIỮA LÔ thì tiếng của nhà đó phải sang nhà kế tiếp, ngay
    # trong lượt này.
    #
    # Bản trước gom tiếng theo nhà đúng MỘT lần ở đầu, nên A chạm 429 giữa
    # chừng là cả nhóm tiếng của A trả về HET_QUOTA và worker hoãn cả job — dù
    # B đang rảnh và thừa sức làm. Với sổ chỉ có một nhà thì không thấy; có
    # nhiều nhà rồi thì đó chính là cảnh đường ống đứng.
    con_lai, da_thu = list(can), set()
    for _vong in range(SO_NHA_THU_TOI_DA):
        if not con_lai:
            break
        vong_nay = _nhom_theo_nha(so, con_lai, da_thu)
        if not vong_nay:
            break
        con_thu: list[str] = []
        for (p, m), loc in vong_nay.items():
            da_thu.add((p, m))
            # 429 giữa lượt gọi cũng là NGHỈ, không phải hết việc. Groq siết
            # theo token/phút chặt hơn ước tính của ta, nên chạm trần là chuyện
            # thường — đợi vài giây rồi gọi lại, thay vì hoãn cả video.
            for lan in range(4):
                nhip_tim(f'gọi {p}/{m} · {len(cau)} câu · {len(loc)} tiếng')
                out, ma, chi_tiet = _goi_mot_nha(so, p, m, cau, loc, dieu_tiet)
                if ma != 'HET_QUOTA' or lan == 3:
                    break
                cho = RT.cho_bao_lau(so, loc)
                if cho is None or cho <= 0 or cho > CHO_TOI_DA_GIAY:
                    break
                print(f'    ({p} nghỉ {cho:.0f}s, đợi rồi gọi lại)')
                time.sleep(cho + 1)
                so.nap()
            if ma == 'MUI_TRA_TIEN':
                return {}, ma, chi_tiet   # §21: dung ngay, khong thu nha khac
            if ma:
                # Lỗi TẠM ghi vào sức khoẻ, KHÔNG vào hạn mức. Hai chiều khác
                # nhau: hết lượt thì chờ, còn 503 thì đổi nhà.
                if ma in ('LOI_NHA_CUNG_CAP', 'JSON_HONG'):
                    RT.ghi_loi_tam(so, p, m, ma, chi_tiet[:120])
                # Giữ mã ĐẦU TIÊN, nhưng HET_QUOTA được ưu tiên: nó quyết định
                # job đi đường "chờ" hay đường "lỗi nhà", và "chờ" là kết luận
                # an toàn hơn cho một job chỉ thiếu hạn mức.
                if ma_dung is None or ma == 'HET_QUOTA':
                    ma_dung, mo_ta = ma, chi_tiet
                if ma in MA_THU_NHA_KHAC:
                    con_thu.extend(loc)   # nhà khác gánh, đừng bỏ mặc
                continue
            RT.ghi_thanh_cong(so, p, m)   # gọi được thì xoá điểm lỗi cũ
            for sid, t in out.items():
                gop.setdefault(sid, {}).update(t)
        con_lai = con_thu
    if not con_lai and ma_dung in MA_THU_NHA_KHAC:
        # Mọi tiếng rốt cuộc đều có nhà làm ⇒ đây không phải lượt thiếu hạn
        # mức, cũng không phải lượt hỏng. Báo lỗi lúc này sẽ hoãn một job đã
        # dịch xong.
        ma_dung, mo_ta = None, ''
    # Tiếng nào đang bị TÁCH thì chạy riêng, lô nhỏ hơn, một tiếng một prompt.
    #
    # Vì sao một-tiếng-một-prompt: ramp 1 cho thấy model đổ nội dung tiếng
    # Philippines vào ô Sinhala khi cả bảy tiếng nằm chung một yêu cầu. Hỏi
    # riêng thì không còn tiếng nào bên cạnh để nhầm sang.
    for l, co in tach.items():
        if co is None:
            continue        # hết bậc thu nhỏ ⇒ bỏ tiếng này khỏi lượt này
        rieng = [c for c in cau if l in c['missing']][:co]
        if not rieng:
            continue
        nh = _nhom_theo_nha(so, [l])
        for (p, m), _ in nh.items():
            out, ma, chi_tiet = _goi_mot_nha(so, p, m, rieng, [l], dieu_tiet)
            if ma == 'MUI_TRA_TIEN':
                return {}, ma, chi_tiet
            if ma:
                continue
            for sid, t in out.items():
                gop.setdefault(sid, {}).update(t)

    if not gop:
        return {}, (ma_dung or 'HET_QUOTA'), mo_ta
    return gop, None, ''


# Bậc thu nhỏ khi một thứ tiếng hỏng hàng loạt: tách ra chạy riêng, nhỏ dần.
# Hết bậc thì BỎ tiếng đó khỏi lượt này — không phải bỏ vĩnh viễn.
BAC_THU_NHO = [10, 5]


def thong_ke_locale(cau: list[dict], ra_map: dict) -> dict[str, tuple[int, int]]:
    """Đếm (đạt, trượt) theo TỪNG thứ tiếng cho một lô.

    Đếm riêng từng tiếng chứ không gộp: cả lô "80% đạt" nghe ổn, trong khi thật
    ra sáu tiếng đạt 100% và một tiếng đạt 0% — và chính tiếng 0% đó mới là thứ
    cần xử lý khác đi.
    """
    ra: dict[str, list[int]] = {}
    for c in cau:
        got = ra_map.get(c['stable_id']) or {}
        for l in c['missing']:
            v = (got.get(l) or '').strip() if isinstance(got, dict) else ''
            o = ra.setdefault(l, [0, 0])
            if v and kiem(c['jp'], v, l)[0]:
                o[0] += 1
            else:
                o[1] += 1
    return {l: (o[0], o[1]) for l, o in ra.items()}


def hong_he_thong(locale: str, tk: dict[str, tuple[int, int]],
                  nguong: float = 0.5) -> bool:
    """Tiếng này hỏng HÀNG LOẠT hay chỉ vài ô lẻ.

    Vài ô trượt là chuyện thường — câu khó, model lỡ tay. Nhưng quá nửa số ô
    của MỘT tiếng cùng trượt thì đó là hỏng có hệ thống: ramp 1 video 300 gặp
    đúng vậy, `si` trượt 20/20 vì model đổ tiếng Philippines vào ô Sinhala.
    Hai kiểu đó cần cách xử lý khác nhau.
    """
    dat, truot = tk.get(locale, (0, 0))
    return (dat + truot) > 0 and truot >= max(2, (dat + truot) * nguong)


def co_lo_cho_locale(lan_hong: int) -> int | None:
    """Lần hỏng thứ N thì cho tiếng đó cỡ lô bao nhiêu. None = bỏ khỏi lượt này.

    Thu nhỏ chứ không lặp lại y nguyên: gửi lại đúng 20 câu × 7 tiếng thì sáu
    tiếng kia đã ghi rồi, lần sau không ghi thêm được gì, `nop` rỗng — và bản
    cũ gọi /fail ở đó, đốt một lượt thử. Ba lần là job chết dù 6/7 tiếng xong.
    """
    if lan_hong <= 0:
        return None
    if lan_hong <= len(BAC_THU_NHO):
        return BAC_THU_NHO[lan_hong - 1]
    return None


def _bao_tien_do(job_id: int, worker_id: str, thieu_truoc: dict | None,
                 ket_qua: str, thieu_sau: dict | None,
                 bo_do: bool = False) -> str:
    """Gắn TIẾN ĐỘ THẬT vào câu kết quả, đo bằng /source chứ không bằng bộ đếm.

    `missing_before - missing_after` là con số duy nhất không nói dối được: nó
    đọc thẳng dữ liệu. Bộ đếm của worker và `written` của máy chủ đều có thể
    lệch — RAMP 1 đã chứng minh.

    [thieu_sau] phải được đo TRƯỚC khi gọi `complete`: `/source` chỉ trả lời cho
    chủ lease của một job đang chạy, nên đo sau đó thì lượt nào cũng hỏng.
    """
    # BỎ ĐO và KHÔNG ĐO ĐƯỢC là hai chuyện khác hẳn, phải nói khác nhau.
    #
    # `bo_do` = đến lượt nghỉ, cố ý không đo — bình thường.
    # `None` mà không `bo_do` = đã gọi `/source` và nó HỎNG — đó là sự cố.
    #
    # Gộp hai thứ vào một câu thì mỗi lần đọc log đều tưởng `/source` đang
    # hỏng, và lần hỏng thật sẽ chìm nghỉm giữa những dòng bình thường. Em vừa
    # mắc đúng lỗi này và cổng tiền-deploy bắt được.
    if bo_do:
        return (f'{ket_qua} · TIẾN ĐỘ: bỏ đo lượt này '
                f'(đo cách quãng {DO_TIEN_DO_PHUT:.0f} phút/lần)')
    if thieu_truoc is None or thieu_sau is None:
        return f'{ket_qua} · TIẾN ĐỘ THẬT: KHÔNG ĐO ĐƯỢC (đọc /source lỗi)'
    truoc_t, sau_t = sum(thieu_truoc.values()), sum(thieu_sau.values())
    return (f'{ket_qua} · TIẾN ĐỘ THẬT: {truoc_t} → {sau_t} '
            f'(giảm {truoc_t - sau_t} ô) {thieu_sau}')


def op_id_cua(nop: list[dict], validator_version: str,
              policy_version: str) -> str:
    """Khoá của MỘT lượt nộp, sinh từ NỘI DUNG thật của nó.

    Sự cố 30/8 (RAMP 1, video 300): opId cũ là `f'{job_id}-lo{lo}'`, mà `lo`
    đếm lại từ 1 mỗi lượt chạy. jobId / sourceRevision / policy đều không đổi,
    nên mỗi lượt chạy phát lại đúng cùng bộ khoá. Máy chủ làm ĐÚNG — từ chối
    ghi lại và trả `duplicate:true` kèm con số cũ — nhưng worker không đọc cờ
    đó nên cộng con số cũ như vừa ghi. Bốn lượt chạy độc lập cho ra y hệt dãy
    89,95,81,28,… trong khi không ô nào được ghi.

    Ngữ nghĩa cần có:
      • gửi lại ĐÚNG payload cũ  ⇒ cùng opId ⇒ máy chủ bỏ qua, ghi 0
      • cùng câu/tiếng nhưng BẢN DỊCH đổi ⇒ opId khác ⇒ là lượt nộp mới

    Nên phải băm cả bản dịch, không chỉ danh sách câu và tiếng. Chuẩn hoá thứ
    tự trước khi băm để "cùng nội dung, khác thứ tự" vẫn ra cùng khoá.
    """
    o = []
    for m in nop:
        sid = m.get('stableId', '')
        for l in sorted(k for k in m if k != 'stableId'):
            o.append((str(sid), str(l), str(m[l])))
    o.sort()
    than = json.dumps(
        {'cells': o, 'validator': validator_version, 'policy': policy_version},
        ensure_ascii=False, separators=(',', ':'), sort_keys=True)
    return hashlib.sha256(than.encode('utf-8')).hexdigest()[:32]


# Đo tiến độ CÁCH QUÃNG, không phải mỗi job.
#
# `dem_o_thieu` quét tới 200 trang `/source`, HAI LẦN mỗi job — chỉ để in một
# dòng "TIẾN ĐỘ THẬT". Đo 14/9 trên log máy chủ: 89 trên 100 yêu cầu tới máy
# chủ là vòng quét này, `/health` chỉ có 2. Máy chủ MỘT vCPU chia sẻ, nên
# yêu cầu của học viên không chen vào được: 29 lần `/health` hết giờ (18%)
# ngay cả sau khi đã nghỉ 0,7 giây giữa các trang.
#
# Nghỉ giữa các trang chỉ làm mỗi yêu cầu nhẹ đi, KHÔNG làm chúng ít đi. Phải
# cắt số lượng.
#
# Một dòng log mỗi 30 phút vẫn đủ để biết đường ống có chạy không. Một dòng
# log mỗi job mà đổi bằng việc học viên không mở được app thì không đáng.
DO_TIEN_DO_PHUT = float(os.environ.get('XSGO_DO_TIEN_DO_PHUT', '30'))
_LAN_DO_CUOI = 0.0


def nen_do_tien_do() -> bool:
    """Đã tới lượt đo chưa. Gọi hàm này TRƯỚC khi gọi `dem_o_thieu`."""
    global _LAN_DO_CUOI
    if time.time() - _LAN_DO_CUOI < DO_TIEN_DO_PHUT * 60:
        return False
    _LAN_DO_CUOI = time.time()
    return True


def dem_o_thieu(job_id: int, worker_id: str) -> dict[str, int] | None:
    """Đếm ô còn thiếu ở các tiếng ĐANG BẬT, đọc thẳng từ máy chủ.

    Đây là NGUỒN SỰ THẬT về tiến độ. Con số `written` máy chủ trả về chỉ là
    telemetry: khi lượt nộp bị coi là trùng, nó là con số của lần trước và
    không phản ánh gì về lần này.
    """
    dem = {l: 0 for l in LOC_CHINH}
    sau = None
    for vong in range(200):
        # NHƯỜNG CPU cho học viên.
        #
        # Máy chủ chạy trên MỘT vCPU chia sẻ, và mỗi trang `/source` của video
        # dài tốn ~2 giây CPU. Vòng này quét tới 200 trang, chạy hai lần mỗi
        # job — chỉ để in một dòng log. Ngày 14/9 nó làm `/health` hết giờ 29
        # lần, tức app không mở được với người đang học.
        #
        # Một con số tiến độ đẹp mà làm học viên không vào được app thì không
        # đáng. Nghỉ giữa các trang để yêu cầu của họ chen vào được.
        if vong:
            time.sleep(NGHI_TRANG_GIAY)
        nhip_tim(f'đếm ô thiếu job {job_id} trang {vong}')
        q = f'?workerId={worker_id}' + (f'&afterOrd={sau}' if sau is not None else '')
        ma, src = _api(f'/worker/video-jobs/{job_id}/source{q}')
        if ma != 200:
            # KHÔNG trả số cụt. Trả về dở dang trông y hệt "đã đếm xong", và
            # một lần đọc hỏng giữa chừng sẽ báo 0 ô thiếu — đúng cái bẫy đã
            # làm hỏng công cụ đo trước đó. Không đo được thì nói là không đo
            # được.
            return None
        ds = src.get('sentences') or []
        if not ds:
            break
        for s in ds:
            for l in s['missing']:
                if l in LOC_CHINH:
                    dem[l] += 1
        sau = max(s['ord'] for s in ds)
    return dem


# Bao nhiêu lần trượt thì treo một ô lại.
#
# Đo 13/9: 1.592 dòng trượt trong 5.000 dòng cuối, nhưng chỉ 195 ô RIÊNG BIỆT
# — một ô lặp tới 138 lần. Ô hỏng theo cùng một kiểu mỗi lần thì lần thứ 139
# cũng hỏng, mà mỗi lần đều tiêu hạn mức của ô còn cứu được. Với ~64% thời
# gian worker đã ngồi chờ hạn mức, đó là chỗ chảy máu lớn nhất.
#
# Sáu lần là đủ rộng để một ô khó gặp may ở nhà cung cấp khác (router xoay
# vòng), và đủ chặt để không ai lặp tới trăm lần.
NGUONG_TREO = int(os.environ.get('XSGO_NGUONG_TREO', '6'))
# Treo bao lâu thì cho thử lại.
#
# Không có mốc này thì sổ đen là ÁN CHUNG THÂN: 728 ô (đo 13/9) sẽ không bao
# giờ được gọi nữa, và học viên thấy tiếng Việt ở đúng những ô đó mãi mãi.
#
# Mà lý do trượt phần lớn KHÔNG vĩnh viễn: "mất số" và "bịa fact" phụ thuộc
# nhà cung cấp nào bắt được lượt, và bể nhà cung cấp đổi theo tuần. Chính hôm
# nay 384 ô "hỏng vĩnh viễn" đã đạt chỉ vì bộ kiểm được vá.
#
# Bảy ngày: đủ dài để không đốt hạn mức, đủ ngắn để một bản vá bộ kiểm hay một
# nhà cung cấp mới có cơ hội cứu chúng.
TREO_NGAY = float(os.environ.get('XSGO_TREO_NGAY', '7'))
# Nghỉ giữa hai trang `/source`. Xem `dem_o_thieu`.
NGHI_TRANG_GIAY = float(os.environ.get('XSGO_NGHI_TRANG', '0.7'))
_MOC_TREO = os.path.expanduser('~/.xsgo_worker/treo_moc.json')
_SO_DEN: dict[tuple[str, str], int] | None = None


def _so_den() -> dict:
    """Đếm số lần mỗi ô (câu × tiếng) đã bị bộ kiểm loại.

    Đọc từ chính nhật ký ô bị loại — không cần kho riêng, và số đếm sống sót
    qua mọi lần khởi động lại.
    """
    global _SO_DEN
    if _SO_DEN is not None:
        return _SO_DEN
    dem: dict[tuple[str, str], int] = {}
    # Bản ghi cũ không có trường `luc`. Lấy MỐC ĐẦU TIÊN ta biết tới làm tuổi
    # cho chúng — nếu coi chúng là "vừa xảy ra" thì án chung thân vẫn nguyên,
    # còn coi là "rất cũ" thì 728 ô cùng lúc quay lại và đốt hạn mức một trận.
    now = time.time()
    try:
        with open(_MOC_TREO, encoding='utf-8') as f:
            moc = float(json.load(f)['moc'])
    except Exception:                                          # noqa: BLE001
        moc = now
        try:
            with open(_MOC_TREO, 'w', encoding='utf-8') as f:
                json.dump({'moc': moc}, f)
        except Exception:                                      # noqa: BLE001
            pass
    han = now - TREO_NGAY * 86400
    p = os.path.expanduser('~/.xsgo_worker/rejected.jsonl')
    try:
        with open(p, encoding='utf-8') as f:
            for line in f:
                try:
                    d = json.loads(line)
                except Exception:                              # noqa: BLE001
                    continue
                sid, loc = d.get('stableId'), d.get('locale')
                if not (sid and loc):
                    continue
                # KHÔNG tính lần trượt mà bộ kiểm HÔM NAY cho qua.
                #
                # Bộ kiểm vừa được vá 13/9: 384 ô từng bị loại oan (tháng
                # thành tên, đơn vị viết thành chữ) nay đạt. Đếm cả những lần
                # đó thì ta treo vĩnh viễn đúng những ô vừa cứu được — lỗi cũ
                # để lại một cái sẹo còn dai hơn chính nó.
                # Lần trượt QUÁ CŨ thì hết hiệu lực — xem `TREO_NGAY`.
                luc = d.get('luc')
                if luc is None:
                    luc = moc          # bản ghi cũ chưa có mốc
                if luc < han:
                    continue
                # Chấm lại KỂ CẢ khi bản dịch rỗng.
                #
                # `if out:` cũ bỏ qua mọi lần trượt có output rỗng, nên những
                # ô mà bộ kiểm hôm nay cho qua với bản dịch rỗng — câu nguồn
                # chỉ là dấu `。` — không bao giờ được xoá án. Chúng treo
                # vĩnh viễn vì một cái guard, không vì nội dung.
                out = d.get('output') or ''
                try:
                    if kiem(d.get('jp') or '', out, loc)[0]:
                        continue
                except Exception:                              # noqa: BLE001
                    pass
                k = (sid, loc)
                dem[k] = dem.get(k, 0) + 1
    except FileNotFoundError:
        pass
    _SO_DEN = dem
    return dem


def _dem_them(muc: list[dict]) -> None:
    """Cộng dồn ngay trong phiên, đừng đợi lần đọc tệp sau."""
    dem = _so_den()
    for m in muc:
        sid, loc = m.get('stableId'), m.get('locale')
        if sid and loc:
            k = (sid, loc)
            dem[k] = dem.get(k, 0) + 1


def bo_o_treo(cau: list[dict]) -> tuple[list[dict], int]:
    """Gỡ những ô đã trượt quá ngưỡng ra khỏi lô sắp gửi đi.

    KHÔNG xoá gì trên máy chủ và KHÔNG đánh dấu là đã dịch — ô vẫn còn thiếu,
    vẫn đếm vào tiến độ. Chỉ là worker thôi xin nó nữa, để hạn mức dồn cho ô
    còn cứu được. Hạ `XSGO_NGUONG_TREO` hoặc xoá `rejected.jsonl` là chúng
    quay lại hàng đợi.
    """
    dem = _so_den()
    ra, treo = [], 0
    for c in cau:
        con = [l for l in c['missing']
               if dem.get((c['stable_id'], l), 0) < NGUONG_TREO]
        treo += len(c['missing']) - len(con)
        if con:
            ra.append({**c, 'missing': con})
    return ra, treo


def _luu_o_bi_loai(job_id: int, muc: list[dict]) -> None:
    """Ghi lại NGUYÊN VĂN những ô bị bộ kiểm loại, ra file cục bộ.

    Vì sao cần: sự cố 30/8 (video 300, 20 ô si bị loại) suýt không điều tra
    được — bản dịch bị loại thì không vào DB, mà worker cũng không giữ lại, nên
    muốn xem model đã viết gì thì phải gọi lại và tiêu thêm hạn mức. Đúng lúc
    hạn mức đã hết.

    Chỉ ghi ở MÁY NHÀ, không đẩy lên máy chủ: đây là dữ liệu để gỡ lỗi, không
    phải nội dung bài học.
    """
    if not muc:
        return
    try:
        os.makedirs(os.path.expanduser('~/.xsgo_worker'), exist_ok=True)
        with open(os.path.expanduser('~/.xsgo_worker/rejected.jsonl'), 'a',
                  encoding='utf-8') as f:
            for m in muc:
                f.write(json.dumps({'jobId': job_id, 'luc': time.time(), **m},
                                   ensure_ascii=False) + '\n')
    except Exception as e:
        print(f'    (không ghi được nhật ký ô bị loại: {e})')


def loc_dat(cau: list[dict], ra_map: dict) -> tuple[list[dict], list[str]]:
    """Chạy bộ kiểm tất định lên TỪNG món. Chỉ giữ món ĐẠT.

    Loại theo từng ô (câu × tiếng), không loại cả câu: một tiếng hỏng không có
    lý do gì kéo theo sáu tiếng kia.
    """
    nop, truot = [], []
    nguyen_van: list[dict] = []
    for c in cau:
        got = ra_map.get(c['stable_id'])
        if not got:
            truot.append(f'{c["stable_id"]}: model không trả câu này')
            nguyen_van.append({'stableId': c['stable_id'], 'locale': None,
                               'jp': c['jp'], 'output': None,
                               'ly_do': ['model không trả câu này']})
            continue
        m = {'stableId': c['stable_id']}
        for l in c['missing']:
            v = (got.get(l) or '').strip()
            if not v:
                truot.append(f'{c["stable_id"]}/{l}: trống')
                nguyen_van.append({'stableId': c['stable_id'], 'locale': l,
                                   'jp': c['jp'], 'output': '',
                                   'ly_do': ['trống']})
                continue
            ok, ly_do = kiem(c['jp'], v, l)
            if not ok:
                truot.append(f'{c["stable_id"]}/{l}: {",".join(ly_do)}')
                # Giữ NGUYÊN VĂN thứ model viết ra. Đây là bằng chứng duy nhất
                # để sau này phân biệt "model sai" với "bộ kiểm sai" mà không
                # phải gọi lại và tiêu thêm hạn mức.
                nguyen_van.append({'stableId': c['stable_id'], 'locale': l,
                                   'jp': c['jp'], 'output': v,
                                   'ly_do': ly_do})
                continue
            m[l] = v
        if len(m) > 1:
            nop.append(m)
    loc_dat.bi_loai = nguyen_van
    _dem_them(nguyen_van)
    return nop, truot


def _tra_lai(worker_id: str, giu: list[int]) -> None:
    """Trả về hàng đợi những việc đã giữ lease nhưng không làm.

    Dùng /defer chứ không /fail: chúng không hỏng, chỉ là không thuộc lượt này.
    """
    for j in giu:
        _api(f'/worker/jobs/{j}/defer', 'POST', {
            'workerId': worker_id, 'maLoi': 'WAIT_FOR_RETRY',
            'reason': 'khong thuoc luot chay nay'})


# Job đã treo hết ô — bỏ qua trong bao lâu, tính tại MÁY NHÀ.
#
# `/defer` của máy chủ cho job về PENDING NGAY, không có trường hoãn. Nên một
# job mà mọi ô còn thiếu đều bị treo sẽ được giao lại tức thì, mãi mãi: đo
# 13/9 sau khi vá, một lượt nhận 6 việc thì cả 6 đều là job chết, ghi 0 ô.
#
# Sửa ở máy chủ thì phải deploy — sếp cấm. Nên nhớ tại đây: gặp lại trong
# vòng một giờ thì trả ngay và xin việc khác, KHÔNG tính vào số việc mỗi lượt.
TREO_JOB_GIAY = float(os.environ.get('XSGO_TREO_JOB_GIAY', '3600'))
_JOB_CHET: dict[int, float] = {}


def lam_mot_viec(worker_id: str, dieu_tiet: DieuTietToken, kho: bool,
                 so: R.So, chi_video: int | None = None) -> str:
    # Xin cho tới khi gặp việc CÓ THỂ LÀM. Trần 12 lượt để không quay vô hạn
    # khi cả hàng đợi đều là job chết.
    bo_qua = 0
    for _ in range(12):
        ma, job = _api('/worker/jobs/claim', 'POST',
                       {'workerId': worker_id, 'leaseSeconds': 1800})
        if ma == 204:
            return 'HANG_DOI_RONG'
        if ma != 200:
            return f'CLAIM_LOI {ma} {job.get("error", "")}'
        den = _JOB_CHET.get(job['id'], 0)
        if den <= time.time():
            break
        _api(f'/worker/jobs/{job["id"]}/defer', 'POST', {
            'workerId': worker_id, 'maLoi': 'WAIT_FOR_RETRY',
            'reason': f'moi o deu treo, bo qua toi {int(den)}'[:200]})
        bo_qua += 1
    else:
        print(f'    bỏ qua {bo_qua} job đã treo hết ô — hàng đợi chưa có việc '
              f'làm được')
        return 'HANG_DOI_RONG'
    if bo_qua:
        print(f'    bỏ qua {bo_qua} job đã treo hết ô')
    job_id, vid = job['id'], job['videoId']
    nhip_tim(f'nhận việc #{job_id} video {vid}')
    giu: list[int] = []          # việc của video khác, GIỮ lease rồi trả sau
    while chi_video is not None and vid != chi_video:
        # Sếp chỉ định đúng một video (bậc thang ramp). Không defer ngay: defer
        # đưa việc về PENDING và lượt claim sau lại bốc trúng nó — kẹt vòng.
        # Giữ lease, claim tiếp, xong việc rồi mới trả tất cả về.
        giu.append(job_id)
        print(f'  (bỏ qua việc #{job_id} · video {vid})')
        if len(giu) > 250:
            _tra_lai(worker_id, giu)
            return (f'BO_QUA (giữ {len(giu)} việc mà không thấy video '
                    f'{chi_video} — hàng đợi dài hơn trần)')
        ma, job = _api('/worker/jobs/claim', 'POST',
                       {'workerId': worker_id, 'leaseSeconds': 1800})
        if ma != 200:
            _tra_lai(worker_id, giu)
            return f'BO_QUA (hàng đợi hết, không có việc của video {chi_video})'
        job_id, vid = job['id'], job['videoId']
    print(f'  việc #{job_id} · video {vid}')
    if giu:
        # Trả ngay: ta đã tìm được việc cần làm, không giữ hộ nữa.
        _tra_lai(worker_id, giu)

    # NGUỒN SỰ THẬT về tiến độ là /source, không phải bộ đếm của worker.
    # Đo hay không quyết định MỘT LẦN cho cả job, để "trước" và "sau" luôn
    # cùng thước — đo trước mà bỏ sau thì con số chênh lệch là bịa.
    do_lan_nay = nen_do_tien_do()
    thieu_truoc = dem_o_thieu(job_id, worker_id) if do_lan_nay else None
    print(f'    còn thiếu trước khi chạy: {thieu_truoc} '
          f'(tổng {sum(thieu_truoc.values())})' if thieu_truoc is not None
          else '    còn thiếu trước khi chạy: KHÔNG ĐO ĐƯỢC')
    tong_nop = tong_truot = 0
    lo = 0
    # Con trỏ đi tiếp khi một cửa sổ bị KẸT.
    #
    # Bẫy 30/8: cửa /source luôn trả 20 câu thiếu ĐẦU TIÊN. Vài câu kẹt ở một
    # thứ tiếng (model nhét sai hệ chữ) sẽ mãi mãi "còn thiếu", nên vòng sau
    # lấy lại đúng chỗ đó — lặp vô hạn, mỗi vòng đốt một lượt miễn phí. Nên khi
    # một cửa sổ không tiến thêm được, ta bỏ qua nó và làm nốt phần còn lại;
    # chỗ kẹt để lượt sau hoặc nhà cung cấp khác.
    sau_ord: int | None = None
    ket: list[int] = []
    # Đếm để biết job này có gì HỎI ĐƯỢC không.
    #
    # Sổ đen chặn gọi mô hình, nhưng worker vẫn đốt trọn một vòng (45s)
    # cho job mà mọi ô còn thiếu đều đã bị treo. Đo 13/9: video 260 nhận
    # 9 lần, 386 nhận 8 lần trong 37 vòng — 68% vòng chạy không ghi được
    # ô nào. Tiết kiệm hạn mức mà đổi lấy quay vòng rỗng thì không lời.
    xin_duoc = 0
    treo_tong = 0
    # Đếm số lần MỘT thứ tiếng hỏng hàng loạt, trong phạm vi lượt chạy này.
    # Lần 1 → tách ra chạy riêng lô 10; lần 2 → lô 5; lần 3 → bỏ tiếng đó khỏi
    # lượt này (chỗ kẹt để lượt sau / nhà cung cấp khác).
    lan_hong: dict[str, int] = {}
    while True:
        q = f'?workerId={worker_id}'
        if sau_ord is not None:
            q += f'&afterOrd={sau_ord}'
        ma, src = _api(f'/worker/video-jobs/{job_id}/source{q}')
        if ma != 200:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': 'SOURCE_LOI',
                'message': str(src)[:200], 'stage': 'translate'})
            return f'SOURCE_LOI {ma}'
        tat_ca = [{'stable_id': s['stableId'], 'jp': s['jp'],
                   'missing': list(s['missing'])} for s in src['sentences']]
        if not tat_ca:
            break

        # Lọc theo `LOC_CHINH` — từ 27/9 là BỐN tiếng.
        #
        # ⚠️ Phép lọc này chỉ ĐÚNG khi máy chủ cũng giao bốn tiếng. Máy chủ
        # giao theo `Db.kTiengDich`; nếu bản trên Fly còn là BẢY mà worker lọc
        # còn BỐN thì mọi việc đều TREO vĩnh viễn — máy chủ vẫn đếm si/bn/fil
        # là còn thiếu nên không job nào về đích. Đúng ca đã xảy ra 5/9 theo
        # chiều ngược lại, và là ca đang đo được suốt 20–27/9.
        #
        # Nên hai chỗ phải đi CÙNG NHAU: sửa `LOC_CHINH` thì phải deploy
        # `kTiengDich`, không có ngoại lệ.
        #
        # Chú thích ở đây từng sai suốt nhiều ngày ("CHỈ bốn tiếng, si/bn/fil
        # bị tắt" khi danh sách đã là bảy). Một chú thích sai nguy hiểm hơn
        # không có chú thích: nó khiến người đọc đi tìm bệnh ở chỗ khác.
        cau = [{**c, 'missing': [l for l in c['missing'] if l in LOC_CHINH]}
               for c in tat_ca]
        cau, treo = bo_o_treo(cau)
        if treo:
            treo_tong += treo
            print(f'    treo {treo} ô đã trượt ≥{NGUONG_TREO} lần — '
                  f'dồn hạn mức cho ô còn cứu được')
        if cau:
            xin_duoc += 1
        cau = [c for c in cau if c['missing']][:CAU_MOI_LO_CHINH]
        if not cau:
            # Cửa sổ này không còn ô nào xin được (ngoài `LOC_CHINH`, hoặc
            # đã bị treo vì trượt quá ngưỡng) ⇒ bỏ qua, tìm chỗ khác.
            ket.extend(s['ord'] for s in src['sentences'])
            sau_ord = max(s['ord'] for s in src['sentences'])
            continue
        lo += 1
        tach = {l: co_lo_cho_locale(n) for l, n in lan_hong.items() if n > 0}
        nhip_tim(f'dịch lô {lo} · job {job_id} · {len(cau)} câu')
        ra_map, ma_dung, mo_ta = dich_lo(cau, dieu_tiet, so, tach=tach)
        if ma_dung == 'HET_QUOTA':
            # Het han muc mien phi KHONG phai hong viec - chi la hom nay het
            # luot. Dung /defer chu khong /fail: /fail an mot luot trong ba luot
            # thu, va ba lan cho han muc se giet mot video dai.
            #
            # Đo TRƯỚC khi defer: defer nhả lease, mà `/source` chỉ trả lời cho
            # chủ lease của job đang chạy.
            thieu_sau_q = (dem_o_thieu(job_id, worker_id)
                           if do_lan_nay else None)
            _api(f'/worker/jobs/{job_id}/defer', 'POST', {
                'workerId': worker_id,
                'maLoi': 'WAIT_FOR_FREE_QUOTA',
                'reason': f'cho han muc mien phi - {mo_ta}'[:200]})
            # In LÝ DO ra log, không chỉ gửi cho máy chủ.
            #
            # 15/9: worker báo `CHO_HAN_MUC (0 ô ghi mới)` suốt, mà log không
            # nói vì sao — không biết là hết lượt thật, hay không tìm được nhà
            # nào, hay trần token. Ba nguyên nhân đó sửa ba kiểu khác nhau.
            return _bao_tien_do(job_id, worker_id, thieu_truoc,
                                f'CHO_HAN_MUC ({tong_nop} ô ghi mới) '
                                f'[{mo_ta}]',
                                thieu_sau_q, bo_do=not do_lan_nay)
        if ma_dung:
            # Lỗi của NHÀ CUNG CẤP không phải lỗi của video. Một HTTP 400 ở
            # một lượt gọi không có lý do gì giết cả job — nhất là khi job đã
            # dịch xong hàng trăm ô.
            #
            # Sự cố 30/8: lượt resume ghi được 868 ô rồi gặp một HTTP 400, bị
            # gọi /fail, và vì attempt đã là 3/3 nên job sang FAILED vĩnh viễn.
            # Muốn chạy tiếp phải nhờ admin xếp hàng lại.
            if ma_dung in ('LOI_NHA_CUNG_CAP', 'JSON_HONG'):
                _api(f'/worker/jobs/{job_id}/defer', 'POST', {
                    'workerId': worker_id,
                    # Nhà lỗi KHÔNG phải hết hạn mức. Gộp hai thứ vào một mã
                    # là lỗi production 1/9.
                    'maLoi': ('PROVIDER_BAD_RESPONSE' if ma_dung == 'JSON_HONG'
                              else 'PROVIDER_TEMPORARY_ERROR'),
                    'reason': f'{ma_dung}: {mo_ta}'[:200]})

        tk = thong_ke_locale(cau, ra_map)
        for l in list(tk):
            if hong_he_thong(l, tk):
                lan_hong[l] = lan_hong.get(l, 0) + 1
                co = co_lo_cho_locale(lan_hong[l])
                print(f'    [{l}] hỏng hàng loạt ({tk[l][1]}/{sum(tk[l])} ô) → '
                      + (f'tách riêng, lô {co}' if co
                         else 'bỏ khỏi lượt này, để lượt sau'))
            elif l in lan_hong and tk[l][0] > 0:
                lan_hong.pop(l, None)   # đã tốt lại thì thôi theo dõi

        nop, truot = loc_dat(cau, ra_map)
        _luu_o_bi_loai(job_id, getattr(loc_dat, 'bi_loai', []))
        tong_truot += len(truot)
        for t in truot[:5]:
            print(f'    trượt · {t}')
        if not nop:
            # KHÔNG giết job. Cả cửa sổ này không ra được ô nào đạt — bỏ qua nó
            # và làm nốt phần còn lại; chỗ kẹt để lượt sau hoặc nhà khác.
            #
            # Bản cũ gọi /fail ở đây, đốt một lượt thử. Với ca ramp 1 (sáu
            # tiếng đã ghi, riêng si hỏng) thì lần gửi lại không ghi thêm được
            # gì nên rơi đúng vào nhánh này — ba lần là job chết dù 6/7 tiếng
            # đã xong.
            ket.extend(s['ord'] for s in src['sentences'])
            sau_ord = max(s['ord'] for s in src['sentences'])
            print(f'    (không ô nào đạt ở ord ≤ {sau_ord} — bỏ qua, để lượt sau)')
            continue

        if kho:
            print(f'    [thử khan] sẽ nộp {len(nop)} câu, bỏ {len(truot)} món')
            return 'THU_KHAN'

        ma, kq = _api(f'/worker/video-jobs/{job_id}/translations', 'POST', {
            'workerId': worker_id,
            'videoId': vid,
            'sourceRevision': src['sourceRevision'],
            'provider': 'multi',
            'model': ','.join(sorted(
                f"{r['provider_id']}/{r['model_id']}"
                for r in so.ban_ghi.values() if r['enabled']))[:200] or 'none',
            'validatorVersion': BO_KIEM,
            'batchPolicyVersion': CHINH_SACH,
            'opId': op_id_cua(nop, BO_KIEM, CHINH_SACH),
            'translations': nop,
        })
        if ma != 200:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': f'NOP_TU_CHOI_{kq.get("code", ma)}',
                'message': str(kq.get('error', ''))[:200], 'stage': 'translate'})
            return f'NOP_TU_CHOI {ma} {kq.get("code", "")}'
        la_trung = bool(kq.get('duplicate'))
        # Máy chủ trả `duplicate:true` kèm `written` của LẦN TRƯỚC. Cộng con số
        # đó vào tiến độ là tự báo cáo khống — đúng lỗi đã làm hỏng RAMP 1.
        viet = 0 if la_trung else kq.get('written', 0)
        tong_nop += viet
        if la_trung:
            print(f'    lô {lo}: DUPLICATE_SUBMISSION — máy chủ đã có lượt nộp '
                  f'y hệt, KHÔNG ghi gì (máy chủ báo written={kq.get("written")} '
                  f'là của lần trước)')
        else:
            print(f'    lô {lo}: ghi {viet} ô, '
                  f'bỏ qua {kq.get("skippedExisting", 0)} ô đã có')
        if viet == 0:
            # Cửa sổ này không tiến thêm được ô nào ⇒ nhảy qua nó. Không nhảy
            # thì vòng sau lấy lại đúng chỗ này và lặp mãi.
            ket.extend(s['ord'] for s in src['sentences'])
            sau_ord = max(s['ord'] for s in src['sentences'])
            print(f'    (kẹt tại ord ≤ {sau_ord} — bỏ qua, để lượt sau)')
        _api(f'/worker/jobs/{job_id}/heartbeat', 'POST',
             {'workerId': worker_id, 'leaseSeconds': 1800, 'stage': 'translate'})

    # ĐO TIẾN ĐỘ TRƯỚC KHI GỌI `complete`.
    #
    # `/source` chỉ trả lời cho CHỦ LEASE của một job ĐANG CHẠY. Gọi `complete`
    # xong là mất cả hai điều kiện, nên phép đo sau đó luôn nhận 409 và
    # `_bao_tien_do` in "KHÔNG ĐO ĐƯỢC (đọc /source lỗi)" — MỌI việc, MỌI lượt
    # chạy. Thước đo tiến độ chưa bao giờ chạy được một lần nào.
    #
    # Đúng thứ §84 dặn: công cụ đo hỏng thì phải BÁO LỖI. Nó có báo — nhưng báo
    # 100% số lượt, nên không ai đọc nữa, và một thông báo lúc nào cũng bật thì
    # cũng vô dụng ngang không có.
    thieu_sau = dem_o_thieu(job_id, worker_id) if do_lan_nay else None

    # Có chỗ kẹt hay không thì vẫn HỎI máy chủ: cổng hoàn thành là của máy chủ
    # (§23 giữ 4 tiếng vi/my/ne/id), không phải của worker. Worker tự đòi đủ cả
    # bảy tiếng mới dám gọi complete thì một video kẹt ở `si` sẽ không bao giờ
    # lên CHỜ DUYỆT, dù bốn tiếng bắt buộc đã xong từ lâu.
    # Job không còn gì HỎI ĐƯỢC vì mọi ô đều bị treo ⇒ trả lại ngay, đừng
    # complete. Complete thì máy chủ thấy vẫn thiếu tiếng và giao lại tức thì,
    # và worker quay vòng rỗng mãi mãi.
    if xin_duoc == 0 and treo_tong:
        _JOB_CHET[job_id] = time.time() + TREO_JOB_GIAY
        _api(f'/worker/jobs/{job_id}/defer', 'POST', {
            'workerId': worker_id, 'maLoi': 'WAIT_FOR_RETRY',
            'reason': f'moi o con thieu deu bi treo ({treo_tong} o)'[:200]})
        return _bao_tien_do(job_id, worker_id, thieu_truoc,
                            f'TREO_HET ({treo_tong} ô bị treo)', thieu_truoc,
                            bo_do=not do_lan_nay)

    ma, than = _api(f'/worker/jobs/{job_id}/complete', 'POST', {
        'workerId': worker_id,
        'qaSummary': f'groq/{batch.MODEL} · {CHINH_SACH} · ghi {tong_nop} ô, '
                     f'loại {tong_truot} món',
    })
    # `complete` đẩy sang CHỜ DUYỆT, KHÔNG publish. Máy chủ đếm lại dữ liệu và
    # từ chối nếu thiếu tiếng bắt buộc — nó từ chối là tin tốt, không phải lỗi.
    if ma != 200:
        thieu = (than or {}).get('missingLocales') or []
        _api(f'/worker/jobs/{job_id}/defer', 'POST', {
            'maLoi': 'TRANSLATION_INCOMPLETE',
            'workerId': worker_id,
            'reason': f'chua du tieng bat buoc: {",".join(thieu)}'[:200]})
        return _bao_tien_do(job_id, worker_id, thieu_truoc,
                            f'CON_KET (thiếu tiếng bắt buộc: '
                            f'{",".join(thieu) or than}, {len(ket)} câu kẹt)',
                            thieu_sau, bo_do=not do_lan_nay)
    return _bao_tien_do(job_id, worker_id, thieu_truoc,
                        f'XONG (loại {tong_truot}, {len(ket)} câu kẹt)',
                        thieu_sau, bo_do=not do_lan_nay)


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument('--max-jobs', type=int, default=1,
                   help='trần số việc mỗi lượt chạy — bậc thang §15: 1 → 3 → 10')
    p.add_argument('--worker-id', default=os.environ.get('XSGO_WORKER_ID', 'mac-nha-1'))
    p.add_argument('--video', type=int, default=None,
                   help='chỉ làm đúng video này; việc của video khác được giữ '
                        'lease rồi trả lại hàng đợi sau')
    p.add_argument('--dry-run', action='store_true',
                   help='dịch và kiểm, KHÔNG nộp — dùng để soi trước khi mở van')
    a = p.parse_args()

    if not os.environ.get('GROQ_API_KEY'):
        print('Thiếu GROQ_API_KEY (source ~/.xsgo_secrets/translation_router.env)')
        return 2
    so = R.So()
    dieu_tiet = DieuTietToken(TranQuota())
    for i in range(a.max_jobs):
        print(f'[{i + 1}/{a.max_jobs}]')
        kq = lam_mot_viec(a.worker_id, dieu_tiet, a.dry_run, so,
                          chi_video=a.video)
        print(f'  → {kq}')
        # `TREO_HET` KHÔNG dừng vòng: job đó không làm được, nhưng job sau có
        # thể làm được ngay. Dừng ở đây là ngủ 45s cho một việc chỉ tốn 1 giây.
        if kq.startswith('TREO_HET'):
            continue
        if (kq.startswith(('CHO_HAN_MUC', 'CON_KET', 'HOAN', 'BO_QUA'))
                or kq in ('HANG_DOI_RONG', 'THU_KHAN')):
            break
        time.sleep(2)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
