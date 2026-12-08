// Không cho job đạt CHỜ DUYỆT khi thiếu ngôn ngữ.
//
// Vì sao cần: 26/8/2026 một job chạy xong trong 6,2 phút, báo READY_FOR_REVIEW,
// và có 113/113 câu tiếng Việt cùng **0/113** cho my, ne, id. Nguyên nhân là
// `--langs` của worker mặc định chỉ 'vi' và harness quên truyền cờ. Nhưng cái
// đáng sợ không phải cái cờ — mà là **máy chủ tin lời worker**. Worker nói
// "xong" thì job thành CHỜ DUYỆT, không ai đi đếm xem thực sự có gì trong DB.
//
// Sửa cái cờ chỉ vá đúng một đường đi sai. Cổng kiểm ở máy chủ chặn MỌI đường:
// worker cũ, worker bị sửa, worker gọi tay bằng curl.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

const _bon = ['vi', 'my', 'ne', 'id'];

void main() {
  late Db db;
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
  });

  tearDown(() => db.dispose());

  /// Nạp [n] câu, mỗi câu có bản dịch cho các ngôn ngữ trong [langs].
  /// [thieuCau] cho phép một ngôn ngữ chỉ dịch được một phần.
  void seed(int n, List<String> langs, {Map<String, int> thieuCau = const {}}) {
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < n; i++) {
      final tr = <String, String>{};
      for (final l in langs) {
        final gioiHan = thieuCau[l];
        if (gioiHan != null && i >= gioiHan) continue;
        tr[l] = 'bản dịch $l $i';
      }
      rows.add({
        'ord': i,
        'startMs': i * 1000,
        'endMs': i * 1000 + 900,
        'textJp': '文$i。',
        'tokens': [
          {'surface': '文$i', 'g': 0}
        ],
        'words': <Map<String, dynamic>>[],
        'translations': tr,
      });
    }
    db.replaceVideoSentences(vid, rows);
  }

  int _job() {
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    return id;
  }

  group('đếm ngôn ngữ còn thiếu', () {
    test('video mới tinh vẫn bị chặn', () {
      // `createVideo` chèn sẵn một câu GIỮ CHỖ ("字幕はまだありません") có sẵn
      // tiếng Việt, nên vi trông như đã đủ. Ba thứ tiếng kia vẫn thiếu, và
      // đó chính là thứ giữ cho video chưa có nội dung không lọt qua cổng.
      expect(db.missingRequiredLocales(vid), ['my', 'ne', 'id']);
    });

    test('video KHÔNG có câu nào thì thiếu HẾT', () {
      db.replaceVideoSentences(vid, const []);
      expect(db.missingRequiredLocales(vid), _bon);
    });

    test('chỉ có tiếng Việt — đúng ca đã xảy ra 26/8', () {
      seed(113, ['vi']);
      expect(db.missingRequiredLocales(vid), ['my', 'ne', 'id']);
    });

    test('đủ bốn thì KHÔNG thiếu gì', () {
      seed(113, _bon);
      expect(db.missingRequiredLocales(vid), isEmpty);
    });

    test('một ngôn ngữ dịch THIẾU CÂU cũng tính là thiếu', () {
      // 113 câu mà tiếng Miến chỉ có 90 thì không phải "xong".
      seed(113, _bon, thieuCau: {'my': 90});
      expect(db.missingRequiredLocales(vid), ['my']);
    });

    test('bản dịch RỖNG không tính là có', () {
      final rows = [
        {
          'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文。',
          'tokens': <Map<String, dynamic>>[], 'words': <Map<String, dynamic>>[],
          'translations': {'vi': 'có', 'my': '', 'ne': '   ', 'id': 'có'},
        }
      ];
      db.replaceVideoSentences(vid, rows);
      expect(db.missingRequiredLocales(vid), ['my', 'ne']);
    });

    test('chính sách khác thì đòi danh sách khác', () {
      seed(10, ['vi']);
      expect(db.missingRequiredLocales(vid, required: ['vi']), isEmpty);
      expect(db.missingRequiredLocales(vid, required: ['vi', 'my']), ['my']);
    });
  });

  group('cổng chặn lúc báo XONG', () {
    test('chỉ vi → TỪ CHỐI, job KHÔNG thành CHỜ DUYỆT', () {
      seed(113, ['vi']);
      final id = _job();
      final r = db.completeVideoJob(id, worker: 'w1');
      expect(r.ok, isFalse);
      expect(r.missingLocales, ['my', 'ne', 'id']);
      expect(db.videoJob(id)!['status'], 'PROCESSING');
    });

    test('vi+my → vẫn TỪ CHỐI', () {
      seed(50, ['vi', 'my']);
      final id = _job();
      final r = db.completeVideoJob(id, worker: 'w1');
      expect(r.ok, isFalse);
      expect(r.missingLocales, ['ne', 'id']);
    });

    test('vi+my+ne → vẫn TỪ CHỐI', () {
      seed(50, ['vi', 'my', 'ne']);
      final id = _job();
      final r = db.completeVideoJob(id, worker: 'w1');
      expect(r.ok, isFalse);
      expect(r.missingLocales, ['id']);
    });

    test('đủ bốn → CHO QUA, tới CHỜ DUYỆT', () {
      seed(50, _bon);
      final id = _job();
      final r = db.completeVideoJob(id, worker: 'w1');
      expect(r.ok, isTrue);
      expect(r.missingLocales, isEmpty);
      expect(db.videoJob(id)!['status'], 'READY_FOR_REVIEW');
    });

    test('thiếu câu ở MỘT ngôn ngữ cũng bị chặn', () {
      seed(100, _bon, thieuCau: {'ne': 99});
      final id = _job();
      expect(db.completeVideoJob(id, worker: 'w1').ok, isFalse);
      expect(db.videoJob(id)!['status'], 'PROCESSING');
    });

    test('lý do hỏng được GHI LẠI để còn lần theo', () {
      seed(113, ['vi']);
      final id = _job();
      db.completeVideoJob(id, worker: 'w1');
      final j = db.videoJob(id)!;
      expect(j['error_code'], 'INCOMPLETE_REQUIRED_LOCALES');
      expect(j['last_error'], contains('my'));
    });

    test('bổ sung ngôn ngữ còn thiếu rồi báo lại → QUA', () {
      seed(50, ['vi']);
      final id = _job();
      expect(db.completeVideoJob(id, worker: 'w1').ok, isFalse);
      seed(50, _bon); // worker dịch nốt rồi đẩy lại
      final r = db.completeVideoJob(id, worker: 'w1');
      expect(r.ok, isTrue);
      expect(db.videoJob(id)!['status'], 'READY_FOR_REVIEW');
    });

    test('cổng chặn KHÔNG phá tính gọi-hai-lần-vẫn-thế', () {
      seed(50, _bon);
      final id = _job();
      expect(db.completeVideoJob(id, worker: 'w1').ok, isTrue);
      expect(db.completeVideoJob(id, worker: 'w1').ok, isTrue);
      expect(db.videoJob(id)!['status'], 'READY_FOR_REVIEW');
    });

    test('worker KHÁC vẫn không báo xong hộ được', () {
      seed(50, _bon);
      final id = _job();
      expect(db.completeVideoJob(id, worker: 'ke-la').ok, isFalse);
    });
  });

  group('không publish được khi cổng chặn', () {
    test('job bị chặn thì admin KHÔNG publish được', () {
      seed(113, ['vi']);
      final id = _job();
      db.completeVideoJob(id, worker: 'w1');
      // Chưa từng tới READY_FOR_REVIEW ⇒ publish phải trượt.
      expect(db.publishVideoJob(id), isFalse);
      expect(db.videoJob(id)!['status'], isNot('PUBLISHED'));
    });
  });
}
