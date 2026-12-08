// Cửa Admin sửa video — quyền và luật giữ-nguyên-trường.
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
  late int admin, thuong, v;

  Future<Response> sua(Map<String, Object?> than, {String? token}) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x/admin/videos/$v'),
          headers: {
            'content-type': 'application/json',
            if (token != null) 'authorization': 'Bearer $token',
          },
          body: jsonEncode(than))));

  String tok(int uid, String mail) =>
      signJwt({'sub': uid, 'email': mail, 'ver': db.bumpTokenVersion(uid)});

  setUp(() {
    db = Db.open(':memory:');
    admin = db.createUser('ad@x.vn', hashPassword('placeholder-ad-1'), 'vi', 'N5');
    thuong = db.createUser('u@x.vn', hashPassword('placeholder-u-1'), 'vi', 'N5');
    db.setRole(admin, 'admin');
    api = buildRouter(db, Ai(), Asr()).call;
    v = db.createVideo(
        title: 'gốc', channel: 'c', level: 'N5', youtubeId: 'yz',
        official: true);
  });
  tearDown(() => db.dispose());

  test('người thường KHÔNG sửa được', () async {
    expect((await sua({'title': 'hack'}, token: tok(thuong, 'u@x.vn')))
        .statusCode, 403);
    expect(db.video(v)!['title'], 'gốc');
  });

  test('không token KHÔNG sửa được', () async {
    expect((await sua({'title': 'hack'})).statusCode, anyOf(401, 403));
  });

  test('admin sửa được metadata mới', () async {
    final r = await sua({
      'description': 'mô tả',
      'category': 'hội thoại',
      'topic': 'chào hỏi',
      'tags': 'N5,cơ bản',
    }, token: tok(admin, 'ad@x.vn'));
    expect(r.statusCode, 200);
    final d = db.video(v)!;
    expect(d['description'], 'mô tả');
    expect(d['tags'], 'N5,cơ bản');
  });

  test('publish rồi gỡ publish', () async {
    final t = tok(admin, 'ad@x.vn');
    await sua({'published': true}, token: t);
    expect(db.video(v)!['published_at'], isNotNull);
    await sua({'published': false}, token: t);
    expect(db.video(v)!['published_at'], isNull);
  });

  test('gửi thiếu trường KHÔNG xoá trường đó', () async {
    final t = tok(admin, 'ad@x.vn');
    await sua({'description': 'giữ tôi'}, token: t);
    await sua({'title': 'đổi tiêu đề'}, token: t);
    expect(db.video(v)!['description'], 'giữ tôi');
  });
}
