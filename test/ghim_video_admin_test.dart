// Ghim video + tự sắp thứ tự trong Admin.
//
// Đây là METADATA QUẢN TRỊ RIÊNG. Sếp dặn rõ: KHÔNG dùng lại `featured`,
// `published_at`, thứ tự của học viên, hay Yêu thích của học viên — và ghim
// KHÔNG được đổi thứ tự nhìn thấy trong app học viên.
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
  late String hocVienJwt;
  late Set<int> cuaToi;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    final hv = db.createUser('hv@xsgo.app', 'x', 'vi', 'N5');
    hocVienJwt = signJwt({'sub': hv, 'email': 'hv@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
    cuaToi = <int>{};
  });
  tearDown(() => db.dispose());

  Future<Response> post(String p, Map<String, dynamic> b, {String? jwt}) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x$p'),
          headers: {
            if (jwt != null) 'authorization': 'Bearer $jwt',
            'content-type': 'application/json',
          },
          body: jsonEncode(b))));

  /// Chỉ giữ những video test này tạo ra: DB mở sẵn có vài video mẫu, và một
  /// phép so tuyệt đối sẽ vỡ vì lý do không liên quan đến điều đang kiểm.

  Future<List<int>> thuTuAdmin() async {
    final r = await Future.sync(() => api(Request(
        'GET', Uri.parse('http://x/admin/videos'),
        headers: {'authorization': 'Bearer $adminJwt'})));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return [
      for (final v in b['videos'] as List)
        if (cuaToi.contains((v as Map)['id'] as int)) v['id'] as int
    ];
  }

  int v(String t) {
    final id = db.createVideo(
        title: t, channel: 'c', level: 'N5', youtubeId: t, official: true);
    cuaToi.add(id);
    return id;
  }

  test('ghim một video thì nó lên ĐẦU danh sách', () async {
    final a = v('a');
    final b = v('b');
    final c = v('c');
    expect(await thuTuAdmin(), [c, b, a], reason: 'mặc định: mới nhất trước');
    expect((await post('/admin/videos/$a/pin', {'pinned': true}, jwt: adminJwt))
        .statusCode, 200);
    expect(await thuTuAdmin(), [a, c, b]);
  });

  test('ghim nhiều video: giữ đúng thứ tự ghim', () async {
    final a = v('a');
    final b = v('b');
    final c = v('c');
    for (final id in [b, a]) {
      await post('/admin/videos/$id/pin', {'pinned': true}, jwt: adminJwt);
    }
    expect(await thuTuAdmin(), [b, a, c],
        reason: 'ghim sau thì xếp sau, trong nhóm đã ghim');
  });

  test('kéo video thứ 3 lên đầu', () async {
    final a = v('a');
    final b = v('b');
    final c = v('c');
    for (final id in [a, b, c]) {
      await post('/admin/videos/$id/pin', {'pinned': true}, jwt: adminJwt);
    }
    expect(await thuTuAdmin(), [a, b, c]);
    final r = await post('/admin/videos/pin-order', {'ids': [c, a, b]},
        jwt: adminJwt);
    expect(r.statusCode, 200);
    expect(await thuTuAdmin(), [c, a, b]);
  });

  test('thứ tự CÒN NGUYÊN sau khi mở lại (đọc từ máy chủ, không từ máy)',
      () async {
    final a = v('a');
    final b = v('b');
    for (final id in [a, b]) {
      await post('/admin/videos/$id/pin', {'pinned': true}, jwt: adminJwt);
    }
    await post('/admin/videos/pin-order', {'ids': [b, a]}, jwt: adminJwt);
    // Dựng lại router = mở Admin từ máy khác.
    api = buildRouter(db, Ai(), Asr()).call;
    expect(await thuTuAdmin(), [b, a]);
  });

  test('bỏ ghim thì về đúng chỗ cũ, không xáo trộn nhóm còn lại', () async {
    final a = v('a');
    final b = v('b');
    final c = v('c');
    for (final id in [a, b]) {
      await post('/admin/videos/$id/pin', {'pinned': true}, jwt: adminJwt);
    }
    expect(await thuTuAdmin(), [a, b, c]);
    await post('/admin/videos/$a/pin', {'pinned': false}, jwt: adminJwt);
    expect(await thuTuAdmin(), [b, c, a],
        reason: 'a về nhóm chưa ghim, xếp theo thứ tự thường (id DESC)');
  });

  test('ghim hai lần liên tiếp KHÔNG đẻ hai chỗ', () async {
    final a = v('a');
    v('b');
    await post('/admin/videos/$a/pin', {'pinned': true}, jwt: adminJwt);
    await post('/admin/videos/$a/pin', {'pinned': true}, jwt: adminJwt);
    expect((await thuTuAdmin()).where((x) => x == a).length, 1);
  });

  test('sắp thứ tự KHÔNG được để lọt video chưa ghim', () async {
    final a = v('a');
    final b = v('b');
    await post('/admin/videos/$a/pin', {'pinned': true}, jwt: adminJwt);
    final r = await post('/admin/videos/pin-order', {'ids': [b, a]},
        jwt: adminJwt);
    expect(r.statusCode, 400,
        reason: 'sắp thứ tự cho video chưa ghim là lệnh mâu thuẫn');
  });

  test('hai lượt sắp thứ tự đồng thời: kết quả vẫn 1..n, không trùng số',
      () async {
    final ids = [for (var i = 0; i < 5; i++) v('v$i')];
    for (final id in ids) {
      await post('/admin/videos/$id/pin', {'pinned': true}, jwt: adminJwt);
    }
    await Future.wait([
      post('/admin/videos/pin-order', {'ids': ids.reversed.toList()},
          jwt: adminJwt),
      post('/admin/videos/pin-order', {'ids': ids}, jwt: adminJwt),
    ]);
    final sau = await thuTuAdmin();
    expect(sau.toSet().length, sau.length, reason: 'không được trùng video');
    expect(sau.toSet(), ids.toSet());
    final so = db.adminVideos().where((r) => (r['admin_pinned'] as int) == 1)
        .map((r) => r['admin_pin_order'] as int).toList();
    expect(so.toSet().length, so.length, reason: 'số thứ tự không được trùng');
  });

  test('video không tồn tại ⇒ 404', () async {
    expect((await post('/admin/videos/99999/pin', {'pinned': true},
            jwt: adminJwt)).statusCode, 404);
  });

  test('học viên KHÔNG ghim được', () async {
    final a = v('a');
    expect((await post('/admin/videos/$a/pin', {'pinned': true},
            jwt: hocVienJwt)).statusCode, anyOf(401, 403));
  });

  test('token worker KHÔNG sửa được thứ tự admin', () async {
    final a = v('a');
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/admin/videos/$a/pin'),
        headers: {
          'x-worker-token': 'gia-vo-la-worker',
          'content-type': 'application/json',
        },
        body: jsonEncode({'pinned': true}))));
    expect(r.statusCode, anyOf(401, 403),
        reason: 'thứ tự admin là việc của sếp, không phải của worker');
  });

  test('ghim KHÔNG đổi thứ tự video của HỌC VIÊN', () async {
    final a = v('a');
    v('b');
    Future<List<int>> thuTuHocVien() async {
      final r = await Future.sync(() => api(Request(
          'GET', Uri.parse('http://x/videos'),
          headers: {'authorization': 'Bearer $hocVienJwt'})));
      final b = jsonDecode(await r.readAsString());
      final ds = (b is Map ? b['videos'] : b) as List;
      return [for (final v in ds) (v as Map)['id'] as int];
    }

    final truoc = await thuTuHocVien();
    await post('/admin/videos/$a/pin', {'pinned': true}, jwt: adminJwt);
    expect(await thuTuHocVien(), truoc,
        reason: 'ghim là metadata QUẢN TRỊ, không phải tín hiệu cho học viên');
  });
}
