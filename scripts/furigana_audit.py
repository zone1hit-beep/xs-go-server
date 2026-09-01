#!/usr/bin/env python3
"""KIỂM TOÁN FURIGANA BẰNG DỮ LIỆU THẬT — không tin nhãn nào.

Không đọc `furigana_status`, không đọc chip giao diện, không đọc enum trạng thái
để KẾT LUẬN. Chỉ đọc `tokens` thật của từng câu qua `GET /videos/<id>` — đúng
cửa mà học viên đang đọc — rồi tự đếm.

Vì sao tồn tại: ngày 1/9/2026 công cụ này đo được 197 video mang nhãn
FURIGANA_READY trong khi 72 trong số đó thiếu 23.197 câu. Mọi phép kiểm khi ấy
đều hỏi *có ruby nào không* thay vì *có đủ ruby không*.

Định nghĩa (khớp từng chữ với `Db.doPhuFurigana` bên máy chủ):

    cau_nguon    câu có chữ Nhật thật (bỏ câu giữ chỗ)
    can          câu CÓ KANJI — câu thuần kana KHÔNG bao giờ tính là thiếu
    du_phu       câu cần ruby và KHÔNG còn token nào thiếu reading
    thieu        câu có token chứa kanji mà reading RỖNG
    co_bat_ky    câu có ít nhất một reading (để tách MISSING khỏi PARTIAL)

Hai đầu phải cho CÙNG kết quả, nên `test_furigana_audit.py` và
`test/furigana_coverage_test.dart` ghim vào cùng một bộ ca mẫu.

CHỈ ĐỌC. Không ghi gì, không gọi AI, không đụng cửa có tác dụng phụ.

    export XSGO_SERVER_URL=https://xs-go-server.fly.dev
    export XSGO_WORKER_TOKEN=$(cat ~/.xsgo_worker_token)
    python3 scripts/furigana_audit.py --out /tmp/furigana_audit.json
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

GIU_CHO = '字幕はまだありません'
# Cùng dải với `Db.canRuby`: CJK cơ bản + phần mở rộng A.
KANJI = re.compile(r'[一-鿿㐀-䶿]')

COMPLETE = 'FURIGANA_COMPLETE'
PARTIAL = 'FURIGANA_PARTIAL'
MISSING = 'FURIGANA_MISSING'
NA = 'FURIGANA_NOT_APPLICABLE'


class LoiMayChu(RuntimeError):
    """Máy chủ trả khác 200. KHÔNG được biến thành "không thiếu gì"."""


def can_ruby(s: str) -> bool:
    """Câu/từ này có chữ Hán không — tức có CẦN reading không."""
    return bool(KANJI.search(s or ''))


def token_cua(cau: dict) -> list[dict]:
    """Token của một câu. Chưa từng tách ⇒ coi cả câu là MỘT token.

    Bỏ qua chỗ này thì câu chưa xử lý bao giờ lại đếm thành "không thiếu":
    `any()` trên danh sách rỗng là False, nên câu trắng trơn trông y hệt câu
    hoàn hảo. Đây đúng là hình dạng của lỗi đã trả giá.
    """
    ts = cau.get('tokens') or []
    if ts:
        return [t for t in ts if isinstance(t, dict)]
    return [{'surface': cau.get('textJp') or ''}]


def do_phu(sentences: list[dict]) -> dict:
    """Đếm độ phủ furigana của MỘT video từ danh sách câu đã có tokens."""
    cau_nguon = can = du_phu = thieu = co_bat_ky = 0
    token_can = token_thieu = 0
    for s in sentences:
        jp = s.get('textJp') or ''
        if jp == GIU_CHO:
            continue
        cau_nguon += 1
        ts = token_cua(s)
        if any((t.get('reading') or '').strip() for t in ts):
            co_bat_ky += 1
        if not can_ruby(jp):
            continue                      # thuần kana ⇒ không đòi gì
        can += 1
        thieu_tok = 0
        for t in ts:
            if not can_ruby(t.get('surface') or ''):
                continue
            token_can += 1
            if not (t.get('reading') or '').strip():
                token_thieu += 1
                thieu_tok += 1
        if thieu_tok:
            thieu += 1
        else:
            du_phu += 1

    loai = (NA if can == 0
            else COMPLETE if thieu == 0
            else MISSING if co_bat_ky == 0
            else PARTIAL)
    return {
        'source_sentences': cau_nguon,
        'sentences_need_ruby': can,
        'sentences_with_required_reading': du_phu,
        'sentences_missing_required_reading': thieu,
        'sentences_with_any_reading': co_bat_ky,
        'tokens_need_reading': token_can,
        'tokens_missing_reading': token_thieu,
        'loai': loai,
        'ty_le': 1.0 if can == 0 else du_phu / can,
    }


def dat(loai: str) -> bool:
    """Độ phủ ĐẠT — khớp `Db.phuDat`."""
    return loai in (COMPLETE, NA)


# ----------------------------------------------------------------- mạng ---

def _api(duong: str, worker: bool = False, lan: int = 3) -> tuple[int, dict]:
    """Gọi máy chủ, thử lại khi ĐỨT ĐƯỜNG TRUYỀN.

    Quét 231 video là hơn 400 lượt gọi; một cú rớt TLS giữa chừng không được
    giết cả lượt đo. Nhưng thử lại KHÔNG được biến lỗi thành im lặng: hết lượt
    thì trả mã 0 kèm lý do, và `phai200` sẽ ném.

    Chỉ thử lại lỗi TRUYỀN. Mã 4xx/5xx là câu trả lời của máy chủ — trả về ngay
    để bên gọi quyết định.
    """
    goc = os.environ.get('XSGO_SERVER_URL', '').rstrip('/')
    if not goc:
        raise SystemExit('Thiếu XSGO_SERVER_URL')
    h = {'user-agent': 'xsgo-furigana-audit/1.0'}
    if worker:
        tok = os.environ.get('XSGO_WORKER_TOKEN', '')
        if not tok:
            raise SystemExit('Thiếu XSGO_WORKER_TOKEN')
        # Token đi ở header, KHÔNG bao giờ ở URL: URL lọt vào log truy cập,
        # log proxy, và lịch sử shell.
        h['x-worker-token'] = tok
    loi = ''
    for i in range(lan):
        try:
            with urllib.request.urlopen(
                    urllib.request.Request(goc + duong, headers=h),
                    timeout=180) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if raw.strip() else {})
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                return e.code, json.loads(raw)
            except Exception:                                # noqa: BLE001
                return e.code, {'error': raw[:300].decode('utf-8', 'replace')}
        except Exception as e:                               # noqa: BLE001
            loi = f'{type(e).__name__}: {e}'
            if i < lan - 1:
                time.sleep(2 * (i + 1))
    return 0, {'error': f'không gọi được sau {lan} lượt — {loi}'}


def phai200(ma: int, than: dict, o_dau: str) -> dict:
    if ma != 200:
        raise LoiMayChu(f'{o_dau}: HTTP {ma} · {than}')
    return than


def quet(gioi_han: int = 0) -> dict:
    ids, sau = [], 0
    while True:
        t = phai200(*_api(f'/worker/publish-gate?limit=25&afterVideoId={sau}', True),
                    'liệt kê video')
        if not t['videos']:
            break
        ids += [v['videoId'] for v in t['videos']]
        sau = max(v['videoId'] for v in t['videos'])
    if gioi_han:
        ids = ids[:gioi_han]

    ra, an, loi = [], [], []
    for i, vid in enumerate(ids, 1):
        ma, d = _api(f'/videos/{vid}')
        if ma == 404:
            an.append(vid)               # riêng tư / đã ẩn — ghi nhận riêng
            continue
        try:
            phai200(ma, d, f'đọc video {vid}')
        except LoiMayChu as e:
            loi.append(str(e))
            continue
        r = do_phu(d.get('sentences') or [])
        r['videoId'] = vid
        r['title'] = (d.get('title') or '')[:60]
        # Nhãn đọc CHỈ để đối chiếu, không bao giờ để kết luận — nên đọc hỏng
        # thì ghi nhận là KHÔNG ĐỌC ĐƯỢC chứ không giết cả lượt đo, và cũng
        # không được lặng lẽ coi như khớp.
        man, rs = _api(f'/worker/videos/{vid}/ruby-sample?n=1', True)
        r['nhan'] = rs.get('furiganaStatus') if man == 200 else None
        r['nhanDocDuoc'] = man == 200
        r['publishedAt'] = rs.get('publishedAt') if man == 200 else None
        ra.append(r)
        if i % 25 == 0:
            print(f'  ... {i}/{len(ids)}', file=sys.stderr)
    return {'videos': ra, 'an': an, 'loi': loi,
            'nguon': os.environ.get('XSGO_SERVER_URL', '?')}


def in_bao_cao(kq: dict, top: int = 20) -> None:
    vs = kq['videos']
    dem = {k: sum(1 for v in vs if v['loai'] == k)
           for k in (COMPLETE, PARTIAL, MISSING, NA)}
    tong = lambda k: sum(v[k] for v in vs)     # noqa: E731
    print(f"\nNGUỒN: {kq['nguon']} (LIVE)")
    print(f"Video soi được: {len(vs)}  ·  ẩn/riêng tư: {len(kq['an'])}\n")
    for k in (COMPLETE, PARTIAL, MISSING, NA):
        print(f'  {k:26} {dem[k]:>5}')
    print()
    print(f"  câu nguồn                        {tong('source_sentences'):>8}")
    print(f"  câu CẦN ruby                     {tong('sentences_need_ruby'):>8}")
    print(f"  câu ĐỦ reading                   {tong('sentences_with_required_reading'):>8}")
    print(f"  ** câu THIẾU reading bắt buộc ** {tong('sentences_missing_required_reading'):>8}")
    print(f"  ** token THIẾU reading **        {tong('tokens_missing_reading'):>8}")

    xau = sorted(vs, key=lambda v: -v['sentences_missing_required_reading'])
    xau = [v for v in xau if v['sentences_missing_required_reading'] > 0][:top]
    if xau:
        print(f'\n  TOP {len(xau)} video thiếu nhiều nhất:')
        for v in xau:
            print(f"    {v['videoId']:>5}  {v['loai'].replace('FURIGANA_',''):9} "
                  f"nhãn={str(v['nhan']):18} "
                  f"{v['sentences_with_required_reading']:>5}/"
                  f"{v['sentences_need_ruby']:<5} thiếu "
                  f"{v['sentences_missing_required_reading']:>5}")
    else:
        print('\n  Không video nào thiếu reading. PARTIAL = 0 · MISSING = 0.')

    # Nhãn nói gì vs dữ liệu nói gì — chỗ này mới là bằng chứng.
    sai = [v for v in vs if v.get('nhanDocDuoc')
           and (v['nhan'] == 'FURIGANA_READY') != dat(v['loai'])]
    kho = [v for v in vs if not v.get('nhanDocDuoc')]
    if kho:
        print(f"\n  ⚠ {len(kho)} video KHÔNG đọc được nhãn (độ phủ vẫn đo được)")
    print(f"\n  nhãn LỆCH dữ liệu: {len(sai)} video"
          f"{' → ' + str([v['videoId'] for v in sai[:15]]) if sai else ''}")
    if kq['loi']:
        print(f"\n  ⚠ {len(kq['loi'])} video KHÔNG ĐO ĐƯỢC:")
        for x in kq['loi'][:5]:
            print(f'      {x}')


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument('--out', default='', help='ghi báo cáo JSON ra tệp')
    p.add_argument('--max-videos', type=int, default=0, help='0 = tất cả')
    p.add_argument('--top', type=int, default=20)
    a = p.parse_args()
    kq = quet(a.max_videos)
    in_bao_cao(kq, a.top)
    if a.out:
        with open(a.out, 'w', encoding='utf-8') as f:
            json.dump(kq, f, ensure_ascii=False, indent=1)
        print(f'\n  báo cáo: {a.out}')
    # Còn video không đo được thì đây KHÔNG phải một lượt chạy thành công.
    return 1 if kq['loi'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
