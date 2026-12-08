// Yêu thích + tên hiển thị qua HTTP thật.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

const _pw = 'placeholder-test-pw-1';

void main() {
  late Db db;
  late Handler api;
  late int uidA, uidB, vid;
  late String tokA, tokB;

  Future<(int, Map<String, dynamic>)> call(String m, String p,
      {String? token, Map<String, dynamic>? body}) async {
    final r = await api(Request(m, Uri.parse('http://x$p'),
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
    uidA = db.createUser('a@x.vn', hashPassword(_pw), 'vi', 'N5');
    uidB = db.createUser('b@x.vn', hashPassword(_pw), 'vi', 'N5');
    tokA = signJwt({'sub': uidA, 'email': 'a@x.vn', 'ver': 0});
    tokB = signJwt({'sub': uidB, 'email': 'b@x.vn', 'ver': 0});
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  group('tim', () {
    test('chưa đăng nhập thì KHÔNG đọc/ghi được', () async {
      expect((await call('GET', '/me/favorites')).$1, 401);
      expect((await call('POST', '/me/favorites/$vid', body: {})).$1, 401);
    });

    test('bật rồi tắt', () async {
      var (st, b) = await call('POST', '/me/favorites/$vid',
          token: tokA, body: {'favorite': true});
      expect(st, 200);
      expect(b['favorite'], isTrue);
      (st, b) = await call('POST', '/me/favorites/$vid',
          token: tokA, body: {'favorite': false});
      expect(b['favorite'], isFalse);
    });

    test('bấm nhanh hai lần vẫn ra một kết quả', () async {
      await call('POST', '/me/favorites/$vid', token: tokA, body: {'favorite': true});
      await call('POST', '/me/favorites/$vid', token: tokA, body: {'favorite': true});
      final (_, b) = await call('GET', '/me/favorites', token: tokA);
      expect((b['videoIds'] as List), hasLength(1));
    });

    test('A thích KHÔNG hiện trong danh sách của B', () async {
      await call('POST', '/me/favorites/$vid', token: tokA, body: {'favorite': true});
      final (_, b) = await call('GET', '/me/favorites', token: tokB);
      expect(b['videoIds'], isEmpty);
    });

    test('KHÔNG thích được video riêng của người khác', () async {
      final riengB = db.createVideo(
          title: 'riêng B', channel: 'c', level: 'N5', youtubeId: 'yB',
          ownerUserId: uidB, official: false);
      final (st, _) = await call('POST', '/me/favorites/$riengB',
          token: tokA, body: {'favorite': true});
      expect(st, 404, reason: 'không được lộ cả sự tồn tại của video riêng');
    });

    test('video không tồn tại → 404', () async {
      expect((await call('POST', '/me/favorites/999999',
              token: tokA, body: {'favorite': true}))
          .$1, 404);
    });
  });

  group('tên hiển thị', () {
    test('mới đăng nhập thì displayName null', () async {
      expect(db.displayName(uidA), isNull);
    });

    test('đặt được tên của CHÍNH MÌNH', () async {
      final (st, b) = await call('POST', '/me/display-name',
          token: tokA, body: {'displayName': 'Hồng'});
      expect(st, 200);
      expect(b['displayName'], 'Hồng');
    });

    test('KHÔNG có đường sửa tên người khác', () async {
      // Route không nhận userId — muốn sửa hộ cũng không có tham số để truyền.
      await call('POST', '/me/display-name', token: tokA, body: {'displayName': 'A'});
      await call('POST', '/me/display-name', token: tokB, body: {'displayName': 'B'});
      expect(db.displayName(uidA), 'A');
      expect(db.displayName(uidB), 'B');
    });

    test('tên quá dài → 400', () async {
      expect((await call('POST', '/me/display-name',
              token: tokA, body: {'displayName': 'x' * 200}))
          .$1, 400);
    });

    test('rỗng thì xoá tên, không thành tên rỗng', () async {
      await call('POST', '/me/display-name', token: tokA, body: {'displayName': 'Hồng'});
      final (_, b) = await call('POST', '/me/display-name',
          token: tokA, body: {'displayName': '  '});
      expect(b['displayName'], isNull);
    });

    test('chưa đăng nhập → 401', () async {
      expect((await call('POST', '/me/display-name', body: {'displayName': 'X'})).$1,
          401);
    });
  });
}
