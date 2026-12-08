#!/usr/bin/env python3
"""CANARY BÓNG — đo một model mới bằng dữ liệu thật, nhưng KHÔNG ghi vào bài học.

"Bóng" ở đây có nghĩa đen: câu nguồn lấy từ video production, nhưng bản dịch
sinh ra chỉ để chấm điểm rồi vứt. Không có đường nào từ file này tới API nộp
bản dịch — model chưa chứng nhận không được chạm vào dữ liệu học viên (§5).

Cách chấm: đúng bộ kiểm tất định đã chứng nhận, đúng bộ mẫu phân tầng có seed.
Không nới bộ kiểm để model đẹp điểm (§7).

    python3 canary.py --provider openrouter --model x --locales vi,id --n 20
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import providers as P
import registry as R
from sampler import lay_mau
from validators import kiem

TEN = {'vi': 'Vietnamese', 'my': 'Burmese', 'ne': 'Nepali', 'id': 'Indonesian',
       'si': 'Sinhala', 'bn': 'Bengali', 'fil': 'Filipino'}

HARDSET = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                       'dataset', 'hardset.json')


def nap_mau(n: int, seed: int = 20260829) -> list[dict]:
    with open(HARDSET, encoding='utf-8') as f:
        d = json.load(f)
    return lay_mau(d['cau'], n, seed=seed)


def dung_prompt(cau: list[dict], locales: list[str]) -> str:
    """Cùng khuôn prompt đã chứng nhận: NGẮN, và nói rõ mỗi dòng độc lập.

    Prompt dài từng làm model dịch nhầm chính câu hướng dẫn (sự cố 22/8), nên
    đây không phải chỗ để sáng tạo.
    """
    ds = '\n'.join(f'{c["stable_id"]}\t{c["jp"]}' for c in cau)
    ng = ', '.join(f'{k}={TEN[k]}' for k in locales)
    return (f'Translate each Japanese line into: {ng}.\n'
            'Each line is INDEPENDENT. Do not use context from other lines.\n'
            'Keep all numbers exactly. Output ONLY a JSON array, one object per line:\n'
            '[{"id":"<id>","t":{' + ','.join(f'"{k}":"..."' for k in locales) +
            '}}]\n\n' + ds)


def boc_json(txt: str):
    """Bóc mảng JSON. KHÔNG vá JSON mù để ép PASS — hỏng thì trả None."""
    import re
    t = re.sub(r'^```(?:json)?|```$', '', (txt or '').strip(), flags=re.M).strip()
    for thu in (t,):
        try:
            d = json.loads(thu)
            break
        except Exception:
            d = None
    if d is None:
        m = re.search(r'\[.*\]', t, re.S)
        if not m:
            return None
        try:
            d = json.loads(m.group(0))
        except Exception:
            return None
    if isinstance(d, dict):
        for k in ('items', 'results', 'translations', 'data'):
            if isinstance(d.get(k), list):
                return d[k]
        # MỘT món trả về trần, không bọc mảng: `{"id":…,"t":{…}}`.
        #
        # Đo được 30/8: khi lô thu nhỏ còn ĐÚNG một câu, model trả object đơn
        # thay vì mảng một phần tử — bản dịch đúng và đủ, chỉ khác lớp vỏ. Bộ
        # bóc cũ trả None nên nhánh "thu nhỏ rồi thử lại" luôn thất bại ở bậc
        # cuối, và 145 câu của video 300 kẹt lại vì đúng lý do đó.
        #
        # Chỉ nhận khi có ĐỦ `id` và `t` là dict — không đoán mò hình dạng khác.
        if isinstance(d.get('id'), str) and isinstance(d.get('t'), dict):
            return [d]
        return None
    return d if isinstance(d, list) else None


# ---- phân loại thất bại (§7) --------------------------------------------
#
# Không tự kết luận "model sai" khi điểm thấp. Bốn lần trước ở lab, bảy lỗi hoá
# ra là bộ kiểm phạt model vì model làm ĐÚNG. Nên mỗi thất bại phải được xếp
# loại trước khi tính vào điểm.

def phan_loai(kq: dict, items, cau: list[dict]) -> str | None:
    if kq.get('thieu_khoa'):
        return 'INFRA_QUOTA'
    if kq.get('het_quota') or kq.get('http') == 429:
        return 'INFRA_QUOTA'
    if kq.get('mui_tra_tien'):
        return 'PAID_SIGNAL'
    if kq.get('loi'):
        return 'INFRA_QUOTA' if kq.get('http', 0) >= 500 or kq.get('http') == 0 \
            else 'SCHEMA_FAILURE'
    if items is None:
        return 'SCHEMA_FAILURE'
    tra = {str(i.get('id', '')) for i in items if isinstance(i, dict)}
    if not (tra & {c['stable_id'] for c in cau}):
        return 'SCHEMA_FAILURE'   # trả về nhưng ánh xạ id sai hoàn toàn
    return None


def do_mot_luot(provider: str, model: str, cau: list[dict], locales: list[str],
                max_tokens: int = 3000) -> dict:
    """Một lượt gọi + chấm. Trả điểm THEO TỪNG TIẾNG, không gộp trung bình.

    Gộp trung bình là cách che một thứ tiếng yếu: model đạt 100% vi/id nhưng
    0% my vẫn ra "67%" nhìn như tàm tạm.
    """
    kq = P.goi(provider, model, dung_prompt(cau, locales), max_tokens)
    items = boc_json(kq.get('text', '')) if not kq.get('loi') else None
    van_de = phan_loai(kq, items, cau)
    ra = {'http': kq.get('http'), 'latency_ms': kq.get('latency_ms'),
          'in_tok': kq.get('in_tok', 0), 'out_tok': kq.get('out_tok', 0),
          'van_de': van_de, 'loi': kq.get('loi'),
          'mui_tra_tien': kq.get('mui_tra_tien'),
          'theo_locale': {l: {'dat': 0, 'truot': 0} for l in locales},
          'thieu_cau': 0, 'chi_tiet': []}
    if van_de:
        return ra

    theo_id = {str(i['id']): (i.get('t') or {}) for i in items
               if isinstance(i, dict) and 'id' in i}
    for c in cau:
        got = theo_id.get(c['stable_id'])
        if not got:
            # Model bỏ sót câu = hỏng ánh xạ, KHÔNG phải lỗi chất lượng của
            # từng tiếng. Đếm riêng để không đổ oan cho tiếng nào.
            ra['thieu_cau'] += 1
            continue
        for l in locales:
            v = (got.get(l) or '').strip() if isinstance(got, dict) else ''
            if not v:
                ra['theo_locale'][l]['truot'] += 1
                ra['chi_tiet'].append((c['stable_id'], l, 'trống', c['jp'], ''))
                continue
            ok, ly_do = kiem(c['jp'], v, l)
            if ok:
                ra['theo_locale'][l]['dat'] += 1
            else:
                ra['theo_locale'][l]['truot'] += 1
                ra['chi_tiet'].append(
                    (c['stable_id'], l, ','.join(ly_do), c['jp'], v[:120]))
    return ra


def chay(provider: str, model: str, locales: list[str], n: int,
         lo: int, ngan_sach: int, seed: int = 20260829) -> dict:
    """Canary cho một model. `ngan_sach` = trần số lượt gọi (§19).

    Ngân sách là bắt buộc chứ không phải tuỳ chọn: nhà nào hạn mức nhỏ mà để
    canary chạy thoải mái thì production hết phần.
    """
    mau = nap_mau(n, seed)
    tong = {l: {'dat': 0, 'truot': 0} for l in locales}
    su_co, chi_tiet, goi_da_dung, thieu_cau = [], [], 0, 0
    do_tre, tok = [], 0
    for i in range(0, len(mau), lo):
        if goi_da_dung >= ngan_sach:
            su_co.append(f'dừng sớm: hết ngân sách canary ({ngan_sach} lượt)')
            break
        r = do_mot_luot(provider, model, mau[i:i + lo], locales)
        goi_da_dung += 1
        if r.get('mui_tra_tien'):
            # §21: có mùi tính tiền ⇒ DỪNG NGAY, không thử tiếp.
            return {'dung_khan': 'PAID_SIGNAL', 'chi_tiet': r['mui_tra_tien'],
                    'goi': goi_da_dung, 'theo_locale': tong}
        if r['van_de']:
            su_co.append(f"lô {i // lo}: {r['van_de']} {r.get('loi') or ''}".strip())
            if r['van_de'] in ('INFRA_QUOTA', 'PAID_SIGNAL'):
                break        # hết hạn mức thì dừng, KHÔNG quay vòng thử lại
            continue
        for l in locales:
            tong[l]['dat'] += r['theo_locale'][l]['dat']
            tong[l]['truot'] += r['theo_locale'][l]['truot']
        thieu_cau += r['thieu_cau']
        chi_tiet += r['chi_tiet']
        do_tre.append(r['latency_ms'])
        tok += r['in_tok'] + r['out_tok']

    ty_le = {l: (v['dat'] / (v['dat'] + v['truot'])) if (v['dat'] + v['truot']) else None
             for l, v in tong.items()}
    return {'provider': provider, 'model': model, 'seed': seed,
            'co_mau': n, 'lo': lo, 'goi': goi_da_dung,
            'theo_locale': tong, 'ty_le': ty_le, 'thieu_cau': thieu_cau,
            'su_co': su_co, 'chi_tiet': chi_tiet[:40],
            'do_tre_tb': int(sum(do_tre) / len(do_tre)) if do_tre else None,
            'token': tok}


def xep_hang(kq: dict, nguong: float = 0.90) -> tuple[str, list[str]]:
    """Áp cổng §8 → (trạng thái, danh sách tiếng được phép).

    Câu bị bỏ sót (`thieu_cau`) tính là hỏng ÁNH XẠ, và hỏng ánh xạ là lỗi hệ
    thống — nó nghĩa là câu A có thể nhận bản dịch của câu B. Không cho qua dù
    điểm từng tiếng có đẹp.
    """
    if kq.get('dung_khan'):
        return 'DISABLED', []

    # KHÔNG ĐO ĐƯỢC ≠ ĐO RỒI TRƯỢT.
    #
    # Lỗi thật 30/8: OpenRouter trả 429 ngay lô đầu, và bản trước của hàm này
    # trả REJECTED — tức là ghi vĩnh viễn vào sổ rằng một model CHƯA HỀ được đo
    # là "trượt". Sếp đã dặn từ vòng benchmark trước: 429 không phải lỗi chất
    # lượng dịch. Hết hạn mức thì hẹn đo lại, không kết án.
    do_duoc = [l for l, t in (kq.get('ty_le') or {}).items() if t is not None]
    if not do_duoc:
        su_co = kq.get('su_co') or []
        het_han = any('INFRA_QUOTA' in x or '429' in x for x in su_co)
        # KHÔNG CÒN TỒN TẠI ≠ CHƯA ĐO ĐƯỢC.
        #
        # Đo 13/9: `groq/llama-3.3-70b-versatile` trả 404 "model does not
        # exist", `openrouter/z-ai/glm-5.2:free` trả 404 "This model is
        # unavailable for free". Cả hai là VĨNH VIỄN — nhà cung cấp đã gỡ
        # model, hoặc đã bỏ gói miễn phí.
        #
        # Bản trước xếp chúng vào `TESTING` ("chưa đo được"), nên chúng nằm
        # trong danh sách chờ đo mãi mãi và mỗi lượt quét lại đốt hạn mức cho
        # một địa chỉ không có thật.
        chet = any('404' in x and ('does not exist' in x
                                   or 'unavailable for free' in x
                                   or 'No endpoints found' in x)
                   for x in su_co)
        if chet:
            return 'DISABLED', []
        return ('COOLDOWN' if het_han else 'TESTING'), []

    if kq.get('thieu_cau', 0) > 0:
        # Hỏng ánh xạ id là lỗi HỆ THỐNG: câu A có thể nhận bản dịch của câu B.
        # Điểm từng tiếng đẹp cũng không cứu được.
        return 'REJECTED', []
    dat = [l for l, t in (kq.get('ty_le') or {}).items()
           if t is not None and t >= nguong]
    if not dat:
        return 'REJECTED', []
    if len(dat) == len(do_duoc) == 7:
        return 'CERTIFIED_FREE', dat
    return 'LOCALE_LIMITED', dat


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--provider', required=True)
    ap.add_argument('--model', required=True)
    # Mặc định ĐỦ BẢY tiếng. Chú thích cũ ở đây ghi "si/bn/fil bị sếp tắt
    # (30/8)" — hết hiệu lực: ba tiếng đó đang chạy production và ghi nhiều
    # hơn bốn tiếng kia.
    #
    # Và phải là BẢY, không được đo lẻ ba tiếng: `--ghi-so` ghi
    # `allowed_locales=dat`, tức GHI ĐÈ. Đo lẻ si/bn/fil rồi ghi sổ là xoá
    # mất vi/my/ne/id của chính nhà đó — hỏng production cho bốn tiếng để
    # thêm ba tiếng.
    ap.add_argument('--locales', default='vi,my,ne,id,si,bn,fil')
    ap.add_argument('--n', type=int, default=20)
    ap.add_argument('--lo', type=int, default=10)
    ap.add_argument('--ngan-sach', type=int, default=4)
    ap.add_argument('--ghi-so', action='store_true',
                    help='tự phong cấp vào sổ nếu đạt cổng §8')
    a = ap.parse_args()
    loc = [x for x in a.locales.split(',') if x]
    t0 = time.time()
    kq = chay(a.provider, a.model, loc, a.n, a.lo, a.ngan_sach)
    tt, dat = xep_hang(kq)
    kq['trang_thai'] = tt
    kq['locale_dat'] = dat
    kq['giay'] = round(time.time() - t0, 1)
    print(json.dumps(kq, ensure_ascii=False, indent=1))

    if a.ghi_so:
        so = R.So()
        so.them(a.provider, a.model)
        if tt in R.DUOC_DUNG:
            # §10: chứng nhận CHẤT LƯỢNG chưa đủ để cho vào lịch chạy. Còn phải
            # có cỡ lô ĐO RIÊNG cho nhà này. Bê 20×7 của Groq sang model khác
            # thì hoặc phí hạn mức, hoặc mất dữ liệu âm thầm — model trả thiếu
            # id mà vẫn đúng JSON, nhìn vào tưởng xong.
            #
            # Nên ở đây: ghi trạng thái đã đạt, nhưng chỉ BẬT khi đã có cỡ lô.
            cu = so.lay(a.provider, a.model) or {}
            co_lo = bool((cu.get('batch_policy') or {}).get('sentences'))
            so.dat(a.provider, a.model,
                   f'canary đạt cổng §8: {kq["ty_le"]}'
                   + ('' if co_lo else ' — CHƯA bật: thiếu cỡ lô đo riêng (§10)'),
                   enabled=co_lo, certification_status=tt, allowed_locales=dat,
                   certified_at=int(time.time()), validator_version='v1',
                   benchmark_fingerprint=f'seed{kq["seed"]}-n{a.n}',
                   health='OK')
        elif tt in ('COOLDOWN', 'TESTING'):
            # Chưa đo được. Giữ nguyên hồ sơ, chỉ ghi lý do hoãn — để hôm sau
            # hạn mức reset thì con này vẫn còn trong danh sách chờ đo.
            #
            # KHÔNG tắt một nhà ĐÃ CHỨNG NHẬN chỉ vì canary gặp 429.
            #
            # Bản trước ghi thẳng `enabled=False`, trái với chính câu chú thích
            # ngay trên nó. Đo 13/9: canary ba nhà cohere/mistral trượt vì
            # "Trial key 1000 lượt/tháng" — cả ba đang phục vụ vi/my/ne/id trên
            # production. Suýt tắt ba nhà đang chạy để đổi lấy một phép đo
            # KHÔNG thực hiện được.
            #
            # `xep_hang` đã nói rõ: 429 là KHÔNG ĐO ĐƯỢC, không phải ĐO RỒI
            # TRƯỢT. Chỗ này phải hành xử đúng như thế.
            cu = so.lay(a.provider, a.model) or {}
            giu_bat = bool(cu.get('enabled')) and \
                cu.get('certification_status') in R.DUOC_DUNG
            so.dat(a.provider, a.model, f'chưa đo được: {tt}',
                   enabled=giu_bat,
                   certification_status=(cu.get('certification_status')
                                         if giu_bat else tt),
                   quota_state='COOLDOWN' if tt == 'COOLDOWN' else 'AVAILABLE',
                   last_429=int(time.time()) if tt == 'COOLDOWN' else None,
                   cooldown_until=int(time.time()) + 3600 if tt == 'COOLDOWN' else 0,
                   last_error=str(kq.get('su_co'))[:200])
        else:
            so.dat(a.provider, a.model, f'canary trượt: {tt}',
                   enabled=False, certification_status=tt,
                   last_error=str(kq.get('su_co') or kq.get('chi_tiet'))[:200])
        so.luu()
        print(f'  → sổ: {a.provider}/{a.model} = {tt} {dat}', file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())
