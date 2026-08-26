// TOTP (RFC 6238) cho tài khoản Admin.
//
// Không tự nghĩ ra số để kiểm: dùng thẳng **vector chuẩn trong RFC 6238**.
// Một cài đặt TOTP sai vẫn sinh ra sáu chữ số trông rất thuyết phục và vẫn
// khớp với chính nó, nên chỉ có vector ngoài mới chứng minh được là nó đúng —
// và đúng ở đây nghĩa là app Google Authenticator của Owner đọc được.
import 'package:test/test.dart';
import 'package:xs_go_server/totp.dart';

void main() {
  // RFC 6238 Appendix B: secret ASCII "12345678901234567890", HMAC-SHA1.
  const seed = '12345678901234567890';

  group('vector chuẩn RFC 6238 (8 chữ số)', () {
    final vectors = {
      59: '94287082',
      1111111109: '07081804',
      1111111111: '14050471',
      1234567890: '89005924',
      2000000000: '69279037',
      20000000000: '65353130',
    };
    vectors.forEach((t, mong) {
      test('T=$t → $mong', () {
        expect(totpAt(seed.codeUnits, t, digits: 8), mong);
      });
    });
  });

  group('sáu chữ số — cái Google Authenticator dùng', () {
    test('luôn ra ĐÚNG 6 chữ số, kể cả khi có số 0 đứng đầu', () {
      for (var t = 0; t < 3000; t += 137) {
        final code = totpAt(seed.codeUnits, t);
        expect(code.length, 6, reason: 'T=$t ra "$code"');
        expect(int.tryParse(code), isNotNull);
      }
    });

    test('đổi theo mỗi bước 30 giây', () {
      expect(totpAt(seed.codeUnits, 0), totpAt(seed.codeUnits, 29));
      expect(totpAt(seed.codeUnits, 0), isNot(totpAt(seed.codeUnits, 30)));
    });
  });

  group('kiểm mã', () {
    test('mã đúng ở đúng thời điểm thì qua', () {
      final code = totpAt(seed.codeUnits, 1000);
      expect(verifyTotp(seed.codeUnits, code, now: 1000), isTrue);
    });

    test('CHẤP NHẬN lệch một bước — đồng hồ điện thoại hiếm khi khớp tuyệt đối', () {
      final code = totpAt(seed.codeUnits, 1000);
      expect(verifyTotp(seed.codeUnits, code, now: 1000 + 30), isTrue);
      expect(verifyTotp(seed.codeUnits, code, now: 1000 - 30), isTrue);
    });

    test('lệch HAI bước thì từ chối — cửa sổ rộng là cửa sổ cho kẻ khác', () {
      final code = totpAt(seed.codeUnits, 1000);
      expect(verifyTotp(seed.codeUnits, code, now: 1000 + 90), isFalse);
    });

    test('mã sai thì từ chối', () {
      expect(verifyTotp(seed.codeUnits, '000000', now: 1000),
          totpAt(seed.codeUnits, 1000) == '000000');
    });

    test('mã rác không làm nổ', () {
      for (final rac in ['', 'abcdef', '12345', '1234567', '  ']) {
        expect(verifyTotp(seed.codeUnits, rac, now: 1000), isFalse);
      }
    });

    test('mã có khoảng trắng/gạch vẫn đọc được — người ta gõ tay', () {
      final code = totpAt(seed.codeUnits, 1000);
      final gian = '${code.substring(0, 3)} ${code.substring(3)}';
      expect(verifyTotp(seed.codeUnits, gian, now: 1000), isTrue);
    });
  });

  group('base32 — để quét được bằng QR', () {
    test('khớp vector RFC 4648', () {
      expect(base32Encode('f'.codeUnits), 'MY======');
      expect(base32Encode('fo'.codeUnits), 'MZXQ====');
      expect(base32Encode('foo'.codeUnits), 'MZXW6===');
      expect(base32Encode('foob'.codeUnits), 'MZXW6YQ=');
      expect(base32Encode('fooba'.codeUnits), 'MZXW6YTB');
      expect(base32Encode('foobar'.codeUnits), 'MZXW6YTBOI======');
    });

    test('giải mã ngược lại đúng chuỗi ban đầu', () {
      for (final s in ['f', 'fo', 'foo', 'foob', 'fooba', 'foobar']) {
        expect(base32Decode(base32Encode(s.codeUnits)), s.codeUnits);
      }
    });
  });

  group('sinh secret', () {
    test('đủ dài để không dò được', () {
      final s = newTotpSecret();
      expect(base32Decode(s).length, greaterThanOrEqualTo(20));
    });

    test('mỗi lần một khác', () {
      expect(newTotpSecret(), isNot(newTotpSecret()));
    });

    test('chỉ chứa ký tự base32 hợp lệ', () {
      expect(RegExp(r'^[A-Z2-7]+=*$').hasMatch(newTotpSecret()), isTrue);
    });
  });

  group('URI cho QR', () {
    test('đúng khuôn otpauth mà app xác thực đọc được', () {
      final uri = totpUri(secret: 'JBSWY3DPEHPK3PXP', account: 'admin@xsgo.app');
      expect(uri, startsWith('otpauth://totp/'));
      expect(uri, contains('secret=JBSWY3DPEHPK3PXP'));
      expect(uri, contains('XS%20GO'));
    });
  });
}
