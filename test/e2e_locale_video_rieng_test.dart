// E2E: chọn ngôn ngữ → nhập video riêng → video mang ĐÚNG ngôn ngữ đó.
//
// Sếp hỏi hai câu và đòi bằng chứng, không phải đọc mã:
//   1. Chọn ngôn ngữ thì TOÀN BỘ app có đổi không?
//   2. Premium thêm video YouTube thì có được dịch sang ĐÚNG tiếng của họ không?
//
// Test này trả lời câu 2 ở tầng máy chủ, đi qua ĐÚNG cửa HTTP mà app gọi.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  ({int id, String jwt}) taoNguoiDung(String email, String lang) {
    final u = db.createUser(email, hashPassword('x'), lang, 'N5');
    return (id: u, jwt: signJwt({'sub': u, 'email': email}));
  }

  Future<Response> themVideo(String jwt, String yt) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x/videos'),
          headers: {
            'authorization': 'Bearer $jwt',
            'content-type': 'application/json',
          },
          body: jsonEncode({'youtube': yt, 'title': 'Bài học riêng'}))));

  // §17: ma trận E2E cho BỐN locale đang chạy.
  for (final loc in Db.kTiengDangBat) {
    test('E2E $loc · hồ sơ $loc ⇒ video riêng mang requested_locale=$loc',
        () async {
      final u = taoNguoiDung('$loc@x.app', loc);

      // A. ngôn ngữ hồ sơ là nguồn sự thật phía máy chủ
      expect(db.localeCuaNguoiDung(u.id), loc);

      // G. thêm video riêng qua ĐÚNG cửa app gọi
      final r = await themVideo(u.jwt, 'dQw4w9WgXcQ');
      // KHÔNG có đường thoát: nếu ở đây không 200 thì bằng chứng E2E vô giá
      // trị, và ta phải biết ngay chứ không phải test lặng lẽ xanh.
      expect(r.statusCode, 200,
          reason: 'nhập video riêng cho $loc phải thành công. '
              'Thân: ${await r.readAsString()}');

      // H. ngôn ngữ đích đã CHỐT, và chốt đúng
      final v = db.raw('SELECT id, requested_locale, owner_user_id '
              'FROM videos WHERE owner_user_id = ?', [u.id])
          .first;
      expect(v['requested_locale'], loc);
      expect(v['owner_user_id'], u.id);
    });
  }

  test('máy khách KHÔNG tự khai được ngôn ngữ đích', () async {
    final u = taoNguoiDung('a@x.app', 'my');
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/videos'),
        headers: {
          'authorization': 'Bearer ${u.jwt}',
          'content-type': 'application/json',
        },
        body: jsonEncode({
          'youtube': 'dQw4w9WgXcQ',
          'title': 't',
          // Máy khách cố ép sang tiếng khác — máy chủ phải bỏ qua.
          'requestedLocale': 'vi',
          'lang': 'vi',
        }))));
    expect(r.statusCode, 200);
    final v = db.raw('SELECT requested_locale FROM videos '
        'WHERE owner_user_id = ?', [u.id]).first;
    expect(v['requested_locale'], 'my',
        reason: 'ngôn ngữ đích phải suy từ hồ sơ, không nhận từ thân yêu cầu');
  });

  test('đổi ngôn ngữ hồ sơ KHÔNG làm hỏng video đã tạo', () async {
    final u = taoNguoiDung('b@x.app', 'my');
    final id = db.createVideo(
        title: 't', channel: 'c', level: 'N5', youtubeId: 'y',
        ownerUserId: u.id, requestedLocale: db.localeCuaNguoiDung(u.id));
    db.setNativeLang(u.id, 'id');
    expect(db.video(id)!['requested_locale'], 'my');
    expect(db.localeCuaNguoiDung(u.id), 'id');
  });

  test('si/bn/fil ĐÃ THU: từ chối ở cửa, và KHÔNG đổi ngôn ngữ hồ sơ', () async {
    // Chính sách đã đảo hai lần: từ chối (trước 5/9) → nhận (5/9) → từ chối
    // lại (27/9, sau khi thu chặng dịch về bốn tiếng).
    //
    // Điều test này canh chưa lần nào đổi: người dùng si/bn/fil KHÔNG được bị
    // lặng lẽ đổi sang tiếng khác. Khi bản dịch đang tới thì giữ lời hứa bằng
    // cách NHẬN; khi chặng dịch đã dừng thì giữ lời hứa bằng cách TỪ CHỐI ở
    // cửa — điều không bao giờ được phép là nhận rồi âm thầm dịch ra tiếng
    // khác, hoặc sửa ngôn ngữ hồ sơ của người ta cho vừa hệ thống.
    for (final loc in ['si', 'bn', 'fil']) {
      final u = taoNguoiDung('$loc@x.app', loc);
      expect(db.localeCuaNguoiDung(u.id), loc);
      final r = await themVideo(u.jwt, 'dQw4w9WgXcQ');
      expect(r.statusCode, 422,
          reason: '$loc đã thu — phải nói KHÔNG chứ không nhận rồi để chờ');
      expect(db.raw(
              'SELECT id FROM videos WHERE owner_user_id = ?', [u.id]),
          isEmpty);
      expect(db.localeCuaNguoiDung(u.id), loc,
          reason: 'từ chối video KHÔNG được kéo theo việc đổi tiếng hồ sơ');
    }
  });

  test('KHÔNG đăng nhập thì không nhập được video riêng', () async {
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/videos'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'youtube': 'dQw4w9WgXcQ', 'title': 't'}))));
    expect(r.statusCode, 401);
  });
}
