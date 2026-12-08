// Tên hiển thị — do người dùng tự đặt, không suy ra từ email.
//
// Lấy phần trước dấu @ làm tên là đoán, và đoán sai thì người ta thấy Trang chủ
// gọi mình bằng một chuỗi họ chưa từng chọn. Thà chào chung chung còn hơn gọi
// nhầm tên.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late int uid;

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('a@x.vn', hashPassword('pw'), 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  test('mới tạo thì CHƯA có tên — null, không phải chuỗi rỗng', () {
    expect(db.displayName(uid), isNull);
  });

  test('đặt rồi đọc lại được', () {
    expect(db.setDisplayName(uid, 'Hồng'), isTrue);
    expect(db.displayName(uid), 'Hồng');
  });

  test('cắt khoảng trắng thừa', () {
    db.setDisplayName(uid, '  Hồng  ');
    expect(db.displayName(uid), 'Hồng');
  });

  test('chuỗi rỗng XOÁ tên chứ không thành tên rỗng', () {
    db.setDisplayName(uid, 'Hồng');
    expect(db.setDisplayName(uid, '   '), isTrue);
    expect(db.displayName(uid), isNull,
        reason: 'tên rỗng làm lời chào thành "Xin chào, " — cụt lủn');
  });

  test('giữ được chữ có dấu và chữ ngoài Latin', () {
    for (final t in ['Nguyễn Hồng', 'မောင်မောင်', 'सुनिता', 'Budi Santoso', '日本語']) {
      db.setDisplayName(uid, t);
      expect(db.displayName(uid), t, reason: t);
    }
  });

  test('tên quá dài bị TỪ CHỐI, không cắt cụt', () {
    // Cắt cụt tạo ra một cái tên người ta không chọn; từ chối thì họ tự sửa.
    expect(db.setDisplayName(uid, 'x' * 200), isFalse);
    expect(db.displayName(uid), isNull);
  });

  test('60 ký tự vẫn nhận', () {
    expect(db.setDisplayName(uid, 'x' * 60), isTrue);
  });

  test('bỏ ký tự điều khiển — chống chèn xuống dòng vào lời chào', () {
    db.setDisplayName(uid, 'Hồng\nQuản trị viên');
    expect(db.displayName(uid)!.contains('\n'), isFalse);
  });

  test('KHÔNG đụng email/provider/quyền', () {
    final truoc = db.userById(uid)!;
    db.setDisplayName(uid, 'Hồng');
    final sau = db.userById(uid)!;
    for (final k in ['email', 'provider', 'role', 'password', 'disabled']) {
      expect(sau[k], truoc[k], reason: 'đổi tên không được đụng $k');
    }
  });

  test('người dùng không tồn tại thì trả false', () {
    expect(db.setDisplayName(999999, 'X'), isFalse);
  });

  test('mỗi người một tên riêng', () {
    final khac = db.createUser('b@x.vn', hashPassword('pw'), 'vi', 'N5');
    db.setDisplayName(uid, 'A');
    db.setDisplayName(khac, 'B');
    expect(db.displayName(uid), 'A');
    expect(db.displayName(khac), 'B');
  });
}
