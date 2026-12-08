// Cửa "đảm bảo có việc" cho MỘT video — dùng khi cần chứng nhận một video cụ
// thể mà bộ xếp lịch gần-xong-trước chưa tới lượt.
//
// Áp ĐÚNG luật của cửa admin: cửa này không được lỏng tay hơn, nếu không nó
// thành đường vòng để đẩy video chưa đủ điều kiện vào hàng đợi.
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

  int video(String yt, {int cau = 0, List<String> dich = const []}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);
    if (cau > 0) {
      db.replaceVideoSentences(v, [
        for (var i = 0; i < cau; i++)
          {
            'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
            'textJp': '文$i。', 'tokens': const <Map<String, dynamic>>[],
            'words': const <Map<String, dynamic>>[],
            'translations': {for (final l in dich) l: '$l-x'},
          }
      ]);
    }
    return v;
  }

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> post(String path, Object body) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x$path'),
          headers: {
            'authorization': 'Bearer $adminJwt',
            'content-type': 'application/json'
          },
          body: jsonEncode(body))));

  test('video đủ điều kiện → tạo việc', () async {
    final v = video('yt1', cau: 3);
    final r = await post('/worker/jobs/ensure', {'videoId': v});
    expect(r.statusCode, 200);
    expect(db.videoJobDangSong(v), isNotNull);
  });

  test('gọi hai lần KHÔNG tạo việc thứ hai', () async {
    final v = video('yt2', cau: 3);
    await post('/worker/jobs/ensure', {'videoId': v});
    await post('/worker/jobs/ensure', {'videoId': v});
    expect(db.listVideoJobs().where((j) => j['video_id'] == v), hasLength(1));
  });

  test('video CHƯA có phụ đề thật → từ chối', () async {
    final v = video('yt3');
    final r = await post('/worker/jobs/ensure', {'videoId': v});
    expect(r.statusCode, 400);
    expect(db.videoJobDangSong(v), isNull);
  });

  test('video đã đủ 4 tiếng → từ chối, không đẻ việc rác', () async {
    final v = video('yt4', cau: 3, dich: ['vi', 'my', 'ne', 'id']);
    final r = await post('/worker/jobs/ensure', {'videoId': v});
    expect(r.statusCode, 400);
    expect(db.videoJobDangSong(v), isNull);
  });

  test('không có token thì không vào được', () async {
    final v = video('yt5', cau: 3);
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/worker/jobs/ensure'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'videoId': v}))));
    expect(r.statusCode, anyOf(401, 403));
    expect(db.videoJobDangSong(v), isNull);
  });

  test('KHÔNG publish gì cả', () async {
    final v = video('yt6', cau: 3);
    await post('/worker/jobs/ensure', {'videoId': v});
    expect(db.video(v)!['published_at'], isNull);
  });
}
