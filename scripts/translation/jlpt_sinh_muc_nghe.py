#!/usr/bin/env python3
"""Sinh 8 mục 聴解 còn rỗng cho đề thi thử N4→N1. KHÔNG AI, ¥0.

Sếp 27/10/2026: "cả" — làm cả mục nghe lẫn phần nghĩa còn lại.

Vì sao LÀM ĐƯỢC BÂY GIỜ mà hôm 11/10 thì không: hôm đó hai kho nguyên liệu
đều không dùng được —

  • `listening` của bài học: mỗi bậc 240 lượt nhưng chỉ 10–19 câu RIÊNG
    (N2 có một câu lặp 59 lần).
  • từ vựng: rộng (600–720/bậc) nhưng `meaning_status` tự thú 1.909 nghĩa là
    máy sinh chưa duyệt, và soi mẫu thì sai thật (ゴム cao su → "lợi").

Nay sau đợt 27/10 đã có kho TIN ĐƯỢC: 1.495 từ do người soạn + 531 từ dịch lại
từ tiếng Nhật ĐÃ QUA CHẤM A/B. Mỗi bậc còn 160–600 từ riêng, đủ nghĩa 4 tiếng.

Hình dạng câu nghe — bám đúng cơ chế đã có (`cauNghe` trong jlpt_bai.dart):

    prompt_ja  = CHÍNH TỪ (kanji). TTS đọc nó; `cauNghe` thay từ đó trong đề
                 bài chữ bằng 「…」 nên học viên KHÔNG đọc được, phải nghe.
    options    = 4 NGHĨA bằng tiếng học viên, KHÔNG kèm chữ Nhật — kèm vào là
                 lộ đáp án bằng mắt, và bài nghe thành bài đối chiếu chữ.
    giải thích = hiện sau khi trả lời, lúc đó mới lộ từ (đúng chỗ nên lộ).

Mọi chuỗi khuôn rút TỪ DỮ LIỆU (câu nghe N5 sẵn có + câu hỏi từ vựng của bài),
không viết cứng, nên bản dịch khuôn luôn khớp bản đã có và không có chuỗi nào
do máy dịch thêm.

TẤT ĐỊNH: chọn từ theo `vocab_id` đã sắp, không random — chạy lại ra đúng kết
quả cũ, diff sạch, xem lại được.

    python3 jlpt_sinh_muc_nghe.py            # xem trước
    python3 jlpt_sinh_muc_nghe.py --ghi
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys

ASSET = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     '..', '..', '..', 'xs_go', '.worktrees',
                     'build18-sweep', 'assets', 'jlpt')
BAC = ['n4', 'n3', 'n2', 'n1']
LOC = ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']
TIN = (None, 'retranslated_from_ja_20261014', 'repaired_from_wiktionary')
CAU_MOI_MUC = 5
SO_DAP_AN = 4
DAU = 'sinh_tu_tu_vung_v1'


def doc(p):
    with open(p, encoding='utf-8') as f:
        return json.load(f)


def _bai(d):
    return d['bai'] if isinstance(d, dict) and 'bai' in d else d


def khuon_de() -> dict:
    """Khuôn câu dẫn, rút từ CÂU HỎI TỪ VỰNG của bài học (mọi bậc đều có).

    Trả {loc: mẫu} với `{ja}` là chỗ thay.
    """
    for bac in ('n5', 'n4', 'n3'):
        d = _bai(doc(os.path.join(ASSET, f'{bac}_bai.json')))
        for b in d:
            for q in b.get('questions') or []:
                if q.get('skill') != 'vocabulary_comprehension':
                    continue
                pv = q.get('prompt_vi') or ''
                m = re.search(r'「(.+?)」', pv)
                if not m:
                    continue
                ja = m.group(1)
                k = {'vi': pv.replace(ja, '{ja}')}
                for l, v in (q.get('prompt_vi_i18n') or {}).items():
                    if isinstance(v, str) and ja in v:
                        k[l] = v.replace(ja, '{ja}')
                if len(k) >= 4:
                    return k
    raise SystemExit('không rút được khuôn câu dẫn')


def nguyen_lieu(bac: str) -> list[dict]:
    """Từ có nghĩa TIN ĐƯỢC và đủ nghĩa 4 tiếng đang mở."""
    ra, thay = [], set()
    d = _bai(doc(os.path.join(ASSET, f'{bac}_bai.json')))
    for b in d:
        for v in b.get('vocabulary') or []:
            if v.get('meaning_status') not in TIN:
                continue
            ja = (v.get('ja') or '').strip()
            vi = (v.get('vi') or '').strip()
            i18n = v.get('vi_i18n') or {}
            if not (ja and vi) or ja in thay:
                continue
            if not all((i18n.get(l) or '').strip() for l in ('my', 'ne', 'id')):
                continue
            # Từ một ký tự kana nghe không phân biệt được — bỏ.
            if len(ja) < 2:
                continue
            thay.add(ja)
            ra.append({'ja': ja, 'reading': (v.get('reading') or '').strip(),
                       'vi': vi, 'i18n': dict(i18n),
                       'vocab_id': v.get('vocab_id') or '',
                       'from_lesson': b.get('id') or ''})
    ra.sort(key=lambda x: (x['vocab_id'], x['ja']))
    return ra


def dung_cau(khuon: dict, dap: dict, nhieu: list[dict], so: int) -> dict:
    opts = [dap] + nhieu
    vi_tri = so % SO_DAP_AN
    opts.insert(vi_tri, opts.pop(0))
    de = {l: m.replace('{ja}', dap['ja']) for l, m in khuon.items()}
    return {
        'skill': 'listening_comprehension',
        # TTS đọc từ này; `cauNghe` che nó trong đề bài chữ.
        'prompt_ja': dap['ja'],
        'prompt_vi': de.pop('vi'),
        # KHÔNG có khoá `ja`: kèm chữ Nhật vào đáp án là lộ bằng mắt.
        'options': [{'vi': o['vi'], 'vi_i18n': dict(o['i18n'])} for o in opts],
        'correct_index': vi_tri,
        'explanation_vi': f"「{dap['ja']}」({dap['reading']}) nghĩa là {dap['vi']}.",
        'explanation_vi_i18n': {
            l: f"「{dap['ja']}」({dap['reading']}): {dap['i18n'].get(l, '')}"
            for l in LOC if l != 'vi' and dap['i18n'].get(l)
        },
        'concept_ids': [dap['vocab_id']] if dap['vocab_id'] else [],
        'source_ref': f"nghe_{dap['vocab_id']}",
        'from_lesson': dap['from_lesson'],
        'gen': DAU,
        'prompt_vi_i18n': de,
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--ghi', action='store_true')
    a = ap.parse_args()
    k = khuon_de()
    print(f'khuôn câu dẫn: {len(k)} tiếng · mẫu vi = {k["vi"]!r}')
    tong = 0
    for bac in BAC:
        p = os.path.join(ASSET, f'{bac}_de.json')
        d = doc(p)
        lieu = nguyen_lieu(bac)
        print(f'\n{bac}: {len(lieu)} từ tin được')
        if len(lieu) < CAU_MOI_MUC * 2 + SO_DAP_AN:
            print('  KHÔNG đủ nguyên liệu — bỏ qua bậc này'); continue
        dung_roi = 0
        for x in d:
            if x.get('kind') != 'mock_test':
                continue
            for s in x.get('sections') or []:
                if not s.get('listening'):
                    continue
                if s.get('questions'):
                    print(f'  {x["id"]}: đã có {len(s["questions"])} câu — bỏ qua')
                    continue
                cau = []
                for i in range(CAU_MOI_MUC):
                    dap = lieu[(dung_roi + i) % len(lieu)]
                    nh, j = [], 1
                    while len(nh) < SO_DAP_AN - 1:
                        c = lieu[(dung_roi + i + j * 37) % len(lieu)]
                        if (c['ja'] != dap['ja'] and c['vi'] != dap['vi']
                                and all(c['ja'] != y['ja'] for y in nh)):
                            nh.append(c)
                        j += 1
                    cau.append(dung_cau(k, dap, nh, i))
                dung_roi += CAU_MOI_MUC
                s['questions'] = cau
                tong += len(cau)
                # `total_questions` phải theo SỰ THẬT.
                #
                # Cổng `jlpt_asset_du_test` so số đếm được với số đề KHAI, và
                # nó bắt đúng: thêm câu mà không sửa số khai thì đề nói một
                # đằng nội dung một nẻo — mà chấm điểm thì đọc số khai.
                truoc = x.get('total_questions')
                x['total_questions'] = (
                    len(x.get('questions') or [])
                    + sum(len(y.get('questions') or [])
                          for y in (x.get('sections') or [])))
                print(f'  {x["id"]}: sinh {len(cau)} câu · '
                      f'total_questions {truoc} → {x["total_questions"]}')
        if a.ghi:
            json.dump(d, open(p, 'w', encoding='utf-8'),
                      ensure_ascii=False, indent=2)
            print(f'  → đã ghi {os.path.basename(p)}')
    print(f'\nTỔNG: {tong} câu' + ('' if a.ghi else '  (xem trước — CHƯA ghi)'))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
