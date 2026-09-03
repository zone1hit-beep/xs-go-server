// Một người = một tài khoản, dù đăng nhập bằng đường nào.
//
// Lỗi thật: `upsertSocial` cũ làm `UPDATE users SET provider=?, provider_id=?`
// nên gắn nhà cung cấp thứ hai sẽ GỠ MẤT cái thứ nhất. Người dùng đăng nhập
// Apple hôm nay, Google ngày mai, rồi Apple ngày kia — lần thứ ba không còn
// khớp gì nữa nên tạo TÀI KHOẢN MỚI, và toàn bộ tiến độ, từ đã lưu, video
// riêng, quyền đã mua đều nằm lại ở tài khoản cũ.
//
// Mất quyền đã mua là loại lỗi người dùng không tự sửa được và cũng không tha
// thứ. Nên một tài khoản phải giữ được NHIỀU danh tính cùng lúc.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  Map<String, dynamic> social(String p, String pid, String mail) =>
      db.upsertSocial(
          provider: p, providerId: pid, email: mail, emailVerified: true);

  test('email/mật khẩu rồi Google CÙNG email → CÙNG một tài khoản', () {
    final uid = db.createUser('x@gmail.com', 'h', 'vi', 'N5');
    final u = social('google', 'g-1', 'x@gmail.com');
    expect(u['id'], uid, reason: 'không được tạo tài khoản thứ hai');
  });

  test('CA THẬT: Apple rồi Google rồi Apple lại — vẫn một tài khoản', () {
    final a1 = social('apple', 'ap-1', 'x@gmail.com');
    final g = social('google', 'g-1', 'x@gmail.com');
    expect(g['id'], a1['id'], reason: 'gắn thêm, không thay thế');
    final a2 = social('apple', 'ap-1', 'x@gmail.com');
    expect(a2['id'], a1['id'],
        reason: 'đây là chỗ bản cũ đẻ ra tài khoản trùng');
  });

  test('mỗi danh tính chỉ thuộc MỘT tài khoản', () {
    final u1 = social('google', 'g-1', 'a@gmail.com');
    // Cùng providerId nhưng email khác (nhà cung cấp đổi email của tài khoản)
    final u2 = social('google', 'g-1', 'b@gmail.com');
    expect(u2['id'], u1['id'], reason: 'nhận theo danh tính, không theo email');
  });

  test('email KHÔNG xác minh thì KHÔNG gộp', () {
    final uid = db.createUser('y@gmail.com', 'h', 'vi', 'N5');
    final u = db.upsertSocial(
        provider: 'google', providerId: 'g-9', email: 'y@gmail.com',
        emailVerified: false);
    expect(u['id'], isNot(uid),
        reason: 'chưa xác minh mà gộp là mở đường chiếm tài khoản');
  });

  test('tài khoản bị KHOÁ không nhận thêm danh tính', () {
    final uid = db.createUser('z@gmail.com', 'h', 'vi', 'N5');
    db.setUserDisabled(uid, true);
    social('google', 'g-2', 'z@gmail.com');
    expect(db.userIdTheoDanhTinh('google', 'g-2'), isNull,
        reason: 'gắn được là mở lối vào tài khoản đã khoá');
  });

  test('dữ liệu CŨ (provider trên bảng users) vẫn nhận ra được', () {
    // Người dùng đã đăng nhập social TRƯỚC bản này: danh tính của họ nằm ở cột
    // cũ. Không nhận ra thì bản vá này tự tạo ra đúng thứ nó đi sửa.
    final u = social('apple', 'ap-cu', 'old@gmail.com');
    db.xoaBangDanhTinhChoTest();
    final lai = social('apple', 'ap-cu', 'old@gmail.com');
    expect(lai['id'], u['id']);
  });

  test('giữ nguyên tiến độ và quyền đã mua khi gắn thêm danh tính', () {
    final uid = db.createUser('keep@gmail.com', 'h', 'vi', 'N5');
    db.grantEntitlement(uid, 'video_monthly');
    final u = social('google', 'g-3', 'keep@gmail.com');
    expect(u['id'], uid);
    expect(db.userEntitlements(uid), contains('video_monthly'));
  });
}
