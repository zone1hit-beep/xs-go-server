// Hàng đợi đã được NỐI vào router thật chưa, và cửa worker có fail-closed không.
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
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> call(String method, String path,
          {String? token, Object? body}) =>
      Future.sync(() => api(Request(method, Uri.parse('http://x$path'),
          headers: {
            if (token != null) 'authorization': 'Bearer $token',
            if (body != null) 'content-type': 'application/json',
          },
          body: body == null ? null : jsonEncode(body))));

  test('cửa worker FAIL-CLOSED khi chưa đặt XSGO_WORKER_TOKEN', () async {
    // Không đặt secret ⇒ cửa worker coi như KHÔNG TỒN TẠI. Đây là nếp đã có
    // từ §32a, hàng đợi phải theo đúng nếp đó.
    final r = await call('POST', '/worker/jobs/claim',
        body: {'workerId': 'kẻ-lạ'});
    expect(r.statusCode, 403);
  });

  test('admin xếp hàng được qua router thật', () async {
    // Cần phụ đề THẬT: cửa xếp hàng bỏ qua video chỉ có câu giữ chỗ (xem
    // `admin_enqueue_translate_test.dart`).
    db.replaceVideoSentences(vid, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '今日は。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    final r = await call('POST', '/admin/jobs',
        token: adminJwt, body: {'videoId': vid});
    expect(r.statusCode, 200);
    final j = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect(j['status'], 'PENDING');
    expect(j['videoId'], vid);
  });

  test('không đăng nhập thì KHÔNG xếp hàng được', () async {
    expect((await call('POST', '/admin/jobs', body: {'videoId': vid})).statusCode,
        403);
  });

  test('admin xem được hàng đợi', () async {
    db.enqueueVideoJob(vid);
    final r = await call('GET', '/admin/jobs', token: adminJwt);
    expect(r.statusCode, 200);
    expect(
        ((jsonDecode(await r.readAsString()) as Map)['jobs'] as List).length, 1);
  });

  test('route CŨ vẫn chạy y như trước (không phá gì)', () async {
    expect((await call('GET', '/health')).statusCode, 200);
    expect((await call('GET', '/videos')).statusCode, 200);
    expect((await call('POST', '/admin/config')).statusCode, 403);
  });
}
