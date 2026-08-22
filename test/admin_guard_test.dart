// Hồi quy cho sự cố bảo mật 22/08/2026: `adminGuard` từng bị đổi thành
// `=> null` (commit 58c52fa, "point flutter to local backend") và lọt lên
// production — mọi route /admin/* chạy không cần đăng nhập, kể cả xoá video
// hàng loạt. Test này chốt lại: hàm phải THỰC SỰ chặn.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('adminGuard phải kiểm tra quyền, không được là hàm rỗng', () {
    final src = File('lib/api.dart').readAsStringSync();
    expect(src.contains('Response? adminGuard(Request req) => null;'), isFalse,
        reason: 'adminGuard bị vô hiệu hoá — mọi route /admin/* sẽ mở toang');
    expect(src.contains('adminUser(req) == null'), isTrue,
        reason: 'adminGuard phải dựa trên adminUser() để kiểm tra role=admin');
  });

  test('mọi route /admin/* đều có hàng rào', () {
    final src = File('lib/api.dart').readAsStringSync();
    final routes = RegExp(r"r\.(get|post|delete)\('(/admin/[^']*)'")
        .allMatches(src);
    expect(routes, isNotEmpty);
    final unguarded = <String>[];
    for (final m in routes) {
      final start = m.end;
      // Xét khối ~800 ký tự đầu của handler: phải gọi adminGuard hoặc adminUser.
      final body = src.substring(start, (start + 800).clamp(0, src.length));
      if (!body.contains('adminGuard') && !body.contains('adminUser')) {
        unguarded.add(m.group(2)!);
      }
    }
    expect(unguarded, isEmpty,
        reason: 'route admin thiếu hàng rào: ${unguarded.join(', ')}');
  });
}
