#!/usr/bin/env python3
"""Bảng nhà cung cấp + năng lực miễn phí mỗi ngày (§20, §26).

Tách rõ PRODUCTION và CANARY BÓNG: gộp hai cột đó lại là tự lừa mình — số
"đơn vị dịch/ngày" gồm cả lượt đo thử thì không dùng để hứa gì được.

    python3 report.py              # bảng cho sếp
    python3 report.py --json
"""
from __future__ import annotations

import argparse
import json
import time

import registry as R
import router as RT

# Một video XS GO trung bình ~100 câu (đo trên 101 video production).
CAU_MOI_VIDEO = 100


def bang() -> dict:
    so = R.So()
    hang = []
    for k in sorted(so.ban_ghi):
        r = so.ban_ghi[k]
        bp = r.get('batch_policy') or {}
        con = (r.get('quota_limits') or {}).get('remaining_requests_day')
        don_vi_ngay = int(RT.nang_luc_con_lai(r)) if r['enabled'] else 0
        hang.append({
            'provider': r['provider_id'], 'model': r['model_id'],
            'status': r['certification_status'],
            'locales': {l: ('✓' if l in (r['allowed_locales'] or []) else '·')
                        for l in R.LOCALES},
            'batch': (f"{bp.get('sentences')}×{bp.get('locales')}"
                      if bp.get('sentences') else '—'),
            'units_per_req': bp.get('units') or 0,
            'rpd_remaining': con,
            'units_day': don_vi_ngay,
            'quota_state': r['quota_state'],
            'enabled': r['enabled'],
            'free_evidence': r.get('free_evidence'),
            'last_429': r.get('last_429'),
            'last_error': (r.get('last_error') or '')[:60],
        })
    prod = [h for h in hang if h['enabled']]
    tong_don_vi = sum(h['units_day'] for h in prod)
    # Một video "hoàn chỉnh" theo cổng đang chạy = 4 tiếng (vi/my/ne/id) — §23
    # giữ nguyên cổng đó, nên ETA phải tính theo 4, không phải 7.
    don_vi_moi_video_4 = CAU_MOI_VIDEO * 4
    don_vi_moi_video_7 = CAU_MOI_VIDEO * 7
    return {
        'luc': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'hang': hang,
        'production': {
            'so_model': len(prod),
            'don_vi_moi_ngay': tong_don_vi,
            'video_moi_ngay_4_tieng': tong_don_vi // don_vi_moi_video_4 if tong_don_vi else 0,
            'video_moi_ngay_7_tieng': tong_don_vi // don_vi_moi_video_7 if tong_don_vi else 0,
            'chi_phi': '¥0',
        },
        'eta_1000_video': (
            (1000 * don_vi_moi_video_7 + tong_don_vi - 1) // tong_don_vi
            if tong_don_vi else None),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--json', action='store_true')
    a = ap.parse_args()
    d = bang()
    if a.json:
        print(json.dumps(d, ensure_ascii=False, indent=1))
        return 0

    L = R.LOCALES
    print(f"\n  {'NHÀ':11} {'MODEL':34} {'TRẠNG THÁI':16} "
          + ' '.join(f'{l:>3}' for l in L)
          + f"  {'LÔ':>7} {'ĐV/LƯỢT':>7} {'CÒN':>6} {'ĐV/NGÀY':>8}  PROD")
    print('  ' + '-' * 132)
    for h in d['hang']:
        print(f"  {h['provider']:11} {h['model'][:34]:34} {h['status']:16} "
              + ' '.join(f"{h['locales'][l]:>3}" for l in L)
              + f"  {h['batch']:>7} {h['units_per_req']:>7} "
              + f"{(h['rpd_remaining'] if h['rpd_remaining'] is not None else '—'):>6} "
              + f"{h['units_day']:>8}  {'✓' if h['enabled'] else '·'}")
    p = d['production']
    print(f"\n  TỔNG (chỉ tính PRODUCTION, không tính canary bóng)")
    print(f"    model đang dùng            : {p['so_model']}")
    print(f"    đơn vị dịch/ngày           : {p['don_vi_moi_ngay']:,}")
    print(f"    video/ngày (4 tiếng, cổng hiện tại): {p['video_moi_ngay_4_tieng']}")
    print(f"    video/ngày (7 tiếng)       : {p['video_moi_ngay_7_tieng']}")
    print(f"    ETA 1.000 video × 7 tiếng  : "
          f"{d['eta_1000_video'] if d['eta_1000_video'] else '—'} ngày")
    print(f"    CHI PHÍ                    : {p['chi_phi']}\n")
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
