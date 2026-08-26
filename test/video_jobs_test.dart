// Hàng đợi video có THUÊ (lease) — nền của Checkpoint 2.
//
// Vì sao cần: hàng đợi hiện tại là `List<int>` trong RAM, mất sạch mỗi lần
// deploy — mà mình deploy vài lần một ngày, nên video đang xử lý thành mồ côi
// không ai biết (§44b). Và worker THẬT chạy ở máy nhà chứ không phải trên Fly
// (YouTube/Groq chặn IP trung tâm dữ liệu, §31c), nên hàng đợi phải NHẬN VIỆC
// ĐƯỢC TỪ BÊN NGOÀI.
//
// Cơ chế THUÊ chứ không "gán việc": worker giữ job kèm hạn. Máy nhà mất điện
// giữa chừng thì hết hạn thuê job tự về PENDING — không cần ai dọn tay. Đây
// đúng là thứ đã cứu được ca #232 (chết vì DNS, để lại video nửa vời).
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

(Db, int) _dbWithVideo() {
  final db = Db.open(':memory:');
  final vid = db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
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

  group('xếp hàng', () {
    test('video mới xếp hàng thì ở trạng thái PENDING', () {
      final id = db.enqueueVideoJob(vid);
      final job = db.videoJob(id)!;
      expect(job['status'], 'PENDING');
      expect(job['video_id'], vid);
      expect(job['attempt'], 0);
      expect(job['created_at'], isNotNull);
    });

    test('KHÔNG xếp hàng hai lần cho cùng một video đang chờ', () {
      final a = db.enqueueVideoJob(vid);
      final b = db.enqueueVideoJob(vid);
      expect(b, a, reason: 'phải trả lại job đang có, không tạo job thứ hai');
      expect(db.listVideoJobs().length, 1);
    });

    test('video đang CHỜ DUYỆT thì xếp hàng lại trả về đúng job đó', () {
      // READY_FOR_REVIEW nghĩa là việc đã xong và đang chờ admin — xếp hàng
      // lại lúc này chỉ tổ làm lại việc đã làm. Muốn chạy lại thì admin phải
      // `retry` hoặc `reject` trước.
      final a = db.enqueueVideoJob(vid);
      final claimed = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.completeVideoJob(claimed['id'] as int, worker: 'w1');
      expect(db.enqueueVideoJob(vid), a);
    });

    test('video đã HỎNG thì xếp hàng lại được', () {
      final a = db.enqueueVideoJob(vid, maxAttempts: 1);
      final claimed = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.failVideoJob(claimed['id'] as int, worker: 'w1',
          errorCode: 'PERMANENT', message: 'hỏng', retryable: false);
      expect(db.enqueueVideoJob(vid), isNot(a));
    });
  });

  group('nhận việc (claim) có thuê', () {
    test('nhận được job PENDING và job chuyển sang PROCESSING', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'mac-1', leaseSeconds: 300)!;
      expect(job['status'], 'PROCESSING');
      expect(job['lease_owner'], 'mac-1');
      expect(job['attempt'], 1, reason: 'mỗi lượt nhận là một lần thử');
      expect(job['started_at'], isNotNull);
      expect((job['lease_expires_at'] as int),
          greaterThan(DateTime.now().millisecondsSinceEpoch));
    });

    test('HAI worker KHÔNG thể cùng nhận một job', () {
      db.enqueueVideoJob(vid);
      final a = db.claimVideoJob(worker: 'w1', leaseSeconds: 300);
      final b = db.claimVideoJob(worker: 'w2', leaseSeconds: 300);
      expect(a, isNotNull);
      expect(b, isNull, reason: 'không còn job nào rảnh');
    });

    test('hàng đợi rỗng thì trả null', () {
      expect(db.claimVideoJob(worker: 'w1', leaseSeconds: 60), isNull);
    });

    test('lấy job có ĐỘ ƯU TIÊN cao trước, rồi tới job cũ hơn', () {
      final v2 = db.createVideo(
          title: 'b', channel: 'c', level: 'N5', youtubeId: 'yt2',
          official: true);
      db.enqueueVideoJob(vid);
      final hot = db.enqueueVideoJob(v2, priority: 10);
      expect(db.claimVideoJob(worker: 'w', leaseSeconds: 60)!['id'], hot);
    });
  });

  group('nhịp tim + job kẹt', () {
    test('nhịp tim gia hạn thuê', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 1)!;
      final before = job['lease_expires_at'] as int;
      final ok = db.heartbeatVideoJob(job['id'] as int, worker: 'w1',
          leaseSeconds: 600, stage: 'TRANSLATION');
      expect(ok, isTrue);
      final after = db.videoJob(job['id'] as int)!;
      expect(after['lease_expires_at'] as int, greaterThan(before));
      expect(after['stage'], 'TRANSLATION');
    });

    test('worker KHÁC không gia hạn được thuê của người khác', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      expect(
          db.heartbeatVideoJob(job['id'] as int, worker: 'kẻ-lạ',
              leaseSeconds: 600),
          isFalse);
    });

    test('hết hạn thuê thì job TỰ về PENDING, không kẹt mãi', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'chết-giữa-chừng', leaseSeconds: -1)!;
      final freed = db.releaseStaleVideoJobs();
      expect(freed, 1);
      final after = db.videoJob(job['id'] as int)!;
      expect(after['status'], 'PENDING');
      expect(after['lease_owner'], isNull);
      expect(after['attempt'], 1, reason: 'giữ số lần đã thử');
    });

    test('job được giải phóng thì worker khác nhận lại được', () {
      db.enqueueVideoJob(vid);
      db.claimVideoJob(worker: 'w1', leaseSeconds: -1);
      db.releaseStaleVideoJobs();
      expect(db.claimVideoJob(worker: 'w2', leaseSeconds: 60), isNotNull);
    });

    test('quá số lần thử thì thành FAILED chứ không quay vòng vô hạn', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 2);
      for (var i = 0; i < 2; i++) {
        db.claimVideoJob(worker: 'w', leaseSeconds: -1);
        db.releaseStaleVideoJobs();
      }
      final after = db.videoJob(id)!;
      expect(after['status'], 'FAILED');
      expect(after['error_code'], 'LEASE_EXPIRED');
    });
  });

  group('kết thúc job', () {
    test('worker KHÔNG có quyền publish — chỉ tới READY_FOR_REVIEW', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.completeVideoJob(job['id'] as int, worker: 'w1',
          qaSummary: '{"needs_review":0}');
      final after = db.videoJob(job['id'] as int)!;
      expect(after['status'], 'READY_FOR_REVIEW');
      expect(after['completed_at'], isNotNull);
      expect(after['qa_summary'], contains('needs_review'));
    });

    test('gọi complete HAI LẦN vẫn ra một kết quả (idempotent)', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      final a = db.completeVideoJob(job['id'] as int, worker: 'w1');
      final b = db.completeVideoJob(job['id'] as int, worker: 'w1');
      expect(a.ok, isTrue);
      expect(b.ok, isTrue, reason: 'lần hai là không-làm-gì, không phải lỗi');
      expect(db.videoJob(job['id'] as int)!['status'], 'READY_FOR_REVIEW');
    });

    test('worker KHÁC không kết thúc hộ job được', () {
      db.enqueueVideoJob(vid);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      expect(db.completeVideoJob(job['id'] as int, worker: 'kẻ-lạ').ok, isFalse);
      expect(db.videoJob(job['id'] as int)!['status'], 'PROCESSING');
    });

    test('báo lỗi TẠM THỜI thì về PENDING để thử lại', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 3);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.failVideoJob(job['id'] as int, worker: 'w1',
          errorCode: 'TRANSIENT', message: 'DNS chớp', retryable: true);
      final after = db.videoJob(id)!;
      expect(after['status'], 'PENDING');
      expect(after['last_error'], contains('DNS'));
    });

    test('báo lỗi VĨNH VIỄN thì FAILED ngay, không thử lại', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 3);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.failVideoJob(job['id'] as int, worker: 'w1',
          errorCode: 'PERMANENT', message: 'không có caption', retryable: false);
      expect(db.videoJob(id)!['status'], 'FAILED');
    });

    test('hết số lần thử thì FAILED dù lỗi tạm thời', () {
      final id = db.enqueueVideoJob(vid, maxAttempts: 1);
      final job = db.claimVideoJob(worker: 'w1', leaseSeconds: 60)!;
      db.failVideoJob(job['id'] as int, worker: 'w1',
          errorCode: 'TRANSIENT', message: 'mạng', retryable: true);
      expect(db.videoJob(id)!['status'], 'FAILED');
    });
  });

  group('bảng mới KHÔNG đụng dữ liệu cũ', () {
    test('mở DB cũ chưa có bảng job vẫn chạy', () {
      final fresh = Db.open(':memory:');
      expect(fresh.listVideoJobs(), isEmpty);
      fresh.dispose();
    });

    test('xếp hàng KHÔNG sửa gì trên bảng videos', () {
      final before = db.video(vid)!;
      db.enqueueVideoJob(vid);
      final after = db.video(vid)!;
      expect(after['status'], before['status']);
      expect(after['is_official'], before['is_official']);
      expect(after['hidden'], before['hidden']);
    });
  });
}
