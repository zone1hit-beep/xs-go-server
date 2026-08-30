#!/usr/bin/env python3
"""Đóng dấu vết QA cho bản dịch DI SẢN — chạy ở máy nhà, KHÔNG gọi AI nào.

Vấn đề: cột `sentences.validated_json` ghi cho từng ô (câu × tiếng) rằng bản
dịch đó đã qua bộ kiểm phiên bản nào. Ô do đường AI TRẢ TIỀN cũ ghi vào (trước
30/8) không mang dấu vết nào, và ô của video 301 mất dấu vì một lỗi lịch sử ở
`replaceVideoSentences`. Cổng xuất bản cứng coi ô không dấu vết là KHÔNG ĐO
ĐƯỢC, và luật của sếp là UNKNOWN = FAIL = KHÔNG PUBLISH — nên những video đó
kẹt vĩnh viễn dù bản dịch có thể hoàn toàn tốt.

Việc của tệp này:

    GET  /worker/qa-backfill/videos     video nào còn ô thiếu dấu
    GET  /worker/qa-backfill/<video>    ô + bản dịch SẴN CÓ (không dịch mới)
    bộ kiểm tất định `validators.kiem`  chạy tại chỗ, ¥0
    POST /worker/qa-backfill/<video>    ĐẠT ⇒ đóng dấu · TRƯỢT ⇒ diện dịch lại

Ba điều cố ý KHÔNG có ở đây:

  • Không import nhà cung cấp nào (`providers`, `router`, `batch`). Tệp này
    không có ĐƯỜNG NÀO tới một lượt gọi trả tiền, và `test_qa_backfill.py`
    canh đúng điều đó bằng cách soi cây import.
  • Không ghi thẳng DB, không SSH/SFTP. Mọi thứ qua API chính thức để máy chủ
    còn kiểm lại được — worker là máy ở nhà, không phải nguồn tin cậy.
  • Không publish. Đóng dấu xong là hết việc; đưa video ra cho học viên là
    quyết định khác, của người khác.

Đo tiến độ bằng CON SỐ MÁY CHỦ BÁO ĐÃ LÀM (`stamped`/`quarantined`), không bằng
mã HTTP và không bằng bộ đếm của chính worker. Trong phiên 30/8 đã hai lần tin
mã 200 rồi báo cáo sai hoàn toàn (cờ `duplicate` bên đường dịch, và `updated: 0`
bên đường furigana).

Chạy:

    export XSGO_SERVER_URL=https://xs-go-server.fly.dev
    export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)
    python3 qa_backfill.py --dry-run          # chỉ ĐO, không ghi gì
    python3 qa_backfill.py --video 301        # làm một video
    python3 qa_backfill.py                    # làm hết
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from validators import kiem  # noqa: E402  — bộ kiểm tất định, không có model

# Phải KHỚP với `Db.bamBanDich` bên máy chủ: sha256 hex, cắt 16 ký tự đầu.
# Lệch cách băm thì máy chủ từ chối SẠCH mọi ô — thà thế còn hơn đóng dấu nhầm.
def bam(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()[:16]


BO_KIEM = 'v1'          # phải khớp phiên bản bộ kiểm đã chứng nhận (§74–75)
O_MOI_LUOT = 300        # trần máy chủ là 400; chừa biên
WORKER_ID = 'qa-backfill-mac'


class LoiMayChu(RuntimeError):
    """Máy chủ trả khác 200. KHÔNG được biến thành 'không thiếu gì'."""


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
        'user-agent': 'xsgo-qa-backfill/1.0',
    })
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {'error': raw[:300].decode('utf-8', 'replace')}


def _phai_200(ma: int, than: dict, o_dau: str) -> dict:
    if ma != 200:
        raise LoiMayChu(f'{o_dau}: HTTP {ma} · {than}')
    return than


def doc_o(vid: int) -> tuple[str, list[dict]]:
    """Mọi ô thiếu dấu của một video + vân tay nguồn, lần theo `afterOrd`."""
    ra: list[dict] = []
    rev = ''
    sau = None
    for _ in range(500):
        q = f'?limit=300' + (f'&afterOrd={sau}' if sau is not None else '')
        than = _phai_200(*_api(f'/worker/qa-backfill/{vid}{q}'), f'đọc ô video {vid}')
        rev = than['sourceRevision']
        ds = than['sentences']
        if not ds:
            break
        ra.extend(ds)
        sau = max(s['ord'] for s in ds)
    return rev, ra


def cham(cau: list[dict], loc_bat: list[str]) -> tuple[list[dict], list[dict], dict]:
    """Chạy bộ kiểm tất định. Trả (ĐẠT, TRƯỢT, thống kê lý do trượt)."""
    dat, truot, vi_sao = [], [], {}
    for s in cau:
        for l, t in s['cells'].items():
            # Lưới của chính worker: máy chủ đã chặn si/bn/fil, nhưng một danh
            # sách đóng ở CẢ HAI đầu thì không có đường nào lọt.
            if l not in loc_bat:
                continue
            ok, loi = kiem(s['jp'], t, l)
            o = {'stableId': s['stableId'], 'locale': l, 'textSha': bam(t)}
            if ok:
                dat.append(o)
            else:
                o['reasons'] = loi
                truot.append(o)
                for x in loi:
                    vi_sao[x.split(':')[0]] = vi_sao.get(x.split(':')[0], 0) + 1
    return dat, truot, vi_sao


def nop(vid: int, rev: str, dat: list[dict], truot: list[dict]) -> dict:
    """Nộp theo mẻ. Cộng CON SỐ MÁY CHỦ BÁO, không cộng số mình gửi đi."""
    tong = {'stamped': 0, 'alreadyStamped': 0, 'quarantined': 0, 'rejected': 0}
    ly_do: list[str] = []
    me: list[tuple[list, list]] = []
    for i in range(0, max(len(dat), 1), O_MOI_LUOT):
        if dat[i:i + O_MOI_LUOT]:
            me.append((dat[i:i + O_MOI_LUOT], []))
    for i in range(0, len(truot), O_MOI_LUOT):
        me.append(([], truot[i:i + O_MOI_LUOT]))
    for d, t in me:
        than = _phai_200(*_api(f'/worker/qa-backfill/{vid}', 'POST', {
            'workerId': WORKER_ID,
            'validatorVersion': BO_KIEM,
            'sourceRevision': rev,
            'pass': d,
            'fail': t,
        }), f'nộp video {vid}')
        for k in tong:
            tong[k] += int(than.get(k) or 0)
        ly_do.extend(than.get('rejectReasons') or [])
    tong['rejectReasons'] = ly_do[:20]
    return tong


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument('--video', type=int, action='append',
                   help='chỉ làm video này (lặp lại được)')
    p.add_argument('--dry-run', action='store_true',
                   help='chỉ ĐO và chấm, KHÔNG ghi gì lên máy chủ')
    p.add_argument('--max-videos', type=int, default=0, help='0 = không giới hạn')
    p.add_argument('--out', default='', help='ghi báo cáo JSON ra tệp')
    a = p.parse_args()

    print(f"NGUỒN: {os.environ.get('XSGO_SERVER_URL', '?')} (LIVE)")
    print(f"CHẾ ĐỘ: {'CHỈ ĐO (dry-run)' if a.dry_run else 'ĐO + ĐÓNG DẤU'}")
    print(f'BỘ KIỂM: {BO_KIEM} · lượt gọi AI trả tiền: 0 (không có đường nào)\n')

    if a.video:
        ds = [{'videoId': v} for v in a.video]
        loc_bat = None
    else:
        ds, sau = [], 0
        while True:
            than = _phai_200(
                *_api(f'/worker/qa-backfill/videos?limit=200&afterVideoId={sau}'),
                'liệt kê video')
            trang = than['videos']
            if not trang:
                break
            ds.extend([v for v in trang if v['cells'] > 0])
            sau = max(v['videoId'] for v in trang)
        loc_bat = None
    if a.max_videos:
        ds = ds[:a.max_videos]
    print(f'Video còn ô thiếu dấu vết: {len(ds)}\n')

    bc = {'videos': [], 'tong': {
        'oThieuDau': 0, 'dat': 0, 'truot': 0,
        'dongDau': 0, 'daCoDau': 0, 'cachLy': 0, 'tuChoi': 0}}
    vi_sao_all: dict[str, int] = {}
    loi_video: list[str] = []

    for i, v in enumerate(ds, 1):
        vid = v['videoId']
        try:
            rev, cau = doc_o(vid)
            bat = loc_bat or _phai_200(
                *_api(f'/worker/qa-backfill/{vid}?limit=1'), f'locales {vid}'
            )['locales']
            dat, truot, vi_sao = cham(cau, bat)
            n_o = len(dat) + len(truot)
            kq = {'stamped': 0, 'alreadyStamped': 0, 'quarantined': 0,
                  'rejected': 0, 'rejectReasons': []}
            if n_o and not a.dry_run:
                kq = nop(vid, rev, dat, truot)
        except LoiMayChu as e:
            # KHÔNG nuốt lỗi thành 0. Công cụ đo báo sai còn nguy hơn không đo.
            loi_video.append(f'video {vid}: {e}')
            print(f'  [{i}/{len(ds)}] video {vid}: LỖI — {e}')
            continue

        for k, x in vi_sao.items():
            vi_sao_all[k] = vi_sao_all.get(k, 0) + x
        bc['tong']['oThieuDau'] += n_o
        bc['tong']['dat'] += len(dat)
        bc['tong']['truot'] += len(truot)
        bc['tong']['dongDau'] += kq['stamped']
        bc['tong']['daCoDau'] += kq['alreadyStamped']
        bc['tong']['cachLy'] += kq['quarantined']
        bc['tong']['tuChoi'] += kq['rejected']
        bc['videos'].append({'videoId': vid, 'o': n_o, 'dat': len(dat),
                             'truot': len(truot), **{k: kq[k] for k in
                             ('stamped', 'alreadyStamped', 'quarantined',
                              'rejected')}})
        print(f"  [{i}/{len(ds)}] video {vid}: {n_o} ô · ĐẠT {len(dat)} · "
              f"TRƯỢT {len(truot)} · máy chủ đóng dấu {kq['stamped']} · "
              f"cách ly {kq['quarantined']} · từ chối {kq['rejected']}")
        if kq['rejectReasons']:
            print(f"        lý do từ chối: {kq['rejectReasons'][:3]}")

    t = bc['tong']
    print('\n' + '=' * 62)
    print(f"  ô thiếu dấu vết đã soi     : {t['oThieuDau']}")
    print(f"  ĐẠT bộ kiểm                : {t['dat']}")
    print(f"  máy chủ ĐÃ ĐÓNG DẤU        : {t['dongDau']}"
          f"{'  (dry-run: chưa ghi)' if a.dry_run else ''}")
    print(f"  đã có dấu từ trước         : {t['daCoDau']}")
    print(f"  TRƯỢT ⇒ diện dịch lại      : {t['truot']} (máy chủ nhận {t['cachLy']})")
    print(f"  máy chủ TỪ CHỐI            : {t['tuChoi']}")
    print(f"  lượt gọi AI trả tiền       : 0")
    if vi_sao_all:
        print(f"  lý do trượt                : "
              f"{dict(sorted(vi_sao_all.items(), key=lambda x: -x[1]))}")
    if loi_video:
        print(f"\n  ⚠ {len(loi_video)} video KHÔNG ĐO ĐƯỢC:")
        for x in loi_video[:10]:
            print(f'      {x}')
    print('=' * 62)

    if a.out:
        bc['loi'] = loi_video
        bc['lyDoTruot'] = vi_sao_all
        bc['dryRun'] = a.dry_run
        with open(a.out, 'w', encoding='utf-8') as f:
            json.dump(bc, f, ensure_ascii=False, indent=2)
        print(f'  báo cáo: {a.out}')

    # Còn video không đo được thì đây KHÔNG phải một lượt chạy thành công.
    return 1 if loi_video else 0


if __name__ == '__main__':
    raise SystemExit(main())
