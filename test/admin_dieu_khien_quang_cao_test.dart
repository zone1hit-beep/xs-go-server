// Admin bật/tắt và chỉnh quảng cáo mà KHÔNG cần phát hành app mới.
//
// Một thiết lập quảng cáo chỉ sửa được bằng bản app mới nghĩa là mỗi lần điều
// chỉnh phải chờ Apple duyệt — và cái van đóng khẩn cấp thì càng không được
// phụ thuộc vào hàng đợi duyệt của người khác.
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
  late int admin, thuong;

  Future<Response> dat(Map<String, Object?> cfg, {String? token}) =>
      Future.sync(() => api(Request('POST', Uri.parse('http://x/admin/config'),
          headers: {
            'content-type': 'application/json',
            if (token != null) 'authorization': 'Bearer $token',
          },
          body: jsonEncode({'config': cfg}))));

  Future<Map<String, dynamic>> doc() async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/config'))));
    return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
  }

  String tok(int uid, String mail) =>
      signJwt({'sub': uid, 'email': mail, 'ver': db.bumpTokenVersion(uid)});

  setUp(() {
    db = Db.open(':memory:');
    admin = db.createUser('ad@x.vn', hashPassword('placeholder-ad-2'), 'vi', 'N5');
    thuong = db.createUser('u@x.vn', hashPassword('placeholder-u-2'), 'vi', 'N5');
    db.setRole(admin, 'admin');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  test('mặc định TẮT khi chưa ai đặt gì', () async {
    expect((await doc())['ads']['bat'], false);
  });

  test('ĐỔI cấu hình đòi XÁC MINH LẠI, không chỉ là admin', () async {
    // Thay đổi không lùi lại được thì phải chứng minh lại gần thời điểm bấm —
    // token 12 giờ nằm trong máy bị mượn không được đủ để bật quảng cáo.
    final r = await dat({'ads_enabled': '1'}, token: tok(admin, 'ad@x.vn'));
    expect(r.statusCode, anyOf(401, 403));
    expect((await doc())['ads']['bat'], false);
  });

  test('đặt xong thì app đọc thấy ngay', () async {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_mid', '1');
    db.setConfig('ads_mid_every_min', '10');
    final c = (await doc())['ads'];
    expect(c['bat'], true);
    expect(c['giua'], true);
    expect(c['phutMoiLanGiua'], 10);
  });

  test('VAN ĐÓNG KHẨN: ads_kill đè mọi thứ', () async {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_mid', '1');
    expect((await doc())['ads']['bat'], true);
    db.setConfig('ads_kill', '1');
    final c = (await doc())['ads'];
    expect(c['bat'], false);
    expect(c['giua'], false, reason: 'van đóng phải tắt cả từng vị trí');
  });

  test('người thường KHÔNG đổi được cấu hình quảng cáo', () async {
    final r = await dat({'ads_enabled': '1'}, token: tok(thuong, 'u@x.vn'));
    expect(r.statusCode, 403);
    expect((await doc())['ads']['bat'], false);
  });

  test('không token cũng không', () async {
    expect((await dat({'ads_enabled': '1'})).statusCode, anyOf(401, 403));
    expect((await doc())['ads']['bat'], false);
  });

  test('/config KHÔNG lộ khoá bí mật nào', () async {
    db.setConfig('ads_enabled', '1');
    db.setConfig('XSGO_SECRET_TEST', 'khong-duoc-lo');
    final j = jsonEncode(await doc());
    expect(j, isNot(contains('khong-duoc-lo')),
        reason: 'cửa công khai chỉ trả khoá trong danh sách trắng');
  });
}
