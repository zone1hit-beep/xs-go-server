// Cửa khôi phục câu bị mất: POST /admin/videos/<id>/sentences/va
//
// Ra đời sau sự cố v329 (2/9/2026): 1.181 câu cuối bị một lượt tải caption cụt
// xoá mất, bản lưu vẫn còn đủ, nhưng không có đường nào đưa chúng về mà không
// phải xoá sạch rồi chèn lại — tức là hy sinh 770 ô my/ne/id đã dịch.
//
// Cửa này chỉ THÊM vào chỗ trống. Và nó là cửa ADMIN: khôi phục là quyết định
// của người, không phải một bước dây chuyền — worker không được chạm vào.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/security.dart';
import 'package:xs_go_server/db.dart';

const _pwAdmin = 'placeholder-admin-pw-1';

void main() {
  late Db db;
  late Handler api;
  late int uidAdmin, uidThuong, v;

  Future<Response> call(String method, String path,
          {String? token, Object? body, Map<String, String>? headers}) =>
      Future.sync(() => api(Request(method, Uri.parse('http://x$path'), headers: {
        'content-type': 'application/json',
        if (token != null) 'authorization': 'Bearer $token',
        ...?headers,
      }, body: body == null ? null : jsonEncode(body))));

  String tok(int uid, String email) =>
      signJwt({'sub': uid, 'email': email, 'ver': db.bumpTokenVersion(uid)});

  Map<String, dynamic> cau(int i, String jp, {Map<String, String>? dich}) => {
        'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900, 'textJp': jp,
        if (dich != null) 'translations': dich,
      };

  setUp(() {
    db = Db.open(':memory:');
    uidAdmin = db.createUser('ad@x.vn', hashPassword(_pwAdmin), 'vi', 'N5');
    uidThuong = db.createUser('u@x.vn', hashPassword('placeholder-user-pw-2'), 'vi', 'N5');
    db.setRole(uidAdmin, 'admin');
    api = buildRouter(db, Ai(), Asr()).call;
    v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'y', official: true);
    db.replaceVideoSentences(v, [
      cau(0, 'あ', dich: {'vi': 'a', 'my': 'မ'}),
      cau(1, 'い', dich: {'vi': 'i'}),
    ]);
  });
  tearDown(() => db.dispose());

  test('vá được đuôi bị mất, phần đang có nguyên vẹn', () async {
    final r = await call('POST', '/admin/videos/$v/sentences/va',
        token: tok(uidAdmin, 'ad@x.vn'),
        body: {'sentences': [cau(0, 'KHÁC'), cau(1, 'KHÁC'), cau(2, 'う'), cau(3, 'え')]});
    expect(r.statusCode, 200);
    final b = jsonDecode(await r.readAsString()) as Map;
    expect(b['them'], 2);
    expect(b['sau'], 4);
    final s = db.sentences(v);
    expect(s[0]['text_jp'], 'あ', reason: 'câu đang chạy không được ghi đè');
    expect(s[0]['translations_json'], contains('မ'), reason: 'ô my phải còn');
    expect(s[3]['text_jp'], 'え');
  });

  test('người dùng thường KHÔNG vào được', () async {
    final r = await call('POST', '/admin/videos/$v/sentences/va',
        token: tok(uidThuong, 'u@x.vn'), body: {'sentences': [cau(2, 'う')]});
    expect(r.statusCode, 403);
    expect(db.sentences(v).length, 2);
  });

  test('không token thì KHÔNG vào được', () async {
    final r = await call('POST', '/admin/videos/$v/sentences/va',
        body: {'sentences': [cau(2, 'う')]});
    expect(r.statusCode, anyOf(401, 403));
    expect(db.sentences(v).length, 2);
  });

  test('token WORKER không mở được cửa admin', () async {
    // Worker chạy dây chuyền; khôi phục dữ liệu là việc của người.
    final r = await call('POST', '/admin/videos/$v/sentences/va',
        headers: {'x-worker-token': 'bat-ky-thu-gi'},
        body: {'sentences': [cau(2, 'う')]});
    expect(r.statusCode, anyOf(401, 403));
    expect(db.sentences(v).length, 2);
  });

  test('video không tồn tại → 404', () async {
    final r = await call('POST', '/admin/videos/999999/sentences/va',
        token: tok(uidAdmin, 'ad@x.vn'), body: {'sentences': [cau(0, 'う')]});
    expect(r.statusCode, 404);
  });

  test('thân rỗng hoặc sai kiểu → 400, không đụng dữ liệu', () async {
    final t = tok(uidAdmin, 'ad@x.vn');
    for (final body in [<String, Object>{}, {'sentences': <Object>[]}, {'sentences': 'x'}]) {
      final r = await call('POST', '/admin/videos/$v/sentences/va',
          token: t, body: body);
      expect(r.statusCode, 400, reason: 'thân: $body');
    }
    expect(db.sentences(v).length, 2);
  });
}
