// Cửa đo tiến độ dịch TRONG từng tiếng.
//
// Vì sao cần: `thieuTiengBatBuoc` là được-ăn-cả-ngã-về-không — một tiếng chỉ
// rời danh sách khi ĐỦ cả video. Trong lúc worker dịch 1.571 câu × 3 tiếng,
// bên ngoài nhìn vào thấy y hệt lúc worker chết cứng. Ngày 31/8 worker kẹt 40
// vòng ở một ô mà không cửa nào nhìn ra được; bài học §93 là đường ống tự động
// cần cửa ĐO độc lập, không phải thêm chỗ báo "thành công".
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

  test('đếm số ô đã dịch theo từng tiếng, và số câu CẦN dịch', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc', official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
      {'ord': 1, 'startMs': 1, 'endMs': 2, 'textJp': '今日はいい天気ですね。'},
      // Câu chỉ có dấu câu: KHÔNG có gì để dịch, không được tính vào mẫu số —
      // nếu tính thì tiến độ mãi mãi không bao giờ chạm đáy (ca thật: v301 ord 39).
      {'ord': 2, 'startMs': 2, 'endMs': 3, 'textJp': '。'},
    ]);
    db.cacheTranslation(db.sentences(v).first['id'] as int, 'vi', 'Khoẻ không?');

    final r = await Future.sync(() => api(Request(
        'GET', Uri.parse('http://x/worker/videos/$v/ruby-sample'),
        headers: {'authorization': 'Bearer $adminJwt'})));
    expect(r.statusCode, 200);
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;

    expect(b['cauCanDich'], 2, reason: 'câu chỉ có dấu câu không cần dịch');
    final dem = b['oDaDich'] as Map<String, dynamic>;
    expect(dem['vi'], 1);
    expect(dem['my'], 0);
    expect(dem['ne'], 0);
    expect(dem['id'], 0);
  });
}
