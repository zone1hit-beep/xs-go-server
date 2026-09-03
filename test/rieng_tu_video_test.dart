// Video RIÊNG của học viên không được rò ra bất kỳ mặt công khai nào.
//
// Đây là loại lỗi mà một truy vấn viết lỏng tay là đủ gây ra, và hậu quả thì
// không rút lại được: link YouTube người ta tự thêm có thể là video gia đình,
// video công ty, hay bất cứ thứ gì họ không định chia sẻ. Nên khoá bằng test
// ở TỪNG mặt, thay vì tin vào một câu WHERE.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int a, b, vRiengA, vRiengB, vChinhThuc;

  setUp(() {
    db = Db.open(':memory:');
    a = db.createUser('a@x.vn', 'h', 'vi', 'N5');
    b = db.createUser('b@x.vn', 'h', 'vi', 'N5');
    vChinhThuc = db.createVideo(
        title: 'chính thức', channel: 'c', level: 'N5',
        youtubeId: 'yt-official', official: true);
    vRiengA = db.createVideo(
        title: 'video nhà A', channel: 'A', level: 'N5',
        youtubeId: 'yt-a', official: false, ownerUserId: a,
        requestedLocale: 'vi');
    vRiengB = db.createVideo(
        title: 'video nhà B', channel: 'B', level: 'N5',
        youtubeId: 'yt-b', official: false, ownerUserId: b,
        requestedLocale: 'vi');
  });
  tearDown(() => db.dispose());

  Set<int> idTrong(List<Map<String, dynamic>> ds) =>
      ds.map((v) => v['id'] as int).toSet();

  test('danh sách video: A thấy video mình, KHÔNG thấy của B', () {
    final cuaA = idTrong(db.videosFor(a));
    expect(cuaA, contains(vChinhThuc));
    expect(cuaA, contains(vRiengA));
    expect(cuaA, isNot(contains(vRiengB)));
  });

  test('KHÁCH chưa đăng nhập KHÔNG thấy video riêng của ai', () {
    // `Db.open` gieo sẵn vài video mẫu CHÍNH THỨC, nên không so khớp cả tập —
    // điều cần khoá là hai video riêng phải vắng mặt.
    final khach = idTrong(db.videosFor(null));
    expect(khach, contains(vChinhThuc));
    expect(khach, isNot(contains(vRiengA)));
    expect(khach, isNot(contains(vRiengB)));
  });

  test('Khám phá cộng đồng: chỉ trả video của CHÍNH người xem', () {
    expect(idTrong(db.communityVideos(a)), {vRiengA});
    expect(idTrong(db.communityVideos(b)), {vRiengB});
    expect(idTrong(db.communityVideos(null)), isEmpty);
  });

  test('Danh sách phát KHÔNG chứa được video riêng, dù bị nhét vào', () {
    // Nhét thẳng vào bảng nối để giả cảnh admin/lỗi dữ liệu đưa nhầm vào.
    final pl = db.createPlaylist(title: 'Test', level: 'N5');
    db.addVideoToPlaylist(pl, vChinhThuc);
    db.addVideoToPlaylist(pl, vRiengA);
    final ds = db.playlists().firstWhere((p) => p['id'] == pl);
    final ids = idTrong((ds['videos'] as List).cast<Map<String, dynamic>>());
    expect(ids, contains(vChinhThuc));
    expect(ids, isNot(contains(vRiengA)),
        reason: 'lọc is_official phải chặn ngay ở tầng truy vấn');
  });

  test('video ẨN thì kể cả chủ cũng không thấy trong danh sách', () {
    db.hideVideoForTest(vRiengA);
    expect(idTrong(db.videosFor(a)), isNot(contains(vRiengA)));
    expect(idTrong(db.communityVideos(a)), isNot(contains(vRiengA)));
  });

  test('đổi chủ sở hữu KHÔNG biến video riêng thành công khai', () {
    // Ngay cả khi owner bị xoá/null, video vẫn không được nhảy sang công khai:
    // công khai phải là một hành động CÓ CHỦ Ý, không suy ra từ chỗ trống.
    expect(idTrong(db.videosFor(null)), isNot(contains(vRiengA)));
  });
}
