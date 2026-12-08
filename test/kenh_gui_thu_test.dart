// Lớp gửi thư: sếp chỉ cắm credential, không ai phải viết thêm logic.
//
// Chưa có nhà cung cấp nào được cấu hình, và đó là trạng thái ĐÚNG lúc này.
// Nhưng phần quanh nó phải xong trước: nếu để tới lúc có credential mới dựng,
// người ta sẽ vừa dựng vừa vội, và cái vội ấy rơi đúng vào đường đặt lại mật
// khẩu — chỗ không được phép cẩu thả.
import 'package:test/test.dart';
import 'package:xs_go_server/mail.dart';

void main() {
  test('chưa cấu hình gì → TẮT, và nói rõ vì sao', () {
    final k = KenhThu.tuMoiTruong(const {});
    expect(k.sanSang, isFalse);
    expect(k.lyDo, contains('chưa cấu hình'));
  });

  test('gửi khi chưa sẵn sàng thì TỪ CHỐI, không im lặng nuốt', () async {
    final k = KenhThu.tuMoiTruong(const {});
    final r = await k.gui(toi: 'a@x.vn', tieuDe: 't', than: 'n');
    expect(r.ok, isFalse);
    expect(r.lyDo, isNotEmpty,
        reason: 'nuốt lặng lẽ nghĩa là người dùng chờ mãi một lá thư không tới');
  });

  test('SMTP đủ khoá → sẵn sàng', () {
    final k = KenhThu.tuMoiTruong(const {
      'XSGO_MAIL_KIEU': 'smtp',
      'XSGO_MAIL_HOST': 'smtp.example.com',
      'XSGO_MAIL_USER': 'u',
      'XSGO_MAIL_PASS': 'p',
      'XSGO_MAIL_FROM': 'no-reply@xsgo.app',
    });
    expect(k.sanSang, isTrue);
    expect(k.kieu, 'smtp');
  });

  test('THIẾU một khoá → KHÔNG sẵn sàng, và nói THIẾU CÁI GÌ', () {
    final k = KenhThu.tuMoiTruong(const {
      'XSGO_MAIL_KIEU': 'smtp',
      'XSGO_MAIL_HOST': 'smtp.example.com',
    });
    expect(k.sanSang, isFalse);
    expect(k.lyDo, contains('XSGO_MAIL_USER'));
  });

  test('API HTTP cũng dùng được, không phải viết lại gì', () {
    final k = KenhThu.tuMoiTruong(const {
      'XSGO_MAIL_KIEU': 'http',
      'XSGO_MAIL_URL': 'https://api.example.com/send',
      'XSGO_MAIL_TOKEN': 't',
      'XSGO_MAIL_FROM': 'no-reply@xsgo.app',
    });
    expect(k.sanSang, isTrue);
    expect(k.kieu, 'http');
  });

  test('kiểu lạ thì TẮT, không đoán', () {
    final k = KenhThu.tuMoiTruong(const {'XSGO_MAIL_KIEU': 'chim-bo-cau'});
    expect(k.sanSang, isFalse);
    expect(k.lyDo, contains('chim-bo-cau'));
  });

  test('trạng thái KHÔNG bao giờ lộ mật khẩu', () {
    final k = KenhThu.tuMoiTruong(const {
      'XSGO_MAIL_KIEU': 'smtp',
      'XSGO_MAIL_HOST': 'h', 'XSGO_MAIL_USER': 'u',
      'XSGO_MAIL_PASS': 'mat-khau-that', 'XSGO_MAIL_FROM': 'f@x.vn',
    });
    final s = k.trangThai().toString();
    expect(s, isNot(contains('mat-khau-that')));
    expect(s, contains('smtp'));
  });

  test('chế độ THỬ gửi vào sổ, không ra ngoài', () async {
    final k = KenhThu.tuMoiTruong(const {
      'XSGO_MAIL_KIEU': 'thu',
      'XSGO_MAIL_FROM': 'f@x.vn',
    });
    expect(k.sanSang, isTrue);
    final r = await k.gui(toi: 'a@x.vn', tieuDe: 'chào', than: 'nội dung');
    expect(r.ok, isTrue);
    expect(k.hopThuThu.single['toi'], 'a@x.vn');
  });
}
