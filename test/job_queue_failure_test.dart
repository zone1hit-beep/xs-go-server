// TIÊM LỖI vào hàng đợi + BẤT BIẾN TRẠNG THÁI.
//
// `video_jobs_test.dart` kiểm đường đi thuận lợi và vài ca hỏng. File này lo
// phần còn lại: những gì xảy ra khi worker CHẾT, khi server KHỞI ĐỘNG LẠI, khi
// một lời gọi tới HAI LẦN, và — quan trọng nhất — những chuyển trạng thái
// KHÔNG ĐƯỢC PHÉP xảy ra.
//
// Câu hỏi dẫn đường cho cả file: có job nào **kẹt** hoặc **chạy trùng** không?
// Kẹt thì video không bao giờ tới tay học viên. Chạy trùng thì hai worker cùng
// dịch một video, đốt đôi tiền và có thể ghi đè kết quả của nhau.
import 'dart:io';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

/// Hạn thuê ÂM = đã hết hạn hẳn.
///
/// Dùng 0 thì `lease_expires_at` bằng đúng thời điểm hiện tại, mà điều kiện
/// dọn job là `lease_expires_at < now` — test đậu hay rớt tuỳ đồng hồ có nhích
/// qua một mili-giây trong lúc chạy hay không. Đã thấy nó rớt thật.
const _daHetHan = -1;

(Db, int) _dbWithVideo({String yt = 'yt1'}) {
  final db = Db.open(':memory:');
  final vid = db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);
  return (db, vid);
}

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

