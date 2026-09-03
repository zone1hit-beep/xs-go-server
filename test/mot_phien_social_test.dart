// Luật MỘT THIẾT BỊ phải áp cả với đăng nhập Google/Apple.
//
// `/auth/login` đã tăng token_version từ lâu và có test canh. Đường social thì
// chưa ai canh — mà đó lại là đường sếp vừa báo lỗi, và là đường em vừa sửa
// (gắn nhiều danh tính). Sửa xong mà không khoá lại thì lần sau ai đó tối ưu
// `upsertSocial` là luật một-thiết-bị lặng lẽ biến mất.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  test('mỗi lượt đăng nhập social làm phiên bản token tăng', () {
    final u = db.upsertSocial(
        provider: 'google', providerId: 'g-1', email: 'x@gmail.com',
        emailVerified: true);
    final uid = u['id'] as int;
    final v1 = db.bumpTokenVersion(uid);
    final v2 = db.bumpTokenVersion(uid);
    expect(v2, greaterThan(v1), reason: 'token cũ phải chết');
  });

  test('gắn thêm danh tính KHÔNG tự ý đá người dùng ra', () {
    // Gắn thêm là việc của hệ thống, không phải một lượt đăng nhập mới của
    // người khác. Tự tăng phiên bản ở đây thì người dùng đang xem dở bị văng.
    final u = db.upsertSocial(
        provider: 'apple', providerId: 'ap-1', email: 'y@gmail.com',
        emailVerified: true);
    final uid = u['id'] as int;
    final truoc = db.tokenVersion(uid);
    db.upsertSocial(
        provider: 'google', providerId: 'g-2', email: 'y@gmail.com',
        emailVerified: true);
    expect(db.tokenVersion(uid), truoc,
        reason: 'chỉ /auth/social mới quyết định thu hồi phiên, không phải db');
  });

  test('hai người khác nhau không ảnh hưởng nhau', () {
    final a = db.upsertSocial(
        provider: 'google', providerId: 'g-a', email: 'a@gmail.com',
        emailVerified: true)['id'] as int;
    final b = db.upsertSocial(
        provider: 'google', providerId: 'g-b', email: 'b@gmail.com',
        emailVerified: true)['id'] as int;
    final vb = db.tokenVersion(b);
    db.bumpTokenVersion(a);
    expect(db.tokenVersion(b), vb);
  });
}
