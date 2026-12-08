// Đặt lại mật khẩu — cơ chế đã xong, kênh gửi thì chưa.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';
import 'package:xs_go_server/totp.dart';

void main() {
  late Db db;
  late int uid;

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('a@x.vn', hashPassword('MatKhauCu!123'), 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  test('token đủ dài để không dò được', () {
    expect(db.createPasswordReset(uid).length, greaterThanOrEqualTo(32));
  });

  test('mỗi lần một token khác', () {
    expect(db.createPasswordReset(uid), isNot(db.createPasswordReset(uid)));
  });

  test('DB lưu BĂM, không lưu token trần', () {
    final t = db.createPasswordReset(uid);
    // Bảng rò ra thì kẻ đọc được vẫn không đặt lại được mật khẩu của ai.
    expect(db.consumePasswordReset(hashRecoveryCode(t), 'x'), isNull);
  });

  test('token đúng thì đổi được mật khẩu', () {
    final t = db.createPasswordReset(uid);
    expect(db.consumePasswordReset(t, hashPassword('MatKhauMoi!456')), uid);
    final u = db.userById(uid)!;
    expect(verifyPassword('MatKhauMoi!456', u['password'] as String), isTrue);
    expect(verifyPassword('MatKhauCu!123', u['password'] as String), isFalse);
  });

  test('DÙNG MỘT LẦN — token đã tiêu thì trượt', () {
    final t = db.createPasswordReset(uid);
    expect(db.consumePasswordReset(t, hashPassword('MatKhauMoi!456')), uid);
    expect(db.consumePasswordReset(t, hashPassword('Khac!789')), isNull);
  });

  test('token HẾT HẠN thì trượt', () {
    final t = db.createPasswordReset(uid, ttl: const Duration(seconds: -1));
    expect(db.consumePasswordReset(t, hashPassword('MatKhauMoi!456')), isNull);
  });

  test('yêu cầu token MỚI thì token cũ chết', () {
    final cu = db.createPasswordReset(uid);
    db.createPasswordReset(uid);
    expect(db.consumePasswordReset(cu, hashPassword('MatKhauMoi!456')), isNull);
  });

  test('token bịa thì trượt', () {
    expect(db.consumePasswordReset('BAY-GIO-BIA-RA', hashPassword('x')), isNull);
  });

  test('đổi mật khẩu xong thì THU HỒI mọi phiên', () {
    // Nếu không, kẻ đã vào được bằng mật khẩu cũ vẫn ngồi yên trong tài khoản
    // và việc đặt lại mật khẩu chẳng để làm gì.
    final truoc = db.tokenVersion(uid);
    final t = db.createPasswordReset(uid);
    db.consumePasswordReset(t, hashPassword('MatKhauMoi!456'));
    expect(db.tokenVersion(uid), greaterThan(truoc));
  });

  test('dọn token hết hạn', () {
    db.createPasswordReset(uid, ttl: const Duration(seconds: -1));
    expect(db.prunePasswordResets(), greaterThanOrEqualTo(1));
  });
}
