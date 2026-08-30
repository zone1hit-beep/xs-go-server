// Tự xuất bản — CHỈ khi cổng cứng ĐẠT (§13).
//
// Đây là chỗ nguy hiểm nhất của zero-touch: máy tự đưa bài ra trước mặt học
// viên. Nên test ở đây tập trung vào chuyện KHÔNG publish, chứ không phải
// chuyện publish.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;

  int videoSach({bool duQa = true, bool coRuby = true}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5',
        youtubeId: 'yt${DateTime.now().microsecondsSinceEpoch}', official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < 3; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。',
          'tokens': coRuby
              ? [
                  {'surface': '文$i', 'reading': 'ぶん', 'tappable': true}
                ]
              : const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    for (final s in db.sentences(v)) {
      for (final l in Db.kTiengDangBat) {
        db.cacheTranslation(s['id'] as int, l, '$l-ok');
        if (duQa) db.ghiDauQa(s['id'] as int, l, 'v1');
      }
    }
    db.updateVideoStatus(v,
        status: 'completed', errorReason: '', furiganaStatus: 'FURIGANA_READY');
    return v;
  }

  /// Đưa video tới đúng cửa CHỜ DUYỆT — nơi auto-publish được phép nhìn tới.
  int toiChoDuyet(int v) {
    final j = db.enqueueVideoJob(v);
    db.claimVideoJob(worker: 'w', leaseSeconds: 600);
    db.completeVideoJob(j, worker: 'w');
    return j;
  }

  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  test('video sạch ở CHỜ DUYỆT → tự publish', () {
    final v = videoSach();
    toiChoDuyet(v);
    expect(db.tuXuatBan(gioiHan: 10), 1);
    expect(db.video(v)!['published_at'], isNotNull);
  });

  test('THIẾU dấu vết QA → KHÔNG publish', () {
    final v = videoSach(duQa: false);
    toiChoDuyet(v);
    expect(db.tuXuatBan(gioiHan: 10), 0);
    expect(db.video(v)!['published_at'], isNull);
  });

  test('furigana rỗng dù trạng thái READY → KHÔNG publish', () {
    final v = videoSach(coRuby: false);
    toiChoDuyet(v);
    expect(db.tuXuatBan(gioiHan: 10), 0);
    expect(db.video(v)!['published_at'], isNull);
  });

  test('CHƯA tới CHỜ DUYỆT thì không đụng tới, dù sạch', () {
    final v = videoSach();
    expect(db.tuXuatBan(gioiHan: 10), 0);
    expect(db.video(v)!['published_at'], isNull);
  });

  test('trượt cổng thì ghi NEEDS_ATTENTION kèm lý do', () {
    final v = videoSach(duQa: false);
    toiChoDuyet(v);
    db.tuXuatBan(gioiHan: 10);
    final s = (db.video(v)!['error_reason'] as String?) ?? '';
    expect(s, contains('QA_THIEU'));
    expect(db.video(v)!['status'], 'needs_attention');
  });

  test('đã publish rồi thì không publish lại', () {
    final v = videoSach();
    toiChoDuyet(v);
    expect(db.tuXuatBan(gioiHan: 10), 1);
    expect(db.tuXuatBan(gioiHan: 10), 0);
  });

  test('không có gì để làm thì trả 0, không nổ', () {
    expect(db.tuXuatBan(gioiHan: 10), 0);
  });
}
