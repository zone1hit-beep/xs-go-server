// Xoá video phải dọn theo các bản ghi yêu thích.
//
// `video_favorites` không có khoá ngoại tới `videos` (thêm FK vào bảng đang có
// phải dựng lại bảng, không phải thay đổi thêm-mới-thuần). Nên phải dọn tay.
//
// `videos.id` CÓ `AUTOINCREMENT`, nên SQLite không tái dùng id — nguy cơ video
// mới thừa hưởng tim của video cũ KHÔNG áp dụng ở đây. (Đã kiểm, vì nếu thiếu
// AUTOINCREMENT thì đó mới là lỗi nặng.)
//
// Vấn đề còn lại nhỏ hơn nhưng có thật: `favoriteVideoIds` trả về id của video
// đã bị xoá. Client đếm số mục Yêu thích theo danh sách đó, nên người dùng thấy
// con số không khớp với số thẻ hiện ra — và rác cứ tích lại theo thời gian.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late int uid;

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('a@x.vn', hashPassword('pw'), 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  test('admin xoá video thì tim đi theo', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    db.setFavorite(uid, v, true);
    expect(db.favoriteVideoIds(uid), [v]);

    db.adminDeleteVideo(v);
    expect(db.favoriteVideoIds(uid), isEmpty);
  });

  test('người dùng tự xoá video RIÊNG thì tim cũng đi theo', () {
    final rieng = db.createVideo(
        title: 'riêng', channel: 'c', level: 'N5', youtubeId: 'yP',
        ownerUserId: uid, official: false);
    db.setFavorite(uid, rieng, true);
    expect(db.deleteVideo(rieng, uid), 1);
    expect(db.favoriteVideoIds(uid), isEmpty);
  });

  test('xoá hàng loạt cũng dọn theo', () {
    final a = db.createVideo(
        title: 'a', channel: 'c', level: 'N5', youtubeId: 'ya', official: true);
    final b = db.createVideo(
        title: 'b', channel: 'c', level: 'N5', youtubeId: 'yb', official: true);
    db.setFavorite(uid, a, true);
    db.setFavorite(uid, b, true);
    db.adminDeleteVideos([a, b]);
    expect(db.favoriteVideoIds(uid), isEmpty);
    expect(db.orphanFavoriteCount(), 0);
  });

  test('xoá video của MỘT người không đụng tim của người khác', () {
    final khac = db.createUser('b@x.vn', hashPassword('pw'), 'vi', 'N5');
    final v1 = db.createVideo(
        title: 'v1', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    final v2 = db.createVideo(
        title: 'v2', channel: 'c', level: 'N5', youtubeId: 'y2', official: true);
    db.setFavorite(uid, v1, true);
    db.setFavorite(khac, v2, true);

    db.adminDeleteVideo(v1);
    expect(db.favoriteVideoIds(uid), isEmpty);
    expect(db.favoriteVideoIds(khac), [v2]);
  });

  test('KHÔNG còn bản ghi mồ côi nào sau khi xoá', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    db.setFavorite(uid, v, true);
    db.deleteVideo(v, uid);
    expect(db.orphanFavoriteCount(), 0);
  });

  test('id KHÔNG bị tái dùng (AUTOINCREMENT) — canh cho chắc', () {
    // Nếu ai đó bỏ AUTOINCREMENT trong tương lai thì bản ghi mồ côi lập tức
    // thành lỗi nặng, nên canh luôn tính chất này.
    final cu = db.createVideo(
        title: 'cũ', channel: 'c', level: 'N5', youtubeId: 'y1', official: true);
    db.adminDeleteVideo(cu);
    final moi = db.createVideo(
        title: 'mới', channel: 'c', level: 'N5', youtubeId: 'y2', official: true);
    expect(moi, greaterThan(cu));
  });
}
