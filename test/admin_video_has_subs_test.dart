// `hasSubs` mà trang admin đọc phải nói THẬT.
//
// Mọi video vừa tạo đều có sẵn một câu giữ chỗ 「字幕はまだありません」 để màn
// Study không rỗng. Đếm nó là "đã có phụ đề" thì mọi video mới thêm đều trông
// như sẵn sàng dịch — nút "Dịch 7 ngôn ngữ" sẽ sáng lên cho cả những video
// chưa có chữ nào, và worker nhận việc rồi trả về tay trắng.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int taoVideo(String yt) => db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);

  test('video mới tạo: có câu giữ chỗ nhưng CHƯA có phụ đề', () {
    final v = taoVideo('a');
    expect(db.sentences(v), hasLength(1));
    expect(db.sentences(v).first['text_jp'], Db.kSubPlaceholder);
    final row = db.adminVideos().firstWhere((r) => r['id'] == v);
    expect((row['sc'] as num) > 0, isTrue,
        reason: 'đếm thô vẫn > 0 — đó chính là cái bẫy');
    expect(row['hasRealSubs'], 0, reason: 'nhưng phép kiểm THẬT phải nói chưa có');
  });

  test('sau khi nạp phụ đề thật thì báo có', () {
    final v = taoVideo('b');
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '今日は。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    final row = db.adminVideos().firstWhere((r) => r['id'] == v);
    expect(row['hasRealSubs'], 1);
  });
}
