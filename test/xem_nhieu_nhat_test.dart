// "Xem nhiều nhất" — gộp TOÀN CỤC, và không được rò video riêng.
//
// Mục này nguy hiểm hơn vẻ ngoài: nó gộp hành vi của MỌI người rồi đem ra
// trưng. Nếu bộ lọc lỏng tay một chỗ, video một học viên tự nhập — có thể là
// video gia đình — sẽ xuất hiện trên trang chủ của người lạ, kèm bằng chứng
// rằng nhiều người đã xem nó.
//
// Nên luật là: chỉ video CHÍNH THỨC, ĐÃ PUBLISH, KHÔNG ẨN, KHÔNG có chủ.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int u1, u2;
  setUp(() {
    db = Db.open(':memory:');
    u1 = db.createUser('a@x.vn', 'h', 'vi', 'N5');
    u2 = db.createUser('b@x.vn', 'h', 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  int chinhThuc(String yt, {bool publish = true, bool an = false}) {
    final v = db.createVideo(
        title: 'v-$yt', channel: 'c', level: 'N5', youtubeId: yt,
        official: true);
    if (publish) db.danhDauDaXuatBan(v);
    if (an) db.hideVideoForTest(v);
    return v;
  }

  void xem(int uid, int vid, {int lan = 1}) {
    for (var i = 0; i < lan; i++) {
      db.watchUpsert(uid, {
        'key': 'v$vid',
        'videoId': vid,
        'youtubeId': '',
        'title': 't',
        'channel': 'c',
        'level': 'N5',
        'posMs': 1000 * (i + 1),
        'durMs': 60000,
        'done': 0,
        'lastSeen': DateTime.now().millisecondsSinceEpoch + i,
      });
    }
  }

  List<int> top() => db.videoXemNhieuNhat().map((v) => v['id'] as int).toList();

  test('xếp theo SỐ NGƯỜI xem, không theo số lượt của một người', () {
    final a = chinhThuc('yt-a');
    final b = chinhThuc('yt-b');
    xem(u1, a, lan: 50);          // một người xem 50 lần
    xem(u1, b);
    xem(u2, b);                   // hai người khác nhau xem b
    expect(top().first, b,
        reason: 'một người bấm 50 lần không làm video đó phổ biến');
  });

  test('KHÔNG có video riêng của học viên', () {
    final rieng = db.createVideo(
        title: 'nhà tôi', channel: 'c', level: 'N5', youtubeId: 'yt-r',
        official: false, ownerUserId: u1, requestedLocale: 'vi');
    db.danhDauDaXuatBan(rieng);
    xem(u1, rieng, lan: 99);
    xem(u2, rieng, lan: 99);
    expect(top(), isNot(contains(rieng)));
  });

  test('KHÔNG có video chưa publish', () {
    final chua = chinhThuc('yt-c', publish: false);
    xem(u1, chua); xem(u2, chua);
    expect(top(), isNot(contains(chua)));
  });

  test('KHÔNG có video đã ẩn', () {
    final an = chinhThuc('yt-d', an: true);
    xem(u1, an); xem(u2, an);
    expect(top(), isNot(contains(an)));
  });

  test('chưa ai xem thì trả rỗng, không trả bừa', () {
    chinhThuc('yt-e');
    expect(top(), isEmpty, reason: 'không có dữ liệu thì nói không có');
  });

  test('giới hạn số lượng trả về', () {
    for (var i = 0; i < 12; i++) {
      final v = chinhThuc('yt-$i');
      xem(u1, v); xem(u2, v);
    }
    expect(db.videoXemNhieuNhat(gioiHan: 5), hasLength(5));
  });
}
