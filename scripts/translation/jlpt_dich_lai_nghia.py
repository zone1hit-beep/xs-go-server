#!/usr/bin/env python3
"""Dịch LẠI nghĩa từ vựng JLPT — TỪ TIẾNG NHẬT, không qua tiếng Anh.

Sếp 12/10/2026: "dịch 1909 rồi lam tiep".

Vì sao phải dịch lại: `meaning_status` của chính dữ liệu tự thú 1.909 nghĩa ở
N3/N2/N1 là `generated_local_ollama` / `proposed_from_wiktionary` — máy sinh,
chưa ai duyệt. Và soi mẫu thì sai thật, sai ngay từ TIẾNG VIỆT:

    ゴム  = cao su  →  vi "lợi"  · fil "pakinabang" (lợi ích) · si "වාසිය"
    ばね  = lò xo   →  fil "Spring." (tiếng Anh)  · si "වසන්තය" (MÙA xuân)
    ぺん  = bút     →  si "ධාවනිය"

`ゴム` bị đọc thành "gum" → "lợi", rồi mọi tiếng khác dịch tiếp TỪ CÁI SAI ĐÓ.
Chuỗi sai nối nhau. Gốc bệnh là dịch qua tiếng Anh; chữa là dịch thẳng từ tiếng
Nhật — `ばね` trong tiếng Nhật chỉ có một nghĩa là lò xo, không có đường nào
lẫn sang mùa xuân.

Dùng ĐÚNG đường mà worker video đang dùng: `router.chon` chọn nhà đã chứng
nhận, `providers.goi` gọi, `canary.dung_prompt` dựng prompt NGẮN đã chứng nhận
(prompt dài từng làm model dịch nhầm câu hướng dẫn — sự cố 22/8), rồi
`validators.kiem` chấm. Toàn nhà MIỄN PHÍ, ¥0.

GHI RA TỆP NHÁP, KHÔNG đụng `assets/jlpt/`. Đó là nội dung chuẩn của sản phẩm
trả phí; sếp xem mẫu rồi mới áp.

    python3 jlpt_dich_lai_nghia.py --so 30        # thử 30 từ
    python3 jlpt_dich_lai_nghia.py --tat-ca
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import canary                                        # noqa: E402
import providers as P                                # noqa: E402
import registry as R                                 # noqa: E402
import router as RT                                  # noqa: E402
from rate_limiter import DieuTietToken, TranQuota     # noqa: E402
from validators import kiem                          # noqa: E402

ASSET = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     '..', '..', '..', 'xs_go', '.worktrees',
                     'build18-sweep', 'assets', 'jlpt')
BAC = ['n3', 'n2', 'n1']
LOC = ['vi', 'my', 'ne', 'id']
MAY_SINH = ('generated_local_ollama', 'proposed_from_wiktionary')
TU_MOI_LO = 12
NGHI_GIUA_LO = int(os.environ.get('XSGO_NGHI_LO', '45'))
NGHI_HET_NHA = int(os.environ.get('XSGO_NGHI_HET', '180'))
RA = os.path.expanduser(os.environ.get('XSGO_JLPT_RA',
                        '~/.xsgo_worker/jlpt_nghia_moi.jsonl'))


def can_dich() -> list[dict]:
    """Từ có nghĩa do MÁY sinh, chưa duyệt. Dedup theo `ja`, sắp tất định."""
    ra, thay = [], {}
    for bac in BAC:
        p = os.path.join(ASSET, f'{bac}_bai.json')
        d = json.load(open(p, encoding='utf-8'))
        bai = d['bai'] if isinstance(d, dict) and 'bai' in d else d
        for b in bai:
            for v in b.get('vocabulary') or []:
                if v.get('meaning_status') not in MAY_SINH:
                    continue
                ja = (v.get('ja') or '').strip()
                if not ja or ja in thay:
                    continue
                thay[ja] = 1
                ra.append({
                    'vocab_id': v.get('vocab_id') or '',
                    'bac': bac,
                    'ja': ja,
                    'reading': (v.get('reading') or '').strip(),
                    'word_class': v.get('word_class') or '',
                    'cu': {'vi': v.get('vi'), **(v.get('vi_i18n') or {})},
                })
    ra.sort(key=lambda x: (x['bac'], x['vocab_id'], x['ja']))
    return ra


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--so', type=int, default=0, help='0 = tất cả')
    ap.add_argument('--tat-ca', action='store_true')
    a = ap.parse_args()

    ds = can_dich()
    print(f'từ có nghĩa MÁY SINH, chưa duyệt (dedup theo ja): {len(ds):,}')
    if not (a.tat_ca or a.so):
        print('  (chưa chạy — thêm --so N hoặc --tat-ca)')
        return 0
    if a.so:
        ds = ds[:a.so]
    print(f'sẽ dịch: {len(ds):,} từ × {len(LOC)} tiếng = {len(ds)*len(LOC):,} ô\n')

    so = R.So()
    dt = DieuTietToken(TranQuota())
    xong = {}
    # Bỏ qua cả những từ đã thử ở LƯỢT TRƯỚC, không chỉ lượt này.
    #
    # Thiếu vế này thì lượt 3 dịch lại cả 1.007 từ để tìm 24 từ chưa thử —
    # tốn hàng giờ công suất cho việc đã làm rồi.
    nguon = [RA] + [os.path.expanduser(x) for x in
                    (os.environ.get('XSGO_JLPT_DA_THU') or '').split(':') if x]
    for p_ in nguon:
        if not os.path.exists(p_):
            continue
        for line in open(p_, encoding='utf-8'):
            try:
                d = json.loads(line)
            except Exception:
                continue
            # CHỈ bỏ qua từ đã lấy được nghĩa DÙNG ĐƯỢC.
            #
            # Đo 1/11: trong 1.872 từ đã thử, 1.092 (58%) KHÔNG lấy được nghĩa
            # nào — nhà cung cấp lỗi, hết hạn mức, hoặc bản dịch trượt bộ kiểm.
            # Bỏ qua cả nhóm đó thì lượt sau không bao giờ thử lại chúng, và
            # con số "chưa duyệt" đứng im mãi mà nhìn vào tưởng đã làm hết.
            if (d.get('moi') or {}).get('vi'):
                xong[d['ja']] = d
    print(f'đã có trong tệp nháp: {len(xong):,} từ (bỏ qua)')
    con = [x for x in ds if x['ja'] not in xong]

    f = open(RA, 'a', encoding='utf-8')
    dat = truot = 0
    i = 0
    while i < len(con):
        lo = con[i:i + TU_MOI_LO]
        # Gửi kèm CÁCH ĐỌC và TỪ LOẠI.
        #
        # Thử lần đầu chỉ gửi chữ Hán, và nó thụt lùi ở đúng những từ đa nghĩa:
        # `代` đọc しろ là "giá/tiền" (電話代 = tiền điện thoại), nhưng model
        # không có cách nào biết nên trả "thay thế". `強いて` là PHÓ TỪ, gửi trơ
        # thì bị dịch như động từ.
        #
        # Vẫn giữ prompt NGẮN: chỉ thêm vào chính dòng dữ liệu, không thêm câu
        # hướng dẫn nào — prompt dài từng làm model dịch nhầm câu hướng dẫn
        # (sự cố 22/8).
        cau = [{'stable_id': x['vocab_id'] or f'w{j}',
                'jp': (f"{x['ja']}（{x['reading']}・{x['word_class']}）"
                       if x['reading'] and x['word_class'] else
                       (f"{x['ja']}（{x['reading']}）" if x['reading'] else x['ja']))}
               for j, x in enumerate(lo)]
        # HỎI HAI NHÀ, chỉ tin khi hai nhà ĐỒNG Ý.
        #
        # Vì sao cần: bộ kiểm canh số, hệ chữ, echo — nó KHÔNG chấm được
        # nghĩa. Thử 24 từ thì cả 24 ô đều qua bộ kiểm ở cả hai lần, trong khi
        # `部下` ra "bộ hạ" (sắc thái xấu) thua hẳn nghĩa cũ "người dưới quyền".
        # Một cổng không thấy được cái sai thì không phải cổng.
        #
        # Hai nhà độc lập cùng ra một chữ thì xác suất cùng sai một kiểu thấp
        # hẳn; lệch nhau thì ĐÁNH DẤU để người đọc, không tự áp. Đây là cổng
        # ĐO ĐƯỢC, không phải niềm tin.
        # Lấy HAI nhà KHÁC NHAU tường minh.
        #
        # `RT.chon` xếp hạng tất định nên gọi hai lần luôn ra cùng một nhà —
        # thử rồi, và "hai ý kiến" hoá ra là một. Nên đọc thẳng danh sách ứng
        # viên và lấy hai nhà đầu KHÁC NHÀ nhau (khác `provider_id`, không chỉ
        # khác model: hai model cùng nhà hay dùng chung một gốc, đồng ý với
        # nhau không chứng minh được gì).
        ung = so.dung_duoc('vi') or []
        chon2, da_nha = [], set()
        for r in sorted(ung, key=lambda r: (
                0 if r.get('health') == 'OK' else 1, r['provider_id'])):
            if r['provider_id'] in da_nha:
                continue
            da_nha.add(r['provider_id'])
            chon2.append((r['provider_id'], r['model_id']))
            if len(chon2) == 2:
                break
        if not chon2:
            # CHỜ, đừng dừng. Hạn mức miễn phí là trần THEO PHÚT, không phải
            # cạn theo ngày: đo 12/10 thì cả 10 nhà vào COOLDOWN sau 24 từ,
            # trong khi năng lực ngày là 75.282 đơn vị. Việc này phải giãn ra
            # hàng giờ như worker video, không dồn một trận.
            print(f'  cả 10 nhà đang nghỉ — chờ {NGHI_HET_NHA}s'); 
            time.sleep(NGHI_HET_NHA); continue

        ket = {}
        nha_dung = []
        for pid, mid in chon2:
            kq = P.goi(pid, mid, canary.dung_prompt(cau, LOC), 1200)
            if kq.get('loi'):
                print(f'  [{pid}/{mid}] lỗi: {str(kq["loi"])[:70]}')
                RT.ghi_loi_tam(so, pid, mid, 'loi', str(kq['loi'])[:60]); so.luu()
                time.sleep(3)
                continue
            RT.ghi_thanh_cong(so, pid, mid); so.luu()
            nha_dung.append(f'{pid}/{mid}')
            items = canary.boc_json(kq.get('text', '')) or []
            ket[f'{pid}/{mid}'] = {str(it.get('id')): (it.get('t') or {})
                                   for it in items}
        if not ket:
            print('  không nhà nào trả được — bỏ lô'); time.sleep(3); continue

        for x in lo:
            y = {'moi': {}, 'lech': {}, 'truot': {}}
            for l in LOC:
                vs = []
                for ten, theo_id in ket.items():
                    v = ((theo_id.get(x['vocab_id']) or {}).get(l) or '').strip()
                    if not v:
                        continue
                    ok, loi = kiem(x['ja'], v, l)
                    if ok:
                        vs.append((ten, v))
                    else:
                        y['truot'].setdefault(l, []).append([ten, loi])
                if not vs:
                    continue
                chu = {v for _, v in vs}
                if len(vs) >= 2 and len(chu) == 1:
                    y['moi'][l] = vs[0][1]          # hai nhà ĐỒNG Ý
                else:
                    y['lech'][l] = [[t, v] for t, v in vs]   # cần người đọc
            if y['moi'] or y['lech']:
                dat += 1 if y['moi'] else 0
                truot += 0 if y['moi'] else 1
                f.write(json.dumps({**x, **y, 'nha': nha_dung},
                                   ensure_ascii=False) + '\n')
            else:
                truot += 1
        f.flush()
        i += TU_MOI_LO
        print(f'  lô {i//TU_MOI_LO}: {len(lo)} từ · {len(nha_dung)} nhà · '
              f'đồng ý {dat} · cần đọc {truot}  ({i}/{len(con)})')
        time.sleep(NGHI_GIUA_LO)
    f.close()
    print(f'\nTỔNG: {dat} từ có nghĩa mới · {truot} từ không lấy được')
    print(f'tệp nháp: {RA}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