void main() {
  late Db db;
  late int vid;

  setUp(() {
    final r = _dbWithVideo();
    db = r.$1;
    vid = r.$2;
    _seedDuBonNgonNgu(db, vid);
  });

  tearDown(() => db.dispose());

  String st(int id) => db.videoJob(id)!['status'] as String;

  group('worker chết giữa chừng', () {
    test('chết sau khi nhận việc thì job KHÔNG kẹt mãi ở PROCESSING', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'may-chet', leaseSeconds: _daHetHan);
      expect(st(id), 'PROCESSING');

      // Không ai dọn tay. Hết hạn thuê là job tự quay về hàng đợi.
      expect(db.releaseStaleVideoJobs(), 1);
      expect(st(id), 'PENDING');
    });

    test('worker KHÁC nhận lại được và chạy xong tới CHỜ DUYỆT', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'may-chet', leaseSeconds: _daHetHan);
      db.releaseStaleVideoJobs();

      final lai = db.claimVideoJob(worker: 'may-song');
      expect(lai!['id'], id);
      expect(db.completeVideoJob(id, worker: 'may-song').ok, isTrue);
      expect(st(id), 'READY_FOR_REVIEW');
    });

    test('job bị dọn thì GHI RÕ vì sao, không im lặng quay lại hàng đợi', () {
      // Job tự nhiên xuất hiện lại trong hàng đợi mà không có dấu vết là thứ
      // không ai gỡ nổi lúc 2 giờ sáng. Máy mất điện không phải lỗi nội dung,
      // nên job KHÔNG bị đánh FAILED — nhưng lý do phải còn đó.
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: _daHetHan);
      db.releaseStaleVideoJobs();
      expect(st(id), 'PENDING');
      expect(db.videoJob(id)!['error_code'], 'LEASE_EXPIRED');
      expect(db.videoJob(id)!['last_error'], contains('mất liên lạc'));
    });

    test('worker còn SỐNG thì nhịp tim giữ job lại, không bị dọn', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: _daHetHan);
      // Nhịp tim tới TRƯỚC lượt dọn -> gia hạn -> không còn là job kẹt.
      expect(db.heartbeatVideoJob(id, worker: 'w1', leaseSeconds: 900), isTrue);
      expect(db.releaseStaleVideoJobs(), 0);
      expect(st(id), 'PROCESSING');
    });
  });

  group('gọi trùng lệnh', () {
    test('nhận việc hai lần thì lần hai thấy hàng đợi RỖNG', () {
      db.enqueueVideoJob(vid);
      expect(db.claimVideoJob(worker: 'w1'), isNotNull);
      expect(db.claimVideoJob(worker: 'w2'), isNull);
    });

    test('báo XONG hai lần vẫn ra một kết quả', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      expect(db.completeVideoJob(id, worker: 'w1').ok, isTrue);
      expect(db.completeVideoJob(id, worker: 'w1').ok, isTrue);
      expect(st(id), 'READY_FOR_REVIEW');
    });

    test('báo LỖI hai lần không đốt thêm lượt thử', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 3);
      db.claimVideoJob(worker: 'w1');
      db.failVideoJob(id, worker: 'w1', errorCode: 'TRANSIENT');
      final sauLan1 = db.videoJob(id)!['attempt'];
      // Lần hai không còn giữ thuê nữa -> bị từ chối, số lần thử đứng yên.
      expect(db.failVideoJob(id, worker: 'w1', errorCode: 'TRANSIENT'), isFalse);
      expect(db.videoJob(id)!['attempt'], sauLan1);
      expect(st(id), 'PENDING');
    });

    test('xếp hàng hai lần cho một video KHÔNG tạo job trùng', () {
      final a = db.enqueueVideoJob(vid);
      final b = db.enqueueVideoJob(vid);
      expect(b, a);
      expect(db.listVideoJobs().length, 1);
    });
  });

  group('thuê và nhịp tim đúng chủ', () {
    test('worker KHÁC không gia hạn hộ được', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      expect(db.heartbeatVideoJob(id, worker: 'ke-la', leaseSeconds: 900),
          isFalse);
    });

    test('worker KHÁC không báo xong hộ được', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      expect(db.completeVideoJob(id, worker: 'ke-la').ok, isFalse);
      expect(st(id), 'PROCESSING');
    });

    test('worker KHÁC không báo hỏng hộ được', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      expect(db.failVideoJob(id, worker: 'ke-la', errorCode: 'TRANSIENT'),
          isFalse);
      expect(st(id), 'PROCESSING');
    });

    test('NGHỈ lâu vì máy nghẹt: cứ đập nhịp là giữ được job', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: _daHetHan);
      for (var i = 0; i < 5; i++) {
        expect(db.heartbeatVideoJob(id, worker: 'w1', leaseSeconds: 900), isTrue);
        expect(db.releaseStaleVideoJobs(), 0);
      }
      expect(st(id), 'PROCESSING');
    });
  });

  group('lỗi tạm thời và lỗi vĩnh viễn', () {
    test('lỗi TẠM THỜI thì về hàng đợi để thử lại', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 3);
      db.claimVideoJob(worker: 'w1');
      db.failVideoJob(id, worker: 'w1', errorCode: 'TRANSIENT');
      expect(st(id), 'PENDING');
    });

    test('lỗi VĨNH VIỄN thì hỏng NGAY, không thử lại cho phí', () {
      // Video bị xoá hay khoá riêng tư thì thử lại 3 lần cũng thế.
      final id = db.enqueueVideoJob(vid, maxAttempts: 3);
      db.claimVideoJob(worker: 'w1');
      db.failVideoJob(id,
          worker: 'w1', errorCode: 'PERMANENT', retryable: false);
      expect(st(id), 'FAILED');
      expect(db.videoJob(id)!['attempt'], 1);
    });

    test('hết số lần thử thì FAILED chứ không quay vòng vô hạn', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 2);
      for (var i = 0; i < 2; i++) {
        db.claimVideoJob(worker: 'w1');
        db.failVideoJob(id, worker: 'w1', errorCode: 'TRANSIENT');
      }
      expect(st(id), 'FAILED');
      expect(db.claimVideoJob(worker: 'w1'), isNull);
    });

    test('QA hỏng được ghi lại đủ để lần theo', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.failVideoJob(id,
          worker: 'w1',
          errorCode: 'QA',
          message: 'my: 4 câu thiếu số lượng',
          stage: 'QA',
          retryable: false);
      final j = db.videoJob(id)!;
      expect(j['status'], 'FAILED');
      expect(j['error_code'], 'QA');
      expect(j['error_stage'], 'QA');
      expect(j['last_error'], contains('thiếu số lượng'));
    });

    test('job chạy SẠCH thì không để lại vết lỗi nào', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1', qaSummary: '{"vi":100}');
      final j = db.videoJob(id)!;
      expect(j['error_code'], isNull);
      expect(j['last_error'], isNull);
      expect(j['error_stage'], isNull);
      expect(j['qa_summary'], '{"vi":100}');
    });
  });

  group('khởi động lại', () {
    test('server khởi động lại thì job vẫn còn nguyên trạng thái', () {
      final f = '${Directory.systemTemp.path}/xsgo_restart_${DateTime.now().microsecondsSinceEpoch}.db';
      var d = Db.open(f);
      final v = d.createVideo(
          title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt9', official: true);
      final id = d.enqueueVideoJob(v);
      d.claimVideoJob(worker: 'w1');
      d.dispose();

      // Đây chính là lý do hàng đợi phải nằm trong DB chứ không phải RAM:
      // mình deploy vài lần một ngày (§44b).
      d = Db.open(f);
      expect(d.videoJob(id)!['status'], 'PROCESSING');
      expect(d.videoJob(id)!['lease_owner'], 'w1');
      d.dispose();
      File(f).deleteSync();
    });

    test('worker khởi động lại với TÊN KHÁC thì phải chờ hết hạn thuê', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
      // Worker mới KHÔNG được cướp job đang có chủ còn hạn.
      expect(db.claimVideoJob(worker: 'w1-moi'), isNull);
      expect(db.heartbeatVideoJob(id, worker: 'w1-moi', leaseSeconds: 900),
          isFalse);
    });
  });

  group('BẤT BIẾN: không có đường tắt tới PUBLISHED', () {
    test('worker chạy xong CHỈ tới CHỜ DUYỆT', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      expect(st(id), isNot('PUBLISHED'));
      expect(st(id), 'READY_FOR_REVIEW');
    });

    test('CHỈ publish được từ CHỜ DUYỆT', () {
      final id = db.enqueueVideoJob(vid);
      expect(st(id), 'PENDING');
      expect(db.publishVideoJob(id), isFalse);  // chưa ai xem thì chưa được ra
      expect(st(id), 'PENDING');

      db.claimVideoJob(worker: 'w1');
      expect(db.publishVideoJob(id), isFalse);  // đang chạy dở
      expect(st(id), 'PROCESSING');

      db.completeVideoJob(id, worker: 'w1');
      expect(db.publishVideoJob(id), isTrue);
      expect(st(id), 'PUBLISHED');
    });

    test('ĐÃ PUBLISHED thì retry KHÔNG kéo ngược về hàng đợi được', () {
      // Đây là ca nguy hiểm nhất: video đang phát cho học viên mà bị đem đi
      // xử lý lại thì nội dung có thể đổi dưới chân người đang học.
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      db.publishVideoJob(id);

      expect(db.retryVideoJob(id), isFalse);
      expect(st(id), 'PUBLISHED');
      expect(db.claimVideoJob(worker: 'w2'), isNull);
    });

    test('ĐÃ PUBLISHED thì từ chối cũng không được', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      db.publishVideoJob(id);
      expect(db.rejectVideoJob(id, reason: 'đổi ý'), isFalse);
      expect(st(id), 'PUBLISHED');
    });

    test('đang PROCESSING mà còn hạn thuê thì retry bị từ chối', () {
      // Nếu cho phép, job về PENDING rồi worker thứ hai nhận trong khi worker
      // thứ nhất vẫn đang dịch — chạy TRÙNG, đốt đôi tiền.
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
      expect(db.retryVideoJob(id), isFalse);
      expect(st(id), 'PROCESSING');
    });

    test('PROCESSING đã HẾT hạn thuê thì retry được — đó là đường cứu', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: _daHetHan);
      expect(db.retryVideoJob(id), isTrue);
      expect(st(id), 'PENDING');
    });

    test('job HỎNG thì admin cho chạy lại được và số lần thử đặt lại', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 1);
      db.claimVideoJob(worker: 'w1');
      db.failVideoJob(id, worker: 'w1', errorCode: 'TRANSIENT');
      expect(st(id), 'FAILED');

      expect(db.retryVideoJob(id), isTrue);
      expect(st(id), 'PENDING');
      expect(db.videoJob(id)!['attempt'], 0);
      expect(db.videoJob(id)!['error_code'], isNull);
      expect(db.claimVideoJob(worker: 'w2'), isNotNull);
    });

    test('CHỜ DUYỆT vẫn cho chạy lại — admin thấy kết quả tệ thì làm lại', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      expect(db.retryVideoJob(id), isTrue);
      expect(st(id), 'PENDING');
    });

    test('CHỜ DUYỆT KHÔNG tự nhảy sang PROCESSING nếu không qua retry', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      // Không ai retry -> không worker nào nhận được.
      expect(db.claimVideoJob(worker: 'w2'), isNull);
      expect(st(id), 'READY_FOR_REVIEW');
    });

    test('dọn job kẹt KHÔNG đụng tới job đã CHỜ DUYỆT hay đã PUBLISHED', () {
      final id = db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1');
      db.completeVideoJob(id, worker: 'w1');
      expect(db.releaseStaleVideoJobs(), 0);
      expect(st(id), 'READY_FOR_REVIEW');

      db.publishVideoJob(id);
      expect(db.releaseStaleVideoJobs(), 0);
      expect(st(id), 'PUBLISHED');
    });
  });
}
