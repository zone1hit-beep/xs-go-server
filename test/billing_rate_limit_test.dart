/// ============================================================
///  CHÍNH SÁCH TẦN SUẤT CHO BILLING + FAST PATH TRA SỔ
/// ============================================================
///
/// Sự cố Sandbox build 14: app mở màn Premium là gửi 11 lệnh
/// `POST /billing/apple/verify`. Hạn mức cũ là MỘT tầng 30 request/giờ/user,
/// nên mở hai lần là hết, và giao dịch user VỪA MUA cũng bị 429 theo. Tệ hơn:
/// 429 không kèm `Retry-After` nên client không biết chờ bao lâu.
///
/// Test ở đây chốt bốn thứ:
///  1. Mọi 429 phải có header `Retry-After`.
///  2. Restore hợp lệ 20 giao dịch KHÔNG bị chặn như tấn công.
///  3. Giao dịch đã nằm trong sổ của CHÍNH user thì trả kết quả ngay, **không
///     gọi Apple** và **không tiêu hạn mức gọi Apple**.
///  4. Fast path không thể bị lợi dụng: ID của người khác, ID bịa, giao dịch
///     hết hạn/bị thu hồi đều KHÔNG đi đường tắt.
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/apple_billing.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// Verifier đếm số lần thực sự bị gọi — để chứng minh fast path bỏ qua Apple.
class CountingVerifier implements AppleVerifier {
  CountingVerifier(this._build);

  final AppleVerifiedTransaction Function() _build;
  int calls = 0;

  @override
  bool get configured => true;

  @override
  Future<AppleVerifiedTransaction> verifyAndReconcileTransaction(
      String signedTransaction) async {
    calls++;
    return _build();
  }

  @override
  Future<AppleVerifiedNotification> verifyNotification(
          String signedPayload) async =>
      throw UnimplementedError();
}

AppleVerifiedTransaction tx({
  required String accountToken,
  String transactionId = 'tx-1',
  String originalTransactionId = 'orig-1',
  String productId = 'com.xsgo.xsGo.bjt.lifetime',
  String kind = 'non_consumable',
  String status = 'active',
  int expiresAt = 0,
}) =>
    AppleVerifiedTransaction(
      bundleId: 'com.xsgo.xsGo',
      environment: 'Sandbox',
      productId: productId,
      transactionId: transactionId,
      originalTransactionId: originalTransactionId,
      appAccountToken: accountToken,
      kind: kind,
      status: status,
      signedDate: 100,
      purchasedAt: 100,
      expiresAt: expiresAt,
      revokedAt: 0,
      transactionJwsVerified: true,
      serverApiReconciled: true,
    );

