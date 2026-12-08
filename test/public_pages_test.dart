// Trang công khai mà App Store / Google Play trỏ tới (Support URL, Privacy
// Policy URL). Chính sách bảo mật phải khớp với app thật: app có AdMob ở gói
// Free nên không được ghi "không có quảng cáo / không dùng Advertising ID".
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

  Future<Response> get(String path) => Future.sync(
      () => api(Request('GET', Uri.parse('http://localhost$path'))));

  test('/support là trang hỗ trợ riêng và có email liên hệ', () async {
    final response = await get('/support');
    final body = await response.readAsString();
    expect(response.statusCode, 200);
    expect(body, contains('Hỗ trợ XS GO'));
    expect(body, contains('mailto:'));
  });

  test('chính sách bảo mật công bố quảng cáo AdMob và mã quảng cáo', () async {
    final response = await get('/privacy');
    final body = await response.readAsString();
    expect(response.statusCode, 200);
    expect(body, contains('AdMob'));
    expect(body, contains('IDFA'));
    expect(body, isNot(contains('ứng dụng không có quảng cáo')));
    expect(body, isNot(contains('Singapore')));
  });
}
