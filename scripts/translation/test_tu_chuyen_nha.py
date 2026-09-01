#!/usr/bin/env python3
"""Tự chuyển nhà khi nhà lỗi TẠM THỜI — không chỉ khi hết hạn mức.

Sự cố production 1/9: Mistral trả HTTP 503 / JSON hỏng. Worker chỉ chuyển nhà
khi mã là HET_QUOTA, nên nhóm tiếng của Mistral bị bỏ mặc và cả job bị hoãn —
trong khi SÁU nhà khoẻ không được hỏi lần nào. Admin đọc mã hoãn cứng
`WAIT_FOR_FREE_QUOTA` nên hiện "CHỜ QUOTA" cho 64 video dù bể còn đầy.

Ba thứ phải đúng cùng lúc:
  1. lỗi tạm thời cũng phải chuyển nhà (không riêng hết hạn mức)
  2. nhà lỗi lặp lại phải bị hạ tạm, thôi đứng hạng nhất mỗi vòng
  3. lý do hoãn phải nói ĐÚNG chuyện gì xảy ra
"""
from __future__ import annotations

import os
import tempfile

import registry as R
import router as RT
import translate_worker as W

so_loi = 0


def kt(t, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {t}' + ('' if dk else f'   {gc}'))
    if not dk:
        so_loi += 1


def so_moi():
    return R.So(os.path.join(tempfile.mkdtemp(), 's.json'))


def cn(s, p, m, loc=('vi', 'my', 'ne', 'id'), **kw):
    s.them(p, m)
    s.dat(p, m, 'test', enabled=True, certification_status='CERTIFIED_FREE',
          allowed_locales=list(loc), health='OK',
          batch_policy={'sentences': 15, 'units': 60}, **kw)


CAU = [{'stableId': 't1', 'jp': 'こんにちは。',
        'missing': ['vi', 'my', 'ne', 'id']}]


def chay(s, kich_ban, cau=None):
    """Chạy dich_lo với `_goi_mot_nha` giả. kich_ban: provider -> mã lỗi/None."""
    that = W._goi_mot_nha
    da_goi = []

    def gia(so, p, m, c, loc, dt):
        da_goi.append((p, tuple(sorted(loc))))
        ma = kich_ban.get(p)
        if ma == 'HET_QUOTA':
            RT.ghi_429(so, p, m, 600)
            return {}, 'HET_QUOTA', f'{p} het han muc'
        if ma:
            return {}, ma, f'{p}: gia lap {ma}'
        return ({'t1': {l: f'[{p}] {l}' for l in loc}}, None, '')

    W._goi_mot_nha = gia
    try:
        ra, m, mo = W.dich_lo(cau or CAU, W.DieuTietToken(), s)
    finally:
        W._goi_mot_nha = that
    return ra, m, mo, da_goi


# ---------------------------------------------------------------- A
print('\nA · nhà lỗi 503 ⇒ nhà kế tiếp được gọi, bản dịch vẫn ghi')
s = so_moi()
cn(s, 'mistral', 'm', quota_limits={'remaining_requests_day': 900})
cn(s, 'cohere', 'c', quota_limits={'remaining_requests_day': 100})
ra, ma, mo, goi = chay(s, {'mistral': 'LOI_NHA_CUNG_CAP'})
kt('mistral được gọi trước', goi and goi[0][0] == 'mistral', goi)
kt('cohere ĐƯỢC gọi sau khi mistral 503', any(p == 'cohere' for p, _ in goi), goi)
kt('có bản dịch đủ 4 tiếng', sorted((ra.get('t1') or {})) ==
   ['id', 'my', 'ne', 'vi'], ra)
kt('KHÔNG trả mã lỗi khi đã có nhà làm được', ma is None, (ma, mo))

# ---------------------------------------------------------------- B
print('\nB · JSON hỏng ⇒ cũng chuyển nhà')
s = so_moi()
cn(s, 'mistral', 'm', quota_limits={'remaining_requests_day': 900})
cn(s, 'gemini', 'g', quota_limits={'remaining_requests_day': 100})
ra, ma, mo, goi = chay(s, {'mistral': 'JSON_HONG'})
kt('gemini được gọi', any(p == 'gemini' for p, _ in goi), goi)
kt('có bản dịch', bool(ra.get('t1')), ra)

# ---------------------------------------------------------------- C
print('\nC · lỗi lặp lại ⇒ nhà bị HẠ TẠM, thôi đứng hạng nhất')
s = so_moi()
cn(s, 'mistral', 'm', quota_limits={'remaining_requests_day': 900})
cn(s, 'cohere', 'c', quota_limits={'remaining_requests_day': 100})
kt('ban đầu mistral hạng nhất', RT.chon(s, 'vi')['provider_id'] == 'mistral')
for _ in range(R.NGUONG_HA_TAM):
    RT.ghi_loi_tam(s, 'mistral', 'm', 'LOI_NHA_CUNG_CAP', 'HTTP 503')
r = RT.chon(s, 'vi')
kt('sau N lỗi liên tiếp, mistral KHÔNG còn hạng nhất',
   r is None or r['provider_id'] != 'mistral',
   r and r['provider_id'])
kt('nhưng KHÔNG bị chấm trượt chất lượng',
   s.lay('mistral', 'm')['certification_status'] == 'CERTIFIED_FREE')
kt('và KHÔNG bị tắt vĩnh viễn', s.lay('mistral', 'm')['enabled'] is True)
kt('trạng thái nói rõ là lỗi TẠM',
   s.lay('mistral', 'm')['health'] == 'TEMP_DEGRADED',
   s.lay('mistral', 'm')['health'])

# ---------------------------------------------------------------- D
print('\nD · thành công sau khi hết hạ tạm ⇒ hồi phục')
s.dat('mistral', 'm', 'hết giờ hạ tạm', cooldown_until=0)
RT.ghi_thanh_cong(s, 'mistral', 'm')
kt('điểm lỗi được xoá', (s.lay('mistral', 'm').get('loi_lien_tiep') or 0) == 0)
kt('sức khoẻ về OK', s.lay('mistral', 'm')['health'] == 'OK')
kt('quay lại hạng nhất', RT.chon(s, 'vi')['provider_id'] == 'mistral')

# ---------------------------------------------------------------- E
print('\nE · 429 ⇒ vẫn là hạn mức, vẫn chuyển nhà')
s = so_moi()
cn(s, 'groq', 'q', quota_limits={'remaining_requests_day': 900})
cn(s, 'cohere', 'c', quota_limits={'remaining_requests_day': 100})
ra, ma, mo, goi = chay(s, {'groq': 'HET_QUOTA'})
kt('cohere gánh tiếp', any(p == 'cohere' for p, _ in goi), goi)
kt('groq bị cho nghỉ', s.lay('groq', 'q')['quota_state'] == 'COOLDOWN')

# ---------------------------------------------------------------- F
print('\nF · bể Cloudflare dùng chung vẫn được tôn trọng')
s = so_moi()
cn(s, 'cloudflare', 'a', quota_pool='cloudflare')
cn(s, 'cloudflare', 'b', quota_pool='cloudflare')
cn(s, 'gemini', 'g', quota_pool='gemini:g')
RT.ghi_429(s, 'cloudflare', 'a', 600)
kt('model Cloudflare còn lại cũng nghỉ',
   s.lay('cloudflare', 'b')['cooldown_until'] > 0)
kt('gemini không bị ảnh hưởng', s.lay('gemini', 'g')['cooldown_until'] == 0)

print('\nF2 · hạ tạm vì 5xx KHÔNG lan sang model cùng bể')
s = so_moi()
cn(s, 'cloudflare', 'a', quota_pool='cloudflare')
cn(s, 'cloudflare', 'b', quota_pool='cloudflare')
for _ in range(R.NGUONG_HA_TAM):
    RT.ghi_loi_tam(s, 'cloudflare', 'a', 'LOI_NHA_CUNG_CAP', '503')
kt('chỉ model lỗi bị hạ, model anh em vẫn OK',
   s.lay('cloudflare', 'b')['health'] == 'OK',
   s.lay('cloudflare', 'b')['health'])

# ---------------------------------------------------------------- G
print('\nG · nhà làm được VI nhưng trượt MY ⇒ giữ VI, MY sang nhà khác')
s = so_moi()
cn(s, 'a', 'm', loc=('vi', 'ne', 'id'), quota_limits={'remaining_requests_day': 900})
cn(s, 'b', 'm', loc=('my',), quota_limits={'remaining_requests_day': 100})
ra, ma, mo, goi = chay(s, {})
kt('cả hai nhà cùng được dùng', len({p for p, _ in goi}) == 2, goi)
kt('đủ bốn tiếng', sorted((ra.get('t1') or {})) == ['id', 'my', 'ne', 'vi'], ra)

# ---------------------------------------------------------------- H
print('\nH · hết SẠCH hạn mức ⇒ mới được báo hết hạn mức')
s = so_moi()
cn(s, 'a', 'm')
cn(s, 'b', 'm')
ra, ma, mo, goi = chay(s, {'a': 'HET_QUOTA', 'b': 'HET_QUOTA'})
kt('trả HET_QUOTA', ma == 'HET_QUOTA', (ma, mo))

# ---------------------------------------------------------------- I
print('\nI · còn nhà nhưng ai cũng lỗi TẠM ⇒ KHÔNG được nói hết hạn mức')
s = so_moi()
cn(s, 'a', 'm')
cn(s, 'b', 'm')
ra, ma, mo, goi = chay(s, {'a': 'LOI_NHA_CUNG_CAP', 'b': 'LOI_NHA_CUNG_CAP'})
kt('cả hai nhà đều được thử', len({p for p, _ in goi}) == 2, goi)
kt('mã trả về KHÔNG phải HET_QUOTA', ma != 'HET_QUOTA', (ma, mo))
kt('mã nói đúng là lỗi nhà cung cấp', ma == 'LOI_NHA_CUNG_CAP', ma)

# ---------------------------------------------------------------- J
print('\nJ · chuyển nhà có TRẦN, không lặp vô hạn')
s = so_moi()
for i in range(3):
    cn(s, f'p{i}', 'm')
ra, ma, mo, goi = chay(s, {f'p{i}': 'LOI_NHA_CUNG_CAP' for i in range(3)})
kt('mỗi nhà chỉ thử một lần trong lượt',
   len(goi) == len({p for p, _ in goi}), goi)
kt('không vượt trần nhà', len(goi) <= W.SO_NHA_THU_TOI_DA, len(goi))

# ---------------------------------------------------------------- L
print('\nL · KHÔNG bao giờ gọi đường trả tiền')
s = so_moi()
cn(s, 'a', 'm')
s.them('anthropic', 'claude')
s.dat('anthropic', 'claude', 'trả tiền', enabled=True,
      certification_status='CERTIFIED_FREE', allowed_locales=['vi', 'my', 'ne', 'id'],
      free_only=False, health='OK')
ra, ma, mo, goi = chay(s, {'a': 'LOI_NHA_CUNG_CAP'})
kt('nhà trả tiền KHÔNG được gọi dù nhà free lỗi',
   all(p != 'anthropic' for p, _ in goi), goi)

if so_loi:
    print(f'\n  {so_loi} test TRƯỢT\n')
    raise SystemExit(1)
print('\n  tất cả test tự chuyển nhà ĐẠT\n')
