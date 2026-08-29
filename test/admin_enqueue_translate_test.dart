// Nút "Dịch 7 ngôn ngữ" ở trang admin gọi vào đây.
//
// Luật §6 của sếp: bấm Dịch cho một loạt video thì phải BỎ QUA những video
// không dịch được, và nói rõ bỏ qua bao nhiêu, vì sao. Không được im lặng tạo
// việc rác — hàng đợi đầy job cho video không có phụ đề thì worker cứ nhận rồi
// trả về, đốt hạn mức miễn phí mà không ra chữ nào.
//
// Cố ý KHÔNG tạo hàng đợi thứ hai: `POST /admin/jobs` đã tồn tại từ Checkpoint
// 2, có adminGuard, có nhật ký. Việc ở đây là bổ sung luật bỏ qua vào chính nó.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

void main() {
  late Db db;
  late Handler admin;
  var adminOk = true;

  int videoCoPhuDe({int n = 3, String yt = 'yt1'}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < n; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。', 'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    return v;
  }

  int videoKhongPhuDe({String yt = 'yt0'}) => db.createVideo(
      title: 'trống', channel: 'c', level: 'N5', youtubeId: yt, official: true);

  setUp(() {
    db = Db.open(':memory:');
    adminOk = true;
    admin = buildAdminJobRouter(db,
        guard: (_) => adminOk ? null : Response.forbidden('không phải admin')).call;
  });
  tearDown(() => db.dispose());

  Future<Response> call(String method, String path, [Object? body]) =>
      Future.sync(() => admin(Request(method, Uri.parse('http://x$path'),
          headers: body == null ? null : {'content-type': 'application/json'},
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> json_(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  test('câu GIỮ CHỖ không tính là có phụ đề', () async {
    // `createVideo` chèn sẵn một câu 「字幕はまだありません」 để màn Study không
    // rỗng. Đếm nó là "đã có phụ đề" thì mọi video vừa thêm đều trông như đã
    // sẵn sàng dịch — và worker sẽ nhận việc rồi trả về tay trắng.
    final v = videoKhongPhuDe();
    expect(db.sentences(v), hasLength(1), reason: 'có đúng câu giữ chỗ');
    expect(db.videoHasRealSubs(v), isFalse);
    final b = await json_(await call('POST', '/jobs', {'videoIds': [v]}));
    expect(b['queued'], 0);
    expect((b['skipped'] as List).first['reason'], 'NO_SUBTITLES');
  });

  test('phải là admin mới xếp hàng được', () async {
    adminOk = false;
    final v = videoCoPhuDe();
    expect((await call('POST', '/jobs', {'videoId': v})).statusCode, 403);
    expect(db.listVideoJobs(), isEmpty, reason: 'từ chối rồi thì không được tạo việc');
  });

  test('video CÓ phụ đề thì xếp được', () async {
    final v = videoCoPhuDe();
    final r = await call('POST', '/jobs', {'videoIds': [v]});
    expect(r.statusCode, 200);
    final b = await json_(r);
    expect(b['queued'], 1);
    expect(b['skipped'], isEmpty);
  });

  test('video KHÔNG có phụ đề thì bỏ qua, kèm lý do', () async {
    final v = videoKhongPhuDe();
    final b = await json_(await call('POST', '/jobs', {'videoIds': [v]}));
    expect(b['queued'], 0);
    final bo = (b['skipped'] as List).cast<Map<String, dynamic>>();
    expect(bo, hasLength(1));
    expect(bo.first['videoId'], v);
    expect(bo.first['reason'], 'NO_SUBTITLES');
    expect(db.listVideoJobs(), isEmpty, reason: 'không đẻ việc rác');
  });

  test('đang có việc SỐNG thì không tạo việc thứ hai', () async {
    final v = videoCoPhuDe();
    final b1 = await json_(await call('POST', '/jobs', {'videoIds': [v]}));
    final b2 = await json_(await call('POST', '/jobs', {'videoIds': [v]}));
    expect(b2['queued'], 0);
    expect((b2['skipped'] as List).first['reason'], 'ALREADY_QUEUED');
    expect(db.listVideoJobs(), hasLength(1),
        reason: 'bấm hai lần vẫn chỉ một việc');
    expect((b1['jobs'] as List).first['id'],
        (b2['skipped'] as List).first['jobId']);
  });

  test('video đã dịch đủ thì bỏ qua', () async {
    final v = videoCoPhuDe();
    for (final s in db.sentences(v)) {
      for (final l in ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']) {
        db.cacheTranslation(s['id'] as int, l, '$l-xong');
      }
    }
    final b = await json_(await call('POST', '/jobs', {'videoIds': [v]}));
    expect(b['queued'], 0);
    expect((b['skipped'] as List).first['reason'], 'ALREADY_TRANSLATED');
  });

  test('lô nhiều video: đếm đúng xếp / bỏ qua / lỗi', () async {
    final ok1 = videoCoPhuDe(yt: 'a');
    final ok2 = videoCoPhuDe(yt: 'b');
    final trong = videoKhongPhuDe(yt: 'c');
    final b = await json_(await call('POST', '/jobs',
        {'videoIds': [ok1, ok2, trong, 999999]}));
    expect(b['queued'], 2);
    expect((b['skipped'] as List), hasLength(1));
    expect((b['errors'] as List), hasLength(1),
        reason: 'video không tồn tại là LỖI, khác với bỏ qua');
    expect((b['errors'] as List).first['videoId'], 999999);
    expect(db.listVideoJobs(), hasLength(2));
  });

  test('cả lô toàn video hỏng thì vẫn 200, không phải 400', () async {
    // Bấm Dịch cho 10 video mà 10 cái đều đã dịch xong không phải là LỖI của
    // sếp — báo "0 xếp hàng, 10 bỏ qua" rõ hơn là một popup đỏ.
    final trong = videoKhongPhuDe(yt: 'z');
    final r = await call('POST', '/jobs', {'videoIds': [trong]});
    expect(r.statusCode, 200);
    expect((await json_(r))['queued'], 0);
  });

  test('video chính thức được ưu tiên cao hơn', () async {
    final v = videoCoPhuDe();
    await call('POST', '/jobs', {'videoIds': [v], 'priority': 10});
    expect(db.listVideoJobs().first['priority'], 10);
  });

  test('xếp hàng KHÔNG publish gì cả', () async {
    final v = videoCoPhuDe();
    await call('POST', '/jobs', {'videoIds': [v]});
    expect(db.video(v)!['published_at'], isNull);
  });
}
