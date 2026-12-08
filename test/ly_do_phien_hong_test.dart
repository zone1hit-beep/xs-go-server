// Vì sao người dùng bị đá ra? Ba lý do rất khác nhau với họ.
//
// Bản cũ: `authUserId` trả null cho MỌI kiểu hỏng, nên app chỉ nói được một
// câu chung "phiên đã hết hạn". Nhưng ba tình huống này khác hẳn nhau:
//
//   · chưa đăng nhập bao giờ      → mời đăng nhập
//   · token hết hạn sau 30 ngày   → đăng nhập lại, bình thường
//   · vừa đăng nhập ở máy khác    → "tài khoản đang dùng ở thiết bị khác"
//
// Câu thứ ba mà nói thành "hết hạn" thì người dùng tưởng app hỏng — và nếu
// thật sự có người khác vào được tài khoản, họ mất luôn dấu hiệu duy nhất.
import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';

void main() {
  test('không có header → CHUA_DANG_NHAP', () {
    expect(lyDoPhienHong(null, null), LyDoPhien.chuaDangNhap);
  });

  test('header không phải Bearer → CHUA_DANG_NHAP', () {
    expect(lyDoPhienHong('Basic abc', null), LyDoPhien.chuaDangNhap);
  });

  test('token giải mã không ra → TOKEN_HONG', () {
    expect(lyDoPhienHong('Bearer rac', null), LyDoPhien.tokenHong);
  });

  test('token đọc được nhưng phiên bản CŨ HƠN → THIẾT BỊ KHÁC', () {
    expect(lyDoPhienHong('Bearer x', (verToken: 3, verHienTai: 5)),
        LyDoPhien.thietBiKhac);
  });

  test('phiên bản khớp → không có lý do gì (còn hợp lệ)', () {
    expect(lyDoPhienHong('Bearer x', (verToken: 5, verHienTai: 5)), isNull);
  });

  test('token cũ KHÔNG có claim ver (hiểu là 0) vẫn dùng được khi ver=0', () {
    // Bản deploy không được đá ai ra.
    expect(lyDoPhienHong('Bearer x', (verToken: 0, verHienTai: 0)), isNull);
  });

  test('mã gửi cho app là chuỗi ỔN ĐỊNH', () {
    // App map mã này sang câu đã dịch; đổi mã là làm app cũ hiện chữ lạ.
    expect(LyDoPhien.thietBiKhac.ma, 'DEVICE_REPLACED');
    expect(LyDoPhien.chuaDangNhap.ma, 'LOGIN_REQUIRED');
    expect(LyDoPhien.tokenHong.ma, 'SESSION_INVALID');
  });
}
