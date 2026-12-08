// Mã hoá TOTP secret khi nằm trong DB.
//
// Mã khôi phục băm một chiều là đủ — chỉ cần so khớp. TOTP secret thì KHÔNG:
// máy chủ phải đọc lại được nó để tính mã sáu số. Nên nó không thể băm, và nếu
// để trần thì bất kỳ ai cầm được bản sao DB — một file backup, một snapshot
// volume, một lần `sftp get` — đều tự sinh được mã hợp lệ và MFA thành vô nghĩa.
//
// Dùng AES-GCM của pointycastle chứ không tự chế: mã hoá tự chế là thứ trông
// đúng cho tới ngày nó không đúng, và không ai phát hiện ra ở giữa.
import 'package:test/test.dart';
import 'package:xs_go_server/secret_box.dart';

void main() {
  final khoa = SecretBox('khoa-thu-nghiem-dai-va-ngau-nhien-123456');

  group('vòng đi vòng về', () {
    test('mã hoá rồi giải ra đúng chuỗi ban đầu', () {
      const goc = 'JBSWY3DPEHPK3PXP';
      expect(khoa.mo(khoa.dong(goc)), goc);
    });

    test('chuỗi rỗng cũng chạy', () {
      expect(khoa.mo(khoa.dong('')), '');
    });

    test('bản mã KHÔNG chứa bản rõ', () {
      const goc = 'JBSWY3DPEHPK3PXP';
      expect(khoa.dong(goc).contains(goc), isFalse);
    });

    test('mã hoá CÙNG một chuỗi hai lần ra hai bản mã KHÁC nhau', () {
      // Nonce ngẫu nhiên mỗi lần. Nếu giống nhau thì nhìn DB là biết hai admin
      // dùng chung một secret, và tệ hơn là lộ cấu trúc.
      const goc = 'JBSWY3DPEHPK3PXP';
      expect(khoa.dong(goc), isNot(khoa.dong(goc)));
    });
  });

  group('chống sửa trộm', () {
    test('đổi một ký tự trong bản mã thì giải ra null, không ra rác', () {
      final bm = khoa.dong('JBSWY3DPEHPK3PXP');
      final hong = bm.substring(0, bm.length - 2) +
          (bm[bm.length - 2] == 'A' ? 'B' : 'A') + bm[bm.length - 1];
      expect(khoa.mo(hong), isNull);
    });

    test('khoá KHÁC thì không mở được', () {
      final bm = khoa.dong('JBSWY3DPEHPK3PXP');
      expect(SecretBox('mot-khoa-hoan-toan-khac-987654321').mo(bm), isNull);
    });

    test('rác thì trả null chứ không nổ', () {
      for (final r in ['', 'không-phải-base64', 'AAAA', '!!!']) {
        expect(khoa.mo(r), isNull);
      }
    });
  });

  group('khoá', () {
    test('cùng khoá thì mở được bản mã của phiên trước (giả lập restart)', () {
      final bm = SecretBox('khoa-on-dinh-abcdefghijklmnop').dong('BIMAT');
      // Máy chủ khởi động lại: đối tượng mới, cùng khoá.
      expect(SecretBox('khoa-on-dinh-abcdefghijklmnop').mo(bm), 'BIMAT');
    });
  });
}
