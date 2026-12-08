// Bảng điều hành: số THEO THỜI GIAN, không phải số đếm.
//
// `adminStats()` trả `users: 23`. Nó không nói tuần này tăng hay giảm, người
// mới có quay lại không, ai sắp bỏ. Một bảng chỉ có số đếm trả lời được "hiện
// có bao nhiêu" — còn câu cần hỏi là "đang tốt lên hay xấu đi".
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  const ngay = 86400000;
  final bayGio = DateTime.utc(2026, 9, 20, 12).millisecondsSinceEpoch;

  setUp(() => db = Db.open(':memory:'));

  int taoUser(String email, int tuoiNgay) {
    final id = db.createUser(email, 'x', 'vi', 'N5');
    db.raw('UPDATE users SET created_at = ? WHERE id = ?',
        [bayGio - tuoiNgay * ngay, id]);
    return id;
  }

  var _dem = 0;
  void xem(int uid, int truocNgay) {
    // `vkey` phải KHÁC nhau: (user_id, vkey) là khoá duy nhất, nên ba lượt
    // xem cùng một video của một người là MỘT hàng chứ không phải ba.
    db.raw(
        'INSERT INTO watch_history (user_id, vkey, last_seen) VALUES (?,?,?)',
        [uid, 'v${++_dem}', bayGio - truocNgay * ngay]);
  }

  group('hoạt động', () {
    test('DAU/WAU/MAU đếm người RIÊNG BIỆT, không đếm lượt xem', () {
      final a = taoUser('a@x', 40);
      xem(a, 0);
      xem(a, 0);
      xem(a, 0);
      final h = db.hoatDong(bayGioMs: bayGio);
      expect(h['dau'], 1, reason: 'ba lượt xem của MỘT người vẫn là một người');
    });

    test('người xem 10 ngày trước KHÔNG tính vào DAU nhưng có trong MAU', () {
      final a = taoUser('a@x', 40);
      xem(a, 10);
      final h = db.hoatDong(bayGioMs: bayGio);
      expect(h['dau'], 0);
      expect(h['wau'], 0);
      expect(h['mau'], 1);
    });

    test('chưa ai dùng thì độ dính là null, KHÔNG phải 0', () {
      expect(db.hoatDong(bayGioMs: bayGio)['doDinh'], isNull,
          reason: '"chưa ai dùng" khác hẳn "dùng rồi nhưng không quay lại" — '
              'trả 0 cho cả hai là xoá mất phân biệt đó');
    });
  });

  group('giữ chân', () {
    test('nhóm chưa đủ tuổi thì D7 là null, KHÔNG phải 0%', () {
      final a = taoUser('a@x', 2);
      xem(a, 1);
      final g = db.giuChan(soNhom: 14, bayGioMs: bayGio);
      final nhom = g.firstWhere((x) => x['soNguoi'] == 1);
      expect(nhom['d1'], isNotNull);
      expect(nhom['d7'], isNull,
          reason: 'nhóm mới 2 ngày tuổi chưa thể có D7; báo 0% là nói dối '
              'theo hướng bi quan, và sẽ làm người đọc tưởng app đang hỏng');
    });

    test('D1 tính đúng tỷ lệ', () {
      final a = taoUser('a@x', 10);
      final b = taoUser('b@x', 10);
      taoUser('c@x', 10);
      xem(a, 8);
      xem(b, 8);
      final g = db.giuChan(soNhom: 14, bayGioMs: bayGio);
      final nhom = g.firstWhere((x) => x['soNguoi'] == 3);
      expect(nhom['d1'], closeTo(2 / 3, 0.001));
    });

    test('nghỉ đúng ngày thứ N vẫn tính là còn ở lại', () {
      // Quay lại = có hoạt động TỪ ngày N trở đi. Đòi đúng ngày N thì một
      // người dùng đều đặn nhưng nghỉ hôm đó bị tính là đã bỏ, và con số tụt
      // vì lịch nghỉ chứ không vì sản phẩm.
      final a = taoUser('a@x', 10);
      xem(a, 2); // hoạt động ngày thứ 8, bỏ qua ngày 1 và 7
      final g = db.giuChan(soNhom: 14, bayGioMs: bayGio);
      final nhom = g.firstWhere((x) => x['soNguoi'] == 1);
      expect(nhom['d1'], 1.0);
      expect(nhom['d7'], 1.0);
    });

    test('ngày không ai đăng ký thì KHÔNG đẻ ra hàng rỗng', () {
      taoUser('a@x', 3);
      final g = db.giuChan(soNhom: 14, bayGioMs: bayGio);
      expect(g.every((x) => (x['soNguoi'] as int) > 0), isTrue,
          reason: 'hàng 0 người làm bảng dài ra mà không thêm thông tin');
    });
  });

  group('nhật ký thao tác', () {
    test('ghi rồi đọc lại được, mới nhất lên đầu', () {
      db.ghiNhatKy('xoa_video', email: 'a@x', doiTuong: 'video/1');
      db.ghiNhatKy('cap_quyen', email: 'a@x', doiTuong: 'user/2',
          chiTiet: 'bjt');
      final n = db.nhatKy();
      expect(n.length, 2);
      expect(n.first['hanh_dong'], 'cap_quyen');
    });

    test('chi tiết quá dài bị cắt, không làm phình bảng', () {
      db.ghiNhatKy('x', chiTiet: 'a' * 2000);
      expect((db.nhatKy().first['chi_tiet'] as String).length, 500);
    });
  });

  group('lỗi phía app', () {
    test('lỗi lặp GỘP theo vân tay, đếm số lần', () {
      for (var i = 0; i < 5; i++) {
        db.ghiLoiApp(nenTang: 'ios', man: 'Home', loi: 'Null check operator');
      }
      final l = db.loiApp();
      expect(l.length, 1,
          reason: 'lưu 5 dòng cho cùng một lỗi thì bảng đầy rác và lỗi thứ '
              'hai không ai thấy');
      expect(l.first['so_lan'], 5);
    });

    test('lỗi KHÁC màn là lỗi khác', () {
      db.ghiLoiApp(nenTang: 'ios', man: 'Home', loi: 'X');
      db.ghiLoiApp(nenTang: 'ios', man: 'Video', loi: 'X');
      expect(db.loiApp().length, 2);
    });

    test('xếp theo SỐ LẦN trước, không theo thời gian', () {
      db.ghiLoiApp(man: 'A', loi: 'hiếm');
      for (var i = 0; i < 3; i++) {
        db.ghiLoiApp(man: 'B', loi: 'hay gặp');
      }
      expect(db.loiApp().first['man'], 'B',
          reason: 'lỗi hay gặp nhất phải lên đầu — đó là câu cần hỏi');
    });
  });

  group('doanh thu', () {
    test('không có đơn nào vẫn trả về cấu trúc đầy đủ, không nổ', () {
      final d = db.doanhThu(bayGioMs: bayGio);
      expect(d['tongDon'], 0);
      expect(d['donGanDay'], isEmpty);
      expect(d['theoSanPham'], isEmpty);
    });
  });
}
