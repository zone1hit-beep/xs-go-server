// Trạng thái furigana phải NÓI THẬT (§4).
//
// LƯU Ý HỢP ĐỒNG: route đọc chuỗi ruby từ trường **`jp`**, không phải `ruby`.
// Bản đầu của test này dùng `ruby` — cùng lỗi với worker, nên nó xác nhận một
// hợp đồng không tồn tại và che mất chuyện 0 dòng được ghi. Test viết theo trí
// nhớ về API, không theo mã API, thì chỉ chứng minh hai chỗ sai giống nhau.
//
// Trước đây chỉ có hai giá trị mơ hồ: `completed` (ghi cả khi không gọi gì) và
// `pending-local` (ghi rồi kẹt mãi ở đó vì route nhận furigana không cập nhật
// trạng thái). Sếp nhìn chip xanh mà câu không có ruby nào.
//
// Bốn trạng thái sếp chốt: PENDING → PROCESSING → READY | FAILED.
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
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    db.replaceVideoSentences(vid, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語を勉強します。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
      {
        'ord': 1, 'startMs': 1000, 'endMs': 1900, 'textJp': 'こんにちは。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
    ]);
    db.updateVideoStatus(vid, furiganaStatus: 'FURIGANA_PENDING');
  });
  tearDown(() => db.dispose());

  Future<Response> call(String method, String path, [Object? body]) =>
      Future.sync(() => api(Request(method, Uri.parse('http://x$path'),
          headers: {
            'authorization': 'Bearer $adminJwt',
            if (body != null) 'content-type': 'application/json',
          },
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> json_(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  test('cửa worker liệt kê được video CẦN furigana', () async {
    final r = await call('GET', '/worker/furigana/pending?limit=10');
    expect(r.statusCode, 200);
    final ds = ((await json_(r))['videos'] as List).cast<Map<String, dynamic>>();
    final ta = ds.firstWhere((v) => v['videoId'] == vid);
    // Cửa trả về ĐÚNG câu còn thiếu reading, không trả cả video.
    // `こんにちは。` thuần kana ⇒ không có gì để chú ⇒ KHÔNG phải việc.
    expect((ta['sentences'] as List), hasLength(1));
    expect((ta['sentences'] as List).first['jp'], '日本語を勉強します。');
    expect(ta['sourceRevision'], db.sourceRevision(vid));
    // Độ phủ đi kèm để worker tự kiểm sau khi ghi, thay vì tin mã HTTP.
    expect((ta['coverage'] as Map)['loai'], 'FURIGANA_MISSING');
    expect((ta['coverage'] as Map)['can'], 1);
    expect((ta['coverage'] as Map)['thieu'], 1);
  });

  test('video CHƯA có phụ đề thật thì không nằm trong danh sách', () async {
    final trong = db.createVideo(
        title: 'trống', channel: 'c', level: 'N5', youtubeId: 'yt0',
        official: true);
    final ds = ((await json_(await call('GET', '/worker/furigana/pending')))
        ['videos'] as List).cast<Map<String, dynamic>>();
    expect(ds.map((v) => v['videoId']), isNot(contains(trong)));
  });

  test('đẩy furigana lên → trạng thái thành FURIGANA_READY', () async {
    final r = await call('POST', '/admin/videos/$vid/furigana', {
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]を[勉強|べんきょう]します。',
         'units': ['[日本語|にほんご]', 'を', '[勉強|べんきょう]', 'します', '。']},
        {'ord': 1, 'jp': 'こんにちは。', 'units': ['こんにちは', '。']},
      ]
    });
    expect(r.statusCode, 200);
    expect(db.video(vid)!['furigana_status'], 'FURIGANA_READY');
  });

  test('sau khi READY thì không còn nằm trong danh sách chờ', () async {
    await call('POST', '/admin/videos/$vid/furigana', {
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]を[勉強|べんきょう]します。'},
        {'ord': 1, 'jp': 'こんにちは。'},
      ]
    });
    final ds = ((await json_(await call('GET', '/worker/furigana/pending')))
        ['videos'] as List).cast<Map<String, dynamic>>();
    expect(ds.map((v) => v['videoId']), isNot(contains(vid)));
  });

  test('worker báo HỎNG → ghi lý do RIÊNG, KHÔNG giả thành công', () async {
    final r = await call('POST', '/worker/furigana/$vid/failed',
        {'reason': 'SudachiPy chưa cài trên máy này'});
    expect(r.statusCode, 200);
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect(b['attempts'], 1, reason: 'phải đếm lượt hỏng');
    expect((db.video(vid)!['furigana_error'] as String?) ?? '',
        contains('Sudachi'));
    // Và KHÔNG được nhét vào lý do lỗi chung: cổng xuất bản chặn mọi video có
    // `error_reason`, nên làm thế là để trục trặc furigana chặn xuất bản vì
    // một lý do khác hẳn.
    expect((db.video(vid)!['error_reason'] as String?) ?? '', isEmpty);
    expect(db.congXuatBan(vid).thieu, isNot(contains('TRANG_THAI_VIDEO')));
    // Nhãn furigana vẫn do MÁY CHỦ tính từ dữ liệu, không do worker gán.
    expect(db.video(vid)!['furigana_status'], 'FURIGANA_PENDING');
  });

  test('đẩy lại lần hai KHÔNG nhân đôi câu hay đơn vị', () async {
    final goi = {
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]を[勉強|べんきょう]します。',
         'units': ['[日本語|にほんご]', 'を', '[勉強|べんきょう]', 'します', '。']},
      ]
    };
    await call('POST', '/admin/videos/$vid/furigana', goi);
    final sau1 = db.sentences(vid);
    await call('POST', '/admin/videos/$vid/furigana', goi);
    final sau2 = db.sentences(vid);
    expect(sau2.length, sau1.length, reason: 'không nhân đôi câu');
    // So SỐ TOKEN và mặt chữ, không so nguyên chuỗi JSON: lượt hai bổ sung mốc
    // thời gian (`tMs`) cho từng token — đó là làm giàu dữ liệu, không phải
    // nhân đôi. Assertion so nguyên chuỗi bắt nhầm chính hành vi đúng.
    List<String> mat(List<Map<String, dynamic>> rows) => [
          for (final r in rows)
            for (final t in jsonDecode(r['tokens_json'] as String) as List)
              '${(t as Map)['surface']}|${t['reading'] ?? ''}'
        ];
    expect(mat(sau2), mat(sau1), reason: 'token và cách đọc không đổi');
  });

  test('cửa worker cần token — người lạ không đọc được', () async {
    final r = await Future.sync(() => api(
        Request('GET', Uri.parse('http://x/worker/furigana/pending'))));
    expect(r.statusCode, anyOf(401, 403));
  });
}
