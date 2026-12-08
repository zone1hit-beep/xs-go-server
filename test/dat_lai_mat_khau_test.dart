// Vòng đời token đặt lại mật khẩu.
//
// Kênh GỬI THƯ chưa có (OWNER_ACTION_REQUIRED_EMAIL_PROVIDER), nhưng phần
// nguy hiểm nhất của tính năng này không nằm ở việc gửi — nó nằm ở token: một
// token dùng lại được, hết hạn mà vẫn nhận, hay lưu dạng trần trong DB, là
// một đường vào tài khoản người khác.
//
// Nên phần ấy phải xong và có test TRƯỚC, để đến lúc cắm kênh gửi vào thì
// không ai phải vừa dựng vừa nghĩ về bảo mật.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late int u;
  setUp(() {
    db = Db.open(':memory:');
    u = db.createUser('a@x.vn', hashPassword('placeholder-cu'), 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  test('token dùng được ĐÚNG MỘT LẦN', () {
    final t = db.createPasswordReset(u);
    expect(db.consumePasswordReset(t, hashPassword('placeholder-moi-1')), u);
    expect(db.consumePasswordReset(t, hashPassword('placeholder-moi-2')), isNull,
        reason: 'token dùng lại được là một đường vào tài khoản');
  });

  test('token HẾT HẠN không dùng được', () {
    final t = db.createPasswordReset(u, ttl: const Duration(seconds: -1));
    expect(db.consumePasswordReset(t, hashPassword('placeholder-moi-3')), isNull);
  });

  test('token BỊA không dùng được', () {
    for (final t in ['', 'rac', 'a' * 64]) {
      expect(db.consumePasswordReset(t, hashPassword('placeholder-x')), isNull);
    }
  });

  test('DB chỉ lưu BĂM, không lưu token trần', () {
    final t = db.createPasswordReset(u);
    final co = db.coTokenTranTrongDbChoTest(t);
    expect(co, isFalse,
        reason: 'lộ bản sao DB là lộ luôn mọi token đang sống');
  });

  test('đổi mật khẩu xong thì mật khẩu CŨ hết dùng được', () {
    final t = db.createPasswordReset(u);
    db.consumePasswordReset(t, hashPassword('placeholder-moi-4'));
    final row = db.userById(u)!;
    expect(verifyPassword('placeholder-cu', row['password'] as String), isFalse);
    expect(verifyPassword('placeholder-moi-4', row['password'] as String), isTrue);
  });

  test('đổi mật khẩu THU HỒI mọi phiên đang mở', () {
    final truoc = db.tokenVersion(u);
    final t = db.createPasswordReset(u);
    db.consumePasswordReset(t, hashPassword('placeholder-moi-5'));
    expect(db.tokenVersion(u), greaterThan(truoc),
        reason: 'người vừa đổi mật khẩu thường là người vừa bị chiếm tài khoản');
  });

  test('token của người này KHÔNG đổi được mật khẩu người kia', () {
    final v = db.createUser('b@x.vn', hashPassword('placeholder-b'), 'vi', 'N5');
    final t = db.createPasswordReset(u);
    expect(db.consumePasswordReset(t, hashPassword('placeholder-moi-6')), u,
        reason: 'phải trả về ĐÚNG chủ token');
    expect(verifyPassword('placeholder-b', db.userById(v)!['password'] as String),
        isTrue, reason: 'tài khoản kia không được đụng tới');
  });
}
