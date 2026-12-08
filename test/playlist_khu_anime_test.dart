// Danh sách phát phải đặt được vào khu ANIME.
//
// Sếp báo 20/9 kèm ảnh màn "Tạo danh sách phát": ô "Hiện ở đâu trong app?" mới
// có hai lựa chọn — Danh sách phát và Khám phá. Một bộ anime hiện đang là 24
// video rời gắn cờ `is_anime`; sếp muốn nó thành MỘT danh sách gọn như mấy
// mục kia.
//
// Kèm theo: `section` trước đây KHÔNG được kiểm giá trị. Gõ sai một chữ là
// danh sách phát biến mất khỏi mọi khu — không khu nào nhận, mà cũng không
// báo lỗi. Lỗi im lặng kiểu đó đắt hơn một thông báo 400.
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
  late String adminJwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> luu(Map<String, dynamic> b) => Future.sync(() => api(Request(
      'POST', Uri.parse('http://x/admin/playlists'),
      headers: {
        'authorization': 'Bearer $adminJwt',
        'content-type': 'application/json',
      },
      body: jsonEncode(b))));

  Future<String?> khuCua(int id) async {
    final r = await Future.sync(() => api(Request(
        'GET', Uri.parse('http://x/admin/playlists'),
        headers: {'authorization': 'Bearer $adminJwt'})));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    for (final p in b['playlists'] as List) {
      if ((p as Map)['id'] == id) return p['section'] as String?;
    }
    return null;
  }

  test('tạo danh sách phát ở khu anime', () async {
    final r = await luu({'title': 'Shangri-La Frontier', 'section': 'anime'});
    expect(r.statusCode, 200);
    final id = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    expect(await khuCua(id), 'anime');
  });

  test('chuyển một danh sách phát cũ sang khu anime', () async {
    final r = await luu({'title': 'Bộ phim'});
    final id = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    expect(await khuCua(id), 'home');
    await luu({'id': id, 'title': 'Bộ phim', 'section': 'anime'});
    expect(await khuCua(id), 'anime');
  });

  test('khu lạ bị TỪ CHỐI chứ không im lặng nuốt', () async {
    final r = await luu({'title': 'Sai khu', 'section': 'aminе'});
    expect(r.statusCode, 400,
        reason: 'gõ sai khu thì danh sách biến mất khỏi mọi mục mà không báo');
  });

  test('ba khu hợp lệ đều nhận', () async {
    for (final khu in ['home', 'explore', 'anime']) {
      final r = await luu({'title': 'DS $khu', 'section': khu});
      expect(r.statusCode, 200, reason: '$khu phải hợp lệ');
    }
  });
}
