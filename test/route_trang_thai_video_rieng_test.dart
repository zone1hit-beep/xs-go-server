// GET /videos/mine/status — chỉ chủ video đọc được, và phải đăng nhập.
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
  late int a, b, va;

  Future<Response> goi(String? token) => Future.sync(() => api(Request(
      'GET', Uri.parse('http://x/videos/mine/status'),
      headers: {if (token != null) 'authorization': 'Bearer $token'})));

  String tok(int uid, String mail) =>
      signJwt({'sub': uid, 'email': mail, 'ver': db.bumpTokenVersion(uid)});

  setUp(() {
    db = Db.open(':memory:');
    a = db.createUser('a@x.vn', hashPassword('placeholder-pw-a'), 'vi', 'N5');
    b = db.createUser('b@x.vn', hashPassword('placeholder-pw-b'), 'vi', 'N5');
    api = buildRouter(db, Ai(), Asr()).call;
    va = db.createVideo(
        title: 'video nhà A', channel: 'c', level: 'N5', youtubeId: 'yt-a',
        official: false, ownerUserId: a, requestedLocale: 'vi');
  });
  tearDown(() => db.dispose());

  Future<List> ds(Response r) async =>
      ((jsonDecode(await r.readAsString()) as Map)['videos'] as List);

  test('chưa đăng nhập → 401', () async {
    expect((await goi(null)).statusCode, 401);
  });

  test('chủ video thấy video mình, kèm nhóm trạng thái', () async {
    final r = await goi(tok(a, 'a@x.vn'));
    expect(r.statusCode, 200);
    final l = await ds(r);
    expect(l, hasLength(1));
    expect(l.first['id'], va);
    expect(l.first['nhom'], isNotNull, reason: 'phải nói đang ở bước nào');
  });

  test('người khác KHÔNG thấy video của A', () async {
    expect(await ds(await goi(tok(b, 'b@x.vn'))), isEmpty);
  });

  test('không rò dữ liệu chủ sở hữu ra ngoài', () async {
    final l = await ds(await goi(tok(a, 'a@x.vn')));
    expect(l.first.containsKey('ownerId'), isFalse);
    expect(l.first.containsKey('owner_user_id'), isFalse);
  });
}
