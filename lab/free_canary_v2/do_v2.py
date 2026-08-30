#!/usr/bin/env python3
"""BƯỚC B — đo chất lượng + cỡ lô cho những con BƯỚC A nói là gọi được.

Giữ nguyên bộ mẫu phân tầng, seed, và bộ kiểm đã chứng nhận của v1. Khác v1 ở
bốn chỗ, tất cả đều là chỗ v1 tự chỉ ra là sai:

1. **Ứng viên đến từ danh mục sống**, không từ sổ (v1 mất 4 ô vì 404/410).
2. **Phân loại thất bại theo §6**, không gộp mọi HTTP < 500 vào SCHEMA_FAILURE.
   v1 ghi 401 và 410 thành "trượt chất lượng" cho model CHƯA HỀ ĐƯỢC GỌI.
3. **Cùng trần token** cho leo thang cỡ lô và cho chấm điểm. Chọn ở một điều
   kiện rồi chấm ở điều kiện chật hơn thì con số chứng nhận nói về thứ khác.
4. **Ngân sách lượt gọi theo NHÀ**, không theo model. OpenRouter có 50
   lượt/ngày cho CẢ khoá; trần-theo-model không nhìn thấy trần đó.

KHÔNG ghi sổ thật. KHÔNG bật nhà nào. KHÔNG deploy.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

TAI = os.path.dirname(os.path.abspath(__file__))
GOC = os.path.dirname(os.path.dirname(TAI))
sys.path.insert(0, os.path.join(GOC, 'scripts', 'translation'))
sys.path.insert(0, TAI)

import canary as C          # noqa: E402
import providers as P       # noqa: E402
import registry as R        # noqa: E402

LOCALE_BAT = ['vi', 'my', 'ne', 'id']
NGUONG = 0.90
SEED = 20260829
MAX_TOKENS = 6000           # DÙNG CHUNG cho leo thang và cho chấm điểm
BAC_LO = [1, 5, 10, 20, 30]

SO_CACH_LY = os.path.join(TAI, 'registry_canary_v2.json')

# Kho thật (§79, đã đếm): 383 câu/video × 4 tiếng = 1.532 đơn vị cho một video.
DON_VI_MOI_VIDEO = 383 * len(LOCALE_BAT)

# Ngân sách lượt gọi theo NHÀ cho cả đợt đo. Hạn mức miễn phí là tài nguyên
# chung với production — canary tiêu hết thì không còn gì để dịch thật.
NGAN_SACH_NHA = {
    'openrouter': 40,    # nhà tự khai is_free_tier ⇒ 50 lượt/NGÀY cho cả khoá
    'cohere': 60,        # x-endpoint-monthly-call-limit: 1000 lượt/THÁNG
    'gemini': 120,
    'cloudflare': 150,
    'nvidia': 150,
    'mistral': 120,
}


# ---- phân loại thất bại (§6) — thay bản gộp của canary.phan_loai -----------

def phan_loai(kq: dict, items, cau: list[dict]) -> str | None:
    """Sáu nhánh, mỗi nhánh dẫn tới một hành động KHÁC nhau.

    `canary.phan_loai` gộp mọi HTTP < 500 vào SCHEMA_FAILURE. Hệ quả thật ở
    v1: Cerebras (401) và NVIDIA (410) bị ghi là trượt chất lượng dù chưa dịch
    câu nào — và một model bị ghi "trượt" thì không ai đo lại nó nữa.
    """
    ma = kq.get('http') or 0
    if kq.get('thieu_khoa'):
        return 'AUTH_ERROR'
    if kq.get('mui_tra_tien') or ma == 402:
        return 'PAYMENT_BLOCKED'
    if ma in (401, 403):
        return 'AUTH_ERROR'
    if ma in (404, 410):
        return 'MODEL_REMOVED'
    if ma == 429 or kq.get('het_quota'):
        return 'INFRA_QUOTA'
    if ma >= 500 or ma == 0:
        return 'INFRA_QUOTA'
    if kq.get('loi'):
        return 'SCHEMA_ERROR'
    if items is None:
        return 'SCHEMA_ERROR'
    tra = {str(i.get('id', '')) for i in items if isinstance(i, dict)}
    if not (tra & {c['stable_id'] for c in cau}):
        return 'SCHEMA_ERROR'
    return None


# Hai loại này nghĩa là CHƯA ĐO ĐƯỢC — không bao giờ được thành REJECTED.
CHUA_DO_DUOC = {'AUTH_ERROR', 'MODEL_REMOVED', 'INFRA_QUOTA', 'PAYMENT_BLOCKED'}


def mot_luot(provider: str, model: str, cau: list[dict]) -> dict:
    """Một lượt gọi + chấm, dùng bộ kiểm đã chứng nhận, phân loại theo §6."""
    kq = P.goi(provider, model, C.dung_prompt(cau, LOCALE_BAT), MAX_TOKENS)
    items = C.boc_json(kq.get('text', '')) if not kq.get('loi') else None
    van_de = phan_loai(kq, items, cau)
    ra = {'http': kq.get('http'), 'latency_ms': kq.get('latency_ms'),
          'in_tok': kq.get('in_tok', 0), 'out_tok': kq.get('out_tok', 0),
          'van_de': van_de, 'loi': (kq.get('loi') or '')[:220],
          'mui_tra_tien': kq.get('mui_tra_tien'),
          'theo_locale': {l: {'dat': 0, 'truot': 0} for l in LOCALE_BAT},
          'thieu_cau': 0, 'chi_tiet': []}
    if van_de:
        return ra
    theo_id = {str(i['id']): (i.get('t') or {}) for i in items
               if isinstance(i, dict) and 'id' in i}
    for c in cau:
        got = theo_id.get(c['stable_id'])
        if not got:
            ra['thieu_cau'] += 1
            continue
        for l in LOCALE_BAT:
            v = (got.get(l) or '').strip() if isinstance(got, dict) else ''
            if not v:
                ra['theo_locale'][l]['truot'] += 1
                ra['chi_tiet'].append([c['stable_id'], l, 'trống', c['jp'], ''])
                continue
            ok, ly_do = C.kiem(c['jp'], v, l)
            if ok:
                ra['theo_locale'][l]['dat'] += 1
            else:
                ra['theo_locale'][l]['truot'] += 1
                ra['chi_tiet'].append(
                    [c['stable_id'], l, ','.join(ly_do), c['jp'], v[:130]])
    return ra


# ---- cỡ lô riêng, cùng trần token với lúc chấm ------------------------------

def tim_lo(provider: str, model: str, nghi: float, con_lai: list[int]) -> dict:
    """Leo 1→5→10→20→30, DỪNG ở bậc đầu tiên hỏng. Trả cả lý do dừng."""
    bac, tot = [], None
    for n in BAC_LO:
        if con_lai[0] <= 0:
            bac.append({'cau': n, 'ghi_chu': 'dừng: hết ngân sách lượt của nhà'})
            break
        mau = C.nap_mau(max(n, 5), SEED)[:n]
        r = mot_luot(provider, model, mau)
        con_lai[0] -= 1
        dat = sum(v['dat'] for v in r['theo_locale'].values())
        truot = sum(v['truot'] for v in r['theo_locale'].values())
        o = len(mau) * len(LOCALE_BAT)
        b = {'cau': n, 'o_yeu_cau': o, 'dat': dat, 'truot': truot,
             'thieu_cau': r['thieu_cau'], 'van_de': r['van_de'],
             'loi': r['loi'][:160], 'ms': r['latency_ms'],
             'ty_le': (dat / o) if o else 0.0, 'don_vi_dat': dat,
             'out_tok': r['out_tok']}
        bac.append(b)
        if r['van_de'] in CHUA_DO_DUOC:
            b['ghi_chu'] = f'dừng: {r["van_de"]} — CHƯA ĐO ĐƯỢC, không phải trượt'
            break
        if r['thieu_cau'] or r['van_de'] == 'SCHEMA_ERROR':
            b['ghi_chu'] = 'dừng: mất ánh xạ stable_id hoặc vỡ JSON'
            break
        if b['ty_le'] < NGUONG:
            b['ghi_chu'] = f'dừng: chất lượng tụt dưới {int(NGUONG*100)}%'
            break
        if tot is None or b['don_vi_dat'] > tot['don_vi_dat']:
            tot = b
        time.sleep(nghi)
    return {'bac': bac, 'tot_nhat': tot}


def canary(provider: str, model: str, n: int, lo: int, nghi: float,
           con_lai: list[int]) -> dict:
    mau = C.nap_mau(n, SEED)
    tong = {l: {'dat': 0, 'truot': 0} for l in LOCALE_BAT}
    su_co, chi_tiet, goi, thieu = [], [], 0, 0
    tre, tok, lo_dat, lo_thu, loai_hong = [], 0, 0, 0, []
    for i in range(0, len(mau), lo):
        if con_lai[0] <= 0:
            su_co.append('dừng sớm: hết ngân sách lượt của nhà')
            break
        r = mot_luot(provider, model, mau[i:i + lo])
        con_lai[0] -= 1
        goi += 1
        lo_thu += 1
        if r['van_de']:
            su_co.append(f"lô {i // lo}: {r['van_de']} {r['loi']}".strip())
            loai_hong.append(r['van_de'])
            if r['van_de'] in CHUA_DO_DUOC:
                break
            time.sleep(nghi)
            continue
        lo_dat += 1
        for l in LOCALE_BAT:
            tong[l]['dat'] += r['theo_locale'][l]['dat']
            tong[l]['truot'] += r['theo_locale'][l]['truot']
        thieu += r['thieu_cau']
        chi_tiet += r['chi_tiet']
        tre.append(r['latency_ms'])
        tok += r['in_tok'] + r['out_tok']
        time.sleep(nghi)
    ty_le = {l: (v['dat'] / (v['dat'] + v['truot'])) if (v['dat'] + v['truot'])
             else None for l, v in tong.items()}
    cham = max((v['dat'] + v['truot']) for v in tong.values()) if tong else 0
    return {'seed': SEED, 'co_mau_yeu_cau': n, 'cau_da_cham': cham, 'lo': lo,
            'goi': goi, 'lo_dat': lo_dat, 'lo_thu': lo_thu,
            'max_tokens': MAX_TOKENS, 'theo_locale': tong, 'ty_le': ty_le,
            'thieu_cau': thieu, 'su_co': su_co, 'chi_tiet': chi_tiet[:40],
            'loai_hong': sorted(set(loai_hong)),
            'do_tre_tb': int(sum(tre) / len(tre)) if tre else None, 'token': tok}


# ---- xếp hạng §8 ------------------------------------------------------------

def xep_hang(kq: dict, chan: str | None) -> tuple[str, list[str]]:
    """Trạng thái §8. KHÔNG dùng CERTIFIED_PRODUCTION trong task song song này."""
    if chan == 'PAYMENT_BLOCKED':
        return 'PAYMENT_BLOCKED', []
    if chan == 'AUTH_ERROR':
        return 'AUTH_BLOCKED', []
    if chan in ('MODEL_REMOVED', 'INFRA_QUOTA', 'SCHEMA_ERROR', 'ECHO_TEMPLATE'):
        return 'NOT_TESTABLE', []
    ty = kq.get('ty_le') or {}
    do_duoc = [l for l, t in ty.items() if t is not None]
    if not do_duoc:
        return 'NOT_TESTABLE', []
    if kq.get('thieu_cau', 0) > 0:
        # Hỏng ánh xạ id là lỗi HỆ THỐNG: câu A nhận bản dịch của câu B. Điểm
        # từng tiếng đẹp cũng không cứu được.
        return 'REJECTED', []
    dat = [l for l in LOCALE_BAT if ty.get(l) is not None and ty[l] >= NGUONG]
    if not dat:
        return 'REJECTED', []
    if len(dat) == len(LOCALE_BAT):
        return 'READY_FOR_INTEGRATION', dat
    return 'LOCALE_LIMITED', dat


# Từ vựng trạng thái của task này KHÔNG phải từ vựng của sổ production.
#
# `registry.TRANG_THAI` là danh sách của production, và nó ĐÚNG khi từ chối
# `READY_FOR_INTEGRATION` — sổ production không nên biết tới một trạng thái chỉ
# có nghĩa trong một task song song. Sửa `registry.py` cho vừa lab là đem rủi
# ro của lab vào file mà worker thật đọc.
#
# Nên: dịch sang từ vựng sổ để ghi, và giữ NGUYÊN trạng thái v2 ở một trường
# riêng. Không mất thông tin, không nới luật của production.
SANG_TU_VUNG_SO = {
    'READY_FOR_INTEGRATION': 'CERTIFIED_FREE',
    'LOCALE_LIMITED': 'LOCALE_LIMITED',
    'REJECTED': 'REJECTED',
    'NOT_TESTABLE': 'TESTING',
    'AUTH_BLOCKED': 'DISABLED',
    'PAYMENT_BLOCKED': 'DISABLED',
}


def ghi_so(so: R.So, r: dict) -> None:
    """Ghi ĐỀ XUẤT vào sổ CÁCH LY. `enabled` luôn False — task này không bật."""
    p, m = r['provider'], r['model']
    so.them(p, m)
    t = {'enabled': False,
         'certification_status': SANG_TU_VUNG_SO.get(r['trang_thai'], 'TESTING'),
         'v2_status': r['trang_thai'],
         'allowed_locales': r.get('locale_dat') or [],
         'last_error': (r.get('ly_do') or str(r.get('su_co') or ''))[:200]}
    if r.get('lo_tot_nhat'):
        t['batch_policy'] = {'sentences': r['lo_tot_nhat']['cau'],
                             'locales': len(LOCALE_BAT),
                             'units': r['lo_tot_nhat']['don_vi_dat'],
                             'chung_nhan': f'canary v2 {time.strftime("%Y-%m-%d")}'}
    if r.get('han_muc'):
        t['quota_limits'] = r['han_muc']
    so.dat(p, m, f'canary v2 (song song, KHÔNG bật): {r["trang_thai"]}', **t)


def han_muc_header(kq_headers: dict) -> dict:
    h = {k.lower(): str(v) for k, v in (kq_headers or {}).items()}
    return {k: v for k, v in h.items()
            if k.startswith(('x-ratelimit', 'ratelimit', 'x-trial',
                             'x-endpoint', 'retry-after'))}


def do_mot(provider: str, model: str, n: int, nghi: float,
           con_lai: list[int]) -> dict:
    t0 = time.time()
    ra = {'provider': provider, 'model': model, 'locales': LOCALE_BAT,
          'luc': int(t0)}
    if not P.co_khoa(provider):
        ra.update(trang_thai='AUTH_BLOCKED', locale_dat=[],
                  ly_do='thiếu khoá ở env local', goi=0)
        return ra

    bs = tim_lo(provider, model, nghi, con_lai)
    ra['bac_lo'] = bs['bac']
    cuoi = bs['bac'][-1] if bs['bac'] else {}
    if not bs['tot_nhat']:
        tt, _ = xep_hang({}, cuoi.get('van_de'))
        if tt == 'NOT_TESTABLE' and not cuoi.get('van_de'):
            tt = 'REJECTED'
        ra.update(trang_thai=tt, locale_dat=[],
                  ly_do=f'không bậc lô nào qua: {cuoi.get("ghi_chu") or ""} '
                        f'{cuoi.get("loi") or ""}'.strip()[:220],
                  goi=len(bs['bac']), giay=round(time.time() - t0, 1))
        return ra

    lo = bs['tot_nhat']['cau']
    ra['lo_tot_nhat'] = bs['tot_nhat']
    time.sleep(nghi)
    kq = canary(provider, model, n, lo, nghi, con_lai)
    ra['canary'] = {k: v for k, v in kq.items() if k != 'chi_tiet'}
    ra['truot_mau'] = kq['chi_tiet'][:25]
    chan = kq['loai_hong'][0] if (kq['loai_hong'] and not any(
        t is not None for t in (kq['ty_le'] or {}).values())) else None
    tt, dat = xep_hang(kq, chan)
    ra.update(trang_thai=tt, locale_dat=dat, ty_le=kq['ty_le'],
              thieu_cau=kq['thieu_cau'], su_co=kq['su_co'],
              do_tre_tb=kq['do_tre_tb'], cau_da_cham=kq['cau_da_cham'],
              goi=len(bs['bac']) + kq['goi'],
              on_dinh=f"{kq['lo_dat']}/{kq['lo_thu']} lô",
              giay=round(time.time() - t0, 1))

    # Cảnh báo KHÔNG hạ trạng thái — chỉ nói rõ bằng chứng mỏng ở đâu.
    cb = []
    if kq['cau_da_cham'] < n:
        cb.append(f'chỉ chấm được {kq["cau_da_cham"]}/{n} câu')
    if kq['lo_dat'] < kq['lo_thu']:
        cb.append(f'{kq["lo_thu"] - kq["lo_dat"]}/{kq["lo_thu"]} lô hỏng '
                  f'({",".join(kq["loai_hong"])}) — chưa ổn định')
    if lo <= 1:
        cb.append('cỡ lô 1 câu — thông lượng quá thấp để gánh hàng đợi')
    if (ra.get('do_tre_tb') or 0) > 60000:
        cb.append(f'độ trễ {ra["do_tre_tb"]}ms/lượt — quá chậm cho hàng đợi')
    if cb:
        ra['canh_bao'] = cb
    return ra


def luu_ket_qua(moi: list[dict]) -> None:
    """GỘP, không ghi đè: chạy lại một nhà không được xoá kết quả của nhà khác.

    Đo lại 13 model kia chỉ để làm đầy file là tiêu hạn mức miễn phí vào việc
    đã làm xong.
    """
    duong = os.path.join(TAI, 'KET_QUA_V2.json')
    cu = []
    if os.path.exists(duong):
        cu = (json.load(open(duong, encoding='utf-8')) or {}).get('ket_qua', [])
    gop = {f'{r["provider"]}/{r["model"]}': r for r in cu}
    gop.update({f'{r["provider"]}/{r["model"]}': r for r in moi})
    tam = duong + '.tmp'
    with open(tam, 'w', encoding='utf-8') as f:
        json.dump({'luc': int(time.time()), 'locales': LOCALE_BAT,
                   'nguong': NGUONG, 'paid_allowed': False, 'seed': SEED,
                   'max_tokens': MAX_TOKENS,
                   'ket_qua': [gop[k] for k in sorted(gop)]}, f,
                  ensure_ascii=False, indent=1)
    os.replace(tam, duong)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--nha', required=True)
    ap.add_argument('--model', default='', help='lọc 1 model')
    ap.add_argument('--n', type=int, default=20)
    ap.add_argument('--nghi', type=float, default=3.0)
    ap.add_argument('--ngan-sach', type=int, default=0, help='ghi đè trần nhà')
    a = ap.parse_args()

    for x in ('XSGO_WORKER_TOKEN', 'XSGO_ADMIN_TOKEN'):
        os.environ.pop(x, None)

    td = os.path.join(TAI, f'TD_{a.nha}.json')
    if not os.path.exists(td):
        print(f'chưa có {td} — chạy tham_do.py trước', file=sys.stderr)
        return 2
    ok = [r for r in json.load(open(td, encoding='utf-8'))['ket_qua']
          if r['loai'] == 'OK' and (not a.model or r['m'] == a.model)]
    if not ok:
        print('không con nào GỌI ĐƯỢC ở bước A', file=sys.stderr)
        return 1

    con_lai = [a.ngan_sach or NGAN_SACH_NHA.get(a.nha, 100)]
    print(f'  nhà {a.nha} · {len(ok)} ứng viên · ngân sách {con_lai[0]} lượt\n',
          file=sys.stderr)
    so = R.So(SO_CACH_LY)
    tat_ca = []
    for u in ok:
        print(f"  {u['m']}", file=sys.stderr)
        r = do_mot(a.nha, u['m'], a.n, a.nghi, con_lai)
        r['ly_do_chon'] = u['ly_do']
        r['han_muc'] = u.get('han_muc') or {}
        # Số đo được ghi TRƯỚC, sổ ghi sau.
        #
        # Đo được 30/8: `ghi_so` ném vì sổ không biết từ `READY_FOR_INTEGRATION`,
        # và cả phép đo SEA-LION — đã tiêu hạn mức thật, đã đạt cổng — biến mất
        # cùng tiến trình. Một lỗi ở tầng sổ sách không được phép vứt đi thứ đã
        # trả tiền bằng hạn mức để có.
        tat_ca.append(r)
        luu_ket_qua(tat_ca)
        try:
            ghi_so(so, r)
            so.luu()
        except Exception as e:                                # noqa: BLE001
            r['loi_ghi_so'] = f'{type(e).__name__}: {e}'[:200]
            print(f'      ! không ghi được vào sổ cách ly: {e}', file=sys.stderr)
        ty = r.get('ty_le') or {}
        print(f"      → {r['trang_thai']:22} {r.get('locale_dat')} "
              f"lô={(r.get('lo_tot_nhat') or {}).get('cau','—')} "
              f"gọi={r.get('goi')} còn={con_lai[0]} "
              + ' '.join(f'{l}={ty[l]:.0%}' for l in LOCALE_BAT
                         if ty.get(l) is not None), file=sys.stderr)
        if r.get('canh_bao'):
            print(f"      ! {' · '.join(r['canh_bao'])}", file=sys.stderr)
        if r.get('ly_do'):
            print(f"      └ {r['ly_do'][:170]}", file=sys.stderr)

    print(f'\n  ghi: {os.path.join(TAI, "KET_QUA_V2.json")}   '
          f'(ngân sách còn {con_lai[0]} lượt)', file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())
