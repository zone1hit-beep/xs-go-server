// `/app-ads.txt` — tệp AdMob crawler đọc để xác nhận ai được bán quảng cáo.
//
// Đây là tệp CÔNG KHAI theo thiết kế: IAB đặt ra app-ads.txt để bất kỳ ai
// cũng đọc được và đối chiếu. `pub-...` trong đó là định danh nhà xuất bản,
// không phải bí mật — giấu nó đi thì tệp mất tác dụng.
//
// Ba thứ crawler xét, và sai một là nó bỏ qua cả tệp:
//   · HTTP 200, KHÔNG chuyển hướng
//   · Content-Type là text/plain
//   · nội dung đúng từng ký tự
//
// Nên test này khoá cả ba, thay vì chỉ kiểm "route có tồn tại".
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late Handler api;
  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> goi([Map<String, String>? headers]) => Future.sync(() =>
      api(Request('GET', Uri.parse('http://x/app-ads.txt'), headers: headers)));

  test('trả 200, KHÔNG chuyển hướng', () async {
    final r = await goi();
    expect(r.statusCode, 200);
    expect(r.headers['location'], isNull,
        reason: 'crawler bỏ qua tệp nếu bị chuyển hướng');
  });

  test('nội dung ĐÚNG TỪNG KÝ TỰ', () async {
    expect(await (await goi()).readAsString(),
        'google.com, pub-5170851841867165, DIRECT, f08c47fec0942fa0\n');
  });

  test('Content-Type là text/plain utf-8', () async {
    final ct = (await goi()).headers['content-type'] ?? '';
    expect(ct, contains('text/plain'));
    expect(ct.toLowerCase(), contains('utf-8'));
    expect(ct, isNot(contains('html')));
  });

  test('KHÔNG cần đăng nhập', () async {
    // Không header nào cả, và cả với token rác — crawler không có tài khoản.
    expect((await goi()).statusCode, 200);
    expect((await goi({'authorization': 'Bearer rac'})).statusCode, 200);
  });

  test('KHÔNG đụng vào /terms', () async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/terms'))));
    expect(r.statusCode, 200);
    expect((r.headers['content-type'] ?? ''), contains('text/html'));
  });

  test('chỉ một dòng, kết thúc bằng xuống dòng', () async {
    final s = await (await goi()).readAsString();
    expect(s.trim().split('\n'), hasLength(1));
    expect(s.endsWith('\n'), isTrue,
        reason: 'tệp text theo chuẩn thì kết bằng newline');
  });
}
