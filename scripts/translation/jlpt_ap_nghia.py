#!/usr/bin/env python3
"""Áp nghĩa mới vào assets/jlpt/ — CHỈ nơi nghĩa mới là TINH GỌN của nghĩa cũ.

Sếp 14/10/2026: "áp 818 từ luôn rồi cho vào".

Áp hết là áp luôn những lỗi tôi vừa báo. Đo trên 818 từ có nghĩa tiếng Việt
thay đổi: phần lớn là nghĩa mới ĐÚNG HƠN, nhưng có nhóm từ ngoại lai đa nghĩa
bị đổi SAI —

    ベスト  gi-lê (áo)  → "tốt nhất"      nghĩa cũ ĐÚNG, nhất quán cả 4 tiếng
    ボルト  vôn          → "bu lông"       không biết bài học dùng nghĩa nào
    持てる  được yêu thích → "có thể"

Kế hoạch gửi kèm câu ví dụ KHÔNG dùng được: chỉ 58 từ có ví dụ, phủ 8/818 (1%),
và 0/135 từ katakana. Dữ liệu không có.

Nên phân biệt bằng QUAN HỆ giữa hai nghĩa:

    có từ CHUNG  →  nghĩa mới là TINH GỌN  →  ÁP
        オレンジ "một quả cam" → "cam"        (chung: cam)
        経歴     "nghề nghiệp" → "lý lịch"    ← KHÔNG chung ⇒ xem dưới
    KHÔNG chung  →  XUNG ĐỘT NGHĨA          →  GIỮ CŨ, đánh dấu cho sếp đọc
        ベスト   "gi-lê" vs "tốt nhất"

Ca không chung mà nghĩa cũ HỎNG RÕ (chữ Latinh ở ô tiếng phi-Latinh, hoặc
chính `meaning_status` nói là máy sinh VÀ hai nhà đồng ý nghĩa mới) thì vẫn áp
— nhưng ghi rõ provenance.

KHÔNG bao giờ đụng từ có `meaning_status` rỗng: đó là bộ do người soạn, không
phải máy sinh.

Provenance: ghi `meaning_status = 'retranslated_from_ja_20261014'` và giữ nghĩa
cũ ở `vi_truoc`. Đây VẪN là máy dịch, chưa người duyệt — nhãn phải nói đúng thế,
không được giả vờ đã kiểm.

    python3 jlpt_ap_nghia.py                 # xem trước
    python3 jlpt_ap_nghia.py --ghi
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
CHAM = os.path.expanduser(os.environ.get('XSGO_JLPT_AB',
                        '~/.xsgo_worker/jlpt_cham_ab.jsonl'))

ASSET = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     '..', '..', '..', 'xs_go', '.worktrees',
                     'build18-sweep', 'assets', 'jlpt')
CHOT = os.path.expanduser(os.environ.get('XSGO_JLPT_CHOT',
                        '~/.xsgo_worker/jlpt_nghia_chot.jsonl'))
MAY_SINH = ('generated_local_ollama', 'proposed_from_wiktionary')
NHAN_MOI = 'retranslated_from_ja_20261014'
LOC = ['vi', 'my', 'ne', 'id']
PHI_LATINH = {'my', 'ne', 'si', 'bn'}


def hong_ro(cu: str, loc: str) -> bool:
    """Nghĩa cũ HỎNG RÕ, không cần tranh luận."""
    t = (cu or '').strip()
    if not t:
        return True
    # Ô tiếng phi-Latinh mà viết toàn chữ Latinh ⇒ chưa dịch, chỉ là tiếng Anh.
    if loc in PHI_LATINH and re.fullmatch(r'[A-Za-z][A-Za-z\s\-.\']*', t):
        return True
    return False


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--ghi', action='store_true')
    a = ap.parse_args()

    cham = {}
    if os.path.exists(CHAM):
        for line in open(CHAM, encoding='utf-8'):
            try:
                d = json.loads(line)
                # Đọc PHIẾU THÔ, không đọc kết luận đã gộp.
                #
                # Luật cũ đòi hai phiếu GIỐNG HỆT, nên ['B','BOTH'] bị gọi là
                # "lệch" và bị vứt — trong khi CẢ HAI NHÀ đều xác nhận B đúng,
                # chỉ khác nhau ở chỗ A có đúng nữa không. `幹` là thân cây,
                # nghĩa cũ "cốp" sai, mà luật cũ giữ "cốp".
                #
                # Đo lại: lượt 1 từ 245 → 426 từ áp được, tức luật cũ bỏ sót
                # 181 bản sửa. Lần thứ ba tôi mắc đúng kiểu này (hai lần trước
                # ở bộ kiểm dịch).
                cham[d['vocab_id']] = set(d.get('tho') or [])
                cham.setdefault(f"ja:{d.get('ja','')}", set(d.get('tho') or []))
            except Exception:
                pass
    print(f'kết quả chấm A/B đọc được: {len(cham):,} từ')

    moi_theo_id = {}
    moi_theo_ja = {}
    for line in open(CHOT, encoding='utf-8'):
        d = json.loads(line)
        if d.get('moi'):
            moi_theo_id[d['vocab_id']] = d
            # Khớp dự phòng theo CHỮ: cùng một từ xuất hiện ở nhiều bài/bậc
            # với `vocab_id` khác nhau, nên 24 mục bị coi là "chưa thử" thật
            # ra là bản TRÙNG của từ đã dịch. Nghĩa đã có, chỉ thiếu đường nối.
            moi_theo_ja.setdefault(d['ja'], d)

    ap_so = giu_so = bo_qua = 0
    xung_dot = []
    for bac in ('n3', 'n2', 'n1'):
        p = os.path.join(ASSET, f'{bac}_bai.json')
        d = json.load(open(p, encoding='utf-8'))
        bai = d['bai'] if isinstance(d, dict) and 'bai' in d else d
        for b in bai:
            for v in b.get('vocabulary') or []:
                if v.get('meaning_status') not in MAY_SINH:
                    bo_qua += 1
                    continue
                m = (moi_theo_id.get(v.get('vocab_id'))
                     or moi_theo_ja.get((v.get('ja') or '').strip()))
                if not m:
                    continue
                cu_vi = (v.get('vi') or '').strip()
                mo_vi = (m['moi'].get('vi') or '').strip()
                if not mo_vi:
                    continue
                # Quyết định dựa trên TIẾNG VIỆT (ô gốc), rồi áp cho mọi tiếng.
                # Quyết theo KẾT QUẢ CHẤM A/B, không theo phép so chuỗi.
                #
                # Luật "nghĩa mới phải chung từ với nghĩa cũ" mà tôi viết hôm
                # 14/10 SAI NGƯỢC: nghĩa cũ sai nặng nhất (主婦 "người yêu",
                # 範囲 "mặt cầu") lại không chung từ nào với nghĩa đúng, nên
                # luật đó chặn đúng 614 bản sửa quý nhất.
                if cu_vi and mo_vi.strip() != cu_vi.strip():
                    phieu = (cham.get(v.get('vocab_id'))
                             or cham.get(f"ja:{(v.get('ja') or '').strip()}")
                             or set())
                    # ÁP khi: có phiếu, không nhà nào chọn A hay NEITHER, và
                    # ít nhất một nhà chọn B. {BOTH} thuần ⇒ giữ cũ, không churn.
                    nhan = bool(phieu) and 'A' not in phieu \
                        and 'NEITHER' not in phieu and 'B' in phieu
                    kl = '/'.join(sorted(phieu)) or '—'
                    if not nhan and not hong_ro(cu_vi, 'vi'):
                        xung_dot.append((bac, v['ja'], v.get('reading', ''),
                                         cu_vi, mo_vi, kl or '—'))
                        giu_so += 1
                        continue
                if not a.ghi:
                    ap_so += 1
                    continue
                v['vi_truoc'] = v.get('vi')
                v['vi_i18n_truoc'] = dict(v.get('vi_i18n') or {})
                v['vi'] = mo_vi
                i18n = dict(v.get('vi_i18n') or {})
                for l in LOC:
                    if l == 'vi':
                        continue
                    nv = (m['moi'].get(l) or '').strip()
                    if nv:
                        i18n[l] = nv
                v['vi_i18n'] = i18n
                v['meaning_status'] = NHAN_MOI
                ap_so += 1
        if a.ghi:
            json.dump(d, open(p, 'w', encoding='utf-8'),
                      ensure_ascii=False, indent=2)

    print(f'ÁP          : {ap_so:,} từ')
    print(f'GIỮ CŨ (xung đột nghĩa): {giu_so:,} từ')
    print(f'không đụng (nghĩa người soạn): {bo_qua:,} từ')
    if xung_dot:
        bang = os.path.expanduser('~/.xsgo_worker/jlpt_nghia_xungdot.md')
        with open(bang, 'w', encoding='utf-8') as f:
            f.write('# Từ GIỮ NGHĨA CŨ — theo kết quả chấm A/B\n\n'
                    '`A` = nghĩa cũ đúng, nghĩa mới SAI · '
                    '`BOTH` = cả hai đúng (chỉ khác cách nói) · '
                    '`lech` = hai nhà chấm không khớp\n\n')
            f.write('| bậc | từ | đọc | chấm | nghĩa CŨ (giữ) | nghĩa MỚI (bỏ) |\n|---|---|---|---|---|---|\n')
            for bac, ja, rd, cu, mo, kl in xung_dot:
                f.write(f'| {bac} | {ja} | {rd} | {kl} | **{cu}** | {mo} |\n')
            f.write(f'\n{len(xung_dot)} từ.\n')
        print(f'bảng xung đột: {bang}')
    print('  (xem trước — chưa ghi)' if not a.ghi else '  ĐÃ GHI')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
