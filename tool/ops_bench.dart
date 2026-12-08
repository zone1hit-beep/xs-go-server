// Đo: danh sách điều hành với 500 video × ~200 câu = 100.000 câu.
import 'package:xs_go_server/db.dart';
void main() {
  final db = Db.open(':memory:');
  final t0 = DateTime.now();
  for (var i = 0; i < 500; i++) {
    final v = db.createVideo(
        title: 'video $i', channel: 'c', level: 'N5',
        youtubeId: 'yt$i', official: true);
    db.replaceVideoSentences(v, [
      for (var k = 0; k < 200; k++)
        {'ord': k, 'startMs': k*1000, 'endMs': k*1000+900, 'textJp': '元気ですか?'}
    ]);
    if (i % 3 == 0) {
      for (final s in db.sentences(v)) {
        db.cacheTranslation(s['id'] as int, 'vi', 'x');
        db.ghiDauQa(s['id'] as int, 'vi', 'v1');
      }
    }
  }
  print('  dựng dữ liệu: ${DateTime.now().difference(t0).inSeconds}s '
        '(500 video, 100.000 câu)');
  for (var lan = 1; lan <= 3; lan++) {
    final t = DateTime.now();
    final ds = db.opsVideos();
    print('  lần $lan · opsVideos(): ${DateTime.now().difference(t).inMilliseconds} ms '
          '· ${ds.length} video');
  }
  final t2 = DateTime.now();
  db.opsVideos(gioiHan: 50);
  print('  trang 50 video: ${DateTime.now().difference(t2).inMilliseconds} ms');
  final t3 = DateTime.now();
  db.opsTomTat();
  print('  opsTomTat(): ${DateTime.now().difference(t3).inMilliseconds} ms');
  db.dispose();
}
