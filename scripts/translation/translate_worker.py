#!/usr/bin/env python3
"""Worker dịch MIỄN PHÍ chạy ở máy nhà.

Vòng đời một việc:

    /worker/jobs/claim            nhận việc, có hạn thuê
    /worker/video-jobs/<id>/source   đọc câu còn thiếu + vân tay nguồn
    (Groq free, lô 20 câu × 7 tiếng — đúng chính sách đã chứng nhận)
    bộ kiểm tất định                 loại từng món hỏng, KHÔNG nới để điểm đẹp
    /worker/video-jobs/<id>/translations   nộp phần ĐẠT
    /worker/jobs/<id>/heartbeat      giữ hạn thuê trong lúc chạy
    /worker/jobs/<id>/complete       đẩy sang CHỜ DUYỆT — KHÔNG publish

Ba điều cố ý KHÔNG có trong tệp này:

  • Không có đường nào tới AI trả tiền. Groq hết hạn mức thì việc dừng và trả
    về hàng đợi, chứ không âm thầm rơi sang Claude — tự động rơi về đường trả
    tiền nghĩa là tiền trôi mà không ai bấm nút nào cả.
  • Không publish. Worker dừng ở CHỜ DUYỆT; đưa video ra cho học viên là quyết
    định của sếp.
  • Không ghi thẳng vào DB. Mọi thứ đi qua API chính thức, để máy chủ còn kiểm
    lại được — worker là máy ở nhà, không phải nguồn tin cậy.

Chạy:

    export XSGO_SERVER_URL=https://xs-go-server.fly.dev
    source ~/.xsgo_secrets/translation_router.env   # GROQ_API_KEY
    export XSGO_WORKER_TOKEN=...                    # token worker
    python3 translate_worker.py --max-jobs 1        # bậc đầu của §15
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import batch  # noqa: E402
import canary  # noqa: E402
import providers as P  # noqa: E402
import registry as R  # noqa: E402
import router as RT  # noqa: E402
from rate_limiter import DieuTietToken, TranQuota  # noqa: E402
from validators import kiem  # noqa: E402

CHINH_SACH = '20x7'
BO_KIEM = 'v1'
NGON_NGU = ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']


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
        'user-agent': 'xsgo-translate-worker/1.0',
    })
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {'error': raw[:200].decode('utf-8', 'replace')}


def _nhom_theo_nha(so: R.So, locales: list[str]) -> dict[tuple, list[str]]:
    """Gom các thứ tiếng theo nhà cung cấp mà bộ chọn chỉ định.

    Không giả định một nhà làm được cả bảy tiếng. Model đạt vi/id nhưng trượt
    my thì chỉ nhận vi/id (§9) — phần my đi nhà khác, hoặc chờ.
    """
    nhom: dict[tuple, list[str]] = {}
    for l in locales:
        r = RT.chon(so, l)
        if r is None:
            continue
        nhom.setdefault((r['provider_id'], r['model_id']), []).append(l)
    return nhom


def _goi_mot_nha(so: R.So, p: str, m: str, cau: list[dict], loc: list[str],
                 dieu_tiet: DieuTietToken) -> tuple[dict, str | None]:
    """Gọi một nhà cho một nhóm tiếng. Trả (ánh xạ, lý do dừng)."""
    r = so.lay(p, m) or {}
    bp = r.get('batch_policy') or {}
    vao, ra_uoc = batch.uoc_token(cau, loc)
    if p == 'groq' and not dieu_tiet.xin_phep(vao + ra_uoc):
        return {}, 'HET_QUOTA'
    max_tok = bp.get('max_tokens') or dieu_tiet.max_tokens_cho_phep(vao)
    kq = P.goi(p, m, canary.dung_prompt(cau, loc), max_tok)

    if kq.get('mui_tra_tien'):
        # §21: dừng ngay, tắt nhà đó, báo. Không thử lại.
        RT.ghi_mui_tra_tien(so, p, m, kq['mui_tra_tien'])
        return {}, f'MUI_TRA_TIEN {kq["mui_tra_tien"]}'
    if kq.get('het_quota') or kq.get('http') == 429:
        RT.ghi_429(so, p, m)
        return {}, 'HET_QUOTA'
    if kq.get('loi'):
        return {}, f'{p}/{m}: {kq["loi"]}'
    if p == 'groq':
        dieu_tiet.ghi_thuc_te(kq.get('in_tok', 0) + kq.get('out_tok', 0),
                              vao + ra_uoc, kq.get('quota') or {})

    items = canary.boc_json(kq.get('text', ''))
    if items is None:
        # JSON hỏng ⇒ bỏ cả mẻ. KHÔNG chắp vá để cứu vài món: chắp vá là lúc
        # câu A nhận bản dịch của câu B.
        return {}, 'JSON_HONG'
    out: dict[str, dict[str, str]] = {}
    for it in items:
        if not isinstance(it, dict):
            continue
        sid, t = str(it.get('id', '')), it.get('t')
        if sid and isinstance(t, dict):
            out.setdefault(sid, {}).update(
                {k: str(v) for k, v in t.items() if isinstance(v, str) and k in loc})
    return out, None


def dich_lo(cau: list[dict], dieu_tiet: DieuTietToken,
            so: R.So | None = None) -> tuple[dict, str | None]:
    """Dịch một lô qua BỘ CHỌN, không gọi thẳng một nhà nào.

    Đây là chỗ luật §2 nằm: luồng nghiệp vụ không biết mình đang nói chuyện với
    ai. Thay nhà cung cấp là sửa sổ đăng ký, không sửa file này.
    """
    so = so or R.So()
    can = sorted({l for c in cau for l in c['missing']})
    nhom = _nhom_theo_nha(so, can)
    if not nhom:
        # §16: hết sạch nhà miễn phí ⇒ xếp vào hàng chờ, KHÔNG rơi sang trả tiền.
        return {}, 'HET_QUOTA'

    gop: dict[str, dict[str, str]] = {}
    su_co = []
    for (p, m), loc in nhom.items():
        out, dung = _goi_mot_nha(so, p, m, cau, loc, dieu_tiet)
        if dung and dung.startswith('MUI_TRA_TIEN'):
            return {}, dung
        if dung:
            su_co.append(f'{p}/{m}: {dung}')
            continue
        for sid, t in out.items():
            gop.setdefault(sid, {}).update(t)
    if not gop:
        return {}, (su_co[0] if su_co else 'HET_QUOTA')
    return gop, None


def loc_dat(cau: list[dict], ra_map: dict) -> tuple[list[dict], list[str]]:
    """Chạy bộ kiểm tất định lên TỪNG món. Chỉ giữ món ĐẠT.

    Loại theo từng ô (câu × tiếng), không loại cả câu: một tiếng hỏng không có
    lý do gì kéo theo sáu tiếng kia.
    """
    nop, truot = [], []
    for c in cau:
        got = ra_map.get(c['stable_id'])
        if not got:
            truot.append(f'{c["stable_id"]}: model không trả câu này')
            continue
        m = {'stableId': c['stable_id']}
        for l in c['missing']:
            v = (got.get(l) or '').strip()
            if not v:
                truot.append(f'{c["stable_id"]}/{l}: trống')
                continue
            ok, ly_do = kiem(c['jp'], v, l)
            if not ok:
                truot.append(f'{c["stable_id"]}/{l}: {",".join(ly_do)}')
                continue
            m[l] = v
        if len(m) > 1:
            nop.append(m)
    return nop, truot


def lam_mot_viec(worker_id: str, dieu_tiet: DieuTietToken, kho: bool,
                 so: R.So) -> str:
    ma, job = _api('/worker/jobs/claim', 'POST',
                   {'workerId': worker_id, 'leaseSeconds': 1800})
    if ma == 204:
        return 'HANG_DOI_RONG'
    if ma != 200:
        return f'CLAIM_LOI {ma} {job.get("error", "")}'
    job_id, vid = job['id'], job['videoId']
    print(f'  việc #{job_id} · video {vid}')

    tong_nop = tong_truot = 0
    lo = 0
    while True:
        ma, src = _api(f'/worker/video-jobs/{job_id}/source?workerId={worker_id}')
        if ma != 200:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': 'SOURCE_LOI',
                'message': str(src)[:200], 'stage': 'translate'})
            return f'SOURCE_LOI {ma}'
        cau = [{'stable_id': s['stableId'], 'jp': s['jp'], 'missing': s['missing']}
               for s in src['sentences']]
        if not cau:
            break
        lo += 1
        ra_map, dung = dich_lo(cau, dieu_tiet, so)
        if dung == 'HET_QUOTA':
            # Hết hạn mức miễn phí là chuyện BÌNH THƯỜNG, không phải hỏng việc.
            # Nhả việc về hàng đợi để mai chạy tiếp, KHÔNG đổi sang trả tiền.
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': 'HET_QUOTA_MIEN_PHI',
                'message': 'Groq hết hạn mức ngày — chờ vòng sau',
                'stage': 'translate', 'retryable': True})
            return 'HET_QUOTA'
        if dung:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': 'DICH_LOI',
                'message': dung[:200], 'stage': 'translate'})
            return f'DICH_LOI {dung}'

        nop, truot = loc_dat(cau, ra_map)
        tong_truot += len(truot)
        for t in truot[:5]:
            print(f'    trượt · {t}')
        if not nop:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': 'KHONG_MON_NAO_DAT',
                'message': f'{len(truot)} món trượt bộ kiểm', 'stage': 'translate'})
            return 'KHONG_MON_NAO_DAT'

        if kho:
            print(f'    [thử khan] sẽ nộp {len(nop)} câu, bỏ {len(truot)} món')
            return 'THU_KHAN'

        ma, kq = _api(f'/worker/video-jobs/{job_id}/translations', 'POST', {
            'workerId': worker_id,
            'videoId': vid,
            'sourceRevision': src['sourceRevision'],
            'provider': 'multi',
            'model': ','.join(sorted(
                f"{r['provider_id']}/{r['model_id']}"
                for r in so.ban_ghi.values() if r['enabled']))[:200] or 'none',
            'validatorVersion': BO_KIEM,
            'batchPolicyVersion': CHINH_SACH,
            'opId': f'{job_id}-lo{lo}',
            'translations': nop,
        })
        if ma != 200:
            _api(f'/worker/jobs/{job_id}/fail', 'POST', {
                'workerId': worker_id, 'errorCode': f'NOP_TU_CHOI_{kq.get("code", ma)}',
                'message': str(kq.get('error', ''))[:200], 'stage': 'translate'})
            return f'NOP_TU_CHOI {ma} {kq.get("code", "")}'
        tong_nop += kq.get('written', 0)
        print(f'    lô {lo}: ghi {kq.get("written", 0)} ô, '
              f'bỏ qua {kq.get("skippedExisting", 0)} ô đã có')
        _api(f'/worker/jobs/{job_id}/heartbeat', 'POST',
             {'workerId': worker_id, 'leaseSeconds': 1800, 'stage': 'translate'})

    ma, _ = _api(f'/worker/jobs/{job_id}/complete', 'POST', {
        'workerId': worker_id,
        'qaSummary': f'groq/{batch.MODEL} · {CHINH_SACH} · ghi {tong_nop} ô, '
                     f'loại {tong_truot} món',
    })
    # `complete` đẩy sang CHỜ DUYỆT, KHÔNG publish. Máy chủ còn đếm lại dữ liệu
    # và từ chối nếu thiếu tiếng — nên nó từ chối là tin tốt, không phải lỗi.
    return f'XONG (ghi {tong_nop} ô, loại {tong_truot}) · complete={ma}'


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument('--max-jobs', type=int, default=1,
                   help='trần số việc mỗi lượt chạy — bậc thang §15: 1 → 3 → 10')
    p.add_argument('--worker-id', default=os.environ.get('XSGO_WORKER_ID', 'mac-nha-1'))
    p.add_argument('--dry-run', action='store_true',
                   help='dịch và kiểm, KHÔNG nộp — dùng để soi trước khi mở van')
    a = p.parse_args()

    if not os.environ.get('GROQ_API_KEY'):
        print('Thiếu GROQ_API_KEY (source ~/.xsgo_secrets/translation_router.env)')
        return 2
    so = R.So()
    dieu_tiet = DieuTietToken(TranQuota())
    for i in range(a.max_jobs):
        print(f'[{i + 1}/{a.max_jobs}]')
        kq = lam_mot_viec(a.worker_id, dieu_tiet, a.dry_run, so)
        print(f'  → {kq}')
        if kq in ('HANG_DOI_RONG', 'HET_QUOTA', 'THU_KHAN'):
            break
        time.sleep(2)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
