// Khu "Đang chiếu miễn phí ở Nhật" (anime_co_han) — 1.0.6.
//
// Kênh anime chính hãng Nhật chỉ chiếu miễn phí vài tuần rồi gỡ. Danh sách ở
// khu này phải có hạn, và quá hạn thì app không còn nhận nó nữa — người học
// bấm vào một bộ đã bị gỡ chỉ thấy màn đen.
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

  Future<List<Map>> congKhai() async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/playlists'))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return (b['playlists'] as List).cast<Map>();
  }

  Future<List<Map>> cuaAdmin() async {
    final r = await Future.sync(() => api(Request(
        'GET', Uri.parse('http://x/admin/playlists'),
        headers: {'authorization': 'Bearer $adminJwt'})));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return (b['playlists'] as List).cast<Map>();
  }

  int ngay(int n) =>
      DateTime.now().add(Duration(days: n)).millisecondsSinceEpoch;

  test('khu có hạn là khu hợp lệ', () {
    expect(kKhuDanhSach, contains('anime_co_han'));
  });

  test('tạo ở khu có hạn mà KHÔNG có ngày hết hạn bị từ chối', () async {
    final r = await luu({'title': 'Conan', 'section': 'anime_co_han'});
    expect(r.statusCode, 400);
  });

  test('còn hạn thì app nhận, kèm expiresAt', () async {
    final han = ngay(14);
    final r = await luu(
        {'title': 'Conan', 'section': 'anime_co_han', 'expiresAt': han});
    expect(r.statusCode, 200);
    final ds = await congKhai();
    expect(ds.single['section'], 'anime_co_han');
    expect(ds.single['expiresAt'], han);
  });

  test('quá hạn thì app KHÔNG nhận, admin vẫn thấy để sửa', () async {
    await luu(
        {'title': 'Hết rồi', 'section': 'anime_co_han', 'expiresAt': ngay(-1)});
    expect(await congKhai(), isEmpty);
    expect((await cuaAdmin()).single['title'], 'Hết rồi');
  });

  test('gia hạn một danh sách đã quá hạn làm nó hiện lại', () async {
    final r = await luu(
        {'title': 'TMS', 'section': 'anime_co_han', 'expiresAt': ngay(-1)});
    final id = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    expect(await congKhai(), isEmpty);
    final s = await luu({'id': id, 'title': 'TMS', 'expiresAt': ngay(7)});
    expect(s.statusCode, 200);
    expect((await congKhai()).single['id'], id);
  });

  test('gỡ hạn khi vẫn ở khu có hạn bị từ chối', () async {
    final r = await luu(
        {'title': 'TMS', 'section': 'anime_co_han', 'expiresAt': ngay(7)});
    final id = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    final s = await luu({'id': id, 'title': 'TMS', 'expiresAt': 0});
    expect(s.statusCode, 400);
  });

  test('chuyển sang khu anime thường thì gỡ hạn được', () async {
    final r = await luu(
        {'title': 'Bộ', 'section': 'anime_co_han', 'expiresAt': ngay(-3)});
    final id = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    final s = await luu(
        {'id': id, 'title': 'Bộ', 'section': 'anime', 'expiresAt': null});
    expect(s.statusCode, 200);
    final ds = await congKhai();
    expect(ds.single['section'], 'anime');
    expect(ds.single['expiresAt'], isNull);
  });

  test('danh sách cũ không hạn vẫn hiện như trước', () async {
    await luu({'title': 'Jewelpet', 'section': 'anime'});
    final ds = await congKhai();
    expect(ds.single['title'], 'Jewelpet');
    expect(ds.single['expiresAt'], isNull);
  });

  test('expiresAt sai kiểu bị từ chối', () async {
    final r = await luu(
        {'title': 'X', 'section': 'anime_co_han', 'expiresAt': 'mai'});
    expect(r.statusCode, 400);
  });

  test('officialVideoId tìm đúng video chính thức', () {
    expect(db.officialVideoId('abcdefghijk'), isNull);
    final id = db.createVideo(
        title: 't',
        channel: 'c',
        level: 'N5',
        youtubeId: 'abcdefghijk',
        ownerUserId: null,
        official: true);
    expect(db.officialVideoId('abcdefghijk'), id);
  });

  test('Thêm nhanh lần hai: tập đã có được gắn vào danh sách, không bị bỏ',
      () async {
    final vid = db.createVideo(
        title: 'tập 1',
        channel: 'Sanrio',
        level: 'N4',
        youtubeId: 'Ua0_6OYLYs0',
        ownerUserId: null,
        official: true);
    final r = await luu({'title': 'ジュエルペット', 'section': 'anime'});
    final pl = (jsonDecode(await r.readAsString()) as Map)['id'] as int;
    final b = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/admin/videos/bulk'),
        headers: {
          'authorization': 'Bearer $adminJwt',
          'content-type': 'application/json',
        },
        body: jsonEncode(
            {'text': 'Ua0_6OYLYs0', 'playlistId': pl, 'anime': true}))));
    expect(b.statusCode, 200);
    final kq = jsonDecode(await b.readAsString()) as Map;
    expect(kq['added'], isEmpty);
    expect((kq['skipped'] as List).single['reason'], contains('đã gắn'));
    final ds = await congKhai();
    expect((ds.single['videos'] as List).single['id'], vid);
  });
}
