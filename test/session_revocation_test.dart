// Thu hồi phiên: một tài khoản = một thiết bị đang hoạt động.
//
// Vì sao P0: JWT sống 30 NGÀY, không `jti`, không phiên bản. Máy bị mất hay
// token lọt ra thì cách duy nhất để cắt quyền là đổi `XSGO_JWT_SECRET` — mà
// làm thế là đăng xuất TOÀN BỘ người dùng. Không có nút nào ở giữa.
//
// Cột `users.token_version` đã tồn tại trên production (có tài khoản ở version
// 5) nhưng **không một dòng nào trong repo đọc hay ghi nó** — do một phiên bản
// cũ để lại. Nên phải thêm `_safeAddColumn`: trên production nó là lệnh rỗng,
// còn DB mới thì mới có cột.
//
// Tương thích ngược là bắt buộc: token cũ KHÔNG mang claim `ver`, phải hiểu là
// 0, và người dùng đang ở version 0 vẫn dùng tiếp được — deploy không được
// đá ai ra khỏi app.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late int uid;

  setUp(() {
    db = Db.open(':memory:');
    uid = db.createUser('a@b.c', hashPassword('MatKhau!123'), 'vi', 'N5');
  });

  tearDown(() => db.dispose());

  group('cột và giá trị mặc định', () {
    test('người dùng mới bắt đầu ở version 0', () {
      expect(db.tokenVersion(uid), 0);
    });

    test('tăng version thì trả về giá trị MỚI', () {
      expect(db.bumpTokenVersion(uid), 1);
      expect(db.bumpTokenVersion(uid), 2);
      expect(db.tokenVersion(uid), 2);
    });

    test('người dùng không tồn tại thì trả 0, không nổ', () {
      expect(db.tokenVersion(999999), 0);
    });
  });

  group('token cũ vẫn sống sau khi deploy', () {
    test('JWT KHÔNG có claim ver được hiểu là 0', () {
      final cu = signJwt({'sub': uid, 'email': 'a@b.c'});
      final claims = verifyJwt(cu)!;
      expect(claims['ver'], isNull);
      expect(db.sessionValid(uid, claims), isTrue,
          reason: 'người dùng đang ở version 0 — token cũ phải còn dùng được');
    });

    test('token cũ CHẾT sau khi tài khoản đăng nhập ở máy khác', () {
      final cu = signJwt({'sub': uid, 'email': 'a@b.c'});
      db.bumpTokenVersion(uid);
      expect(db.sessionValid(uid, verifyJwt(cu)!), isFalse);
    });
  });

  group('một tài khoản một thiết bị', () {
    test('máy B đăng nhập thì máy A bị đẩy ra', () {
      final mayA = signJwt({'sub': uid, 'email': 'a@b.c', 'ver': 0});
      final verB = db.bumpTokenVersion(uid);
      final mayB = signJwt({'sub': uid, 'email': 'a@b.c', 'ver': verB});

      expect(db.sessionValid(uid, verifyJwt(mayB)!), isTrue);
      expect(db.sessionValid(uid, verifyJwt(mayA)!), isFalse);
    });

    test('máy A đăng nhập LẠI thì tới lượt máy B bị đẩy ra', () {
      final verB = db.bumpTokenVersion(uid);
      final mayB = signJwt({'sub': uid, 'email': 'a@b.c', 'ver': verB});
      final verA = db.bumpTokenVersion(uid);
      final mayA = signJwt({'sub': uid, 'email': 'a@b.c', 'ver': verA});

      expect(db.sessionValid(uid, verifyJwt(mayA)!), isTrue);
      expect(db.sessionValid(uid, verifyJwt(mayB)!), isFalse);
    });

    test('hai lần đăng nhập gần như CÙNG LÚC: chỉ token mới nhất sống', () {
      // Đua nhau đăng nhập không được để lại HAI phiên cùng hợp lệ.
      final v1 = db.bumpTokenVersion(uid);
      final v2 = db.bumpTokenVersion(uid);
      expect(v2, greaterThan(v1));
      expect(db.sessionValid(uid, {'ver': v1}), isFalse);
      expect(db.sessionValid(uid, {'ver': v2}), isTrue);
    });

    test('người dùng KHÁC không bị ảnh hưởng', () {
      final khac = db.createUser('x@y.z', hashPassword('MatKhau!123'), 'vi', 'N5');
      db.bumpTokenVersion(uid);
      expect(db.sessionValid(khac, {'ver': 0}), isTrue);
    });
  });

  group('ép đăng xuất', () {
    test('thu hồi làm mọi token hiện có mất hiệu lực', () {
      final ver = db.bumpTokenVersion(uid);
      final tok = signJwt({'sub': uid, 'email': 'a@b.c', 'ver': ver});
      expect(db.sessionValid(uid, verifyJwt(tok)!), isTrue);

      db.revokeSessions(uid);
      expect(db.sessionValid(uid, verifyJwt(tok)!), isFalse);
    });

    test('thu hồi rồi đăng nhập lại thì dùng được tiếp', () {
      db.revokeSessions(uid);
      final ver = db.bumpTokenVersion(uid);
      expect(db.sessionValid(uid, {'ver': ver}), isTrue);
    });
  });

  group('không nhận claim ver bịa', () {
    test('ver cao hơn DB cũng KHÔNG được chấp nhận', () {
      // Chữ ký JWT đã chặn việc bịa, nhưng phép so sánh phải là BẰNG chứ không
      // phải "đủ lớn" — nếu không, một lỗi rò secret thành quyền vĩnh viễn.
      expect(db.sessionValid(uid, {'ver': 999}), isFalse);
    });

    test('ver không phải số thì coi như 0', () {
      expect(db.sessionValid(uid, {'ver': 'rác'}), isTrue,
          reason: 'người dùng ở version 0 nên rác → 0 vẫn khớp');
      db.bumpTokenVersion(uid);
      expect(db.sessionValid(uid, {'ver': 'rác'}), isFalse);
    });
  });
}
