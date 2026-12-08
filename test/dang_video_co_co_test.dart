// Đăng video chính thức phải nhận được CỜ TRANG CHỦ ngay lúc đăng.
//
// Sếp báo 20/9 sau khi cài bản QA lên iPhone thật: "khi a đăng thì có mục
// đăng vào anime nữa". Trước đây cờ Anime/Nổi bật/Khám phá chỉ bật được khi
// SỬA một video đã tồn tại — nghĩa là đăng xong phải tìm lại video vừa đăng
// rồi sửa, hai bước cho một việc.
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
  late String adminJwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    // Không hỏi YouTube thật: test không được phụ thuộc mạng.
    api = buildRouter(db, Ai(), Asr(),
        ytInfoOverride: (_) async => const YtInfo(true)).call;
  });
  tearDown(() => db.dispose());

  Future<Map<String, dynamic>> dang(Map<String, dynamic> b) async {
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/admin/videos'),
        headers: {
          'authorization': 'Bearer $adminJwt',
          'content-type': 'application/json',
        },
        body: jsonEncode(b))));
    return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
  }

  test('đăng kèm cờ Anime thì video ra đời đã là Anime', () async {
    final v = await dang({
      'youtube': 'https://youtu.be/aaaaaaaaaaa',
      'title': 'Phim hoạt hình',
      'level': 'N5',
      'anime': true,
    });
    expect(v['anime'], isTrue, reason: 'cờ anime gửi lúc đăng bị bỏ qua');
    expect(v['featured'], isFalse);
    expect(v['discovery'], isFalse);
  });

  test('đăng kèm Nổi bật + Khám phá', () async {
    final v = await dang({
      'youtube': 'https://youtu.be/bbbbbbbbbbb',
      'title': 'Bài mới',
      'level': 'N4',
      'featured': true,
      'discovery': true,
    });
    expect(v['featured'], isTrue);
    expect(v['discovery'], isTrue);
    expect(v['anime'], isFalse);
  });

  test('đăng HÀNG LOẠT kèm cờ Anime: mọi video trong lô đều vào Anime', () async {
    // Một bộ anime là một loạt tập. Nếu cờ chỉ có ở đường đăng-từng-cái thì
    // đăng 24 tập là 24 lượt đi tìm lại video vừa đăng.
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/admin/videos/bulk'),
        headers: {
          'authorization': 'Bearer $adminJwt',
          'content-type': 'application/json',
        },
        body: jsonEncode({
          'text': 'https://youtu.be/ddddddddddd\nhttps://youtu.be/eeeeeeeeeee',
          'level': 'N5',
          'anime': true,
        }))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    final them = b['added'] as List;
    expect(them.length, 2);
    for (final v in them) {
      final chi = db.video((v as Map)['id'] as int)!;
      expect(chi['is_anime'], 1, reason: 'video trong lô không được gắn cờ');
    }
  });

  test('không gửi cờ nào thì video vẫn sạch cờ — không đổi hành vi cũ', () async {
    final v = await dang({
      'youtube': 'https://youtu.be/ccccccccccc',
      'title': 'Bài thường',
      'level': 'N5',
    });
    expect(v['anime'], isFalse);
    expect(v['featured'], isFalse);
    expect(v['discovery'], isFalse);
  });
}
