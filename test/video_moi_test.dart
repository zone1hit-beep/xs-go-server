// "Video mới" — theo `published_at`, và không được rò gì.
//
// HOME-09. Cùng loại rủi ro với "Xem nhiều nhất": đây là mục trên trang chủ,
// nên bất cứ thứ gì lọt vào đều hiện ra trước mặt người lạ.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int u;
  setUp(() {
    db = Db.open(':memory:');
    u = db.createUser('a@x.vn', 'h', 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  List<int> moi() => db.recentlyPublished().map((v) => v['id'] as int).toList();

  test('chỉ video ĐÃ publish', () {
    final chua = db.createVideo(
        title: 'chưa', channel: 'c', level: 'N5', youtubeId: 'y1',
        official: true);
    final roi = db.createVideo(
        title: 'rồi', channel: 'c', level: 'N5', youtubeId: 'y2',
        official: true);
    db.danhDauDaXuatBan(roi);
    expect(moi(), contains(roi));
    expect(moi(), isNot(contains(chua)));
  });

  test('KHÔNG có video riêng, dù đã publish', () {
    final rieng = db.createVideo(
        title: 'nhà tôi', channel: 'c', level: 'N5', youtubeId: 'y3',
        official: false, ownerUserId: u, requestedLocale: 'vi');
    db.danhDauDaXuatBan(rieng);
    expect(moi(), isNot(contains(rieng)));
  });

  test('KHÔNG có video ẩn', () {
    final an = db.createVideo(
        title: 'ẩn', channel: 'c', level: 'N5', youtubeId: 'y4',
        official: true);
    db.danhDauDaXuatBan(an);
    db.hideVideoForTest(an);
    expect(moi(), isNot(contains(an)));
  });

  test('mới nhất đứng trước', () {
    final a = db.createVideo(
        title: 'a', channel: 'c', level: 'N5', youtubeId: 'y5', official: true);
    final b = db.createVideo(
        title: 'b', channel: 'c', level: 'N5', youtubeId: 'y6', official: true);
    db.danhDauDaXuatBan(a);
    db.danhDauDaXuatBan(b);
    final ds = moi();
    expect(ds.indexOf(b), lessThan(ds.indexOf(a)),
        reason: 'cùng mốc thì id lớn hơn (mới hơn) đứng trước');
  });
}
