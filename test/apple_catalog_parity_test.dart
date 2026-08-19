/// ============================================================
///  RELEASE GATE — ALLOWLIST APPLE PHÍA SERVER
/// ============================================================
///
/// Server là nơi CUỐI CÙNG quyết định một giao dịch Apple có được cấp quyền
/// hay không (`AppleProductCatalog.products`). Nếu allowlist này lệch với danh
/// mục app đang bán thì người dùng mua xong sẽ bị từ chối bằng lỗi
/// "Apple product không thuộc allowlist" — trông y hệt "IAP không hoạt động"
/// dưới mắt Apple App Review.
///
/// Test này đối chiếu allowlist với hợp đồng dùng chung
/// `docs/ios/ios_iap_catalog.json` (bản sao giống hệt bên repo app).
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:xs_go_server/apple_billing.dart';

Map<String, dynamic> loadContract() {
  final file = File('docs/ios/ios_iap_catalog.json');
  if (!file.existsSync()) {
    fail('Thiếu docs/ios/ios_iap_catalog.json — phải đồng bộ từ repo app');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final contract = loadContract();
  final products =
      (contract['products'] as List).cast<Map<String, dynamic>>();

  group('allowlist Apple khớp hợp đồng', () {
    test('đúng số lượng sản phẩm', () {
      expect(AppleProductCatalog.products, hasLength(products.length));
      expect(contract['expectedProductCount'], products.length);
    });

    test('mọi Product ID trong hợp đồng đều có trong allowlist server', () {
      for (final p in products) {
        final id = p['appleId'] as String;
        expect(AppleProductCatalog.products.containsKey(id), isTrue,
            reason: '$id có trong app nhưng KHÔNG có trong allowlist server '
                '⇒ mua xong sẽ bị từ chối');
      }
    });

    test('allowlist server không có Product ID thừa', () {
      final expected = {for (final p in products) p['appleId'] as String};
      for (final id in AppleProductCatalog.products.keys) {
        expect(expected, contains(id),
            reason: '$id có trong server nhưng app không bán');
      }
    });

    test('entitlement khớp từng dòng', () {
      for (final p in products) {
        expect(AppleProductCatalog.entitlementOf(p['appleId'] as String),
            p['entitlement'],
            reason: 'lệch entitlement cho ${p['appleId']}');
      }
    });

    test('loại sản phẩm khớp từng dòng', () {
      for (final p in products) {
        final id = p['appleId'] as String;
        final expected = p['type'] == 'auto_renewable_subscription'
            ? 'subscription'
            : 'non_consumable';
        expect(AppleProductCatalog.kindOf(id), expected,
            reason: 'lệch loại cho $id');
      }
    });

    test('bundle id khớp', () {
      expect(AppleBillingService.bundleId, contract['bundleId']);
    });
  });

  group('an toàn allowlist', () {
    test('không có entitlement trùng giữa hai product khác nhau', () {
      final values = AppleProductCatalog.products.values.toList();
      expect(values.toSet(), hasLength(values.length));
    });

    test('Product ID lạ KHÔNG được cấp quyền', () {
      expect(AppleProductCatalog.entitlementOf('com.attacker.premium'), isNull);
      expect(AppleProductCatalog.entitlementOf(''), isNull);
      expect(AppleProductCatalog.kindOf('com.attacker.premium'), isNull);
      // ID Google Play không được dùng làm bằng chứng Apple.
      expect(AppleProductCatalog.entitlementOf('xsgo_bjt_lifetime'), isNull);
    });

    test('mọi ID đều đúng tiền tố bundle, đúng hoa-thường', () {
      for (final id in AppleProductCatalog.products.keys) {
        expect(id, startsWith('com.xsgo.xsGo.'), reason: 'sai tiền tố: $id');
        expect(id.trim(), id);
      }
    });

    test('đúng 2 subscription, còn lại non-consumable', () {
      final subs = AppleProductCatalog.products.keys
          .where((id) => AppleProductCatalog.kindOf(id) == 'subscription')
          .toList();
      expect(subs, hasLength(2));
      expect(subs, contains('com.xsgo.xsGo.video.monthly'));
      expect(subs, contains('com.xsgo.xsGo.video.yearly'));
    });
  });
}
