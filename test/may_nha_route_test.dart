// Cửa cho worker MÁY NHÀ: nhận việc, nhịp tim, trạng thái.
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
  late String jwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    jwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> post(String p, Map<String, dynamic> b, {bool auth = true}) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x$p'),
          headers: {
            if (auth) 'authorization': 'Bearer $jwt',
            'content-type': 'application/json',
          },
          body: jsonEncode(b))));
  Future<Response> get(String p) => Future.sync(() => api(Request(
      'GET', Uri.parse('http://x$p'),
      headers: {'authorization': 'Bearer $jwt'})));
  Future<Map<String, dynamic>> than(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  int v(String yt) => db.createVideo(
      title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);

  test('hàng chờ rỗng ⇒ 204, KHÔNG phải lỗi', () async {
    final r = await post('/worker/source/claim', {'workerId': 'mac-1'});
    expect(r.statusCode, 204, reason: 'rỗng là bình thường — worker ngủ rồi hỏi lại');
  });

  test('nhận việc rồi thì máy khác không nhận được nữa', () async {
    final a = v('a');
    final r = await post('/worker/source/claim', {'workerId': 'mac-1'});
    expect(r.statusCode, 200);
    expect((await than(r))['videoId'], a);
    expect((await post('/worker/source/claim', {'workerId': 'mac-2'})).statusCode,
        204);
  });

  test('nhịp tim: chỉ chủ thuê, người lạ bị 409', () async {
    final a = v('a');
    await post('/worker/source/claim', {'workerId': 'mac-1'});
    expect((await post('/worker/source/$a/heartbeat', {'workerId': 'mac-1'}))
        .statusCode, 200);
    expect((await post('/worker/source/$a/heartbeat', {'workerId': 'ke-la'}))
        .statusCode, 409);
  });

  test('trả việc thì máy khác nhận lại được', () async {
    final a = v('a');
    await post('/worker/source/claim', {'workerId': 'mac-1'});
    await post('/worker/source/$a/release', {'workerId': 'mac-1'});
    expect((await post('/worker/source/claim', {'workerId': 'mac-2'})).statusCode,
        200);
  });

  test('loai lạ bị từ chối', () async {
    v('a');
    expect((await post('/worker/source/claim',
            {'workerId': 'm', 'loai': 'GI_DO'})).statusCode, 400);
  });

  test('cửa nhận việc KHÔNG mở cho người lạ', () async {
    v('a');
    final r = await post('/worker/source/claim', {'workerId': 'm'}, auth: false);
    expect(r.statusCode, anyOf(401, 403));
  });

  test('trạng thái máy nhà: ONLINE suy từ ĐỒNG HỒ, không tin chữ đã ghi',
      () async {
    await post('/worker/home/heartbeat',
        {'workerId': 'mac-1', 'trangThai': 'BUSY', 'ghiChu': 'đang bóc tiếng'});
    final b = await than(await get('/admin/home-worker'));
    expect((b['may'] as List).first['trangThai'], 'BUSY');

    // Nhịp cũ 10 phút trước: worker chết đột ngột không kịp ghi OFFLINE.
    db.ghiNhipMayNha('mac-cu', 'BUSY');
    db.epNhipMayNhaCu('mac-cu', 600);
    final b2 = await than(await get('/admin/home-worker'));
    final cu = (b2['may'] as List)
        .firstWhere((m) => (m as Map)['workerId'] == 'mac-cu') as Map;
    expect(cu['trangThai'], 'OFFLINE',
        reason: 'một chữ "BUSY" cũ nguy hiểm hơn không có thông tin');
  });

  test('đếm đúng hai hàng chờ tách nhau', () async {
    v('caption-1');
    v('caption-2');
    final asr = v('asr-1');
    db.datCanAsr(asr, 'không có track ja; language=ja');
    final b = await than(await get('/admin/home-worker'));
    expect((b['hangCho'] as Map)['caption'], 2);
    expect((b['hangCho'] as Map)['asr'], 1);
  });
}
