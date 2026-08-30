#!/usr/bin/env python3
"""CANARY BÓNG cho 7 nhà miễn phí sếp đã xác nhận — CHỈ ĐO, KHÔNG BẬT.

Khác `scripts/translation/canary.py` ở đúng ba chỗ, và cả ba đều là chỗ an
toàn chứ không phải chỗ tiện:

1. **Sổ CÁCH LY.** Mọi thứ ghi ra đi vào `registry_canary.json` nằm cạnh file
   này, không đụng `~/.xsgo_worker/provider_registry.json`. Worker liên tục
   đang chạy production đọc sổ THẬT; ghi vào đó là bật nhà cung cấp chưa duyệt
   giữa lúc sếp không nhìn. Task này chỉ được phép ĐỀ XUẤT.

2. **Bốn tiếng, không bảy.** `canary.xep_hang` đòi đủ 7 tiếng mới cho
   CERTIFIED_FREE — con số đó có từ hồi si/bn/fil còn bật. Sếp đã tắt ba tiếng
   đó (§85), nên "đủ" bây giờ là 4. Dùng nguyên hàm cũ thì mọi model đạt cả
   bốn tiếng đều bị hạ xuống LOCALE_LIMITED, tức là báo cáo sai theo hướng bi
   quan. Xếp hạng lại ở đây, và nói rõ tập tiếng dùng để xếp.

3. **Cỡ lô riêng cho từng model** (§10), rồi mới đo chất lượng ở đúng cỡ lô
   đó. Đo ở lô 10 rồi khuyến nghị chạy lô 30 là khuyến nghị chưa từng được đo.

KHÔNG có đường nào từ file này tới API nộp bản dịch, tới lệnh deploy, hay tới
sổ thật.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

TAI = os.path.dirname(os.path.abspath(__file__))
GOC = os.path.dirname(os.path.dirname(TAI))            # gốc worktree
sys.path.insert(0, os.path.join(GOC, 'scripts', 'translation'))

import batch_search as BS      # noqa: E402
import canary as C             # noqa: E402
import providers as P          # noqa: E402
import registry as R           # noqa: E402

# ---- hằng số của đợt đo này -------------------------------------------------

SO_CACH_LY = os.path.join(TAI, 'registry_canary.json')
SO_THAT = R.DUONG_SO
THU_MUC_BC = os.path.join(TAI, 'reports')

# Sếp chốt 30/8: chỉ bốn tiếng này. si/bn/fil TẮT — không đo, kể cả bóng.
LOCALE_BAT = ['vi', 'my', 'ne', 'id']

# Bảy nhà sếp đã xác nhận billing. Danh sách này là CỔNG: model nào không
# thuộc nhà trong đây thì không được đo, dù sổ có ghi.
NHA_DUOC_DO = ['cerebras', 'cloudflare', 'cohere', 'gemini', 'mistral',
               'nvidia', 'sambanova']

PAID_ALLOWED = False
NGUONG = 0.90

# Trần lượt gọi cho MỖI model. Hạn mức miễn phí là tài nguyên chung với
# production; canary tiêu hết thì không còn gì để dịch thật.
TRAN_GOI_MOI_MODEL = 12

# Kho thật, đọc từ §79 (đã đếm, không phỏng đoán): 87 video có phụ đề thật,
# 33.347 câu ⇒ 383 câu/video. Với 4 tiếng: 1.532 đơn vị dịch cho một video.
CAU_MOI_VIDEO = 383
DON_VI_MOI_VIDEO = CAU_MOI_VIDEO * len(LOCALE_BAT)


def slug(s: str) -> str:
    return re.sub(r'[^a-z0-9]+', '-', s.lower()).strip('-')


# ---- đọc sổ thật, CHỈ ĐỌC ---------------------------------------------------

def lay_ung_vien() -> list[tuple[str, str]]:
    """14 model của 7 nhà, đọc từ sổ THẬT ở chế độ chỉ đọc."""
    with open(SO_THAT, encoding='utf-8') as f:
        so = json.load(f)
    ra = []
    for khoa, r in sorted(so.items()):
        if r.get('provider_id') in NHA_DUOC_DO:
            ra.append((r['provider_id'], r['model_id']))
    return ra


# ---- hạn mức ---------------------------------------------------------------

def doc_han_muc(headers: dict) -> dict:
    """Bóc hạn mức TỪ HEADER. Nhà nào không trả thì để trống — không đoán.

    Mỗi nhà đặt tên header một kiểu, và tên đó mang thông tin. Ví dụ Cohere trả
    `x-trial-endpoint-call-limit`: chữ **trial** trong tên chính là bằng chứng
    loại khoá mà §79 nói "không cho biết" — hỏi sai chỗ chứ không phải không
    hỏi được.
    """
    h = {k.lower(): str(v) for k, v in (headers or {}).items()}
    ra = {}
    for goc, dich in (
        # chuẩn OpenAI
        ('x-ratelimit-limit-requests', 'luot_tran'),
        ('x-ratelimit-remaining-requests', 'luot_con'),
        ('x-ratelimit-limit-tokens', 'token_tran'),
        ('x-ratelimit-reset-requests', 'reset_luot'),
        # Mistral
        ('x-ratelimit-limit-req-minute', 'luot_phut'),
        ('x-ratelimit-limit-tokens-minute', 'token_phut'),
        ('x-ratelimit-remaining-tokens-minute', 'token_phut_con'),
        # Cohere — tên header nói luôn đây là khoá trial
        ('x-endpoint-monthly-call-limit', 'luot_thang'),
        ('x-trial-endpoint-call-limit', 'luot_phut'),
        ('x-trial-endpoint-call-remaining', 'luot_con'),
        # dạng chung
        ('ratelimit-limit', 'luot_tran'),
        ('ratelimit-remaining', 'luot_con'),
        ('x-ratelimit-limit', 'luot_tran'),
        ('x-ratelimit-remaining', 'luot_con'),
    ):
        if goc in h and dich not in ra:
            ra[dich] = h[goc]
    if any(k.startswith('x-trial-') for k in h):
        ra['loai_khoa'] = 'TRIAL (nhà tự khai qua header x-trial-*)'
    return ra


def thong_luong(han_muc: dict, don_vi_moi_luot: int) -> dict:
    """Đơn vị dịch/ngày + video/ngày. Không suy ra được thì nói KHÔNG ĐO ĐƯỢC.

    Bịa một con số ở đây là cách chắc chắn nhất để sếp xếp lịch sai: một model
    "900 video/ngày" trên giấy mà thật ra 20 lượt/ngày sẽ làm cả hàng đợi đứng.
    """
    luot = han_muc.get('rpd_hoac_rpm')
    try:
        luot_n = int(float(luot)) if luot is not None else None
    except (TypeError, ValueError):
        luot_n = None
    if not luot_n or not don_vi_moi_luot:
        return {'don_vi_ngay': None, 'video_ngay': None,
                'ghi_chu': 'nhà không trả header hạn mức — không đo được'}
    # Header hiếm khi nói rõ là /phút hay /ngày. Ghi cả hai cách đọc, và nói
    # rõ đây là TRẦN TRÊN chứ không phải cam kết.
    dv_neu_ngay = luot_n * don_vi_moi_luot
    return {
        'luot_tho': luot_n,
        'don_vi_ngay': dv_neu_ngay,
        'video_ngay': round(dv_neu_ngay / DON_VI_MOI_VIDEO, 1),
        'ghi_chu': 'suy từ header; chưa rõ /phút hay /ngày ⇒ đọc là TRẦN TRÊN',
    }


# ---- xếp hạng theo tập tiếng ĐANG BẬT ---------------------------------------

def xep_hang_4(kq: dict) -> tuple[str, list[str]]:
    """Cổng §8 áp lên đúng 4 tiếng đang bật.

    Ba nhánh phải giữ tách bạch, vì trộn chúng là cách mất nhà cung cấp tốt:
      • chưa đo được (429 / thiếu khoá)  → COOLDOWN, hẹn đo lại
      • đo được nhưng hỏng ánh xạ id      → REJECTED, không cứu bằng điểm cao
      • đo được và đạt                    → CERTIFIED_FREE / LOCALE_LIMITED
    """
    if kq.get('dung_khan'):
        return 'DISABLED', []
    ty_le = kq.get('ty_le') or {}
    do_duoc = [l for l, t in ty_le.items() if t is not None]
    if not do_duoc:
        het = any('INFRA_QUOTA' in x or '429' in x for x in (kq.get('su_co') or []))
        return ('COOLDOWN' if het else 'TESTING'), []
    if kq.get('thieu_cau', 0) > 0:
        return 'REJECTED', []
    dat = [l for l in LOCALE_BAT if ty_le.get(l) is not None and ty_le[l] >= NGUONG]
    if not dat:
        return 'REJECTED', []
    if len(dat) == len(LOCALE_BAT):
        return 'CERTIFIED_FREE', dat
    return 'LOCALE_LIMITED', dat


# ---- canary ở đúng điều kiện đã dùng để tìm cỡ lô ---------------------------

MAX_TOKENS = 6000


def chay_o_lo(provider: str, model: str, locales: list[str], n: int, lo: int,
              ngan_sach: int, nghi: float, seed: int = 20260829) -> dict:
    """Bản `canary.chay` với trần token BẰNG bản đã dùng để leo thang cỡ lô.

    Vì sao phải viết lại thay vì gọi thẳng: `canary.chay` đóng cứng
    `max_tokens=3000`, còn `batch_search` leo thang ở 6000. Nghĩa là ta CHỌN cỡ
    lô trong một điều kiện rồi CHỨNG NHẬN nó trong một điều kiện khác chật hơn
    — và cái trượt sinh ra ở đó là lỗi của trần token, không phải của model.
    Thấy đúng điều đó ở gemini-3.6: lô 10 leo thang sạch ở 6000, nhưng lô đầu
    của canary vỡ JSON ở 3000, làm mẫu đo tụt từ 20 câu xuống 10.

    Đo và chọn phải cùng một điều kiện, nếu không con số chứng nhận không nói
    về thứ mà ta sẽ chạy.

    Ghi thêm `lo_dat`/`lo_thu` để biết model có ỔN ĐỊNH không: 100% trên một lô
    duy nhất sống sót không giống 100% trên mọi lô.
    """
    mau = C.nap_mau(n, seed)
    tong = {l: {'dat': 0, 'truot': 0} for l in locales}
    su_co, chi_tiet, goi_da_dung, thieu_cau = [], [], 0, 0
    do_tre, tok, lo_dat, lo_thu = [], 0, 0, 0
    for i in range(0, len(mau), lo):
        if goi_da_dung >= ngan_sach:
            su_co.append(f'dừng sớm: hết ngân sách canary ({ngan_sach} lượt)')
            break
        r = C.do_mot_luot(provider, model, mau[i:i + lo], locales,
                          max_tokens=MAX_TOKENS)
        goi_da_dung += 1
        lo_thu += 1
        if r.get('mui_tra_tien'):
            return {'dung_khan': 'PAID_SIGNAL', 'chi_tiet': r['mui_tra_tien'],
                    'goi': goi_da_dung, 'theo_locale': tong}
        if r['van_de']:
            su_co.append(f"lô {i // lo}: {r['van_de']} {r.get('loi') or ''}".strip())
            if r['van_de'] in ('INFRA_QUOTA', 'PAID_SIGNAL'):
                break
            time.sleep(nghi)
            continue
        lo_dat += 1
        for l in locales:
            tong[l]['dat'] += r['theo_locale'][l]['dat']
            tong[l]['truot'] += r['theo_locale'][l]['truot']
        thieu_cau += r['thieu_cau']
        chi_tiet += r['chi_tiet']
        do_tre.append(r['latency_ms'])
        tok += r['in_tok'] + r['out_tok']
        time.sleep(nghi)

    ty_le = {l: (v['dat'] / (v['dat'] + v['truot'])) if (v['dat'] + v['truot']) else None
             for l, v in tong.items()}
    # Số câu THỰC SỰ được chấm — không phải cỡ mẫu yêu cầu. Báo cáo "100%" trên
    # 9 câu mà ghi cỡ mẫu 20 là nói quá bằng chứng mình có.
    cau_da_cham = max((v['dat'] + v['truot']) for v in tong.values()) if tong else 0
    return {'provider': provider, 'model': model, 'seed': seed,
            'co_mau_yeu_cau': n, 'cau_da_cham': cau_da_cham,
            'lo': lo, 'goi': goi_da_dung, 'lo_dat': lo_dat, 'lo_thu': lo_thu,
            'max_tokens': MAX_TOKENS,
            'theo_locale': tong, 'ty_le': ty_le, 'thieu_cau': thieu_cau,
            'su_co': su_co, 'chi_tiet': chi_tiet[:40],
            'do_tre_tb': int(sum(do_tre) / len(do_tre)) if do_tre else None,
            'token': tok}


# ---- một model --------------------------------------------------------------

def do_mot_model(provider: str, model: str, n: int, nghi: float) -> dict:
    t0 = time.time()
    ra: dict = {'provider': provider, 'model': model, 'locales': LOCALE_BAT,
                'luc': int(t0)}

    if not P.co_khoa(provider):
        ra.update(trang_thai='DISABLED', locale_dat=[], chan_do='THIEU_KHOA',
                  ly_do='thiếu khoá ở env local', goi=0)
        return ra

    # --- bước 0: khám đầu vào, 1 lượt rẻ ---
    chan = kham_dau_vao(provider, model)
    if chan:
        ra.update(locale_dat=[], goi=1, **chan)
        return ra

    # --- bước 1: cỡ lô riêng (§10) ---
    bs = BS.tim(provider, model, LOCALE_BAT, nguong=NGUONG, nghi=nghi)
    ra['bac_lo'] = bs['bac']
    tot = bs['tot_nhat']
    goi_da_dung = len(bs['bac']) + 1        # +1 = lượt khám đầu vào

    # Tín hiệu tính tiền ở bước tìm lô cũng là DỪNG — PAID_ALLOWED=false.
    for b in bs['bac']:
        if b.get('van_de') == 'PAID_SIGNAL':
            ra.update(trang_thai='DISABLED', locale_dat=[], goi=goi_da_dung,
                      ly_do=f'tín hiệu tính tiền: {b.get("loi")}',
                      dung_ca_nha=True)
            return ra

    if not tot:
        # Ngay cả ở đây cũng phải tách "hạ tầng chặn" khỏi "dịch kém". Một bậc
        # hỏng vì HTTP thì bậc đó chưa sinh ra bản dịch nào để mà chấm.
        cuoi = bs['bac'][-1] if bs['bac'] else {}
        loi = str(cuoi.get('loi') or '')
        if any(b.get('van_de') == 'INFRA_QUOTA' for b in bs['bac']):
            ra.update(trang_thai='COOLDOWN', chan_do='QUOTA')
        elif loi.startswith('HTTP'):
            ra.update(trang_thai='TESTING', chan_do='HA_TANG')
        else:
            ra.update(trang_thai='REJECTED', chan_do='CHAT_LUONG')
        ra.update(locale_dat=[], goi=goi_da_dung,
                  ly_do=f'không có bậc lô nào qua được — xem bac_lo · {loi[:120]}')
        return ra

    lo = tot['cau']
    ra['lo_tot_nhat'] = {'cau': lo, 'tieng': len(LOCALE_BAT),
                         'don_vi_moi_luot': tot['don_vi_dat']}

    # --- bước 2: canary ở ĐÚNG cỡ lô vừa tìm ---
    con_lai = max(1, TRAN_GOI_MOI_MODEL - goi_da_dung)
    time.sleep(nghi)
    kq = chay_o_lo(provider, model, LOCALE_BAT, n=n, lo=lo, ngan_sach=con_lai,
                   nghi=nghi)
    ra['canary'] = {k: v for k, v in kq.items() if k != 'chi_tiet'}
    ra['truot_mau'] = kq.get('chi_tiet', [])[:20]
    goi_da_dung += kq.get('goi', 0)

    if kq.get('dung_khan') == 'PAID_SIGNAL':
        ra.update(trang_thai='DISABLED', locale_dat=[], goi=goi_da_dung,
                  ly_do=f'tín hiệu tính tiền: {kq.get("chi_tiet")}',
                  dung_ca_nha=True)
        return ra

    tt, dat = xep_hang_4(kq)
    ra.update(trang_thai=tt, locale_dat=dat, goi=goi_da_dung,
              ty_le=kq.get('ty_le'), thieu_cau=kq.get('thieu_cau'),
              su_co=kq.get('su_co'), do_tre_tb=kq.get('do_tre_tb'),
              cau_da_cham=kq.get('cau_da_cham'),
              on_dinh=f"{kq.get('lo_dat', 0)}/{kq.get('lo_thu', 0)} lô",
              giay=round(time.time() - t0, 1))

    # Cảnh báo KHÔNG hạ trạng thái — chỉ nói rõ bằng chứng mỏng ở đâu, để sếp
    # quyết. Tự hạ cấp ngầm cũng là một dạng giấu số liệu.
    canh_bao = []
    if (kq.get('cau_da_cham') or 0) < n:
        canh_bao.append(f'chỉ chấm được {kq.get("cau_da_cham")}/{n} câu')
    if kq.get('lo_dat', 0) < kq.get('lo_thu', 0):
        canh_bao.append(f'{kq["lo_thu"] - kq["lo_dat"]}/{kq["lo_thu"]} lô vỡ JSON '
                        f'— model không ổn định')
    if lo <= 1:
        canh_bao.append('cỡ lô 1 câu — thông lượng quá thấp để gánh hàng đợi')
    if canh_bao:
        ra['canh_bao'] = canh_bao
    return ra


def lay_header_han_muc(provider: str, model: str) -> dict:
    """Một lượt gọi RẤT NGẮN chỉ để đọc header hạn mức.

    Tách khỏi lượt đo chất lượng: prompt dịch dài làm tốn token, mà thứ cần ở
    đây chỉ là bộ header.

    `max_tokens` phải đủ rộng (64), không phải 8. Đo được 30/8: với trần 8
    token, Gemini 3.6 tiêu hết suất vào phần suy nghĩ và trả về khối `parts`
    không có `text` — adapter báo "không đọc được" và tôi suýt ghi một model
    ĐANG SỐNG là hỏng. Trần token của người đo không phải thuộc tính của model.
    """
    try:
        kq = P.goi(provider, model, 'Reply with the single word: ok', 64)
    except Exception as e:                                   # noqa: BLE001
        return {'loi': str(e)[:120]}
    return doc_han_muc(kq.get('headers') or {})


# ---- cổng vào: KHÔNG ĐO ĐƯỢC ≠ ĐO RỒI TRƯỢT --------------------------------
#
# `canary.phan_loai` gộp mọi HTTP < 500 vào SCHEMA_FAILURE, nên 401 (khoá sai)
# và 410 (model đã gỡ) đều rơi xuống REJECTED — tức là ghi vĩnh viễn vào sổ
# rằng một model CHƯA HỀ ĐƯỢC GỌI là "trượt chất lượng". Đó đúng là lỗi §79 đã
# vấp một lần với 429. Ba nguyên nhân dưới đây phải được tách ra TRƯỚC khi tốn
# hạn mức leo thang cỡ lô.

def kham_dau_vao(provider: str, model: str) -> dict | None:
    """Một lượt gọi rẻ để phân biệt: khoá hỏng / model đã gỡ / hết hạn mức.

    Trả None nếu đường đi thông và đáng đo tiếp.
    """
    kq = P.goi(provider, model, 'Reply with the single word: ok', 64)
    ma = kq.get('http') or 0
    if kq.get('mui_tra_tien'):
        return {'trang_thai': 'DISABLED', 'chan_do': 'PAID_SIGNAL',
                'ly_do': f'tín hiệu tính tiền: {kq["mui_tra_tien"]}',
                'dung_ca_nha': True}
    if ma in (401, 403):
        return {'trang_thai': 'DISABLED', 'chan_do': 'AUTH',
                'ly_do': f'khoá không dùng được (HTTP {ma}) — CHƯA ĐO, '
                         f'không phải trượt chất lượng'}
    if ma in (404, 410):
        return {'trang_thai': 'DISABLED', 'chan_do': 'MODEL_GONE',
                'ly_do': f'nhà đã gỡ model này (HTTP {ma}) — model_id trong sổ '
                         f'đã cũ, cần sếp chốt model thay thế'}
    if ma == 429:
        return {'trang_thai': 'COOLDOWN', 'chan_do': 'QUOTA',
                'ly_do': 'hết hạn mức lúc khám (HTTP 429) — hẹn đo lại, '
                         'KHÔNG kết luận chất lượng'}
    if ma == 0 or kq.get('loi') and not kq.get('text'):
        # Mạng hỏng / thân trả lời lạ. Vẫn là CHƯA ĐO ĐƯỢC.
        return {'trang_thai': 'TESTING', 'chan_do': 'KHONG_GOI_DUOC',
                'ly_do': f'không gọi được: {str(kq.get("loi"))[:120]}'}
    return None


# ---- ghi sổ CÁCH LY ---------------------------------------------------------

def ghi_de_xuat(so: R.So, kq: dict) -> None:
    """Ghi ĐỀ XUẤT vào sổ cách ly. `enabled` luôn False — task này không bật."""
    p, m = kq['provider'], kq['model']
    so.them(p, m)
    tt = kq['trang_thai']
    truong = {
        'enabled': False,                      # KHÔNG bật — chỉ đề xuất
        'certification_status': tt,
        'allowed_locales': kq.get('locale_dat') or [],
        'last_error': (kq.get('ly_do') or str(kq.get('su_co') or ''))[:200],
    }
    if kq.get('lo_tot_nhat'):
        truong['batch_policy'] = {
            'sentences': kq['lo_tot_nhat']['cau'],
            'locales': kq['lo_tot_nhat']['tieng'],
            'units': kq['lo_tot_nhat']['don_vi_moi_luot'],
            'chung_nhan': f'canary bóng {time.strftime("%Y-%m-%d")} · 4 tiếng',
        }
    if tt in ('CERTIFIED_FREE', 'LOCALE_LIMITED'):
        truong.update(certified_at=int(time.time()), validator_version='v1',
                      benchmark_fingerprint=f'seed20260829-n{kq.get("co_mau", 20)}',
                      health='OK', quota_state='AVAILABLE')
    if kq.get('han_muc'):
        truong['quota_limits'] = kq['han_muc']
    so.dat(p, m, f'canary bóng (task song song, KHÔNG bật): {tt}', **truong)


# ---- vòng chính -------------------------------------------------------------

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--n', type=int, default=20, help='cỡ mẫu phân tầng')
    ap.add_argument('--nghi', type=float, default=3.0, help='giây nghỉ giữa lượt')
    ap.add_argument('--chi', default='', help='lọc: provider hoặc provider/model')
    a = ap.parse_args()

    if PAID_ALLOWED:
        print('PAID_ALLOWED phải là false trong task này', file=sys.stderr)
        return 2
    # Chốt chặn cứng: không có token production nào được nạp vào tiến trình đo.
    for x in ('XSGO_WORKER_TOKEN', 'XSGO_ADMIN_TOKEN'):
        os.environ.pop(x, None)

    os.makedirs(THU_MUC_BC, exist_ok=True)
    ung_vien = lay_ung_vien()
    if a.chi:
        ung_vien = [(p, m) for p, m in ung_vien
                    if p == a.chi or f'{p}/{m}' == a.chi]
    print(f'  ứng viên: {len(ung_vien)} model / {len(NHA_DUOC_DO)} nhà')
    print(f'  tiếng   : {",".join(LOCALE_BAT)}   ngưỡng {int(NGUONG*100)}%')
    print(f'  sổ ghi  : {SO_CACH_LY}  (CÁCH LY — sổ thật không bị đụng)\n')

    so = R.So(SO_CACH_LY)
    nha_dung = set()
    tat_ca = []

    for p, m in ung_vien:
        if p in nha_dung:
            print(f'  {p}/{m:46} BỎ QUA — nhà đã dừng vì tín hiệu tính tiền')
            tat_ca.append({'provider': p, 'model': m, 'trang_thai': 'DISABLED',
                           'locale_dat': [], 'goi': 0,
                           'ly_do': 'nhà đã dừng vì tín hiệu tính tiền'})
            continue
        print(f'  {p}/{m}')
        kq = do_mot_model(p, m, a.n, a.nghi)
        kq['co_mau'] = a.n
        if kq['trang_thai'] not in ('DISABLED',):
            kq['han_muc'] = lay_header_han_muc(p, m)
            kq['thong_luong'] = thong_luong(
                kq.get('han_muc') or {},
                (kq.get('lo_tot_nhat') or {}).get('don_vi_moi_luot') or 0)
        if kq.get('dung_ca_nha'):
            nha_dung.add(p)
            print(f'      DỪNG CẢ NHÀ {p}: {kq.get("ly_do")}')
        ghi_de_xuat(so, kq)
        so.luu()
        tat_ca.append(kq)
        with open(os.path.join(THU_MUC_BC, f'{slug(p)}__{slug(m)}.json'),
                  'w', encoding='utf-8') as f:
            json.dump(kq, f, ensure_ascii=False, indent=1)
        ty = kq.get('ty_le') or {}
        print(f'      → {kq["trang_thai"]:16} {kq.get("locale_dat")} '
              f'lô={(kq.get("lo_tot_nhat") or {}).get("cau", "—")} '
              f'gọi={kq.get("goi")} '
              + ' '.join(f'{l}={ty[l]:.0%}' for l in LOCALE_BAT
                         if ty.get(l) is not None))
        time.sleep(a.nghi)

    # GỘP, không ghi đè: chạy lại một nhà (ví dụ sau khi vá adapter) không được
    # xoá kết quả của 13 model kia — đo lại chúng chỉ để làm đầy file là tiêu
    # hạn mức miễn phí vào việc đã làm rồi.
    duong_kq = os.path.join(TAI, 'RESULTS.json')
    cu = []
    if os.path.exists(duong_kq):
        with open(duong_kq, encoding='utf-8') as f:
            cu = (json.load(f) or {}).get('ket_qua', [])
    moi = {f'{r["provider"]}/{r["model"]}': r for r in cu}
    moi.update({f'{r["provider"]}/{r["model"]}': r for r in tat_ca})
    with open(duong_kq, 'w', encoding='utf-8') as f:
        json.dump({'luc': int(time.time()), 'locales': LOCALE_BAT,
                   'nguong': NGUONG, 'paid_allowed': PAID_ALLOWED,
                   'ket_qua': [moi[k] for k in sorted(moi)]},
                  f, ensure_ascii=False, indent=1)
    print(f'\n  ghi: {os.path.join(TAI, "RESULTS.json")}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
