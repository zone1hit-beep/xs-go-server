// Yêu thích — dữ liệu THEO NGƯỜI DÙNG.
//
// Không đặt cờ boolean vào bảng `videos`: một video là của chung, còn việc ai
// thích nó là của riêng từng người. Nhét vào `videos` thì người này bấm tim là
// người kia thấy — và không có cách nào sửa mà không đổi schema lần nữa.
//
// Bảng riêng với khoá chính `(user_id, video_id)` làm việc bấm hai lần thành
// vô hại ở tầng dữ liệu, thay vì phải nhớ kiểm ở mọi chỗ gọi.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late int uidA, uidB, vid1, vid2;

  setUp(() {
    db = Db.open(':memory:');
    uidA = db.createUser('a@x.vn', hashPassword('pw'), 'vi', 'N5');
    uidB = db.createUser('b@x.vn', hashPassword('pw'), 'vi', 'N5');
    vid1 = db.createVideo(
        title: 'v1', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    vid2 = db.createVideo(
        title: 'v2', channel: 'c', level: 'N4', youtubeId: 'y2', official: true);
  });
  tearDown(() => db.dispose());

  group('thêm và bỏ', () {
    test('mới vào thì chưa thích gì', () {
      expect(db.favoriteVideoIds(uidA), isEmpty);
      expect(db.isFavorite(uidA, vid1), isFalse);
    });

    test('thích một video', () {
      expect(db.setFavorite(uidA, vid1, true), isTrue);
      expect(db.isFavorite(uidA, vid1), isTrue);
      expect(db.favoriteVideoIds(uidA), [vid1]);
    });

    test('bỏ thích', () {
      db.setFavorite(uidA, vid1, true);
      expect(db.setFavorite(uidA, vid1, false), isTrue);
      expect(db.isFavorite(uidA, vid1), isFalse);
    });

    test('thích HAI LẦN vẫn chỉ một bản ghi', () {
      // Bấm nhanh hai cái, hoặc mạng chập rồi client gửi lại.
      db.setFavorite(uidA, vid1, true);
      db.setFavorite(uidA, vid1, true);
      expect(db.favoriteVideoIds(uidA), [vid1]);
    });

    test('bỏ thích thứ chưa thích cũng không nổ', () {
      expect(db.setFavorite(uidA, vid1, false), isTrue);
      expect(db.favoriteVideoIds(uidA), isEmpty);
    });

    test('video không tồn tại thì từ chối', () {
      expect(db.setFavorite(uidA, 999999, true), isFalse);
    });
  });

  group('cách ly giữa người dùng', () {
    test('A thích KHÔNG làm B thích theo', () {
      db.setFavorite(uidA, vid1, true);
      expect(db.isFavorite(uidB, vid1), isFalse);
      expect(db.favoriteVideoIds(uidB), isEmpty);
    });

    test('A bỏ thích KHÔNG đụng danh sách của B', () {
      db.setFavorite(uidA, vid1, true);
      db.setFavorite(uidB, vid1, true);
      db.setFavorite(uidA, vid1, false);
      expect(db.isFavorite(uidB, vid1), isTrue);
    });

    test('mỗi người một danh sách riêng', () {
      db.setFavorite(uidA, vid1, true);
      db.setFavorite(uidB, vid2, true);
      expect(db.favoriteVideoIds(uidA), [vid1]);
      expect(db.favoriteVideoIds(uidB), [vid2]);
    });
  });

  group('video riêng tư', () {
    test('KHÔNG thích được video riêng của người khác', () {
      final riengB = db.createVideo(
          title: 'riêng B', channel: 'c', level: 'N5', youtubeId: 'yB',
          ownerUserId: uidB, official: false);
      expect(db.setFavorite(uidA, riengB, true), isFalse,
          reason: 'A không được chạm vào thư viện riêng của B, kể cả để thích');
      expect(db.isFavorite(uidA, riengB), isFalse);
    });

    test('thích được video riêng CỦA CHÍNH MÌNH', () {
      final riengA = db.createVideo(
          title: 'riêng A', channel: 'c', level: 'N5', youtubeId: 'yA',
          ownerUserId: uidA, official: false);
      expect(db.setFavorite(uidA, riengA, true), isTrue);
    });
  });

  group('xoá tài khoản dọn theo', () {
    test('xoá người dùng thì mục yêu thích đi theo', () {
      db.setFavorite(uidA, vid1, true);
      db.deleteUser(uidA);
      expect(db.favoriteVideoIds(uidA), isEmpty);
    });
  });

  group('thứ tự', () {
    test('thích gần nhất đứng trước', () {
      db.setFavorite(uidA, vid1, true);
      db.setFavorite(uidA, vid2, true);
      expect(db.favoriteVideoIds(uidA).first, vid2);
    });
  });
}
