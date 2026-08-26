// MFA cho Admin — lưu trữ, ghi danh, khôi phục.
//
// Nguyên tắc chi phối mọi thứ dưới đây: **Owner không được tự khoá mình ra
// ngoài.** MFA làm sai cách thì mất điện thoại = mất quyền admin, và cách sửa
// duy nhất là mở DB production lúc nửa đêm. Nên: mã khôi phục có từ đầu, chúng
// dùng một lần, và MFA chỉ bật khi đã chứng minh được là đọc mã thành công.
import 'dart:io';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';
import 'package:xs_go_server/totp.dart';

void main() {
  late Db db;
  late int uid;

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('ad@x.vn', hashPassword('MatKhau!123'), 'vi', 'N5');
    db.setRole(uid, 'admin');
  });

  tearDown(() => db.dispose());

  group('ghi danh', () {
    test('chưa ghi danh thì MFA TẮT', () {
      expect(db.mfaEnabled(uid), isFalse);
      expect(db.totpSecret(uid), isNull);
    });

    test('bắt đầu ghi danh thì có secret NHƯNG CHƯA bật', () {
      final s = db.beginMfaEnrollment(uid);
      expect(s, isNotEmpty);
      expect(db.totpSecret(uid), s);
      expect(db.mfaEnabled(uid), isFalse,
          reason: 'chưa chứng minh đọc được mã thì chưa được bật');
    });

    test('xác nhận bằng mã ĐÚNG thì mới bật', () {
      final s = db.beginMfaEnrollment(uid);
      final ma = totpAt(base32Decode(s), 1000);
      expect(db.confirmMfaEnrollment(uid, ma, now: 1000), isTrue);
      expect(db.mfaEnabled(uid), isTrue);
    });

    test('mã SAI thì KHÔNG bật — nếu không Owner tự khoá mình', () {
      db.beginMfaEnrollment(uid);
      expect(db.confirmMfaEnrollment(uid, '000000', now: 1000), isFalse);
      expect(db.mfaEnabled(uid), isFalse);
    });

    test('ghi danh lại thì secret ĐỔI', () {
      final a = db.beginMfaEnrollment(uid);
      final b = db.beginMfaEnrollment(uid);
      expect(a, isNot(b));
    });
  });

  group('kiểm mã lúc đăng nhập', () {
    setUp(() {
      final s = db.beginMfaEnrollment(uid);
      db.confirmMfaEnrollment(uid, totpAt(base32Decode(s), 1000), now: 1000);
    });

    test('mã đúng thì qua', () {
      final s = db.totpSecret(uid)!;
      expect(db.verifyMfa(uid, totpAt(base32Decode(s), 2000), now: 2000), isTrue);
    });

    test('mã sai thì trượt', () {
      expect(db.verifyMfa(uid, '000000', now: 2000), isFalse);
    });

    test('KHÔNG dùng lại được mã vừa dùng (chống phát lại)', () {
      final s = db.totpSecret(uid)!;
      final ma = totpAt(base32Decode(s), 2000);
      expect(db.verifyMfa(uid, ma, now: 2000), isTrue);
      expect(db.verifyMfa(uid, ma, now: 2000), isFalse,
          reason: 'mã sống 30 giây — ai đọc trộm được là dùng lại ngay');
    });

    test('mã của bước SAU vẫn dùng được', () {
      final s = base32Decode(db.totpSecret(uid)!);
      db.verifyMfa(uid, totpAt(s, 2000), now: 2000);
      expect(db.verifyMfa(uid, totpAt(s, 2060), now: 2060), isTrue);
    });
  });

  group('mã khôi phục', () {
    late List<String> ma;

    setUp(() {
      final s = db.beginMfaEnrollment(uid);
      db.confirmMfaEnrollment(uid, totpAt(base32Decode(s), 1000), now: 1000);
      ma = db.issueRecoveryCodes(uid);
    });

    test('sinh ra một nắm mã', () {
      expect(ma.length, greaterThanOrEqualTo(8));
    });

    test('DB lưu BĂM, không lưu mã trần', () {
      for (final m in ma) {
        expect(db.recoveryCodeHashes(uid).contains(m), isFalse,
            reason: 'mã khôi phục là mật khẩu dùng một lần — phải băm');
      }
    });

    test('mã khôi phục dùng được thay cho OTP', () {
      expect(db.useRecoveryCode(uid, ma.first), isTrue);
    });

    test('mỗi mã CHỈ dùng được một lần', () {
      expect(db.useRecoveryCode(uid, ma.first), isTrue);
      expect(db.useRecoveryCode(uid, ma.first), isFalse);
    });

    test('các mã khác vẫn dùng được sau khi một mã bị tiêu', () {
      db.useRecoveryCode(uid, ma.first);
      expect(db.useRecoveryCode(uid, ma[1]), isTrue);
    });

    test('mã bịa thì trượt', () {
      expect(db.useRecoveryCode(uid, 'AAAA-AAAA'), isFalse);
    });

    test('không phân biệt hoa thường và dấu gạch — người ta gõ tay', () {
      final m = ma.first.toLowerCase().replaceAll('-', ' ');
      expect(db.useRecoveryCode(uid, m), isTrue);
    });

    test('cấp lại mã thì mã CŨ chết hết', () {
      final moi = db.issueRecoveryCodes(uid);
      expect(db.useRecoveryCode(uid, ma.first), isFalse);
      expect(db.useRecoveryCode(uid, moi.first), isTrue);
    });
  });

  group('tắt MFA', () {
    test('tắt thì xoá sạch secret lẫn mã khôi phục', () {
      final s = db.beginMfaEnrollment(uid);
      db.confirmMfaEnrollment(uid, totpAt(base32Decode(s), 1000), now: 1000);
      db.issueRecoveryCodes(uid);

      db.disableMfa(uid);
      expect(db.mfaEnabled(uid), isFalse);
      expect(db.totpSecret(uid), isNull);
      expect(db.recoveryCodeHashes(uid), isEmpty);
    });
  });

  _canhMaHoa();

  group('người dùng thường', () {
    test('MFA chỉ dành cho admin — người thường không bật được', () {
      final thuong = db.createUser('u@x.vn', hashPassword('MatKhau!123'), 'vi', 'N5');
      expect(() => db.beginMfaEnrollment(thuong), throwsA(isA<StateError>()));
    });
  });
}

