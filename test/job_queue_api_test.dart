// API hàng đợi: cửa WORKER và cửa ADMIN tách bạch.
//
// Luật cứng của sếp: **worker KHÔNG có quyền publish**. Việc của worker dừng ở
// READY_FOR_REVIEW; đưa video ra cho học viên là quyết định của admin.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

/// Nạp câu có ĐỦ bốn ngôn ngữ.
///
/// Từ 26/8/2026 `completeVideoJob` đếm lại dữ liệu đã lưu và từ chối cho job
/// lên CHỜ DUYỆT nếu thiếu vi/my/ne/id. Các test dưới đây không nói về ngôn
/// ngữ — chúng nói về thuê, nhịp tim, gọi trùng — nên phải dựng dữ liệu ĐẠT
/// cổng, chứ không phải nới cổng ra cho vừa test.
void _seedDuBonNgonNgu(Db db, int videoId, {int n = 3}) {
  db.replaceVideoSentences(videoId, [
    for (var i = 0; i < n; i++)
      {
        'ord': i,
        'startMs': i * 1000,
        'endMs': i * 1000 + 900,
        'textJp': '文$i。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': {'vi': 'vi$i', 'my': 'my$i', 'ne': 'ne$i', 'id': 'id$i'},
      }
  ]);
}

/// Video CÒN VIỆC — thiếu một tiếng chính, nên cửa xếp hàng phải nhận.
///
/// Từ 27/9/2026 cửa `/jobs` bỏ qua video đã đủ BỐN tiếng. Trước đó nó vẫn nhận
/// video như thế, vì "còn thiếu" khi ấy tính cả si/bn/fil — và đó chính là chỗ
/// 47 video đã xong cả bốn tiếng chính vẫn bị xếp việc mãi không dứt.
///
/// Các test dùng hàm này nói về CỬA XẾP HÀNG, không nói về chính sách ngôn
/// ngữ, nên phải dựng video còn việc THẬT thay vì nới cổng cho vừa test.
int _videoConViec(Db db, String ytId) {
  final v = db.createVideo(
      title: 'còn việc', channel: 'c', level: 'N5', youtubeId: ytId,
      official: true);
  db.replaceVideoSentences(v, [
    {
      'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文0。',
      'tokens': const <Map<String, dynamic>>[],
      'words': const <Map<String, dynamic>>[],
      // `id` để TRỐNG — đây là phần việc còn lại.
      'translations': const {'vi': 'vi0', 'my': 'my0', 'ne': 'ne0'},
    }
  ]);
  return v;
}

