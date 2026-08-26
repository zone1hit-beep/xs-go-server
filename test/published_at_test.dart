// `videos.published_at` — mốc XS GO DUYỆT ĐƯA RA, không phải mốc YouTube đăng.
//
// Phân biệt này quan trọng: một video quay năm 2019 mà hôm nay mới được duyệt
// thì với học viên nó là video MỚI. Trộn hai khái niệm sẽ khiến mục "Video mới"
// xếp theo tuổi của nội dung gốc thay vì theo thứ mình vừa thêm vào.
//
// 96 video cũ trên production KHÔNG có mốc này và sẽ mang `null`. Nguồn duy
// nhất trông giống mốc là `subs_attempted_at`, nhưng nó nằm gọn trong hai ngày
// 25–26/8 — đó là lúc chạy tạo phụ đề, không phải lúc duyệt. Bịa mốc từ đó là
// dựng ra một lịch sử không có thật.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int vid;

  void seedDu(int videoId) {
    db.replaceVideoSentences(videoId, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': {'vi': 'a', 'my': 'b', 'ne': 'c', 'id': 'd'},
      }
    ]);
  }

  int jobXong(int videoId) {
    final id = db.enqueueVideoJob(videoId);
    db.claimVideoJob(worker: 'w1');
    db.completeVideoJob(id, worker: 'w1');
    return id;
  }

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    seedDu(vid);
  });
  tearDown(() => db.dispose());

  group('chỉ đặt khi ADMIN duyệt', () {
    test('video mới tạo thì CHƯA có mốc', () {
      expect(db.publishedAt(vid), isNull);
    });

    test('worker báo xong KHÔNG đặt mốc', () {
      // Worker chỉ đưa job tới CHỜ DUYỆT. Nếu nó đặt được mốc thì video chưa ai
      // xem đã nằm trong "Video mới" của học viên.
      jobXong(vid);
      expect(db.publishedAt(vid), isNull);
    });

    test('admin publish thì MỚI có mốc', () {
      final id = jobXong(vid);
      db.publishVideoJob(id);
      expect(db.publishedAt(vid), isNotNull);
    });

    test('publish bị TỪ CHỐI thì không đặt mốc', () {
      final id = db.enqueueVideoJob(vid);   // còn PENDING
      expect(db.publishVideoJob(id), isFalse);
      expect(db.publishedAt(vid), isNull);
    });
  });

  group('đăng lại KHÔNG làm video nhảy lên đầu', () {
    test('publish lần hai giữ NGUYÊN mốc đầu tiên', () {
      final id = jobXong(vid);
      db.publishVideoJob(id);
      final lan1 = db.publishedAt(vid);

      // Admin cho chạy lại rồi duyệt lần nữa.
      db.retryVideoJob(id);
      db.claimVideoJob(worker: 'w2');
      db.completeVideoJob(id, worker: 'w2');
      db.publishVideoJob(id);

      expect(db.publishedAt(vid), lan1,
          reason: 'sửa chính tả rồi duyệt lại không biến nó thành video mới');
    });
  });

  group('video RIÊNG không bao giờ có mốc', () {
    test('video của người dùng không nhận mốc publish', () {
      final rieng = db.createVideo(
          title: 'riêng', channel: 'c', level: 'N5', youtubeId: 'ytP',
          ownerUserId: 1, official: false);
      seedDu(rieng);
      final id = jobXong(rieng);
      db.publishVideoJob(id);
      expect(db.publishedAt(rieng), isNull,
          reason: 'My Videos là của riêng người ta, không phải nội dung công khai');
    });
  });

  group('danh sách Video mới', () {
    test('rỗng khi chưa video nào được duyệt', () {
      expect(db.recentlyPublished(), isEmpty);
    });

    test('chỉ chứa video ĐÃ có mốc', () {
      final id = jobXong(vid);
      db.publishVideoJob(id);
      final ds = db.recentlyPublished();
      expect(ds, hasLength(1));
      expect(ds.first['id'], vid);
    });

    test('MỚI NHẤT đứng trước', () {
      final ids = <int>[];
      for (var i = 0; i < 3; i++) {
        final v = db.createVideo(
            title: 'v$i', channel: 'c', level: 'N5', youtubeId: 'yt$i',
            official: true);
        seedDu(v);
        db.publishVideoJob(jobXong(v));
        ids.add(v);
      }
      final ds = db.recentlyPublished().map((e) => e['id']).toList();
      // Cùng mili-giây thì phá hoà bằng id giảm dần — video thêm sau đứng trước.
      expect(ds.first, ids.last);
    });

    test('có TRẦN 20 video', () {
      for (var i = 0; i < 25; i++) {
        final v = db.createVideo(
            title: 'v$i', channel: 'c', level: 'N5', youtubeId: 'z$i',
            official: true);
        seedDu(v);
        db.publishVideoJob(jobXong(v));
      }
      expect(db.recentlyPublished().length, 20);
    });

    test('KHÔNG chứa video riêng tư', () {
      final rieng = db.createVideo(
          title: 'riêng', channel: 'c', level: 'N5', youtubeId: 'ytQ',
          ownerUserId: 1, official: false);
      seedDu(rieng);
      db.publishVideoJob(jobXong(rieng));
      expect(db.recentlyPublished().any((e) => e['id'] == rieng), isFalse);
    });

    test('KHÔNG chứa video bị ẩn', () {
      final id = jobXong(vid);
      db.publishVideoJob(id);
      // Không có setter công khai cho `hidden`; ẩn thẳng như admin vẫn làm.
      db.setConfig('noop', '1');
      db.hideVideoForTest(vid);
      expect(db.recentlyPublished().any((e) => e['id'] == vid), isFalse);
    });
  });

  group('video CŨ mang null, không bịa mốc', () {
    test('96 video cũ kiểu này vẫn đọc được, chỉ là không vào Video mới', () {
      final cu = db.createVideo(
          title: 'cũ', channel: 'c', level: 'N5', youtubeId: 'ytOld',
          official: true);
      expect(db.publishedAt(cu), isNull);
      expect(db.videosFor(null).any((e) => e['id'] == cu), isTrue,
          reason: 'vẫn nằm trong thư viện, chỉ vắng mặt ở Video mới');
    });
  });
}
