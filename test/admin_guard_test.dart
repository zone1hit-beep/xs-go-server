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

  test('cửa worker fail-closed: chưa đặt XSGO_WORKER_TOKEN thì không ai qua', () {
    final src = File('lib/api.dart').readAsStringSync();
    // Phải yêu cầu secret KHÔNG rỗng, so sánh constant-time, và khi không phải
    // worker thì rơi về adminGuard chứ không cho qua.
    expect(src.contains("want.isNotEmpty &&"), isTrue,
        reason: 'secret rỗng phải coi như cửa worker không tồn tại');
    expect(src.contains('_constantTimeEquals(got, want)'), isTrue,
        reason: 'so sánh token phải constant-time');
    expect(src.contains('_isWorker(req) ? null : adminGuard(req)'), isTrue,
        reason: 'không phải worker thì phải qua adminGuard');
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
      // `adminOrWorker` cũng hợp lệ: nó cho worker có token đi qua, còn lại
      // rơi thẳng về adminGuard (xem test fail-closed bên dưới).
      if (!body.contains('adminGuard') &&
          !body.contains('adminUser') &&
          !body.contains('adminOrWorker')) {
        unguarded.add(m.group(2)!);
      }
    }
    expect(unguarded, isEmpty,
        reason: 'route admin thiếu hàng rào: ${unguarded.join(', ')}');
  });
}