void main() {
  late Db db;
  late int vid;
  late Handler worker;
  late Handler admin;
  var workerOk = true;
  var adminOk = true;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    workerOk = true;
    adminOk = true;
    worker = buildWorkerJobRouter(db,
        guard: (_) => workerOk ? null : Response.forbidden('không phải worker')).call;
    admin = buildAdminJobRouter(db,
        guard: (_) => adminOk ? null : Response.forbidden('không phải admin')).call;
    _seedDuBonNgonNgu(db, vid);
  });
  tearDown(() => db.dispose());

  Future<Response> call(Handler h, String method, String path,
          [Object? body]) =>
      Future.sync(() => h(Request(method, Uri.parse('http://x$path'),
          headers: body == null ? null : {'content-type': 'application/json'},
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> json_(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  group('cửa worker', () {
    test('không có token worker thì 403', () async {
      workerOk = false;
      expect((await call(worker, 'POST', '/jobs/claim',
              {'workerId': 'w1'})).statusCode, 403);
    });

    test('hàng đợi rỗng thì 204, không phải lỗi', () async {
      final r = await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'});
      expect(r.statusCode, 204);
    });

    test('nhận việc trả về job kèm hạn thuê', () async {
      db.enqueueVideoJob(vid);
      final r = await call(worker, 'POST', '/jobs/claim',
          {'workerId': 'mac-1', 'leaseSeconds': 300});
      expect(r.statusCode, 200);
      final j = await json_(r);
      expect(j['videoId'], vid);
      expect(j['status'], 'PROCESSING');
      expect(j['leaseExpiresAt'], isNotNull);
    });

    test('thiếu workerId thì 400', () async {
      expect((await call(worker, 'POST', '/jobs/claim', {})).statusCode, 400);
    });

    test('nhịp tim gia hạn được', () async {
      db.enqueueVideoJob(vid);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      final r = await call(worker, 'POST', '/jobs/${j['id']}/heartbeat',
          {'workerId': 'w1', 'stage': 'TRANSLATION'});
      expect(r.statusCode, 200);
      expect(db.videoJob(j['id'] as int)!['stage'], 'TRANSLATION');
    });

    test('worker KHÁC gia hạn hộ thì 409', () async {
      db.enqueueVideoJob(vid);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      expect(
          (await call(worker, 'POST', '/jobs/${j['id']}/heartbeat',
                  {'workerId': 'kẻ-lạ'}))
              .statusCode,
          409);
    });

    test('báo xong thì job tới READY_FOR_REVIEW, KHÔNG phải PUBLISHED', () async {
      db.enqueueVideoJob(vid);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      final r = await call(worker, 'POST', '/jobs/${j['id']}/complete',
          {'workerId': 'w1', 'qaSummary': {'needsReview': 0}});
      expect(r.statusCode, 200);
      expect(db.videoJob(j['id'] as int)!['status'], 'READY_FOR_REVIEW');
    });

    test('gọi complete HAI LẦN vẫn 200 (đẩy trùng không phải lỗi)', () async {
      db.enqueueVideoJob(vid);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      await call(worker, 'POST', '/jobs/${j['id']}/complete', {'workerId': 'w1'});
      expect(
          (await call(worker, 'POST', '/jobs/${j['id']}/complete',
                  {'workerId': 'w1'}))
              .statusCode,
          200);
    });

    test('worker TUYỆT ĐỐI không có route publish', () async {
      db.enqueueVideoJob(vid);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      for (final p in ['publish', 'approve']) {
        expect((await call(worker, 'POST', '/jobs/${j['id']}/$p',
                {'workerId': 'w1'})).statusCode, 404,
            reason: 'cửa worker không được có $p');
      }
    });

    test('báo lỗi tạm thời thì job về PENDING', () async {
      db.enqueueVideoJob(vid, maxAttempts: 3);
      final j = await json_(
          await call(worker, 'POST', '/jobs/claim', {'workerId': 'w1'}));
      await call(worker, 'POST', '/jobs/${j['id']}/fail',
          {'workerId': 'w1', 'errorCode': 'TRANSIENT', 'retryable': true});
      expect(db.videoJob(j['id'] as int)!['status'], 'PENDING');
    });
  });

  group('cửa admin', () {
    test('không phải admin thì 403', () async {
      adminOk = false;
      expect((await call(admin, 'POST', '/jobs', {'videoId': vid})).statusCode,
          403);
    });

    test('xếp hàng một video', () async {
      final r = await call(
          admin, 'POST', '/jobs', {'videoId': _videoConViec(db, 'yt-cv1')});
      expect(r.statusCode, 200);
      expect((await json_(r))['status'], 'PENDING');
    });

    test('video đã ĐỦ BỐN TIẾNG thì KHÔNG xếp nữa', () async {
      // `vid` đủ bốn tiếng từ `setUp`. Trước 27/9 nó vẫn bị xếp việc vì "còn
      // thiếu" tính cả si/bn/fil; nay hết việc thật thì cửa phải nói thế.
      final b = await json_(await call(admin, 'POST', '/jobs', {
        'videoIds': [vid]
      }));
      expect(b['queued'], 0);
      expect((b['skipped'] as List), hasLength(1));
    });

    test('xếp hàng NHIỀU video một lượt', () async {
      // Từ 30/8: phải nạp phụ đề THẬT. `createVideo` chỉ chèn câu giữ chỗ
      // 「字幕はまだありません」, và cửa xếp hàng bỏ qua video như vậy — xếp việc
      // cho nó thì worker nhận rồi trả về tay trắng, tiêu mất một lượt hạn
      // mức miễn phí.
      final r = await call(admin, 'POST', '/jobs', {
        'videoIds': [_videoConViec(db, 'yt-cv2'), _videoConViec(db, 'yt-cv3')]
      });
      expect(r.statusCode, 200);
      expect((await json_(r))['queued'], 2);
    });

    test('trong LÔ, video chưa có phụ đề bị bỏ qua chứ không xếp', () async {
      final trong = db.createVideo(
          title: 'trống', channel: 'c', level: 'N5', youtubeId: 'yt9',
          official: true);
      final r = await call(admin, 'POST', '/jobs', {
        'videoIds': [_videoConViec(db, 'yt-cv4'), trong]
      });
      final b = await json_(r);
      expect(b['queued'], 1);
      expect((b['skipped'] as List).first['reason'], 'NO_SUBTITLES');
    });

    test('video không tồn tại thì 404', () async {
      expect((await call(admin, 'POST', '/jobs', {'videoId': 99999})).statusCode,
          404);
    });

    test('xem danh sách và chi tiết', () async {
      db.enqueueVideoJob(vid);
      expect((await call(admin, 'GET', '/jobs')).statusCode, 200);
      final list = await json_(await call(admin, 'GET', '/jobs'));
      expect((list['jobs'] as List).length, 1);
      final id = (list['jobs'] as List).first['id'];
      expect((await call(admin, 'GET', '/jobs/$id')).statusCode, 200);
    });

    test('CHỈ admin mới publish được, và chỉ từ READY_FOR_REVIEW', () async {
      final id = db.enqueueVideoJob(vid);
      // chưa xong thì không publish được
      expect((await call(admin, 'POST', '/jobs/$id/publish', {})).statusCode, 409);
      final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.completeVideoJob(j['id'] as int, worker: 'w1');
      final r = await call(admin, 'POST', '/jobs/$id/publish', {});
      expect(r.statusCode, 200);
      expect(db.videoJob(id)!['status'], 'PUBLISHED');
    });

    test('từ chối thì job thành FAILED kèm lý do', () async {
      final id = db.enqueueVideoJob(vid);
      final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.completeVideoJob(j['id'] as int, worker: 'w1');
      await call(admin, 'POST', '/jobs/$id/reject', {'reason': 'phụ đề lệch'});
      final after = db.videoJob(id)!;
      expect(after['status'], 'FAILED');
      expect(after['last_error'], contains('lệch'));
    });

    test('retry đưa job hỏng về PENDING và ĐẶT LẠI số lần thử', () async {
      final id = db.enqueueVideoJob(vid, maxAttempts: 1);
      final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.failVideoJob(j['id'] as int, worker: 'w1',
          errorCode: 'X', retryable: false);
      expect((await call(admin, 'POST', '/jobs/$id/retry', {})).statusCode, 200);
      final after = db.videoJob(id)!;
      expect(after['status'], 'PENDING');
      expect(after['attempt'], 0);
    });

    test('dọn job kẹt', () async {
      db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: -1);
      final r = await call(admin, 'POST', '/jobs/reap', {});
      expect((await json_(r))['released'], 1);
    });
  });
}
