// Video đi đường MÁY NHÀ phải chốt trạng thái như đường Fly.
//
// Sự cố đo được 31/8 trên video 332 (zero-touch E2E): Fly bị YouTube chặn nên
// video chuyển sang `waiting_local_source`; máy nhà lấy nguồn xong, đẩy 305 câu
// qua `/admin/videos/<id>/captions-json3` thành công, furigana gắn đủ — nhưng
// `status` vẫn nằm nguyên ở `waiting_local_source` và `error_reason` vẫn giữ
// câu SOURCE_UNAVAILABLE cũ.
//
// Gốc rễ: khối "có câu thật ⇒ completed" chỉ nằm ở đường Fly
// (`generate-subtitles`), không nằm ở đường máy nhà. Hậu quả không phải mỹ
// quan: cổng xuất bản chặn ở TRANG_THAI_VIDEO, nên video KHÔNG BAO GIỜ tự xuất
// bản được — đúng thứ mà đường dự phòng sinh ra để cứu.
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

  Map<String, dynamic> json3(List<String> cau) => {
        'events': [
          for (var i = 0; i < cau.length; i++)
            {
              'tStartMs': i * 2000,
              'dDurationMs': 1800,
              'segs': [
                {'utf8': cau[i]}
              ],
            }
        ],
      };

  Future<Response> day(int v, List<String> cau) => Future.sync(() => api(Request(
      'POST', Uri.parse('http://x/admin/videos/$v/captions-json3'),
      headers: {
        'authorization': 'Bearer $adminJwt',
        'content-type': 'application/json',
      },
      body: jsonEncode({
        'json3': json3(cau),
        'furigana': 'local',
        'translate': 'none',
      }))));

  test('đẩy phụ đề từ máy nhà ⇒ status completed, xoá lý do lỗi cũ', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.datChoNguonLocal(v, 'SOURCE_UNAVAILABLE: YouTube chặn Fly');
    expect(db.video(v)!['status'], 'waiting_local_source');

    final r = await day(v, ['元気ですか?', '今日はいい天気ですね。']);
    expect(r.statusCode, 200);

    expect(db.video(v)!['status'], 'completed',
        reason: 'không chốt thì cổng xuất bản chặn mãi ở TRANG_THAI_VIDEO');
    expect((db.video(v)!['error_reason'] as String?) ?? '', isEmpty,
        reason: 'lý do SOURCE_UNAVAILABLE cũ phải được xoá');
  });

  test('đẩy lên toàn câu giữ chỗ ⇒ failed, KHÔNG được báo xong', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.datChoNguonLocal(v, 'SOURCE_UNAVAILABLE');
    final r = await day(v, ['字幕はまだありません']);
    if (r.statusCode == 200) {
      expect(db.video(v)!['status'], 'failed',
          reason: 'câu giữ chỗ không phải phụ đề thật');
    }
  });

  test('video đã có câu thật mà còn kẹt waiting_local_source ⇒ tự chốt lại',
      () async {
    // Video 332 đã rơi vào đúng ô này TRƯỚC khi lỗi trên được vá: 305 câu thật
    // nằm trong DB, furigana đủ, nhưng status vẫn `waiting_local_source` nên
    // cổng xuất bản chặn mãi. Nhãn nói "đang chờ nguồn", dữ liệu nói "đã có
    // nguồn" — dữ liệu thắng, y như lượt sửa nhãn furigana.
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.datChoNguonLocal(v, 'SOURCE_UNAVAILABLE: YouTube chặn Fly');
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1000, 'textJp': '元気ですか?'},
      {'ord': 1, 'startMs': 1000, 'endMs': 2000, 'textJp': '今日はいい天気ですね。'},
    ]);
    expect(db.video(v)!['status'], 'waiting_local_source');

    final r = await Future.sync(() => api(Request(
        'GET', Uri.parse('http://x/worker/source/pending'),
        headers: {'authorization': 'Bearer $adminJwt'})));
    expect(r.statusCode, 200);

    expect(db.video(v)!['status'], 'completed',
        reason: 'có câu thật thì không còn là "đang chờ nguồn"');
    expect((db.video(v)!['error_reason'] as String?) ?? '', isEmpty);
  });

  test('video nhãn pending mà đã có câu thật cũng phải được chốt lại', () {
    // 15 video đã dịch xong cả 4 tiếng vẫn bị cổng chặn ở TRANG_THAI_VIDEO chỉ
    // vì nhãn còn nằm ở `pending` — trạng thái nghĩa là "chưa có gì xảy ra",
    // trong khi trong DB đã có đủ câu và đủ bản dịch. Cùng một lỗi với video
    // 332, chỉ khác tên nhãn.
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.updateVideoStatus(v, status: 'pending');
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    expect(db.suaTrangThaiNguonSai(), greaterThan(0));
    expect(db.video(v)!['status'], 'completed');
  });

  test('video FAILED thì KHÔNG được tự chốt thành xong', () {
    // Thất bại thật phải nhìn thấy được. Tự gỡ nhãn failed là giấu lỗi.
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.updateVideoStatus(v, status: 'failed', errorReason: 'nguồn hỏng');
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    db.suaTrangThaiNguonSai();
    expect(db.video(v)!['status'], 'failed');
  });

  test('video đang PROCESSING thì để yên', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.updateVideoStatus(v, status: 'processing');
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    db.suaTrangThaiNguonSai();
    expect(db.video(v)!['status'], 'processing');
  });
}
