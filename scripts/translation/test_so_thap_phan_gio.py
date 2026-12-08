#!/usr/bin/env python3
"""Ba lop cong loai OAN, do tren production 12/10/2026.

Sep noi "dich video dang dung cho chay di e" bon lan. Toi da ket luan "chi la
nguon rac" — SAI. Soi 316 o truot trong 48 gio qua thi 290 o (92%) la cong
loai oan ban dich DUNG:

  mat so  159  JP `1.5tから2tの間かなっていうところ。`
                → id "Sepertinya di antara 1,5t dan 2t."   ĐÚNG
                → vi "Có lẽ là ở khoảng giữa 1,5t và 2t."   ĐÚNG
                Tieng Indo/Viet dung DAU PHAY thap phan. Cong thay `1.5` o goc,
                `1,5` o dich roi bao "mat so" VA "bia so" cung luc.

  bia so  111  JP `家を午前中11時半ぐらいに出発して、そこから1時間半`
                → vi "Khởi hành từ nhà vào khoảng 11 giờ 30 sáng"  ĐÚNG
                `半` = 30 phut. Cong khong biet, nen `30` thanh so "bia".

  sai gio  20  JP `んですけど大体1時間あたり23件ぐらいなので`
                → id "Tapi rata-rata sekitar 23 kasus per jam."  ĐÚNG
                `1時間あたり` = "moi gio". Chu so 1 rung la TU NHIEN.

Day la lan thu TU cong nay loai oan (30/8 so ghep don vi, 13/9 thang-thanh-ten,
24/9 so tran bi nuot). Moi lan deu cung mot hinh: cong doc CHU SO theo mat chu
thay vi theo NGHIA.

    python3 test_so_thap_phan_gio.py
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from validators import kiem  # noqa: E402

so_loi = 0
DAT, TRUOT = True, False


def kt(ten, jp, dich, loc, mong, gc=''):
    global so_loi
    ok, loi = kiem(jp, dich, loc)
    dung = (ok == mong)
    print(f'  {"✓" if dung else "✗"} {ten}'
          + ('' if dung else f'  →  ok={ok} {loi}'))
    if not dung:
        so_loi += 1


print('\nDAU PHAY thap phan = DAU CHAM thap phan')
kt('1.5t → 1,5t (id)', '1.5tから2tの間かなっていうところ。',
   'Sepertinya di antara 1,5t dan 2t.', 'id', DAT)
kt('1.5t → 1,5t (vi)', '1.5tから2tの間かなっていうところ。',
   'Có lẽ là ở khoảng giữa 1,5t và 2t.', 'vi', DAT)
kt('0.5 → 0,5', '0.5キロ歩いた。', 'Saya berjalan 0,5 kilometer.', 'id', DAT)

print('\n半 sau gio = 30 phut')
kt('11時半 → 11 giờ 30', '家を午前中11時半ぐらいに出発して、そこから1時間半',
   'Khởi hành từ nhà vào khoảng 11 giờ 30 sáng, từ đó một tiếng rưỡi',
   'vi', DAT)
kt('7時半 → 7:30', '7時半に起きます。', 'Saya bangun pukul 7.30.', 'id', DAT)

print('\nN時間あたり = moi gio, chu so rung la dung')
kt('1時間あたり23件 (id)', 'んですけど大体1時間あたり23件ぐらいなので',
   'Tapi rata-rata sekitar 23 kasus per jam.', 'id', DAT)
kt('1時間あたり23件 (vi)', 'んですけど大体1時間あたり23件ぐらいなので',
   'Nhưng trung bình khoảng 23 ca mỗi giờ.', 'vi', DAT)

print('\nRANH GIOI phai giu — dich SAI so van phai TRUOT')
kt('1.5 → 2,5 la sai', '1.5tから2tの間かなっていうところ。',
   'Sepertinya di antara 2,5t dan 2t.', 'id', TRUOT)
kt('11時半 → 11 giờ 45 la sai', '11時半に出発。',
   'Khởi hành lúc 11 giờ 45.', 'vi', TRUOT)
kt('23件 mat han la sai', 'んですけど大体1時間あたり23件ぐらいなので',
   'Tapi rata-rata sekitar beberapa kasus per jam.', 'id', TRUOT)
# SUA assertion cua chinh toi: `giu_so` CO Y bo qua so MOT chu so (so nho hay
# duoc viet thanh chu o tieng dich), va `khong_bia_so` CO Y doi `len >= 2`. Nen
# `2時間` rung mat `2` hay bia ra `5` deu khong phai viec cua hai cong nay. Lay
# so HAI chu so de canh dung ranh gioi that.
kt('12時間あたり ma dich "moi gio" van phai bat',
   '12時間あたり23件', 'Rata-rata 23 kasus per jam.', 'id', TRUOT)
kt('bia so 2+ chu so van phai bat', 'オンラインで買うことにしました。',
   'Saya memutuskan membeli 123 secara online.', 'id', TRUOT)

print('\nRANH GIOI so THAP PHAN khong duoc hong vi ban va dang gio')
kt('1.5 van la thap phan, khong phai 1 gio 5',
   '1.5キロ', 'Sejauh 1,5 kilometer.', 'id', DAT)
kt('3.75 van la thap phan', '3.75リットル', '3,75 lít.', 'vi', DAT)
kt('1.5 → 1,75 van phai TRUOT', '1.5キロ', 'Sejauh 1,75 kilometer.', 'id', TRUOT)

print(f'\n  {"tat ca test DAT" if not so_loi else f"{so_loi} TRUOT"}\n')
raise SystemExit(1 if so_loi else 0)
