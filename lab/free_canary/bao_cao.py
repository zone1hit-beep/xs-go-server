#!/usr/bin/env python3
"""Dựng bảng kết quả từ RESULTS.json. Không gọi API, không sửa sổ."""
from __future__ import annotations

import json
import os
import time

TAI = os.path.dirname(os.path.abspath(__file__))
LOC = ['vi', 'my', 'ne', 'id']

# Vì sao tách chữ này ra: "trượt" và "chưa đo được" nhìn giống nhau trong một
# bảng nếu cả hai đều là ô trống. Cột LÝ DO phải nói rõ cái nào là cái nào,
# nếu không sếp sẽ loại nhầm một nhà chỉ đang hết hạn mức.
NHAN = {
    'AUTH': 'khoá hỏng (401) — CHƯA ĐO',
    'MODEL_GONE': 'nhà đã gỡ model (404/410) — CHƯA ĐO',
    'QUOTA': 'hết hạn mức (429) — CHƯA ĐO',
    'PAID_SIGNAL': 'đòi tiền (402) — DỪNG NHÀ',
    'THIEU_KHOA': 'thiếu khoá — CHƯA ĐO',
    'HA_TANG': 'hạ tầng chặn — CHƯA ĐO',
    'KHONG_GOI_DUOC': 'không gọi được — CHƯA ĐO',
    'CHAT_LUONG': 'ĐO RỒI, chất lượng dưới ngưỡng',
}


def o(ty_le, l):
    v = (ty_le or {}).get(l)
    return '—' if v is None else f'{v:.0%}'


def so(v):
    """Định dạng kiểu VN: chấm phân nhóm nghìn, phẩy thập phân."""
    if v is None:
        return '—'
    if isinstance(v, float):
        return f'{v:,.1f}'.replace(',', '\x00').replace('.', ',').replace('\x00', '.')
    return f'{v:,}'.replace(',', '.')


# Toàn bộ tồn đọng hiện tại là 87 video (§79). Bất cứ con số nào vượt xa mốc
# này đều KHÔNG có nghĩa là "nhanh hơn" — nó chỉ có nghĩa là trần ngày chưa đo
# được, và trần phút không phải trần ngày. Ghi chú thẳng vào bảng để không ai
# đọc "3.534 video/ngày" thành một lời hứa.
TON_DONG = 87


def video_ngay(tl):
    v = tl.get('video_ngay')
    if v is None:
        return '—'
    if v > TON_DONG:
        return f'>{TON_DONG} ⚠'
    return so(v)


def main() -> None:
    d = json.load(open(os.path.join(TAI, 'RESULTS.json'), encoding='utf-8'))
    kq = d['ket_qua']
    dong = []
    for r in kq:
        lo = r.get('lo_tot_nhat') or {}
        tl = r.get('thong_luong') or {}
        hm = r.get('han_muc') or {}
        if hm.get('luot_thang'):
            quota = f"{hm['luot_thang']} lượt/tháng · {hm.get('luot_phut','?')}/phút"
        elif hm.get('luot_phut'):
            quota = f"{hm['luot_phut']} lượt/phút · {hm.get('token_phut','?')} tok/phút"
        elif r.get('chan_do') or not r.get('lo_tot_nhat'):
            quota = '—'
        else:
            quota = 'không trả header'
        dong.append((
            f"`{r['provider']}/{r['model']}`",
            o(r.get('ty_le'), 'vi'), o(r.get('ty_le'), 'my'),
            o(r.get('ty_le'), 'ne'), o(r.get('ty_le'), 'id'),
            (f"{lo['cau']}×4 = {lo['don_vi_moi_luot']} đv" if lo else '—'),
            quota,
            so(tl.get('don_vi_ngay')),
            video_ngay(tl),
            f"**{r['trang_thai']}**",
        ))

    tieu = ['provider/model', 'VI', 'MY', 'NE', 'ID', 'lô tốt nhất', 'hạn mức',
            'đv dịch/ngày', 'video/ngày', 'trạng thái']
    rong = [max(len(tieu[i]), *(len(x[i]) for x in dong)) for i in range(len(tieu))]

    def hang(c):
        return '| ' + ' | '.join(c[i].ljust(rong[i]) for i in range(len(c))) + ' |'

    ra = [hang(tieu), '|' + '|'.join('-' * (r + 2) for r in rong) + '|']
    ra += [hang(c) for c in dong]

    print(f"# Canary bóng — 7 nhà miễn phí · "
          f"{time.strftime('%d/%m/%Y', time.localtime(d['luc']))}")
    print()
    print(f"Tiếng đo **{' · '.join(d['locales'])}** · ngưỡng **{int(d['nguong']*100)}% "
          f"từng tiếng** · `PAID_ALLOWED={str(d['paid_allowed']).lower()}` · "
          f"si/bn/fil **KHÔNG đo**")
    print()
    print("**Không nhà nào được bật.** Bảng này là ĐỀ XUẤT để sếp quyết; sổ "
          "production không bị đụng.")
    print()
    print('\n'.join(ra))
    print()

    print('## Vì sao trượt / chưa đo được')
    print()
    for r in kq:
        if r.get('chan_do'):
            print(f"- `{r['provider']}/{r['model']}` — "
                  f"{NHAN.get(r['chan_do'], r['chan_do'])}"
                  + (f" · {r.get('ly_do','')[:150]}" if r.get('ly_do') else ''))
    print()

    print('## Cảnh báo trên các model ĐẠT cổng')
    print()
    co = False
    for r in kq:
        if r.get('canh_bao'):
            co = True
            print(f"- `{r['provider']}/{r['model']}` — " + ' · '.join(r['canh_bao']))
    if not co:
        print('_không có_')
    print()

    print('## Căn cứ thông lượng')
    print()
    for r in kq:
        cc = (r.get('thong_luong') or {}).get('can_cu')
        if cc and cc != '—':
            print(f"- `{r['provider']}/{r['model']}` — {cc}")
    print()

    dat = [r for r in kq if r['trang_thai'] in ('CERTIFIED_FREE', 'LOCALE_LIMITED')]
    print(f"**Đạt cổng: {len(dat)}/{len(kq)} model · "
          f"{len({r['provider'] for r in dat})} nhà**")


if __name__ == '__main__':
    main()
