/// ============================================================
///  ĐỔI GÓI TRONG CÙNG SUBSCRIPTION GROUP (Monthly ⇄ Yearly)
/// ============================================================
///
/// Phát hiện khi test Sandbox thật trên iPhone, build 15:
/// ```
/// [apple-billing] verify error: Bad state: Transaction chain ownership/product mismatch
/// [apple-billing] notification failed (StateError)
/// ```
///
/// Nâng cấp Monthly → Yearly trong cùng subscription group thì Apple **giữ
/// nguyên `originalTransactionId`** và chỉ đổi `productId`. Guard cũ coi việc
/// `product_id` đổi trong cùng chuỗi là dấu hiệu gian lận nên ném lỗi, chặn
/// CẢ endpoint verify LẪN webhook Server Notification. Hậu quả: người dùng bị
/// Apple trừ tiền mà không được cấp quyền.
///
/// Luật đúng:
///  * đổi `user_id` / `account_token` → vẫn chặn (gian lận thật);
///  * đổi `product_id` trong cùng chuỗi → HỢP LỆ với `kind == 'subscription'`,
///    vẫn chặn với non-consumable (một chuỗi ứng đúng một sản phẩm).
library;

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int uid;
  const token = '00000000-0000-4000-8000-000000000001';
  const orig = '2000000000000001';

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('sub@xsgo.app', 'x', 'vi', 'N5');
  });

  bool upsert({
    required String transactionId,
    required String productId,
    required String entitlementKey,
    required String kind,
    int? userId,
    String accountToken = token,
    String status = 'active',
    int expiresAt = 9999999999999,
    required int stateChangedAt,
    String originalTransactionId = orig,
  }) =>
      db.upsertStoreTransaction(
        store: 'apple',
        environment: 'Sandbox',
        transactionId: transactionId,
        originalTransactionId: originalTransactionId,
        userId: userId ?? uid,
        accountToken: accountToken,
        productId: productId,
        entitlementKey: entitlementKey,
        kind: kind,
        status: status,
        purchasedAt: 100,
        expiresAt: expiresAt,
        stateChangedAt: stateChangedAt,
      );

  group('nâng/hạ cấp gói — PHẢI được chấp nhận', () {
    test('Monthly → Yearly cùng originalTransactionId KHÔNG còn ném lỗi', () {
      expect(
        upsert(
          transactionId: 'tx-monthly',
          productId: 'com.xsgo.xsGo.video.monthly',
          entitlementKey: 'video_monthly',
          kind: 'subscription',
          stateChangedAt: 1000,
        ),
        isTrue,
      );

      // Đây chính là lệnh đã ném StateError trên production.
      expect(
        () => upsert(
          transactionId: 'tx-yearly',
          productId: 'com.xsgo.xsGo.video.yearly',
          entitlementKey: 'video_yearly',
          kind: 'subscription',
          stateChangedAt: 2000,
        ),
        returnsNormally,
      );
    });

    test('sổ được cập nhật sang sản phẩm MỚI, không giữ sản phẩm cũ', () {
      upsert(
        transactionId: 'tx-monthly',
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      upsert(
        transactionId: 'tx-yearly',
        productId: 'com.xsgo.xsGo.video.yearly',
        entitlementKey: 'video_yearly',
        kind: 'subscription',
        stateChangedAt: 2000,
      );

      final row = db.storeTransactionByOriginal(
        store: 'apple',
        environment: 'Sandbox',
        originalTransactionId: orig,
      );
      expect(row, isNotNull);
      expect(row!['product_id'], 'com.xsgo.xsGo.video.yearly');
      expect(row['entitlement_key'], 'video_yearly');
    });

    test('hạ cấp Yearly → Monthly cũng chạy được', () {
      upsert(
        transactionId: 'tx-yearly',
        productId: 'com.xsgo.xsGo.video.yearly',
        entitlementKey: 'video_yearly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      expect(
        () => upsert(
          transactionId: 'tx-monthly',
          productId: 'com.xsgo.xsGo.video.monthly',
          entitlementKey: 'video_monthly',
          kind: 'subscription',
          stateChangedAt: 2000,
        ),
        returnsNormally,
      );
    });

    test('gia hạn cùng gói (product không đổi) vẫn chạy như cũ', () {
      upsert(
        transactionId: 'tx-1',
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      expect(
        () => upsert(
          transactionId: 'tx-2',
          productId: 'com.xsgo.xsGo.video.monthly',
          entitlementKey: 'video_monthly',
          kind: 'subscription',
          stateChangedAt: 2000,
        ),
        returnsNormally,
      );
    });
  });

  group('gian lận — VẪN phải bị chặn', () {
    test('chuỗi giao dịch của user KHÁC bị từ chối', () {
      upsert(
        transactionId: 'tx-monthly',
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      final other = db.createUser('other@xsgo.app', 'x', 'vi', 'N5');

      expect(
        () => upsert(
          transactionId: 'tx-yearly',
          productId: 'com.xsgo.xsGo.video.yearly',
          entitlementKey: 'video_yearly',
          kind: 'subscription',
          userId: other,
          stateChangedAt: 2000,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('accountToken khác bị từ chối', () {
      upsert(
        transactionId: 'tx-monthly',
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      expect(
        () => upsert(
          transactionId: 'tx-yearly',
          productId: 'com.xsgo.xsGo.video.yearly',
          entitlementKey: 'video_yearly',
          kind: 'subscription',
          accountToken: '11111111-1111-4111-8111-111111111111',
          stateChangedAt: 2000,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('NON-CONSUMABLE đổi sản phẩm trong cùng chuỗi VẪN bị chặn', () {
      upsert(
        transactionId: 'tx-bjt',
        productId: 'com.xsgo.xsGo.bjt.lifetime',
        entitlementKey: 'bjt_lifetime',
        kind: 'non_consumable',
        expiresAt: 0,
        stateChangedAt: 1000,
      );
      expect(
        () => upsert(
          transactionId: 'tx-allaccess',
          productId: 'com.xsgo.xsGo.allaccess.lifetime',
          entitlementKey: 'all_access_lifetime',
          kind: 'non_consumable',
          expiresAt: 0,
          stateChangedAt: 2000,
        ),
        throwsA(isA<StateError>()),
        reason: 'một chuỗi non-consumable chỉ ứng với đúng một sản phẩm',
      );
    });

    test('cùng transactionId mà đổi sản phẩm vẫn bị chặn', () {
      upsert(
        transactionId: 'tx-same',
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        stateChangedAt: 1000,
      );
      expect(
        () => upsert(
          transactionId: 'tx-same',
          productId: 'com.xsgo.xsGo.video.yearly',
          entitlementKey: 'video_yearly',
          kind: 'subscription',
          stateChangedAt: 2000,
        ),
        throwsA(isA<StateError>()),
        reason: 'một transaction không thể tự đổi sản phẩm',
      );
    });
  });
}
