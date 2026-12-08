// Hết hạn mức miễn phí KHÔNG phải hỏng việc.
//
// Sự cố 30/8 (ramp 1, video 300): Groq hết hạn mức ngày, nhưng job bị ghi
// `errorCode = DICH_LOI` — tức là bị xếp cùng loại với "model dịch sai". Hai
// thứ đó cần hành xử ngược nhau: dịch sai thì phải thử lại/đổi nhà, còn hết
// hạn mức thì chỉ cần CHỜ.
//
// Nguy hiểm cụ thể: mỗi lần nhận việc `attempt` tăng 1, và `max_attempts` = 3.
// Ba lần hết hạn mức là job FAILED vĩnh viễn — trong khi chẳng có gì hỏng cả,
// chỉ là hôm nay hết lượt. Nên phải có đường trả việc về hàng đợi mà KHÔNG
// tính là một lần thử.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

void main() {
  late Db db;
  late int vid;
  late int jobId;
  late Handler worker;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    db.replaceVideoSentences(vid, [
      for (var i = 0; i < 3; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。', 'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    jobId = db.enqueueVideoJob(vid);
    worker = buildWorkerJobRouter(db,
        guard: (_) => null, translationIntakeEnabled: () => true).call;
  });
  tearDown(() => db.dispose());

  Future<Response> call(String path, [Object? body]) =>
      Future.sync(() => worker(Request('POST', Uri.parse('http://x$path'),
          headers: body == null ? null : {'content-type': 'application/json'},
          body: body == null ? null : jsonEncode(body))));

  Map<String, dynamic> nhanViec() {
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    return db.videoJob(jobId)!;
  }

  test('hoãn vì hết hạn mức thì job về HÀNG ĐỢI, không FAILED', () async {
    nhanViec();
    final r = await call('/jobs/$jobId/defer',
        {'workerId': 'w1', 'reason': 'Groq hết hạn mức ngày'});
    expect(r.statusCode, 200);
    final j = db.videoJob(jobId)!;
    expect(j['status'], 'PENDING');
    expect(j['error_code'], 'WAIT_FOR_FREE_QUOTA');
    expect(j['completed_at'], isNull, reason: 'chưa xong thì chưa có mốc xong');
  });

  test('hoãn KHÔNG tính là một lần thử', () async {
    final truoc = nhanViec()['attempt'] as int;
    await call('/jobs/$jobId/defer', {'workerId': 'w1', 'reason': 'hết quota'});
    expect(db.videoJob(jobId)!['attempt'], truoc - 1,
        reason: 'trả lại đúng lượt mà claim vừa cộng vào');
  });

  test('hoãn nhiều lần cũng KHÔNG bao giờ đốt hết lượt thử', () async {
    // Đây là điều quan trọng nhất: hạn mức miễn phí hết mỗi ngày, nên một video
    // dài có thể phải chờ qua nhiều ngày. Nếu mỗi lần chờ ăn một lượt thử thì
    // video càng dài càng chắc chắn chết.
    for (var i = 0; i < 10; i++) {
      nhanViec();
      await call('/jobs/$jobId/defer', {'workerId': 'w1', 'reason': 'hết quota'});
    }
    final j = db.videoJob(jobId)!;
    expect(j['status'], 'PENDING');
    expect(j['attempt'], lessThanOrEqualTo(1));
  });

  test('hoãn GIỮ NGUYÊN các ô đã dịch được', () async {
    nhanViec();
    final c = db.sentences(vid).first;
    db.cacheTranslation(c['id'] as int, 'vi', mauDich('vi'));
    await call('/jobs/$jobId/defer', {'workerId': 'w1', 'reason': 'hết quota'});
    final m = jsonDecode(db.sentences(vid).first['translations_json'] as String)
        as Map<String, dynamic>;
    expect(m['vi'], mauDich('vi'), reason: 'công đã làm không được vứt đi');
  });

  test('worker khác không hoãn hộ được', () async {
    nhanViec();
    expect((await call('/jobs/$jobId/defer', {'workerId': 'w2'})).statusCode, 409);
    expect(db.videoJob(jobId)!['status'], 'PROCESSING');
  });

  test('job không đang chạy thì không hoãn được', () async {
    expect((await call('/jobs/$jobId/defer', {'workerId': 'w1'})).statusCode, 409);
  });

  test('hoãn rồi nhận lại được ngay, và chỉ còn phần THIẾU', () async {
    nhanViec();
    final c = db.sentences(vid).first;
    for (final l in ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']) {
      db.cacheTranslation(c['id'] as int, l, mauDich(l));
    }
    await call('/jobs/$jobId/defer', {'workerId': 'w1', 'reason': 'hết quota'});
    final lai = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(lai, isNotNull);
    final r = await Future.sync(() => worker(Request('GET',
        Uri.parse('http://x/video-jobs/$jobId/source?workerId=w1'))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect((b['sentences'] as List), hasLength(2),
        reason: 'câu đã đủ 7 tiếng thì không dịch lại — đỡ tốn hạn mức');
  });
}

/// Bản dịch mẫu HỢP LỆ theo hệ chữ của từng tiếng.
///
/// Trước 7/9 test ghi `'$l-dịch'` cho mọi tiếng. Sau khi hàng đợi biết kiểm
/// hệ chữ (`Db.dungHeChuDich`), chuỗi Latin không còn được tính là bản dịch
/// tiếng Sinhala/Bengali/Myanmar/Nepal — đúng thiết kế. Dữ liệu mẫu phải
/// thật, chứ không nới bộ kiểm cho vừa dữ liệu giả.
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
