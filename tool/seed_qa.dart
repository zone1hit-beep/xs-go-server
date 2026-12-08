// Dữ liệu mẫu cho QA giao diện điều hành: mỗi nhóm ít nhất một video.
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main(List<String> thamSo) {
  final duong = thamSo.isEmpty ? '/tmp/xsgo_qa.db' : thamSo.first;
  final db = Db.open(duong);
  final uid = db.createUser('boss@xsgo.app', hashPassword('xsgo1234'), 'vi', 'N5');
  db.setRole(uid, 'admin');

  int lam(String ten, int soCau) {
    final v = db.createVideo(
        title: ten, channel: 'XS GO', level: 'N5',
        youtubeId: 'yt${ten.hashCode.abs() % 100000}', official: true);
    if (soCau > 0) {
      db.replaceVideoSentences(v, [
        for (var i = 0; i < soCau; i++)
          {'ord': i, 'startMs': i * 2000, 'endMs': i * 2000 + 1800,
           'textJp': '元気ですか？今日はいい天気ですね。'}
      ]);
    }
    return v;
  }

  void dich(int v, List<String> ls, {bool qa = true, int? chiN}) {
    var n = 0;
    for (final s in db.sentences(v)) {
      if (chiN != null && n++ >= chiN) break;
      for (final l in ls) {
        db.cacheTranslation(s['id'] as int, l, 'bản dịch $l');
        if (qa) db.ghiDauQa(s['id'] as int, l, 'v1');
      }
    }
  }

  void ruby(int v) {
    for (final s in db.sentences(v)) {
      db.setSentenceTokens(s['id'] as int, [
        {'surface': '元気', 'reading': 'げんき', 'tappable': true},
        {'surface': 'ですか？', 'reading': '', 'tappable': false},
      ]);
    }
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
  }

  // 1. ĐANG DỊCH — có việc đang thuê
  final a = lam('Hội thoại quán cà phê — bài 12', 120);
  db.updateVideoStatus(a, status: 'completed');
  ruby(a); dich(a, ['vi', 'ne', 'id']); dich(a, ['my'], chiN: 70);
  db.enqueueVideoJob(a, priority: 10);
  db.claimVideoJob(worker: 'mac-1');
  db.ghiBanDich(idemKey: 'seed-a', jobId: db.videoJobDangSong(a)!['id'] as int,
      videoId: a, sourceRevision: db.sourceRevision(a),
      theoCauId: {db.sentences(a).first['id'] as int: {'my': 'bản dịch my'}},
      provider: 'mistral', model: 'mistral-small-latest');

  // 2. CHỜ QUOTA
  final b = lam('Phỏng vấn xin việc — mẫu câu', 200);
  db.updateVideoStatus(b, status: 'completed');
  ruby(b); dich(b, ['vi', 'ne', 'id']);
  final jb = db.enqueueVideoJob(b, priority: 10);
  db.claimVideoJob(worker: 'mac-1');
  db.hoanVideoJob(jb, worker: 'mac-1', ly_do: 'cho han muc mien phi - groq');

  // 3. CHỜ NGUỒN
  final c = lam('Vlog Osaka — chưa có phụ đề', 0);
  db.datChoNguonLocal(c, 'SOURCE_UNAVAILABLE: YouTube chặn Fly');

  // 4. CHỜ ASR
  final d = lam('Podcast tiếng Nhật #53', 0);
  db.datCanAsr(d, 'không có track ja; siêu dữ liệu language=ja');

  // 5. CẦN XỬ LÝ — nguồn hỏng vĩnh viễn
  final e = lam('Bike Trip Vlog (tiếng Anh)', 0);
  db.datNguonHongVinhVien(e, 'NON_JAPANESE_SOURCE: ASR nghe ra en');

  // 6. CẦN XỬ LÝ — thiếu dấu QA
  final f = lam('Ngữ pháp N4 — thể て', 90);
  db.updateVideoStatus(f, status: 'completed');
  ruby(f); dich(f, ['vi', 'my', 'ne', 'id'], qa: false);

  // 7. HOÀN THIỆN
  final g = lam('Từ vựng nhà hàng — trọn bộ', 60);
  db.updateVideoStatus(g, status: 'completed');
  ruby(g); dich(g, ['vi', 'my', 'ne', 'id']);

  // 8. ĐÃ PUBLISH
  final h = lam('Chào hỏi cơ bản — đã lên sóng', 40);
  db.updateVideoStatus(h, status: 'completed');
  ruby(h); dich(h, ['vi', 'my', 'ne', 'id']);
  db.danhDauDaXuatBan(h);

  // 9. ĐANG XỬ LÝ + vài video nền để danh sách dài
  for (var i = 0; i < 12; i++) {
    final v = lam('Bài học số ${i + 1}', 30);
    db.updateVideoStatus(v, status: 'completed');
    if (i.isEven) ruby(v);
    dich(v, ['vi'], chiN: 20);
  }

  final t = db.opsTomTat();
  print('  đã tạo: ${t['tong']} video');
  print('  $t');
  db.dispose();
}
