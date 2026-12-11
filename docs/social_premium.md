# Phòng chat Premium + Khu đền chùa + Xu (module `/sp/`)

Module độc lập `lib/social_premium.dart`, dữ liệu gốc `lib/social_seed.dart`,
mount ở `/sp/` trong `buildRouter`. Mọi bảng mới có tiền tố `sp_`, không sửa
bảng cũ. Tạo bảng tự động khi máy chủ chạy (`migrate()`).

## Nối với Room kaiwa (code kaiwa đang ở máy chủ trên Mac)

1. Trong handler `POST /kaiwa/rooms/:id/join`, trước khi cho vào phòng:
   `if (!sp.canJoinRoom(uid, roomId)) return bad('premium', code: 403);`
   (`sp` là biến `SocialPremium` tạo trong `buildRouter`, ngay trước `return r;`.)
2. Sticker và quà đi qua endpoint nhắn chữ sẵn có dưới dạng mã
   `⟦st:<id>⟧` và `⟦gift:<itemId>:<toUserId>⟧`. Nếu bộ lọc chữ của kaiwa chặn
   ký tự lạ, cho phép đúng hai mẫu này.
3. App tự lấy hồ sơ chat người gửi qua `GET /sp/profiles?ids=1,2,3`, không cần
   sửa API tin nhắn.
4. Admin gắn phòng thành phòng cấp độ / ôn thi / Premium qua
   `POST /sp/admin/rooms/:id/meta` (id phòng kaiwa).

## Công tắc (bảng `config`, admin bật/tắt)

| key | mặc định | ghi chú |
|---|---|---|
| sp_chat_premium_enabled | 1 | khung, hiệu ứng, sticker Premium |
| sp_explain_enabled | 1 | bấm câu xem furigana + dịch (tốn AI lần đầu, có cache) |
| sp_quiz_enabled | 1 | đố kanji trong phòng |
| sp_gift_enabled | 1 | tặng khung |
| sp_shop_enabled | 1 | cửa hàng xu |
| sp_temple_enabled | 1 | khu đền chùa |
| sp_pron_enabled | 0 | chấm phát âm (Groq Whisper) |
| sp_ai_fix_enabled | 0 | sửa câu riêng (Claude) |
| sp_ai_hint_enabled | 0 | gợi ý trả lời cho Premium |
| sp_match_enabled | 0 | ghép đôi luyện nói |
| sp_monk_enabled | 0 | sư AI |
| sp_lantern_enabled | 0 | thả đèn theo mùa |

Hạn mức chỉnh qua `sp_quota_<kind>_free` / `sp_quota_<kind>_premium`
(xem `SocialPremium.kQuota`). Khác: `sp_premium_monthly_coins` (100),
`sp_merit_daily_cap` (300), `sp_challenge_target` (300),
`sp_group_merit_goal` (100000), `sp_quiz_cooldown_sec` (120).

## Xu và mua hàng

- Mã sản phẩm Android: `xsgo_coins_100/550/1200/3300`, `xsgo_season_tet/hanami/obon/xmas`.
- Mã iOS: `com.xsgo.xsGo.coins.100…`, `com.xsgo.xsGo.season.tet…` (loại Consumable).
- `POST /sp/coins/purchase {platform, productId, evidence}`: Android gửi purchase
  token, iOS gửi signedTransaction. Máy chủ xác minh với cửa hàng, cộng xu một lần
  duy nhất theo mã giao dịch.
- Công đức KHÔNG bán, không có món nào mua bằng tiền ra công đức.
- Quảng cáo có thưởng `POST /sp/ads/reward` tin app (tối đa 5 lần/ngày). Khi có
  AdMob SSV thì nên chuyển sang xác minh phía máy chủ.

## Kiểm tra

`dart test test/social_premium_test.dart`
