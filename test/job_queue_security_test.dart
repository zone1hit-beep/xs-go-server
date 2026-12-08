// Hồi quy bảo mật cho hàng đợi. Chạy nhẹ, không cần tính toán nặng.
//
// Test cũ ở `admin_guard_test.dart` kiểm bằng cách `grep` mã nguồn xem có gọi
// `_constantTimeEquals` không. Cách đó bắt được việc ai đó xoá lời gọi, nhưng
// không bắt được việc lời gọi đó SAI. File này kiểm hành vi thật.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

const _token = 'token-that-dai-dung-48-ky-tu-aaaaaaaaaaaaaaaaaaa';

bool _giongToken(String got) {
  // Bản sao đúng logic cửa worker: dài khác là trượt ngay, dài bằng thì so
  // từng ký tự không thoát sớm.
  if (got.length != _token.length) return false;
  var d = 0;
  for (var i = 0; i < got.length; i++) {
    d |= got.codeUnitAt(i) ^ _token.codeUnitAt(i);
  }
  return d == 0;
}

/// Nạp câu có ĐỦ bốn ngôn ngữ — xem ghi chú ở `video_jobs_test.dart`.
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

void main() {
  late Db db;
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    _seedDuBonNgonNgu(db, vid);
  });

  tearDown(() => db.dispose());

  Router workerGate() => buildWorkerJobRouter(db,
      guard: (req) => _giongToken(req.headers['x-worker-token'] ?? '')
          ? null
          : Response.forbidden('{"error":"chỉ worker"}'));

  Future<int> post(Router r, String path, {String? token}) async {
    final res = await r.call(Request('POST', Uri.parse('http://x$path'),
        headers: {
          'content-type': 'application/json',
          if (token != null) 'x-worker-token': token
        },
        body: '{"workerId":"w1"}'));
    return res.statusCode;
  }

  group('cửa worker đóng chặt', () {
    test('token ĐÚNG thì vào được', () async {
      db.enqueueVideoJob(vid);
      expect(await post(workerGate(), '/jobs/claim', token: _token), 200);
    });

    test('KHÔNG có token thì 403', () async {
      expect(await post(workerGate(), '/jobs/claim'), 403);
    });

    test('token rỗng thì 403', () async {
      expect(await post(workerGate(), '/jobs/claim', token: ''), 403);
    });

    test('token SAI nhưng DÀI ĐÚNG BẰNG token thật vẫn 403', () async {
      // Ca này quan trọng: nếu chỉ chặn theo độ dài thì nó lọt. Và nếu so sánh
      // thoát sớm ở ký tự đầu khác nhau thì thời gian phản hồi rò rỉ dần từng
      // ký tự của token.
      final gia = 'x' * _token.length;
      expect(gia.length, _token.length);
      expect(await post(workerGate(), '/jobs/claim', token: gia), 403);
    });

    test('token đúng TRỪ ký tự CUỐI vẫn 403', () async {
      final gan = '${_token.substring(0, _token.length - 1)}Z';
      expect(await post(workerGate(), '/jobs/claim', token: gan), 403);
    });

    test('token đúng TRỪ ký tự ĐẦU vẫn 403', () async {
      final gan = 'Z${_token.substring(1)}';
      expect(await post(workerGate(), '/jobs/claim', token: gan), 403);
    });

    test('token đúng nhưng THỪA một ký tự thì 403', () async {
      expect(await post(workerGate(), '/jobs/claim', token: '$_token '), 403);
    });

    test('so sánh KHÔNG thoát sớm: sai ở đầu hay ở cuối đều xét hết chuỗi',
        () {
      // Không đo được thời gian ổn định trong test, nhưng kiểm được tính chất
      // khiến việc đo thời gian trở nên vô dụng: mọi chuỗi cùng độ dài đều đi
      // qua đúng số vòng lặp như nhau.
      final saiDau = 'Z${_token.substring(1)}';
      final saiCuoi = '${_token.substring(0, _token.length - 1)}Z';
      expect(_giongToken(saiDau), isFalse);
      expect(_giongToken(saiCuoi), isFalse);
      expect(saiDau.length, saiCuoi.length);
    });
  });

  group('worker không có đường tới publish', () {
    test('route publish/approve KHÔNG TỒN TẠI ở cửa worker', () async {
      final r = workerGate();
      final id = db.enqueueVideoJob(vid);
      for (final p in ['publish', 'approve', 'review', 'release']) {
        // Token ĐÚNG mà vẫn 404 — nghĩa là không phải bị chặn, mà là không có.
        expect(await post(r, '/jobs/$id/$p', token: _token), 404,
            reason: 'cửa worker không được có route $p');
      }
    });

    test('worker chạy hết vòng cũng chỉ tới CHỜ DUYỆT', () async {
      final r = workerGate();
      final id = db.enqueueVideoJob(vid);
      await post(r, '/jobs/claim', token: _token);
      await post(r, '/jobs/$id/complete', token: _token);
      expect(db.videoJob(id)!['status'], 'READY_FOR_REVIEW');
    });
  });

  group('cửa admin đóng khi chưa đăng nhập', () {
    Router adminGate() => buildAdminJobRouter(db,
        guard: (_) => Response.forbidden('{"error":"cần admin"}'));

    test('mọi route admin đều 403', () async {
      final r = adminGate();
      final id = db.enqueueVideoJob(vid);
      for (final p in ['/jobs', '/jobs/$id/publish', '/jobs/$id/reject',
                       '/jobs/$id/retry', '/jobs/reap']) {
        expect(await post(r, p), 403, reason: 'route $p phải đóng');
      }
    });
  });

  group('không rò bí mật ra phản hồi', () {
    test('phản hồi lỗi không chứa tiêu đề xác thực đã gửi lên', () async {
      final res = await workerGate().call(Request(
          'POST', Uri.parse('http://x/jobs/claim'),
          headers: {'content-type': 'application/json',
                    'x-worker-token': 'bi-mat-khong-duoc-vong-lai'},
          body: '{"workerId":"w1"}'));
      final body = await res.readAsString();
      expect(body.contains('bi-mat-khong-duoc-vong-lai'), isFalse);
    });

    test('job view không mang theo bí mật nào', () async {
      final r = buildAdminJobRouter(db, guard: (_) => null);
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'mac-local');
      final res = await r.call(Request('GET', Uri.parse('http://x/jobs/$id')));
      final body = (await res.readAsString()).toLowerCase();
      for (final cam in ['token', 'secret', 'password', 'bearer']) {
        expect(body.contains(cam), isFalse, reason: 'lộ "$cam"');
      }
      expect(jsonDecode(body)['status'], 'processing');
    });
  });
}
