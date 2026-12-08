// Admin sửa được metadata video mà KHÔNG cần ai mở SQL.
//
// Sếp quản trị bằng iPhone. Mỗi trường phải sửa được qua giao diện, và mỗi
// lượt sửa phải chỉ đụng đúng trường được gửi — gửi thiếu một trường không
// được biến nó thành rỗng. Đó là cách người ta mất mô tả của 200 video chỉ vì
// một màn hình sửa tiêu đề.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int v;
  setUp(() {
    db = Db.open(':memory:');
    v = db.createVideo(
        title: 'gốc', channel: 'kênh gốc', level: 'N5', youtubeId: 'yt1',
        official: true);
  });
  tearDown(() => db.dispose());

  Map<String, dynamic> lay() => db.video(v)!;

  test('sửa từng trường một', () {
    db.adminUpdateVideo(v, title: 'mới');
    expect(lay()['title'], 'mới');
    db.adminUpdateVideo(v, description: 'Bài học về chào hỏi');
    expect(lay()['description'], 'Bài học về chào hỏi');
    db.adminUpdateVideo(v, category: 'hội thoại');
    expect(lay()['category'], 'hội thoại');
    db.adminUpdateVideo(v, topic: 'chào hỏi');
    expect(lay()['topic'], 'chào hỏi');
    db.adminUpdateVideo(v, tags: 'N5,chào hỏi,cơ bản');
    expect(lay()['tags'], 'N5,chào hỏi,cơ bản');
  });

  test('KHÔNG gửi trường nào thì trường đó GIỮ NGUYÊN', () {
    // Đây là chỗ dễ mất dữ liệu nhất: một màn hình sửa tiêu đề gửi thiếu mô tả
    // và xoá sạch mô tả của mọi video nó chạm vào.
    db.adminUpdateVideo(v, description: 'giữ tôi', tags: 'a,b');
    db.adminUpdateVideo(v, title: 'chỉ đổi tiêu đề');
    expect(lay()['description'], 'giữ tôi');
    expect(lay()['tags'], 'a,b');
    expect(lay()['channel'], 'kênh gốc');
  });

  test('đặt về RỖNG được, khi cố ý gửi chuỗi rỗng', () {
    db.adminUpdateVideo(v, description: 'có');
    db.adminUpdateVideo(v, description: '');
    expect(lay()['description'], '');
  });

  test('publish / gỡ publish', () {
    expect(lay()['published_at'], isNull);
    db.datXuatBan(v, true);
    expect(lay()['published_at'], isNotNull);
    db.datXuatBan(v, false);
    expect(lay()['published_at'], isNull,
        reason: 'gỡ publish phải đưa video ra khỏi mọi mục công khai');
  });

  test('cờ mục trang chủ: featured / anime / discovery độc lập nhau', () {
    db.datMucTrangChu(v, featured: true);
    expect(lay()['is_featured'], 1);
    expect(lay()['is_anime'], 0);
    db.datMucTrangChu(v, anime: true);
    expect(lay()['is_featured'], 1, reason: 'đặt cờ này không được xoá cờ kia');
    expect(lay()['is_anime'], 1);
    db.datMucTrangChu(v, featured: false);
    expect(lay()['is_featured'], 0);
    expect(lay()['is_anime'], 1);
  });

  test('cấp độ chỉ nhận N5..N1', () {
    for (final n in ['N5', 'N4', 'N3', 'N2', 'N1']) {
      db.adminUpdateVideo(v, level: n);
      expect(lay()['level'], n);
    }
    db.adminUpdateVideo(v, level: 'N9');
    expect(lay()['level'], 'N1', reason: 'cấp độ lạ bị bỏ qua, giữ giá trị cũ');
  });

  test('video RIÊNG của học viên không sửa được cờ trang chủ', () {
    final u = db.createUser('u@x.vn', 'h', 'vi', 'N5');
    final r = db.createVideo(
        title: 'riêng', channel: 'c', level: 'N5', youtubeId: 'yt2',
        official: false, ownerUserId: u, requestedLocale: 'vi');
    db.datMucTrangChu(r, featured: true);
    expect(db.video(r)!['is_featured'], 0,
        reason: 'đưa video riêng lên trang chủ là rò dữ liệu người khác');
  });
}
