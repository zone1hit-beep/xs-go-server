#!/usr/bin/env python3
"""Test hồi quy cho chốt chặn chi phí.

Mỗi test là một lỗi đã thật sự xảy ra hoặc một cách hỏng cụ thể. Chốt này sai
theo HAI hướng đều đắt: bỏ sót thì mất tiền, bắt nhầm thì mất nhà cung cấp
đang chạy tốt.
"""
from __future__ import annotations
import providers as P

so_loi = 0
def kt(ten, dk, gc=''):
    global so_loi
    print(f'  {"✓" if dk else "✗"} {ten}' + ('' if dk else f'  {gc}'))
    if not dk: so_loi += 1

# LỖI THẬT 30/8: bộ mẫu có nhóm câu về tiền → bản dịch chứa "billing" → chốt
# tắt nhầm Groq đang chạy tốt.
kt('bản dịch nói về hoá đơn KHÔNG bị coi là tín hiệu tính tiền',
   P.co_mui_tra_tien(P.KetQua(http=200, body='{"choices":[{"message":{"content":"Hãy kiểm tra billing của bạn"}}]}')) is None)
kt('bản dịch chứa chữ "card" cũng không sao',
   P.co_mui_tra_tien(P.KetQua(http=200, body='{"t":"thẻ credit card"}')) is None)

# Vẫn phải bắt được thứ CẦN bắt
kt('402 là tín hiệu tính tiền',
   P.co_mui_tra_tien(P.KetQua(http=402, body='{}')) is not None)
kt('lỗi 4xx nhắc insufficient balance thì bắt',
   P.co_mui_tra_tien(P.KetQua(http=400, body='{"error":"Insufficient Balance"}')) is not None)
kt('lỗi 403 đòi nâng gói thì bắt',
   P.co_mui_tra_tien(P.KetQua(http=403, body='{"error":"upgrade your plan"}')) is not None)
kt('429 hạn mức thường KHÔNG phải tín hiệu tính tiền',
   P.co_mui_tra_tien(P.KetQua(http=429, body='{"error":"rate limit exceeded"}')) is None)
# THÂN 429 THẬT của OpenRouter, chép nguyên 30/8: nó CHÀO MỜI nạp tiền. Lời
# chào mời không phải hoá đơn.
kt('429 có kèm lời mời nạp tiền vẫn KHÔNG phải tín hiệu tính tiền',
   P.co_mui_tra_tien(P.KetQua(http=429, body='{"error":{"message":"Rate limit exceeded: free-models-per-day. Add 10 credits to unlock 1000 free model requests per day","code":429}}')) is None)
kt('lỗi mạng (http=0) không bị coi là tính tiền',
   P.co_mui_tra_tien(P.KetQua(http=0, body='')) is None)


# ---- LOI 30/8 phan 4: moi 429 deu bi cho nghi 1 TIENG ----
#
# 429 vi token/PHUT hoi sau vai giay; 429 vi het luot/NGAY moi can nghi lau.
# Cho nghi 3600s sau moi lan cham tran phut nghia la moi gio chi dich duoc dung
# mot me. Do thay khi resume video 300: ghi duoc 100 o roi nghi 1 tieng, trong
# khi header noi `x-ratelimit-reset-tokens: 105ms`.
print('\n429: hoi nha cung cap nghi bao lau, dung doan')

for v, mong in [('105ms', 0.105), ('7.66s', 7.66), ('5h42m43.2s', 20563.2),
                ('2m30s', 150.0), ('30', 30.0), ('', None), ('abc', None)]:
    kt(f'doc thoi gian {v!r}', P.doc_thoi_gian(v) == mong, P.doc_thoi_gian(v))

_tpm = P.nghi_bao_lau(P.KetQua(http=429, headers={
    'x-ratelimit-remaining-requests': '762',
    'x-ratelimit-reset-tokens': '105ms',
    'x-ratelimit-reset-requests': '5h42m43.2s'}))
kt('429 token/phut -> nghi NGAN (con luot ngay)', _tpm <= 5, _tpm)

_rpd = P.nghi_bao_lau(P.KetQua(http=429, headers={
    'x-ratelimit-remaining-requests': '0',
    'x-ratelimit-reset-tokens': '105ms',
    'x-ratelimit-reset-requests': '5h42m43.2s'}))
kt('429 het luot NGAY -> nghi den luc reset', _rpd > 3600, _rpd)

kt('retry-after duoc uu tien',
   P.nghi_bao_lau(P.KetQua(http=429, headers={
       'retry-after': '12', 'x-ratelimit-reset-tokens': '105ms'})) == 12.0)
kt('khong co header nao -> mac dinh mot cua so phut',
   P.nghi_bao_lau(P.KetQua(http=429, headers={})) == 60.0)

print(f'\n  {"tất cả test ĐẠT" if not so_loi else f"{so_loi} TRƯỢT"}\n')
raise SystemExit(1 if so_loi else 0)