void main() {
  late Db db;
  late int uid;
  late String jwt;

  setUp(() {
    // Bộ đếm tần suất là biến cấp module — không reset thì test trước ăn hết
    // hạn mức của test sau.
    resetRateLimitsForTest();
    db = Db.open(':memory:');
    uid = db.createUser('iap@xsgo.app', 'x', 'vi', 'N5');
    jwt = signJwt({'sub': uid, 'email': 'iap@xsgo.app'});
  });

  Future<Response> post(Handler api, String path,
          {String? token, Object? body}) =>
      Future.sync(() => api(Request(
            'POST',
            Uri.parse('http://localhost$path'),
            headers: {
              if (token != null) 'authorization': 'Bearer $token',
              'content-type': 'application/json',
            },
            body: jsonEncode(body ?? const {}),
          )));

  String accountTokenOf(int userId) => db.billingAccountToken(userId);

  // ================================================================
  //  Retry-After
  // ================================================================

  group('mọi 429 đều kèm Retry-After', () {
    test('vượt hạn mức chống dồn → 429 + Retry-After', () async {
      final verifier = CountingVerifier(() => tx(accountToken: accountTokenOf(uid)));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

      Response? limited;
      // Hạn mức chống dồn là 30 request / 10 giây.
      for (var i = 0; i < 40; i++) {
        final r = await post(api, '/billing/apple/verify',
            token: jwt, body: {'signedTransaction': 'jws-$i'});
        if (r.statusCode == 429) {
          limited = r;
          break;
        }
      }

      expect(limited, isNotNull, reason: 'phải chặn được flood');
      expect(limited!.headers['retry-after'], isNotNull,
          reason: 'client cần biết chờ bao lâu, không được để nó tự đoán');
      expect(int.parse(limited.headers['retry-after']!), greaterThan(0));
    });

    // Ghi chú: hạn mức Google (`bill:u<uid>`, 30/giờ) KHÔNG đổi vì Android đang
    // closed testing — chỉ thêm `Retry-After: 60`. Không test được qua HTTP ở
    // đây vì route trả 503 (thiếu XSGO_GPLAY_SA_JSON) TRƯỚC khi tới limiter;
    // header dùng chung helper `bad()` đã được ca trên kiểm chứng.
  });

  // ================================================================
  //  Restore hợp lệ không bị chặn
  // ================================================================

  test('restore 20 giao dịch KHÁC NHAU không bị 429', () async {
    final token = accountTokenOf(uid);
    var n = 0;
    final verifier = CountingVerifier(() {
      n++;
      return tx(
        accountToken: token,
        transactionId: 'tx-$n',
        originalTransactionId: 'orig-$n',
        productId: 'com.xsgo.xsGo.tokutei.kaigo',
      );
    });
    final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

    final codes = <int>[];
    for (var i = 0; i < 20; i++) {
      final r = await post(api, '/billing/apple/verify',
          token: jwt, body: {'signedTransaction': 'jws-$i'});
      codes.add(r.statusCode);
    }
    expect(codes.where((c) => c == 429), isEmpty,
        reason: 'restore hợp lệ 20 giao dịch KHÔNG được bị coi là tấn công');
    expect(codes.every((c) => c == 200), isTrue);
  });

  // ================================================================
  //  Fast path tra sổ
  // ================================================================

  group('fast path: giao dịch đã nằm trong sổ', () {
    test('lần hai với transactionId hint → KHÔNG gọi Apple nữa', () async {
      final token = accountTokenOf(uid);
      final verifier =
          CountingVerifier(() => tx(accountToken: token, transactionId: 'tx-A'));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

      // Lần 1: chưa có sổ → phải gọi Apple.
      final first = await post(api, '/billing/apple/verify',
          token: jwt, body: {'signedTransaction': 'jws'});
      expect(first.statusCode, 200);
      expect(verifier.calls, 1);
      expect(db.userEntitlements(uid), contains('bjt_lifetime'));

      // Lần 2: gửi kèm hint → đi đường tắt.
      final second = await post(api, '/billing/apple/verify', token: jwt, body: {
        'signedTransaction': 'jws',
        'transactionId': 'tx-A',
      });
      expect(second.statusCode, 200);
      expect(verifier.calls, 1, reason: 'KHÔNG được gọi Apple lần thứ hai');
      final body = jsonDecode(await second.readAsString()) as Map;
      expect(body['source'], 'ledger');
      expect(body['status'], 'active');
      expect((body['owned'] as List), contains('bjt_lifetime'));
    });

    test('khớp cả original_transaction_id (subscription gia hạn)', () async {
      final token = accountTokenOf(uid);
      final verifier = CountingVerifier(() => tx(
            accountToken: token,
            transactionId: 'tx-B',
            originalTransactionId: 'orig-B',
          ));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;
      await post(api, '/billing/apple/verify',
          token: jwt, body: {'signedTransaction': 'jws'});
      expect(verifier.calls, 1);

      final r = await post(api, '/billing/apple/verify', token: jwt, body: {
        'signedTransaction': 'jws',
        'transactionId': 'orig-B',
      });
      expect(r.statusCode, 200);
      expect(verifier.calls, 1);
    });

    test('fast path KHÔNG tiêu hạn mức gọi Apple', () async {
      final token = accountTokenOf(uid);
      final verifier =
          CountingVerifier(() => tx(accountToken: token, transactionId: 'tx-C'));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;
      await post(api, '/billing/apple/verify',
          token: jwt, body: {'signedTransaction': 'jws'});

      // 25 lần đi đường tắt — nếu tiêu hạn mức nặng thì sẽ 429.
      for (var i = 0; i < 25; i++) {
        final r = await post(api, '/billing/apple/verify', token: jwt, body: {
          'signedTransaction': 'jws',
          'transactionId': 'tx-C',
        });
        expect(r.statusCode, 200, reason: 'lần thứ $i bị chặn oan');
      }
      expect(verifier.calls, 1);
    });
  });

  // ================================================================
  //  Fast path phải AN TOÀN
  // ================================================================

  group('fast path không thể bị lợi dụng', () {
    test('transactionId của USER KHÁC không đi được đường tắt', () async {
      final other = db.createUser('other@xsgo.app', 'x', 'vi', 'N5');
      final otherJwt = signJwt({'sub': other, 'email': 'other@xsgo.app'});
      final token = accountTokenOf(uid);

      final verifier =
          CountingVerifier(() => tx(accountToken: token, transactionId: 'tx-D'));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

      // uid mua và ghi sổ.
      await post(api, '/billing/apple/verify',
          token: jwt, body: {'signedTransaction': 'jws'});
      expect(db.userEntitlements(uid), contains('bjt_lifetime'));

      // User khác đoán đúng transactionId → KHÔNG được cấp quyền.
      final r = await post(api, '/billing/apple/verify', token: otherJwt, body: {
        'signedTransaction': 'jws-cua-nguoi-khac',
        'transactionId': 'tx-D',
      });
      // Không đi fast path ⇒ phải qua verifier thật; verifier trả transaction
      // của uid nên ownership check chặn lại.
      expect(r.statusCode, isNot(200));
      expect(db.userEntitlements(other), isEmpty,
          reason: 'tuyệt đối không được cấp quyền cho user khác');
    });

    test('transactionId bịa → không đi đường tắt, vẫn phải verify thật',
        () async {
      final token = accountTokenOf(uid);
      final verifier =
          CountingVerifier(() => tx(accountToken: token, transactionId: 'tx-E'));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

      final r = await post(api, '/billing/apple/verify', token: jwt, body: {
        'signedTransaction': 'jws',
        'transactionId': 'khong-ton-tai-bao-gio',
      });
      expect(r.statusCode, 200);
      expect(verifier.calls, 1, reason: 'ID bịa phải rơi về đường verify thật');
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body['source'], isNot('ledger'));
    });

    test('subscription HẾT HẠN không đi đường tắt — phải hỏi lại Apple',
        () async {
      final token = accountTokenOf(uid);
      // Ghi sổ một subscription đã quá hạn.
      db.upsertStoreTransaction(
        store: 'apple',
        environment: 'Sandbox',
        transactionId: 'tx-expired',
        originalTransactionId: 'orig-expired',
        userId: uid,
        accountToken: token,
        productId: 'com.xsgo.xsGo.video.monthly',
        entitlementKey: 'video_monthly',
        kind: 'subscription',
        status: 'active',
        purchasedAt: 1,
        expiresAt: 2, // rất xa trong quá khứ
        revokedAt: 0,
        stateChangedAt: 1,
      );

      final verifier = CountingVerifier(() => tx(
            accountToken: token,
            transactionId: 'tx-expired',
            originalTransactionId: 'orig-expired',
            productId: 'com.xsgo.xsGo.video.monthly',
            kind: 'subscription',
            expiresAt: 9999999999999,
          ));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

      final r = await post(api, '/billing/apple/verify', token: jwt, body: {
        'signedTransaction': 'jws',
        'transactionId': 'tx-expired',
      });
      expect(r.statusCode, 200);
      expect(verifier.calls, 1,
          reason: 'subscription hết hạn PHẢI hỏi lại Apple, '
              'không được cache vô thời hạn');
    });

    test('giao dịch bị thu hồi/hoàn tiền không đi đường tắt', () async {
      final token = accountTokenOf(uid);
      for (final status in ['revoked', 'refunded', 'expired']) {
        db.upsertStoreTransaction(
          store: 'apple',
          environment: 'Sandbox',
          transactionId: 'tx-$status',
          originalTransactionId: 'orig-$status',
          userId: uid,
          accountToken: token,
          productId: 'com.xsgo.xsGo.bjt.lifetime',
          entitlementKey: 'bjt_lifetime',
          kind: 'non_consumable',
          status: status,
          purchasedAt: 1,
          expiresAt: 0,
          revokedAt: status == 'revoked' ? 2 : 0,
          stateChangedAt: 1,
        );
        final verifier = CountingVerifier(
            () => tx(accountToken: token, transactionId: 'tx-$status'));
        final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;

        await post(api, '/billing/apple/verify', token: jwt, body: {
          'signedTransaction': 'jws',
          'transactionId': 'tx-$status',
        });
        expect(verifier.calls, 1,
            reason: 'trạng thái "$status" không được đi đường tắt');
      }
    });

    test('hint quá dài bị bỏ qua', () async {
      final token = accountTokenOf(uid);
      final verifier =
          CountingVerifier(() => tx(accountToken: token, transactionId: 'tx-F'));
      final api = buildRouter(db, Ai(), Asr(), appleVerifier: verifier).call;
      final r = await post(api, '/billing/apple/verify', token: jwt, body: {
        'signedTransaction': 'jws',
        'transactionId': 'x' * 5000,
      });
      expect(r.statusCode, 200);
      expect(verifier.calls, 1);
    });

    test('vẫn phải đăng nhập mới dùng được fast path', () async {
      final api = buildRouter(db, Ai(), Asr(),
              appleVerifier: CountingVerifier(
                  () => tx(accountToken: accountTokenOf(uid))))
          .call;
      final r = await post(api, '/billing/apple/verify',
          body: {'signedTransaction': 'jws', 'transactionId': 'tx-A'});
      expect(r.statusCode, 401);
    });
  });
}
