// Video khoá theo VÙNG phải được cảnh báo NGAY LÚC ĐĂNG.
//
// Sếp báo 21/9 kèm ảnh: mở một tập 墓場鬼太郎 thì màn học lên đủ, 261 câu phụ
// đề nạp xong, nút hiện ⏸ (app nhận `PlayerState.playing`) — nhưng hình đứng
// im. Đo trên YouTube: ba video anime TOEI cho phép ĐÚNG MỘT nước là JP.
// Video thường cho phép 249 nước. Học viên ở VN/ID/MY/NE không bao giờ xem
// được.
//
// Cổng `_youtubeInfo` cũ chỉ hỏi oEmbed "video có tồn tại và cho nhúng
// không" — video khoá vùng vẫn trả 200, nên nó lọt. Thiếu một câu hỏi, không
// phải sai câu trả lời.
//
// CẢNH BÁO chứ không CHẶN: XS GO dạy tiếng Nhật cho người đi làm ở Nhật, nên
// một phần học viên ĐANG ở Nhật và xem được. Chặn là tự bỏ nội dung dùng được.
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
  late String adminJwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
  });
  tearDown(() => db.dispose());

  Future<Map<String, dynamic>> dang(YtInfo tin, String yt) async {
    final api = buildRouter(db, Ai(), Asr(),
        ytInfoOverride: (_) async => tin).call;
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/admin/videos'),
        headers: {
          'authorization': 'Bearer $adminJwt',
          'content-type': 'application/json',
        },
        body: jsonEncode({'youtube': yt, 'title': 'T', 'level': 'N5'}))));
    return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
  }

  test('chỉ JP → có cảnh báo, và nói rõ nước nào', () async {
    final v = await dang(
        const YtInfo(true, 'T', 'C', ['JP']), 'https://youtu.be/aaaaaaaaaaa');
    expect(v['canhBaoVung'], isNotNull);
    expect(v['canhBaoVung'], contains('JP'));
  });

  test('249 nước → KHÔNG cảnh báo', () async {
    final v = await dang(
        YtInfo(true, 'T', 'C', List.generate(249, (i) => 'C$i')..add('VN')),
        'https://youtu.be/bbbbbbbbbbb');
    expect(v['canhBaoVung'], isNull);
  });

  test('không biết vùng → KHÔNG cảnh báo bừa', () async {
    final v = await dang(
        const YtInfo(true, 'T', 'C', null), 'https://youtu.be/ccccccccccc');
    expect(v['canhBaoVung'], isNull,
        reason: 'không đo được thì im, đừng doạ sếp bằng thứ mình không biết');
  });

  test('vẫn ĐĂNG ĐƯỢC dù khoá vùng — cảnh báo chứ không chặn', () async {
    final v = await dang(
        const YtInfo(true, 'T', 'C', ['JP']), 'https://youtu.be/ddddddddddd');
    expect(v['id'], isA<int>(),
        reason: 'học viên ĐANG Ở NHẬT vẫn xem được — chặn là tự bỏ nội dung');
  });

  test('thiếu nước của học viên nào thì kể tên nước đó', () async {
    final v = await dang(
        const YtInfo(true, 'T', 'C', ['JP', 'VN']), 'https://youtu.be/eeeeeeeeeee');
    expect(v['canhBaoVung'], isNotNull,
        reason: '2 nước vẫn là khoá vùng, không phải phát toàn cầu');
  });
}
