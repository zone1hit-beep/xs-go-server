#!/usr/bin/env python3
"""Chấm lại tệp nháp: ĐỒNG Ý theo TỪ CHUNG, không đòi khớp từng chữ.

Cổng đầu tiên tôi viết đòi hai nhà ra CHÍNH XÁC một chuỗi. Đo trên 1.872 từ:
780 đồng ý, 936 "lệch". Soi 936 ca đó thì phần lớn KHÔNG phải xung đột nghĩa —
chỉ khác cách diễn đạt, và cả hai đều tốt hơn nghĩa cũ:

    化ける (ばける)  cũ "xuất hiện dưới vỏ bọc khác"
        A → biến hóa, hóa thành      B → biến hóa, cải trang
    経歴 (けいれき)  cũ "nghề nghiệp"
        A → kinh nghiệm làm việc, lý lịch   B → lý lịch, quá trình

Đòi khớp từng chữ chính là kiểu khắt khe đã loại oan bốn lần ở bộ kiểm dịch.
Nên chấm theo TỪ CHUNG: hai nhà cùng nêu một thuật ngữ thì đó là đồng ý về
NGHĨA, dù câu chữ khác.

Vẫn giữ được ca xung đột THẬT:
    雛 (ひな)  A → "chồi non, con chim non"   B → "búp bê (hina)"
hai nghĩa khác nhau thật (gà con vs búp bê Hina) ⇒ ĐÁNH DẤU cho người đọc.

Chạy OFFLINE trên tệp nháp đã có — không gọi API, ¥0.

    python3 jlpt_cham_dong_y.py
    python3 jlpt_cham_dong_y.py --bang /tmp/jlpt_nghia.md
"""
from __future__ import annotations

import argparse
import json
import os
import re

NHAP = os.path.expanduser(os.environ.get('XSGO_JLPT_NHAP',
                        '~/.xsgo_worker/jlpt_nghia_moi.jsonl'))
RA = os.path.expanduser(os.environ.get('XSGO_JLPT_CHOT',
                      '~/.xsgo_worker/jlpt_nghia_chot.jsonl'))
LOC = ['vi', 'my', 'ne', 'id']


def cum(s: str) -> list[str]:
    """Tách thành các cụm nghĩa: nghĩa từ vựng hay viết "A, B" hoặc "A; B"."""
    s = re.sub(r'[（(][^）)]*[）)]', ' ', s or '')      # bỏ chú trong ngoặc
    return [t.strip(' .。·-–') for t in re.split(r'[,，;；/、]', s) if t.strip()]


def chuan(t: str) -> str:
    t = t.lower().strip()
    t = re.sub(r'^(sự|việc|cái|người|đồ|loại|the|a|an)\s+', '', t)
    return re.sub(r'\s+', ' ', t)


def dong_y(a: str, b: str) -> str | None:
    """Trả cụm nghĩa CHUNG nếu hai bên cùng nêu, ngược lại None."""
    ca, cb = cum(a), cum(b)
    sa = {chuan(x) for x in ca}
    sb = {chuan(x) for x in cb}
    chung = sa & sb
    if chung:
        # Lấy bản viết ĐẦY ĐỦ của cụm chung, theo bên nêu trước.
        for x in ca:
            if chuan(x) in chung:
                return x
    # Một bên NẰM TRỌN trong bên kia cũng là đồng ý: "lý lịch" ⊂ "lý lịch, quá trình"
    for x in sa:
        for y in sb:
            if x and y and (x in y or y in x) and min(len(x), len(y)) >= 3:
                for z in ca:
                    if chuan(z) == x:
                        return z
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--bang', default='', help='xuất bảng Markdown cho sếp đọc')
    a = ap.parse_args()

    chot = khac = mot = 0
    ra = []
    for line in open(NHAP, encoding='utf-8'):
        d = json.loads(line)
        moi = dict(d.get('moi') or {})          # đã khớp từng chữ ⇒ giữ
        lech = d.get('lech') or {}
        xung_dot = {}
        for l, cap in lech.items():
            if len(cap) < 2:
                mot += 1
                continue
            c = dong_y(cap[0][1], cap[1][1])
            if c:
                moi[l] = c
            else:
                xung_dot[l] = cap
        if moi:
            chot += 1
        if xung_dot:
            khac += 1
        ra.append({**{k: v for k, v in d.items() if k != 'lech'},
                   'moi': moi, 'xung_dot': xung_dot})

    with open(RA, 'w', encoding='utf-8') as f:
        for x in ra:
            f.write(json.dumps(x, ensure_ascii=False) + '\n')

    du = sum(1 for x in ra if all(x['moi'].get(l) for l in LOC))
    print(f'1.872 từ:')
    print(f'  có nghĩa mới (ít nhất 1 tiếng) : {chot:,}')
    print(f'  ĐỦ cả 4 tiếng                  : {du:,}')
    print(f'  còn ô XUNG ĐỘT cần người đọc   : {khac:,}')
    print(f'  ô chỉ 1 nhà trả lời            : {mot:,}')
    print(f'\ntệp chốt: {RA}')

    if a.bang:
        with open(a.bang, 'w', encoding='utf-8') as f:
            f.write('# Nghĩa từ vựng JLPT — dịch lại TỪ TIẾNG NHẬT\n\n')
            f.write('Chỉ liệt kê từ có nghĩa mới KHÁC nghĩa cũ.\n\n')
            f.write('| từ | đọc | bậc | nghĩa CŨ (vi) | nghĩa MỚI (vi) |\n')
            f.write('|---|---|---|---|---|\n')
            n = 0
            for x in ra:
                cu = (x.get('cu') or {}).get('vi') or ''
                mo = x['moi'].get('vi') or ''
                if not mo or mo.strip() == cu.strip():
                    continue
                n += 1
                f.write(f"| {x['ja']} | {x.get('reading','')} | {x['bac']} "
                        f"| {cu} | **{mo}** |\n")
            f.write(f'\n{n} từ có nghĩa tiếng Việt thay đổi.\n')
        print(f'bảng: {a.bang}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