/// Cột trong DB KHÔNG được chứa secret ở dạng đọc được.
void _canhMaHoa() {
  group('mã hoá at-rest', () {
    late Db db;
    late int uid;

    setUp(() {
      db = Db.open(':memory:');
      uid = db.createUser('ad2@x.vn', hashPassword('MatKhau!123'), 'vi', 'N5');
      db.setRole(uid, 'admin');
    });
    tearDown(() => db.dispose());

    test('cột totp_secret KHÔNG chứa bản rõ', () {
      final s = db.beginMfaEnrollment(uid);
      final tho = db.rawTotpSecret(uid)!;
      expect(tho, isNot(s),
          reason: 'ai cầm được bản sao DB là tự sinh được mã hợp lệ');
      expect(tho.contains(s), isFalse);
    });

    test('nhưng máy chủ vẫn đọc lại được để kiểm mã', () {
      final s = db.beginMfaEnrollment(uid);
      expect(db.totpSecret(uid), s);
    });

    test('vẫn kiểm được mã sau khi MỞ LẠI DB (giả lập restart)', () {
      // Ổ nhớ thật, để chứng minh nó sống qua lần khởi động sau.
      final f = '${Directory.systemTemp.path}/xsgo_mfa_'
          '${DateTime.now().microsecondsSinceEpoch}.db';
      var d = Db.open(f);
      final u = d.createUser('r@x.vn', hashPassword('MatKhau!123'), 'vi', 'N5');
      d.setRole(u, 'admin');
      final s = d.beginMfaEnrollment(u);
      d.confirmMfaEnrollment(u, totpAt(base32Decode(s), 1000), now: 1000);
      d.dispose();

      d = Db.open(f);
      expect(d.mfaEnabled(u), isTrue);
      expect(d.verifyMfa(u, totpAt(base32Decode(s), 2000), now: 2000), isTrue);
      d.dispose();
      File(f).deleteSync();
    });
  });
}
