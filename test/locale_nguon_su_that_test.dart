// Ngôn ngữ của người dùng: MỘT nguồn sự thật, và không rơi ngầm về tiếng Việt.
//
// Đo được 2/9 trên mã production:
//   • `_supportedLangs` chỉ có {vi,id,my,ne,en,ja} — người dùng si/bn/fil bị
//     coi là "không hỗ trợ".
//   • `api.dart:1657` làm `if (!_supportedLangs.contains(lang)) lang = 'vi'`
//     — người Sri Lanka chọn සිංහල thì máy chủ ÂM THẦM trả tiếng Việt.
//   • Video riêng của Premium tạo xong KHÔNG lưu ngôn ngữ đích nào, nên đích
//     dịch phụ thuộc vào tham số từng lượt gọi của máy khách.
//
// Bốn khái niệm PHẢI tách: locale sản phẩm · locale nội dung khoá học ·
// locale dịch video công khai · locale dịch video riêng.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  test('BẢY locale sản phẩm, KHÔNG phải bốn', () {
    expect(Db.kLocaleSanPham,
        ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']);
  });

  test('CANH CỔNG: dịch video CÔNG KHAI vẫn ĐÚNG BỐN', () {
    expect(Db.kTiengDangBat, ['vi', 'my', 'ne', 'id']);
    for (final l in ['si', 'bn', 'fil']) {
      expect(Db.kTiengDangBat, isNot(contains(l)),
          reason: 'thêm $l vào đây sẽ nhân khối lượng dịch video lên 7/4');
    }
  });

  test('bốn khái niệm là bốn danh sách khác nhau', () {
    expect(Db.kLocaleSanPham.length, 7);
    expect(Db.kTiengDangBat.length, 4);
    // 27/9/2026: thu video RIÊNG về bốn theo `kTiengDich` — nhận video bằng
    // một tiếng mà chặng dịch đã dừng là để người ta chờ vô hạn.
    //
    // `kLocaleSanPham` KHÔNG thu theo, và đó là điều test này canh nhất: nó là
    // cửa nhận mã ngôn ngữ HỒ SƠ, thu nó thì người đã chọn සිංහල bị coi là mã
    // lạ — đúng lỗi đã đo 2/9.
    expect(Db.kLocaleVideoRieng.length, 4);
    expect(identical(Db.kLocaleSanPham, Db.kTiengDangBat), isFalse);
  });

  test('locale hợp lệ thì giữ nguyên, KHÔNG ép về tiếng Việt', () {
    for (final l in Db.kLocaleSanPham) {
      expect(Db.locHopLe(l), l, reason: '$l là locale sản phẩm hợp lệ');
    }
  });

  test('locale LẠ trả null để chỗ gọi tự quyết, không đoán bừa', () {
    expect(Db.locHopLe('zz'), isNull);
    expect(Db.locHopLe(''), isNull);
    expect(Db.locHopLe(null), isNull);
  });

  test('si/bn/fil là locale sản phẩm HỢP LỆ — không bị coi là lạ', () {
    for (final l in ['si', 'bn', 'fil']) {
      expect(Db.locHopLe(l), l,
          reason: 'người dùng $l chọn xong mà bị ép về vi là lỗi đã đo được');
    }
  });

  group('video riêng của Premium', () {
    int nguoiDung(String lang) {
      final u = db.createUser('u$lang@x.app', 'h', lang, 'N5');
      return u;
    }

    test('CHỐT ngôn ngữ đích lúc TẠO việc, lấy từ hồ sơ người dùng', () {
      final u = nguoiDung('my');
      final v = db.createVideo(
          title: 't', channel: 'c', level: 'N5', youtubeId: 'y1',
          ownerUserId: u, requestedLocale: db.localeCuaNguoiDung(u));
      expect(db.video(v)!['requested_locale'], 'my');
    });

    test('đổi ngôn ngữ hồ sơ KHÔNG làm hỏng việc đã tạo', () {
      final u = nguoiDung('my');
      final v = db.createVideo(
          title: 't', channel: 'c', level: 'N5', youtubeId: 'y2',
          ownerUserId: u, requestedLocale: db.localeCuaNguoiDung(u));
      db.setNativeLang(u, 'id');
      expect(db.video(v)!['requested_locale'], 'my',
          reason: 'đổi ngôn ngữ giữa chừng mà job đổi theo thì bản dịch nửa '
              'my nửa id — hỏng cả video');
      expect(db.localeCuaNguoiDung(u), 'id');
    });

    test('video tạo SAU khi đổi thì dùng ngôn ngữ MỚI', () {
      final u = nguoiDung('my');
      db.setNativeLang(u, 'ne');
      final v = db.createVideo(
          title: 't', channel: 'c', level: 'N5', youtubeId: 'y3',
          ownerUserId: u, requestedLocale: db.localeCuaNguoiDung(u));
      expect(db.video(v)!['requested_locale'], 'ne');
    });

    test('locale NGOÀI danh sách sản phẩm thì KHÔNG xếp hàng bừa', () {
      // si/bn/fil đã THU HỒI (27/9). Điều phải canh vẫn còn nguyên và không
      // phụ thuộc con số: một mã KHÔNG dịch được thì phải bị TỪ CHỐI ở cửa,
      // không được lặng lẽ dịch sang tiếng khác.
      nguoiDung('si');
      expect(Db.videoRiengDichDuoc('si'), isFalse,
          reason: 'chặng dịch đã dừng si — từ chối ở cửa còn hơn chờ vô hạn');
      expect(Db.videoRiengDichDuoc('th'), isFalse,
          reason: 'mã ngoài danh sách sản phẩm thì phải từ chối, không đoán');
      expect(Db.videoRiengDichDuoc(null), isFalse);
      expect(Db.videoRiengDichDuoc('my'), isTrue);
    });

    test('video riêng KHÔNG lọt vào danh sách công khai', () {
      final a = nguoiDung('vi');
      final b = db.createUser('b@x.app', 'h', 'vi', 'N5');
      final v = db.createVideo(
          title: 'riêng', channel: 'c', level: 'N5', youtubeId: 'y4',
          ownerUserId: a, requestedLocale: 'vi');
      final cuaB = db.communityVideos(b, lang: 'vi').map((r) => r['id']);
      expect(cuaB, isNot(contains(v)),
          reason: 'video riêng của A mà B thấy được là rò dữ liệu');
    });

    test('khoá cache gồm CẢ ngôn ngữ đích — không tái dùng my cho id', () {
      expect(db.khoaCacheDich('abc123', 'my'),
          isNot(db.khoaCacheDich('abc123', 'id')));
      expect(db.khoaCacheDich('abc123', 'my'),
          db.khoaCacheDich('abc123', 'my'));
    });
  });
}
