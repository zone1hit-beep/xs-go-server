// Cửa nhận bản dịch do worker ngoài sinh ra (Phương án A+, §3–§9).
//
// Vì sao phải có file test riêng và dài thế này: đây là con đường ĐẦU TIÊN cho
// phép dữ liệu từ bên ngoài ghi thẳng vào nội dung bài học. Trước đây bản dịch
// chỉ do chính máy chủ gọi AI sinh ra, nên "tin tưởng đầu vào" không tốn gì.
// Bây giờ thì máy chủ KHÔNG được tin worker: mỗi thứ worker khai — job nào,
// video nào, câu nào, dịch từ bản nguồn nào — đều phải đối chiếu lại với DB.
//
// Luật của sếp mà các test dưới đây canh:
//   • worker KHÔNG publish được (§10) — kết quả dừng ở chỗ chờ admin duyệt
//   • kết quả dịch của một bản nguồn CŨ phải bị từ chối (§4), không ghi đè
//   • nộp lại đúng lượt cũ là PASS, không ghi nhân đôi (§5)
//   • không đè bản dịch đã có (§6)
//   • trần 20 câu nguồn mỗi lượt (§8)
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

const _kLocales = ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil'];

/// Nạp câu nguồn CHƯA có bản dịch — đúng trạng thái worker gặp ngoài đời.
void _seedNguon(Db db, int videoId, {int n = 3}) {
  db.replaceVideoSentences(videoId, [
    for (var i = 0; i < n; i++)
      {
        'ord': i,
        'startMs': i * 1000,
        'endMs': i * 1000 + 900,
        'textJp': '文$i。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
  ]);
}

void main() {
  late Db db;
  late int vid;
  late int jobId;
  late Handler worker;
  var workerOk = true;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    _seedNguon(db, vid);
    jobId = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    workerOk = true;
    worker = buildWorkerJobRouter(db,
        guard: (_) => workerOk ? null : Response.forbidden('không phải worker'),
        translationIntakeEnabled: () => true).call;
  });
  tearDown(() => db.dispose());

  Future<Response> call(String method, String path, [Object? body]) =>
      Future.sync(() => worker(Request(method, Uri.parse('http://x$path'),
          headers: body == null ? null : {'content-type': 'application/json'},
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> json_(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  /// Payload hợp lệ, đầy đủ — các test hỏng sẽ bẻ đúng MỘT chi tiết từ đây.
  Map<String, dynamic> goi({
    int? job,
    int? video,
    String? rev,
    String? workerId,
    String? opId,
    List<Map<String, dynamic>>? items,
  }) {
    final cau = db.sentences(vid);
    return {
      'workerId': workerId ?? 'w1',
      'videoId': video ?? vid,
      'sourceRevision': rev ?? db.sourceRevision(vid),
      'provider': 'groq',
      'model': 'llama-3.3-70b',
      'validatorVersion': 'v1',
      'batchPolicyVersion': '20x7',
      'opId': opId ?? 'op-1',
      'translations': items ??
          [
            for (final c in cau)
              {
                'stableId': Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String),
                for (final l in _kLocales) l: '$l:${c['ord']}',
              }
          ],
    };
  }

  String duong([int? j]) => '/video-jobs/${j ?? jobId}/translations';

  group('cổng quyền', () {
    test('không có token worker thì 403, không ghi gì', () async {
      workerOk = false;
      expect((await call('POST', duong(), goi())).statusCode, 403);
      expect(db.sentences(vid).first['translations_json'], '{}');
    });

    test('cửa worker KHÔNG có route publish', () async {
      for (final p in ['/jobs/$jobId/publish', '/video-jobs/$jobId/publish']) {
        expect((await call('POST', p, {'workerId': 'w1'})).statusCode, 404,
            reason: 'worker không được có đường nào tới publish: $p');
      }
    });

    test('tắt cờ tính năng thì cửa đóng', () async {
      final tat = buildWorkerJobRouter(db,
          guard: (_) => null, translationIntakeEnabled: () => false).call;
      final r = await tat(Request('POST', Uri.parse('http://x${duong()}'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode(goi())));
      expect(r.statusCode, 404);
      expect(db.sentences(vid).first['translations_json'], '{}');
    });
  });

  group('máy chủ không tin worker', () {
    test('job không tồn tại thì 404', () async {
      expect((await call('POST', duong(999999), goi(job: 999999))).statusCode, 404);
    });

    test('job đã xong rồi thì không nhận thêm (409)', () async {
      db.failVideoJob(jobId, worker: 'w1', errorCode: 'THU', retryable: false);
      expect((await call('POST', duong(), goi())).statusCode, 409);
    });

    test('worker khác đang giữ job thì 409', () async {
      expect((await call('POST', duong(), goi(workerId: 'w2'))).statusCode, 409);
    });

    test('hết hạn thuê thì 409 — worker này không còn quyền ghi', () async {
      db.failVideoJob(jobId, worker: 'w1', errorCode: 'NHA', retryable: true);
      expect((await call('POST', duong(), goi())).statusCode, 409);
    });

    test('videoId khai sai so với job thì 400', () async {
      final v2 = db.createVideo(
          title: 'x', channel: 'c', level: 'N5', youtubeId: 'yt2', official: true);
      expect((await call('POST', duong(), goi(video: v2))).statusCode, 400);
      expect(db.sentences(vid).first['translations_json'], '{}');
    });

    test('bản nguồn đã đổi thì TỪ CHỐI kết quả cũ (409)', () async {
      final cu = goi(); // dịch theo nguồn hiện tại
      db.replaceVideoSentences(vid, [
        {
          'ord': 0,
          'startMs': 0,
          'endMs': 900,
          'textJp': 'CÂU HOÀN TOÀN KHÁC。',
          'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
      ]);
      final r = await call('POST', duong(), cu);
      expect(r.statusCode, 409);
      expect((await json_(r))['code'], 'STALE_SOURCE');
      expect(db.sentences(vid).first['translations_json'], '{}',
          reason: 'dịch của văn bản cũ không được dính vào văn bản mới');
    });

    test('stableId không có trong video thì 400', () async {
      expect(
          (await call('POST', duong(), goi(items: [
            {'stableId': 'v1-s0-deadbeef00', for (final l in _kLocales) l: 'x'}
          ]))).statusCode,
          400);
    });

    test('stableId trùng nhau trong cùng lượt nộp thì 400', () async {
      final c = db.sentences(vid).first;
      final sid = Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String);
      expect(
          (await call('POST', duong(), goi(items: [
            {'stableId': sid, for (final l in _kLocales) l: 'a'},
            {'stableId': sid, for (final l in _kLocales) l: 'b'},
          ]))).statusCode,
          400);
    });

    test('ngôn ngữ ngoài danh sách cho phép thì 400', () async {
      final c = db.sentences(vid).first;
      final sid = Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String);
      expect(
          (await call('POST', duong(), goi(items: [
            {'stableId': sid, 'vi': 'ổn', 'zz': 'lạ'}
          ]))).statusCode,
          400);
    });

    test('bản dịch rỗng hoặc chỉ có khoảng trắng thì 400', () async {
      final c = db.sentences(vid).first;
      final sid = Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String);
      expect(
          (await call('POST', duong(), goi(items: [
            {'stableId': sid, 'vi': '   '}
          ]))).statusCode,
          400);
    });

    test('quá 20 câu nguồn một lượt thì từ chối (§8)', () async {
      _seedNguon(db, vid, n: 21);
      final cau = db.sentences(vid);
      final r = await call('POST', duong(), goi(items: [
        for (final c in cau)
          {
            'stableId': Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String),
            'vi': 'x',
          }
      ]));
      expect(r.statusCode, 400);
      expect((await json_(r))['code'], 'TOO_MANY_SENTENCES');
    });
  });

  group('đọc câu nguồn', () {
    test('trả stableId + vân tay nguồn khớp thứ mà cửa nộp đòi', () async {
      final r = await call('GET', '/video-jobs/$jobId/source?workerId=w1');
      expect(r.statusCode, 200);
      final b = await json_(r);
      expect(b['sourceRevision'], db.sourceRevision(vid));
      expect(b['videoId'], vid);
      final ds = (b['sentences'] as List).cast<Map<String, dynamic>>();
      expect(ds.length, 3);
      // Nộp thẳng thứ vừa đọc được: nếu hai đầu lệch nhau thì test này đỏ.
      final nop = await call('POST', duong(), {
        'workerId': 'w1',
        'videoId': vid,
        'sourceRevision': b['sourceRevision'],
        'batchPolicyVersion': '20x7',
        'opId': 'tu-doc',
        'translations': [
          for (final d in ds)
            {'stableId': d['stableId'], for (final l in _kLocales) l: '$l-x'}
        ],
      });
      expect(nop.statusCode, 200);
    });

    test('chỉ trả câu CÒN THIẾU bản dịch', () async {
      final cau = db.sentences(vid);
      for (final l in _kLocales) {
        db.cacheTranslation(cau.first['id'] as int, l, mauDich(l));
      }
      final b = await json_(await call('GET', '/video-jobs/$jobId/source?workerId=w1'));
      final ds = (b['sentences'] as List).cast<Map<String, dynamic>>();
      expect(ds.length, 2, reason: 'câu đã đủ 7 tiếng thì đừng bắt worker dịch lại');
    });

    test('trả tối đa 20 câu một lượt (§8)', () async {
      _seedNguon(db, vid, n: 25);
      final b = await json_(await call('GET', '/video-jobs/$jobId/source?workerId=w1'));
      expect((b['sentences'] as List).length, 20);
    });

    test('worker khác thì không đọc được', () async {
      expect((await call('GET', '/video-jobs/$jobId/source?workerId=w2')).statusCode, 409);
    });

    test('không có token worker thì 403', () async {
      workerOk = false;
      expect((await call('GET', '/video-jobs/$jobId/source?workerId=w1')).statusCode, 403);
    });
  });

  group('ghi dữ liệu', () {
    test('nộp hợp lệ thì ghi đủ 7 ngôn ngữ', () async {
      final r = await call('POST', duong(), goi());
      expect(r.statusCode, 200);
      final m = jsonDecode(db.sentences(vid).first['translations_json'] as String)
          as Map<String, dynamic>;
      expect(m.keys.toSet(), _kLocales.toSet());
      expect(m['fil'], 'fil:0');
    });

    test('nộp lại đúng lượt cũ là PASS và KHÔNG ghi thêm lần nữa', () async {
      final p = goi();
      final r1 = await call('POST', duong(), p);
      expect(r1.statusCode, 200);
      final lan1 = (await json_(r1))['written'];
      final r2 = await call('POST', duong(), p);
      expect(r2.statusCode, 200);
      final b2 = await json_(r2);
      expect(b2['duplicate'], true);
      expect(b2['written'], lan1);
    });

    test('KHÔNG đè bản dịch đã có', () async {
      final c = db.sentences(vid).first;
      db.cacheTranslation(c['id'] as int, 'vi', 'BẢN ĐÃ DUYỆT');
      await call('POST', duong(), goi(opId: 'op-2'));
      final m = jsonDecode(db.sentences(vid).first['translations_json'] as String)
          as Map<String, dynamic>;
      expect(m['vi'], 'BẢN ĐÃ DUYỆT', reason: 'công soát của người không được mất');
      expect(m['my'], 'my:0', reason: 'ô còn trống thì vẫn phải điền');
    });

    test('lượt nộp hỏng giữa chừng thì không ghi nửa vời', () async {
      final cau = db.sentences(vid);
      final r = await call('POST', duong(), goi(items: [
        {
          'stableId': Db.stableIdCua(vid, cau[0]['ord'] as int, cau[0]['text_jp'] as String),
          'vi': 'ổn'
        },
        {'stableId': 'v1-s9-khongco00', 'vi': 'hỏng'},
      ]));
      expect(r.statusCode, 400);
      expect(db.sentences(vid).first['translations_json'], '{}',
          reason: 'một món hỏng thì cả lượt không vào');
    });

    test('chép nguyên câu Nhật thì từ chối (§7 lưới cuối)', () async {
      final c = db.sentences(vid).first;
      final sid = Db.stableIdCua(vid, c['ord'] as int, c['text_jp'] as String);
      final r = await call('POST', duong(), goi(items: [
        {'stableId': sid, 'vi': c['text_jp'] as String}
      ]));
      expect(r.statusCode, 400);
      expect((await json_(r))['code'], 'COPIED_SOURCE');
    });

    test('nhận bản dịch KHÔNG tự đẩy job sang chờ duyệt', () async {
      await call('POST', duong(), goi());
      expect(db.videoJob(jobId)!['status'], 'PROCESSING',
          reason: 'đưa lên chờ duyệt là việc của /jobs/<id>/complete, không phải cửa này');
    });
  });

  group('quan trắc (§17)', () {
    late List<Map<String, dynamic>> vet;
    Handler coVet() {
      vet = [];
      return buildWorkerJobRouter(db,
          guard: (_) => null,
          translationIntakeEnabled: () => true,
          audit: vet.add).call;
    }

    test('mỗi lượt nộp để lại một dấu vết đủ để truy nguồn gốc', () async {
      final h = coVet();
      await h(Request('POST', Uri.parse('http://x${duong()}'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode(goi())));
      expect(vet, hasLength(1));
      final e = vet.single;
      expect(e['hanh_dong'], 'worker_translations');
      expect(e['jobId'], jobId);
      expect(e['videoId'], vid);
      expect(e['provider'], 'groq');
      expect(e['model'], 'llama-3.3-70b');
      expect(e['validatorVersion'], 'v1');
      expect(e['sourceRevision'], db.sourceRevision(vid));
      expect(e['written'], 21, reason: '3 câu × 7 tiếng');
    });

    test('dấu vết KHÔNG chứa nội dung bản dịch hay token', () async {
      final h = coVet();
      await h(Request('POST', Uri.parse('http://x${duong()}'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode(goi())));
      // Nhật ký hay bị dán vào chat lúc gỡ lỗi. Thứ gì lọt vào đây coi như đã
      // công khai — nên chỉ CON SỐ và nhãn, không nội dung.
      final s = jsonEncode(vet.single);
      expect(s.contains('vi:0'), isFalse);
      expect(s.toLowerCase().contains('token'), isFalse);
    });

    test('lượt nộp bị TỪ CHỐI thì không đẻ ra dấu vết giả', () async {
      final h = coVet();
      await h(Request('POST', Uri.parse('http://x${duong()}'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode(goi(rev: 'cu-roi'))));
      expect(vet, isEmpty, reason: 'từ chối mà vẫn ghi vết là nhật ký nói dối');
    });
  });

  _khongDuongToiAiTraTien();
}

// §9 FREE_FIRST: cửa này KHÔNG được có đường nào gọi AI trả tiền.
//
// Kiểm bằng mã nguồn chứ không bằng mock: mock chỉ chứng minh lần chạy này
// không gọi, còn đọc import chứng minh đường đó không tồn tại. Nếu mai có
// người thêm `import 'ai.dart'` vào đây để "tiện fallback", test đỏ ngay.
void _khongDuongToiAiTraTien() {
  test('job_queue.dart không có đường tới AI trả tiền', () {
    final src = File('lib/job_queue.dart').readAsStringSync();
    expect(src.contains("import 'ai.dart'"), isFalse);
    expect(src.contains('anthropic'), isFalse);
    expect(src.contains('api.anthropic.com'), isFalse);
  });
}

/// Bản dịch mẫu HỢP LỆ theo hệ chữ của từng tiếng.
///
/// Trước 7/9 các test ghi thẳng `'xong'` cho cả 7 tiếng. Sau khi hàng đợi biết
/// kiểm hệ chữ (`Db.dungHeChuDich`), chuỗi Latin đó không còn được tính là bản
/// dịch tiếng Sinhala/Bengali/Myanmar/Nepal — đúng như thiết kế. Nên dữ liệu
/// mẫu phải thật, chứ không phải nới bộ kiểm ra cho vừa dữ liệu giả.
String mauDich(String loc) => const {
      'vi': 'Xong rồi.',
      'id': 'Sudah selesai.',
      'fil': 'Tapos na.',
      'my': 'ပြီးပါပြီ။',
      'ne': 'सकियो।',
      'si': 'අවසන්.',
      'bn': 'শেষ।',
    }[loc] ??
    'Xong rồi.';
