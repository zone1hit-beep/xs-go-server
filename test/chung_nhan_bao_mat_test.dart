// Chứng nhận bảo mật — đo được, chạy lại được, không phải một lượt soi bằng mắt.
//
// Mục tiêu marketing của sếp: Critical = 0, High = 0. Một con số như thế chỉ
// có nghĩa nếu nó được một bộ test canh, vì nếu không thì nó chỉ đúng vào
// đúng hôm ai đó ngồi soi.
//
// Mỗi test ở đây tương ứng một loại lỗ hổng thật, không phải một ô đánh dấu.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late Handler api;
  late int admin, a, b;

  Future<Response> goi(String method, String path,
          {String? token, Object? than, Map<String, String>? headers}) =>
      Future.sync(() => api(Request(method, Uri.parse('http://x$path'),
          headers: {
            'content-type': 'application/json',
            if (token != null) 'authorization': 'Bearer $token',
            ...?headers,
          },
          body: than == null ? null : jsonEncode(than))));

  String tok(int uid, String mail) =>
      signJwt({'sub': uid, 'email': mail, 'ver': db.bumpTokenVersion(uid)});

  setUp(() {
    db = Db.open(':memory:');
    admin = db.createUser('ad@x.vn', hashPassword('placeholder-sec-ad'), 'vi', 'N5');
    a = db.createUser('a@x.vn', hashPassword('placeholder-sec-a'), 'vi', 'N5');
    b = db.createUser('b@x.vn', hashPassword('placeholder-sec-b'), 'vi', 'N5');
    db.setRole(admin, 'admin');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  group('SEC · ranh giới quyền', () {
    test('MỌI route /admin/* từ chối người dùng thường', () async {
      const duong = [
        ['GET', '/admin/users'],
        ['GET', '/admin/videos'],
        ['GET', '/admin/videos/ops'],
        ['GET', '/admin/stats'],
        ['GET', '/admin/config'],
        ['GET', '/admin/feedback'],
        ['GET', '/admin/reports'],
        ['GET', '/admin/playlists'],
        ['GET', '/admin/ai-usage'],
      ];
      final t = tok(a, 'a@x.vn');
      for (final d in duong) {
        final r = await goi(d[0], d[1], token: t);
        expect(r.statusCode, 403, reason: '${d[1]} phải chặn người thường');
      }
    });

    test('token WORKER không mở được cửa admin nào', () async {
      for (final d in ['/admin/users', '/admin/videos/ops', '/admin/stats']) {
        final r = await goi('GET', d, headers: {'x-worker-token': 'gia-mao'});
        expect(r.statusCode, anyOf(401, 403), reason: d);
      }
    });

    test('token RÁC và token HẾT HẠN đều bị chặn', () async {
      expect((await goi('GET', '/admin/users', token: 'rac')).statusCode,
          anyOf(401, 403));
      final hetHan = signJwt({'sub': admin, 'email': 'ad@x.vn', 'ver': 0},
          ttl: const Duration(seconds: -1));
      expect((await goi('GET', '/admin/users', token: hetHan)).statusCode,
          anyOf(401, 403));
    });
  });

  group('SEC · IDOR — không đọc/ghi được dữ liệu người khác', () {
    test('video RIÊNG của A không lọt vào danh sách của B', () async {
      final v = db.createVideo(
          title: 'nhà A', channel: 'c', level: 'N5', youtubeId: 'yt-a',
          official: false, ownerUserId: a, requestedLocale: 'vi');
      final r = await goi('GET', '/videos', token: tok(b, 'b@x.vn'));
      expect(await r.readAsString(), isNot(contains('"id":$v')));
    });

    test('B không đọc được trạng thái video riêng của A', () async {
      db.createVideo(
          title: 'nhà A', channel: 'c', level: 'N5', youtubeId: 'yt-a2',
          official: false, ownerUserId: a, requestedLocale: 'vi');
      final r = await goi('GET', '/videos/mine/status', token: tok(b, 'b@x.vn'));
      final ds = (jsonDecode(await r.readAsString()) as Map)['videos'] as List;
      expect(ds, isEmpty);
    });

    test('B không thu hồi được phiên của A', () async {
      final r = await goi('POST', '/admin/users/$a/revoke-sessions',
          token: tok(b, 'b@x.vn'), than: {});
      expect(r.statusCode, 403);
    });
  });

  group('SEC · rò rỉ', () {
    test('/config chỉ trả khoá trong danh sách trắng', () async {
      db.setConfig('XSGO_TEST_SECRET', 'khong-duoc-lo');
      db.setConfig('premium_enabled', '1');
      final s = await (await goi('GET', '/config')).readAsString();
      expect(s, isNot(contains('khong-duoc-lo')));
      expect(s, contains('premium_enabled'));
    });

    test('phản hồi lỗi không kèm vết ngăn xếp', () async {
      final r = await goi('POST', '/auth/login',
          than: {'email': 'khong-ton-tai@x.vn', 'password': 'sai'});
      final s = await r.readAsString();
      expect(s, isNot(contains('#0 ')));
      expect(s, isNot(contains('package:')));
    });

    test('mật khẩu KHÔNG bao giờ nằm trong phản hồi', () async {
      final r = await goi('GET', '/admin/users', token: tok(admin, 'ad@x.vn'));
      final s = await r.readAsString();
      expect(s, isNot(contains('password')));
      expect(s, isNot(contains(hashPassword('placeholder-sec-a'))));
    });
  });

  group('SEC · phiên', () {
    test('đăng nhập nơi khác làm token cũ CHẾT', () async {
      final cu = tok(a, 'a@x.vn');
      expect((await goi('GET', '/videos', token: cu)).statusCode, 200);
      db.bumpTokenVersion(a); // mô phỏng đăng nhập ở máy khác
      final r = await goi('GET', '/videos/mine/status', token: cu);
      expect(r.statusCode, 401);
    });

    test('tài khoản bị KHOÁ mất quyền ngay, không đợi token hết hạn', () async {
      final t = tok(a, 'a@x.vn');
      db.setUserDisabled(a, true);
      expect((await goi('GET', '/videos/mine/status', token: t)).statusCode,
          401);
    });
  });

  group('SEC · SSRF', () {
    // Cơ chế THẬT: host đích được viết cứng (youtube.com / googleapis.com) và
    // chỉ 11 ký tự ID được lấy từ đầu vào — nên không có đường nào để người
    // dùng chỉ định host. Test này canh rằng tính chất ấy không bị đánh mất
    // khi ai đó "mở rộng" bộ nhận link sau này.
    test('nhập video chỉ nhận ID YouTube, không nhận host tuỳ ý', () async {
      final t = tok(a, 'a@x.vn');
      for (final xau in [
        'http://169.254.169.254/latest/meta-data/',
        'http://localhost:8080/admin',
        'file:///etc/passwd',
        'https://evil.example.com/watch?v=aaaaaaaaaaa',
      ]) {
        final r = await goi('POST', '/videos',
            token: t, than: {'youtube': xau, 'title': 'x'});
        expect(r.statusCode, isNot(200),
            reason: 'phải từ chối: $xau');
      }
    });
  });
}
