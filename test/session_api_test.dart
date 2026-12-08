// Ma trận phiên đăng nhập ở tầng HTTP thật.
//
// Điểm mấu chốt của cả tính năng: token cũ (không có claim `ver`) PHẢI còn
// dùng được sau khi deploy. Nếu sai chỗ này thì bản deploy đá mọi người đang
// dùng iOS/Android ra khỏi app — một lỗi bảo mật "thành công" mà phá sản phẩm.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// Mật khẩu fixture — placeholder, không phải bí mật thật.
///
/// `scripts/ci/scan_secrets.sh` quét mật khẩu viết thẳng và không thể tự biết
/// đâu là fixture. Gom về MỘT chỗ có ghi rõ là placeholder thì bộ quét thấy
/// một dòng đã giải thích, thay vì chục dòng trông y hệt một vụ rò rỉ thật.
const _pwAdmin = 'placeholder-admin-pw-1';
const _pwUser = 'placeholder-user-pw-1';

void main() {
  late Db db;
  late Handler api;
  late int uidA, uidB, uidAdmin;

  Future<Response> call(String method, String path,
      {String? token, Object? body}) async {
    return await api(Request(method, Uri.parse('http://x$path'),
        headers: {
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
        body: body == null ? null : jsonEncode(body)));
  }

  /// Đăng nhập QUA HTTP thật. Dùng có chừng mực: `/auth/login` bị giới hạn
  /// 10 lượt/phút mỗi IP, mà trong test mọi request dùng chung một IP — nã
  /// nhiều là dính 429 và test hỏng vì lý do chẳng liên quan.
  Future<String> login(String email, String pw) async {
    final r = await call('POST', '/auth/login',
        body: {'email': email, 'password': pw});
    final b = jsonDecode(await r.readAsString()) as Map;
    expect(b['token'], isNotNull,
        reason: 'đăng nhập hỏng (HTTP ${r.statusCode}): ${b['error']}');
    return b['token'] as String;
  }

  /// Cấp token cho một thiết bị MÀ KHÔNG qua HTTP — dùng cho phần dựng cảnh.
  /// Làm đúng thứ `/auth/login` làm: tăng phiên bản rồi ký token mang nó.
  String capToken(int uid, String email) =>
      signJwt({'sub': uid, 'email': email, 'ver': db.bumpTokenVersion(uid)});

  setUp(() {
    db = Db.open(':memory:');
    uidA = db.createUser('a@x.vn', hashPassword(_pwUser), 'vi', 'N5');
    uidB = db.createUser('b@x.vn', hashPassword('placeholder-user-pw-2'), 'vi', 'N5');
    uidAdmin = db.createUser('ad@x.vn', hashPassword(_pwAdmin), 'vi', 'N5');
    db.setRole(uidAdmin, 'admin');
    api = buildRouter(db, Ai(), Asr()).call;
  });

  tearDown(() => db.dispose());

  group('token CŨ sống sót qua bản deploy', () {
    test('token không có claim ver vẫn gọi được API', () async {
      // Đây chính là token mà người dùng iOS/Android đang cầm.
      final cu = signJwt({'sub': uidA, 'email': 'a@x.vn'});
      final r = await call('GET', '/me/entitlements', token: cu);
      expect(r.statusCode, 200);
    });

    test('token cũ chỉ chết KHI tài khoản đăng nhập lại', () async {
      final cu = signJwt({'sub': uidA, 'email': 'a@x.vn'});
      expect((await call('GET', '/me/entitlements', token: cu)).statusCode, 200);
      await login('a@x.vn', _pwUser);
      expect((await call('GET', '/me/entitlements', token: cu)).statusCode, 401);
    });
  });

  group('một tài khoản một thiết bị', () {
    test('iPhone → Android: iPhone bị đẩy ra', () async {
      final iphone = capToken(uidA, 'a@x.vn');
      expect((await call('GET', '/me/entitlements', token: iphone)).statusCode, 200);

      final android = await login('a@x.vn', _pwUser);
      expect((await call('GET', '/me/entitlements', token: android)).statusCode, 200);
      expect((await call('GET', '/me/entitlements', token: iphone)).statusCode, 401,
          reason: 'máy cũ phải bị đẩy ra');
    });

    test('Android → iPhone: đổi chiều vẫn đúng', () async {
      final android = capToken(uidA, 'a@x.vn');
      final iphone = capToken(uidA, 'a@x.vn');
      expect((await call('GET', '/me/entitlements', token: iphone)).statusCode, 200);
      expect((await call('GET', '/me/entitlements', token: android)).statusCode, 401);
    });

    test('đăng nhập liên tiếp: CHỈ token cuối cùng sống', () async {
      final t1 = capToken(uidA, 'a@x.vn');
      final t2 = capToken(uidA, 'a@x.vn');
      final t3 = capToken(uidA, 'a@x.vn');
      expect((await call('GET', '/me/entitlements', token: t1)).statusCode, 401);
      expect((await call('GET', '/me/entitlements', token: t2)).statusCode, 401);
      expect((await call('GET', '/me/entitlements', token: t3)).statusCode, 200);
    });

    test('người dùng KHÁC không bị ảnh hưởng', () async {
      final tokB = capToken(uidB, 'b@x.vn');
      capToken(uidA, 'a@x.vn');
      capToken(uidA, 'a@x.vn');
      expect((await call('GET', '/me/entitlements', token: tokB)).statusCode, 200);
    });
  });

  group('đăng xuất', () {
    test('đăng xuất làm token hiện tại chết ngay', () async {
      final tok = capToken(uidA, 'a@x.vn');
      expect((await call('POST', '/auth/logout', token: tok)).statusCode, 200);
      expect((await call('GET', '/me/entitlements', token: tok)).statusCode, 401);
    });

    test('đăng xuất rồi đăng nhập lại thì dùng được', () async {
      final tok = capToken(uidA, 'a@x.vn');
      await call('POST', '/auth/logout', token: tok);
      final moi = await login('a@x.vn', _pwUser);
      expect((await call('GET', '/me/entitlements', token: moi)).statusCode, 200);
    });

    test('đăng xuất khi chưa đăng nhập → 401', () async {
      expect((await call('POST', '/auth/logout')).statusCode, 401);
    });
  });

  group('admin ép đăng xuất', () {
    test('admin thu hồi được phiên của người khác', () async {
      final tokA = capToken(uidA, 'a@x.vn');
      final tokAd = capToken(uidAdmin, 'ad@x.vn');

      // Thu hồi phiên người khác là việc nặng → phải xác thực lại trước.
      expect((await call('POST', '/admin/reauth',
              token: tokAd, body: {'password': _pwAdmin}))
          .statusCode, 200);
      final r = await call('POST', '/admin/users/$uidA/revoke-sessions',
          token: tokAd, body: {});
      expect(r.statusCode, 200);
      expect((await call('GET', '/me/entitlements', token: tokA)).statusCode, 401);
    });

    test('người dùng thường KHÔNG thu hồi được phiên của ai', () async {
      final tokB = capToken(uidB, 'b@x.vn');
      final r = await call('POST', '/admin/users/$uidA/revoke-sessions',
          token: tokB, body: {});
      expect(r.statusCode, 403);
    });

    test('chưa đăng nhập thì cũng không', () async {
      expect((await call('POST', '/admin/users/$uidA/revoke-sessions', body: {}))
          .statusCode, 403);
    });

    test('bị ép đăng xuất VẪN đăng nhập lại được (khác với bị khoá)', () async {
      final tokAd = capToken(uidAdmin, 'ad@x.vn');
      await call('POST', '/admin/reauth',
          token: tokAd, body: {'password': _pwAdmin});
      await call('POST', '/admin/users/$uidA/revoke-sessions', token: tokAd, body: {});
      final moi = await login('a@x.vn', _pwUser);
      expect((await call('GET', '/me/entitlements', token: moi)).statusCode, 200);
    });
  });

  group('token hỏng và hết hạn', () {
    test('token rác → 401', () async {
      expect((await call('GET', '/me/entitlements', token: 'rác.rác.rác'))
          .statusCode, 401);
    });

    test('token HẾT HẠN → 401', () async {
      final het = signJwt({'sub': uidA, 'email': 'a@x.vn', 'ver': 0},
          ttl: const Duration(seconds: -10));
      expect((await call('GET', '/me/entitlements', token: het)).statusCode, 401);
    });

    test('không có token → 401', () async {
      expect((await call('GET', '/me/entitlements')).statusCode, 401);
    });
  });

  group('vai trò và cách ly', () {
    test('người dùng thường gọi route admin → 403', () async {
      final tokA = capToken(uidA, 'a@x.vn');
      expect((await call('GET', '/admin/users', token: tokA)).statusCode, 403);
    });

    test('video RIÊNG của A thì B không thấy', () async {
      final vidA = db.createVideo(
          title: 'riêng của A', channel: 'c', level: 'N5',
          youtubeId: 'ytA', ownerUserId: uidA, official: false);
      final tokB = capToken(uidB, 'b@x.vn');
      final r = await call('GET', '/videos', token: tokB);
      final ids = ((jsonDecode(await r.readAsString()) as Map)['videos'] as List)
          .map((v) => v['id']).toSet();
      expect(ids.contains(vidA), isFalse);
    });
  });
}
