// Phân loại KẾT THÚC cho chặng lấy nguồn.
//
// Sếp ra lệnh 31/8 sau khi hai video quay vòng vô hạn trong hàng chờ:
//   • `32ZUM_XQ9-w` — podcast tiếng Nhật thật, YouTube KHÔNG có phụ đề nào
//     (cả thật lẫn tự động). Thử lại mãi không làm phụ đề xuất hiện.
//   • `URGNl5BGuYE` — vlog TIẾNG ANH. Phụ đề thật là `en`; caption tự động là
//     `en-en` và `ja-en`. `ja-en` là tiếng Nhật DO MÁY DỊCH TỪ TIẾNG ANH.
//
// Luật sếp đặt:
//   phụ đề ja thật              → dùng caption
//   không có ja + audio Nhật    → NEEDS_ASR (máy nhà làm, không trả tiền)
//   audio không phải tiếng Nhật → SOURCE_PERMANENT
//   caption dạng `ja-en`        → KHÔNG BAO GIỜ coi là nguồn tiếng Nhật
//
// `THU_LAI_SAU` không được là kết cục cho điều kiện vĩnh viễn.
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
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> phanLoai(int vid, Map<String, dynamic> than) =>
      Future.sync(() => api(Request(
          'POST', Uri.parse('http://x/worker/source/$vid/phan-loai'),
          headers: {
            'authorization': 'Bearer $adminJwt',
            'content-type': 'application/json',
          },
          body: jsonEncode(than))));

  int v(String yt) => db.createVideo(
      title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);

  List<int> hangChoNguon() =>
      db.videoCanLayNguonLocal(gioiHan: 50).map((r) => r['id'] as int).toList();
  List<int> hangChoAsr() =>
      db.videoCanAsr(gioiHan: 50).map((r) => r['id'] as int).toList();

  test('NEEDS_ASR rời hàng chờ nguồn và sang hàng chờ ASR', () {
    final id = v('32ZUM_XQ9-w');
    expect(hangChoNguon(), contains(id));
    db.datCanAsr(id, 'không có phụ đề nào; siêu dữ liệu language=ja');
    expect(hangChoNguon(), isNot(contains(id)),
        reason: 'thử lại lấy caption mãi không làm phụ đề xuất hiện');
    expect(hangChoAsr(), contains(id));
  });

  test('SOURCE_PERMANENT rời CẢ HAI hàng chờ', () {
    final id = v('URGNl5BGuYE');
    db.datNguonHongVinhVien(id, 'NON_JAPANESE_SOURCE: ASR YouTube nghe ra en');
    expect(hangChoNguon(), isNot(contains(id)));
    expect(hangChoAsr(), isNot(contains(id)),
        reason: 'audio tiếng Anh thì bóc tiếng cũng ra tiếng Anh');
  });

  test('có phụ đề thật rồi thì rời hàng chờ ASR', () {
    final id = v('x');
    db.datCanAsr(id, 'chưa có phụ đề');
    expect(hangChoAsr(), contains(id));
    db.replaceVideoSentences(id, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    expect(hangChoAsr(), isNot(contains(id)),
        reason: 'đã có nguyên liệu thì không cần bóc tiếng nữa');
  });

  test('NEEDS_ASR KHÔNG bị bản vá nhãn tự chốt thành completed', () {
    // `suaTrangThaiNguonSai` chốt nhãn theo dữ liệu. Video NEEDS_ASR chưa có
    // câu nào nên không được nó đụng tới — nhưng phải kiểm, vì gỡ nhầm nhãn ở
    // đây là đẩy video quay lại vòng lặp vô hạn.
    final id = v('y');
    db.datCanAsr(id, 'chưa có phụ đề');
    db.suaTrangThaiNguonSai();
    expect(hangChoAsr(), contains(id));
  });

  test('route phân loại: NEEDS_ASR chuyển đúng hàng chờ', () async {
    final id = v('a');
    final r = await phanLoai(id, {
      'ketLuan': 'NEEDS_ASR',
      'lyDo': 'không có phụ đề nào; siêu dữ liệu language=ja',
    });
    expect(r.statusCode, 200);
    expect(hangChoAsr(), contains(id));
    expect(hangChoNguon(), isNot(contains(id)));
  });

  test('route phân loại: SOURCE_PERMANENT rời mọi hàng chờ', () async {
    final id = v('b');
    final r = await phanLoai(id, {
      'ketLuan': 'SOURCE_PERMANENT',
      'lyDo': 'NON_JAPANESE_SOURCE: caption tự động en-en ⇒ ASR nghe ra en',
    });
    expect(r.statusCode, 200);
    expect(hangChoNguon(), isNot(contains(id)));
    expect(hangChoAsr(), isNot(contains(id)));
  });

  test('kết luận KHÔNG có bằng chứng thì không được ghi', () async {
    final id = v('c');
    final r = await phanLoai(id, {'ketLuan': 'SOURCE_PERMANENT', 'lyDo': '  '});
    expect(r.statusCode, 400,
        reason: 'ba tháng sau phải trả lời được "vì sao video này bị loại"');
    expect(hangChoNguon(), contains(id), reason: 'chưa loại thì vẫn ở hàng chờ');
  });

  test('kết luận lạ bị từ chối, không âm thầm bỏ qua', () async {
    final id = v('d');
    final r = await phanLoai(id, {'ketLuan': 'CHAC_LA_HONG', 'lyDo': 'x'});
    expect(r.statusCode, 400);
    expect(hangChoNguon(), contains(id));
  });

  test('cửa phân loại KHÔNG mở cho người lạ', () async {
    final id = v('e');
    final r = await Future.sync(() => api(Request(
        'POST', Uri.parse('http://x/worker/source/$id/phan-loai'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'ketLuan': 'SOURCE_PERMANENT', 'lyDo': 'x'}))));
    expect(r.statusCode, anyOf(401, 403));
    expect(hangChoNguon(), contains(id));
  });
}
