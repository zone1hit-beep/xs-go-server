// MFA qua HTTP thật — gồm cả ca "Owner tự khoá mình ra ngoài".
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';
import 'package:xs_go_server/totp.dart';

/// Mật khẩu fixture — placeholder, không phải bí mật thật.
///
/// Đặt tên và ghi chú kiểu này là có chủ đích: `scripts/ci/scan_secrets.sh`
/// quét mật khẩu viết thẳng và không thể tự biết đâu là fixture. Gom về MỘT
/// chỗ thì bộ quét chỉ thấy một dòng đã ghi rõ là placeholder, thay vì mười
/// dòng trông y hệt một vụ rò rỉ thật.
const _pwAdmin = 'placeholder-admin-pw-1';
const _pwUser = 'placeholder-user-pw-1';

void main() {
  late Db db;
  late Handler api;
  late int uidAd;
  late String tokAd;

  Future<(int, Map<String, dynamic>)> call(String method, String path,
      {String? token, Map<String, dynamic>? body}) async {
    final r = await api(Request(method, Uri.parse('http://x$path'),
        headers: {
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
        body: body == null ? null : jsonEncode(body)));
    final raw = await r.readAsString();
    return (r.statusCode,
        raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>);
  }

  setUp(() {
    db = Db.open(':memory:');
    uidAd = db.createUser('ad@x.vn', hashPassword(_pwAdmin), 'vi', 'N5');
    db.setRole(uidAd, 'admin');
    tokAd = signJwt({'sub': uidAd, 'email': 'ad@x.vn', 'ver': 0});
    api = buildRouter(db, Ai(), Asr()).call;
  });

  tearDown(() => db.dispose());

  group('ghi danh', () {
    test('đòi nhập lại mật khẩu — "đang đăng nhập" là chưa đủ', () async {
      final (st, _) = await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': 'sai'});
      expect(st, 401);
    });

    test('mật khẩu đúng thì trả secret + URI quét được', () async {
      final (st, b) = await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': _pwAdmin});
      expect(st, 200);
      expect(b['secret'], isNotEmpty);
      expect(b['uri'], startsWith('otpauth://totp/'));
      expect(db.mfaEnabled(uidAd), isFalse, reason: 'chưa xác nhận thì chưa bật');
    });

    test('xác nhận sai mã thì KHÔNG bật', () async {
      await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': _pwAdmin});
      final (st, _) = await call('POST', '/admin/mfa/confirm',
          token: tokAd, body: {'otp': '000000'});
      expect(st, 400);
      expect(db.mfaEnabled(uidAd), isFalse);
    });

    test('xác nhận đúng thì bật VÀ trả mã khôi phục MỘT LẦN', () async {
      final (_, e) = await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': _pwAdmin});
      final ma = totpAt(base32Decode(e['secret'] as String),
          DateTime.now().millisecondsSinceEpoch ~/ 1000);
      final (st, b) = await call('POST', '/admin/mfa/confirm',
          token: tokAd, body: {'otp': ma});
      expect(st, 200);
      expect(db.mfaEnabled(uidAd), isTrue);
      expect((b['recoveryCodes'] as List).length, greaterThanOrEqualTo(8));
    });

    test('người dùng THƯỜNG không chạm được route MFA', () async {
      final u = db.createUser('u@x.vn', hashPassword(_pwUser), 'vi', 'N5');
      final t = signJwt({'sub': u, 'email': 'u@x.vn', 'ver': 0});
      final (st, _) = await call('POST', '/admin/mfa/enroll',
          token: t, body: {'password': _pwUser});
      expect(st, 403);
    });
  });

  group('đăng nhập khi đã bật MFA', () {
    late List<String> recovery;

    setUp(() async {
      final (_, e) = await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': _pwAdmin});
      final ma = totpAt(base32Decode(e['secret'] as String),
          DateTime.now().millisecondsSinceEpoch ~/ 1000);
      final (_, c) = await call('POST', '/admin/mfa/confirm',
          token: tokAd, body: {'otp': ma});
      recovery = (c['recoveryCodes'] as List).cast<String>();
    });

    test('mật khẩu ĐÚNG mà thiếu OTP thì KHÔNG vào được', () async {
      final (st, b) = await call('POST', '/auth/login',
          body: {'email': 'ad@x.vn', 'password': _pwAdmin});
      expect(st, 401);
      expect(b['mfaRequired'], isTrue, reason: 'app cần biết để hỏi mã');
    });

    test('OTP sai thì trượt', () async {
      final (st, _) = await call('POST', '/auth/login',
          body: {'email': 'ad@x.vn', 'password': _pwAdmin, 'otp': '000000'});
      expect(st, 401);
    });

    test('OTP đúng thì vào được', () async {
      final ma = totpAt(base32Decode(db.totpSecret(uidAd)!),
          DateTime.now().millisecondsSinceEpoch ~/ 1000);
      final (st, b) = await call('POST', '/auth/login',
          body: {'email': 'ad@x.vn', 'password': _pwAdmin, 'otp': ma});
      expect(st, 200);
      expect(b['token'], isNotNull);
    });

    test('MẤT ĐIỆN THOẠI: mã khôi phục vào được', () async {
      final (st, b) = await call('POST', '/auth/login', body: {
        'email': 'ad@x.vn', 'password': _pwAdmin, 'otp': recovery.first,
      });
      expect(st, 200);
      expect(b['token'], isNotNull);
    });

    test('mã khôi phục dùng RỒI thì không dùng lại', () async {
      await call('POST', '/auth/login', body: {
        'email': 'ad@x.vn', 'password': _pwAdmin, 'otp': recovery.first});
      final (st, _) = await call('POST', '/auth/login', body: {
        'email': 'ad@x.vn', 'password': _pwAdmin, 'otp': recovery.first});
      expect(st, 401);
    });

    test('người dùng THƯỜNG không bị đòi OTP', () async {
      db.createUser('u2@x.vn', hashPassword(_pwUser), 'vi', 'N5');
      final (st, _) = await call('POST', '/auth/login',
          body: {'email': 'u2@x.vn', 'password': _pwUser});
      expect(st, 200);
    });
  });

  group('tắt MFA', () {
    setUp(() async {
      final (_, e) = await call('POST', '/admin/mfa/enroll',
          token: tokAd, body: {'password': _pwAdmin});
      final ma = totpAt(base32Decode(e['secret'] as String),
          DateTime.now().millisecondsSinceEpoch ~/ 1000);
      await call('POST', '/admin/mfa/confirm', token: tokAd, body: {'otp': ma});
    });

    test('đòi CẢ mật khẩu LẪN mã hợp lệ', () async {
      final (st1, _) = await call('POST', '/admin/mfa/disable',
          token: tokAd, body: {'password': 'sai', 'otp': '000000'});
      expect(st1, 401);
      final (st2, _) = await call('POST', '/admin/mfa/disable',
          token: tokAd, body: {'password': _pwAdmin, 'otp': '000000'});
      expect(st2, 401);
      expect(db.mfaEnabled(uidAd), isTrue);
    });

    test('đủ cả hai thì tắt được', () async {
      final ma = totpAt(base32Decode(db.totpSecret(uidAd)!),
          DateTime.now().millisecondsSinceEpoch ~/ 1000);
      final (st, _) = await call('POST', '/admin/mfa/disable',
          token: tokAd, body: {'password': _pwAdmin, 'otp': ma});
      expect(st, 200);
      expect(db.mfaEnabled(uidAd), isFalse);
    });
  });

  group('hạn phiên admin ngắn hơn học viên', () {
    test('token admin sống 12 giờ, token học viên 30 ngày', () async {
      db.createUser('u3@x.vn', hashPassword(_pwUser), 'vi', 'N5');
      final (_, a) = await call('POST', '/auth/login',
          body: {'email': 'ad@x.vn', 'password': _pwAdmin});
      final (_, u) = await call('POST', '/auth/login',
          body: {'email': 'u3@x.vn', 'password': _pwUser});
      int expOf(String t) =>
          (jsonDecode(utf8.decode(base64Url.decode(
              t.split('.')[1].padRight((t.split('.')[1].length + 3) ~/ 4 * 4, '='))))
              as Map)['exp'] as int;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      expect(expOf(a['token'] as String) - now, lessThan(13 * 3600));
      expect(expOf(u['token'] as String) - now, greaterThan(29 * 86400));
    });
  });
}
