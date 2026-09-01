// Tiền dịch bị trả HAI LẦN (phát hiện 23/08/2026, mục 5 HANDOFF_NEXT_CHAT):
// worker ở máy nhà đã dịch xong bằng Ollama (chi phí 0) rồi đẩy bản dịch lên
// qua route `/admin/videos/<id>/furigana`, NHƯNG khi nhận caption server vẫn tự
// gọi cloud AI dịch trọn video cho cả 4 ngôn ngữ. Tiền đó vứt đi: bản dịch
// Ollama đè lên ngay sau đó.
//
// Hợp đồng: worker gửi `"translate": "none"` trong body captions-json3 để báo
// "đã dịch rồi, đừng dịch nữa". Không gửi → giữ nguyên nếp cũ (server dịch).
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// Ai giả: BẬT (như production có API key) và ghi lại mọi lượt gọi tốn tiền.
class SpyAi extends Ai {
  SpyAi() : super(apiKey: 'test-key');

  final translateCalls = <String>[];

  @override
  bool get enabled => true;

  @override
  Future<List<String>> translate(List<String> jp, String lang) async {
    translateCalls.add(lang);
    return [for (final s in jp) 'dịch-$lang-$s'];
  }

}

Map<String, dynamic> _json3() => {
      'events': [
        for (var i = 0; i < 6; i++)
          {
            'tStartMs': i * 4000,
            'segs': [
              {'utf8': 'これは$iつめの文章です。', 'tOffsetMs': 0}
            ],
          },
      ],
    };

void main() {
  late Db db;
  late String adminJwt;
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
  });

  tearDown(() => db.dispose());

  Future<Response> push(Handler api, Map<String, dynamic> body) =>
      Future.sync(() => api(Request(
            'POST',
            Uri.parse('http://localhost/admin/videos/$vid/captions-json3'),
            headers: {
              'authorization': 'Bearer $adminJwt',
              'content-type': 'application/json',
            },
            body: jsonEncode(body),
          )));

  test('worker báo "translate: none" → server KHÔNG gọi cloud AI dịch', () async {
    final ai = SpyAi();
    final api = buildRouter(db, ai, Asr()).call;

    final res = await push(api,
        {'json3': _json3(), 'furigana': 'local', 'translate': 'none'});
    expect(res.statusCode, 200);
    // Job nền chạy unawaited — cho nó thời gian để nếu có gọi thì lộ ra.
    await Future.delayed(const Duration(milliseconds: 300));

    expect(ai.translateCalls, isEmpty,
        reason: 'worker đã dịch bằng Ollama rồi — mọi lượt gọi ở đây là tiền vứt đi');
    // `Ai.furigana` KHÔNG CÒN TỒN TẠI (RC-1, kiểm toán 1/9): đường furigana
    // bằng model trả tiền đã bị gỡ hẳn, nên ở đây không còn gì để đếm. Bất
    // biến được canh mạnh hơn ở `furigana_coverage_test.dart`: quét cả `lib/`
    // để chắc không tệp nào dựng lại đường đó.
  });

  test('worker báo "translate: none" → KHÔNG treo trạng thái dịch ở processing',
      () async {
    final ai = SpyAi();
    final api = buildRouter(db, ai, Asr()).call;
    await push(api, {'json3': _json3(), 'furigana': 'local', 'translate': 'none'});
    await Future.delayed(const Duration(milliseconds: 300));

    final v = db.video(vid)!;
    for (final col in ['trans_vi_status', 'trans_id_status', 'trans_my_status',
      'trans_ne_status']) {
      expect(v[col], isNot('processing'),
          reason: '$col treo ở processing trong khi không có job nào chạy');
    }
  });

  test('KHÔNG gửi cờ → giữ nguyên nếp cũ, server vẫn dịch (không vá quá tay)',
      () async {
    final ai = SpyAi();
    final api = buildRouter(db, ai, Asr()).call;
    await push(api, {'json3': _json3(), 'furigana': 'local'});
    await Future.delayed(const Duration(milliseconds: 300));

    expect(ai.translateCalls, isNotEmpty,
        reason: 'đường cũ (admin bấm trên web) vẫn phải tự dịch như trước');
  });
}
