# Canary bóng — 7 nhà miễn phí sếp đã xác nhận

**KHÔNG bật nhà nào. KHÔNG deploy. KHÔNG ghi vào sổ thật. KHÔNG chạm dữ liệu học viên.**

Task này chỉ trả lời đúng một câu: *trong 14 model đó, con nào đủ tư cách được
sếp xét cho vào pool production?* Việc bật là một quyết định khác, của người
khác, ở một phiên khác.

## Cách ly

| Thứ | Đường |
|---|---|
| Sổ THẬT (worker production đọc) | `~/.xsgo_worker/provider_registry.json` — **chỉ đọc** |
| Sổ của task này | `lab/free_canary/registry_canary.json` |
| Nhật ký kiểm toán của task này | `lab/free_canary/registry_audit.jsonl` |
| Báo cáo từng model | `lab/free_canary/reports/*.json` |

`registry.So` nhận đường sổ làm tham số, và nhật ký đi **theo sổ** — nên sổ
cách ly không làm bẩn lịch sử production. Mọi bản ghi task này viết ra đều có
`enabled: false`.

Worker liên tục đang chạy production trong lúc đo. Bảy nhà này nằm ở bể hạn
mức khác Groq, nên canary không ăn vào phần của production.

## Chạy

```bash
set -a; . ~/.xsgo_secrets/translation_router.env; set +a
python3 sweep_free.py --n 20 --nghi 4          # cả 14 model
python3 sweep_free.py --chi cohere             # một nhà
python3 bao_cao.py > BAO_CAO.md
```

## Ba bước cho mỗi model

1. **Khám đầu vào** — một lượt gọi rẻ, tách *khoá hỏng* (401) / *model đã gỡ*
   (410) / *hết hạn mức* (429) ra khỏi *dịch kém*. Không có bước này thì một
   khoá sai bị ghi vào sổ thành "trượt chất lượng", và ta mất nhà cung cấp vì
   một lý do sai.
2. **Cỡ lô riêng** (`batch_search`) — leo 1 → 5 → 10 → 20 → 30 câu, dừng ở bậc
   đầu tiên hỏng. Không bê cỡ lô của Groq sang nhà khác (§10).
3. **Canary** ở đúng cỡ lô vừa tìm, mẫu phân tầng có seed, chấm bằng bộ kiểm
   tất định đã chứng nhận (`validators.kiem`).

## Cổng

Đạt = **≥90% ở TỪNG tiếng** trong `vi, my, ne, id` · `thieu_cau == 0` (không
mất ánh xạ stable-id) · không có tín hiệu tính tiền.

- đủ cả 4 tiếng → `CERTIFIED_FREE`
- đạt một phần → `LOCALE_LIMITED`
- **chưa đo được** (429/401/410) → `COOLDOWN` / `DISABLED` + `chan_do`, **không
  bao giờ** `REJECTED`

`si, bn, fil` TẮT — không đo, kể cả bóng.

## Khác `scripts/translation/canary.py` ở đâu

`canary.xep_hang` đòi đủ **7** tiếng mới cho `CERTIFIED_FREE`. Con số đó có từ
hồi si/bn/fil còn bật; sếp đã tắt ba tiếng đó (§85). Dùng nguyên hàm cũ thì mọi
model đạt cả bốn tiếng đều bị hạ xuống `LOCALE_LIMITED` — báo cáo sai theo
hướng bi quan. Ở đây xếp hạng theo tập tiếng ĐANG BẬT, và nói rõ tập đó là gì.
