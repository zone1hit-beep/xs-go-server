// Đọc câu nguồn phải BỎ QUA ĐƯỢC những câu đang kẹt.
//
// Bẫy phát hiện 30/8: cửa `/source` luôn trả 20 câu THIẾU ĐẦU TIÊN theo ord.
// Video 300 có 20 câu kẹt ở tiếng si (model nhét tiếng Philippines vào), và
// những câu đó sẽ mãi mãi "còn thiếu si". Worker lấy về, dịch, si lại trượt,
// vòng sau lấy đúng 20 câu đó — lặp vô hạn, và mỗi vòng đốt một lượt trong
// 1.000 lượt miễn phí mỗi ngày.
//
// Nên phải có đường đi tiếp: `afterOrd` để bỏ qua cửa sổ đang kẹt và làm nốt
// phần còn lại, rồi quay lại chỗ kẹt ở lượt khác / nhà cung cấp khác.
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
      for (var i = 0; i < 60; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。', 'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    jobId = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    worker = buildWorkerJobRouter(db,
        guard: (_) => null, translationIntakeEnabled: () => true).call;
  });
  tearDown(() => db.dispose());

  Future<Map<String, dynamic>> nguon([String extra = '']) async {
    final r = await Future.sync(() => worker(Request('GET',
        Uri.parse('http://x/video-jobs/$jobId/source?workerId=w1$extra'))));
    return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
  }

  test('mặc định trả 20 câu thiếu đầu tiên', () async {
    final b = await nguon();
    final ds = (b['sentences'] as List).cast<Map<String, dynamic>>();
    expect(ds, hasLength(20));
    expect(ds.first['ord'], 0);
    expect(ds.last['ord'], 19);
  });

  test('afterOrd bỏ qua cửa sổ đang kẹt', () async {
    final b = await nguon('&afterOrd=19');
    final ds = (b['sentences'] as List).cast<Map<String, dynamic>>();
    expect(ds.first['ord'], 20, reason: 'đi tiếp từ sau câu 19');
    expect(ds, hasLength(20));
  });

  test('afterOrd vượt quá cuối thì trả rỗng, không lỗi', () async {
    final b = await nguon('&afterOrd=999');
    expect((b['sentences'] as List), isEmpty);
  });

  test('afterOrd KHÔNG làm đổi vân tay nguồn', () async {
    // Vân tay là của cả video, không phải của cửa sổ đang đọc. Đổi theo cửa sổ
    // thì mọi lượt nộp đều bị từ chối vì lệch vân tay.
    expect((await nguon())['sourceRevision'],
        (await nguon('&afterOrd=19'))['sourceRevision']);
  });

  test('câu đã đủ 7 tiếng vẫn bị bỏ qua khi dùng afterOrd', () async {
    for (final c in db.sentences(vid).take(30)) {
      for (final l in ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']) {
        db.cacheTranslation(c['id'] as int, l, mauDich(l));
      }
    }
    final ds = ((await nguon('&afterOrd=19'))['sentences'] as List)
        .cast<Map<String, dynamic>>();
    expect(ds.first['ord'], 30, reason: 'ord 20-29 đã đủ tiếng thì bỏ qua');
  });
}

/// Bản dịch mẫu HỢP LỆ theo hệ chữ. Xem ghi chú cùng tên ở các test khác:
/// chuỗi Latin không còn được tính là bản dịch tiếng Sinhala/Bengali/Myanmar/
/// Nepal sau khi hàng đợi biết kiểm hệ chữ (7/9).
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
