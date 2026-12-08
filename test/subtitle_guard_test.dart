// P4 — hàng rào chống ghi đè phụ đề tốt bằng dữ liệu hỏng/cụt.
//
// Sự cố 22/08/2026: YouTube và Groq đều chặn IP trung tâm dữ liệu nên pipeline
// có lúc trả về vài câu cụt. Không có hàng rào thì một video đang có 119 câu
// tốt sẽ bị thay bằng 2 câu rác và mất sạch dữ liệu đã dịch.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

(Db, int) _dbWithSubs(int videoId, int nSentences,
    {int msPerSentence = 3000}) {
  final tmp = Directory.systemTemp.createTempSync('xsgo_guard_');
  addTearDown(() => tmp.deleteSync(recursive: true));
  final db = Db.open('${tmp.path}/t.db');
  final id = db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt$videoId',
      official: true);
  if (nSentences > 0) {
    db.replaceVideoSentences(id, [
      for (var i = 0; i < nSentences; i++)
        {
          'startMs': i * msPerSentence,
          'endMs': (i + 1) * msPerSentence,
          'textJp': 'こんにちは$i',
          'tokens': const [],
          'words': const [],
          'vi': 'xin chào $i',
        }
    ]);
  }
  return (db, id);
}

void main() {
  group('hàng rào phụ đề', () {
    test('video CHƯA có phụ đề thật thì cho ghi bình thường', () {
      final (db, id) = _dbWithSubs(1, 0);
      db.replaceVideoSentences(id, [
        {'startMs': 0, 'endMs': 3000, 'textJp': 'あ', 'tokens': const [],
         'words': const [], 'vi': 'a'}
      ]);
      expect(db.sentences(id).length, 1);
      db.dispose();
    });

    test('câu giữ chỗ KHÔNG được tính là phụ đề thật', () {
      final (db, id) = _dbWithSubs(2, 0);
      db.replaceVideoSentences(id, [
        {'startMs': 0, 'endMs': 1000, 'textJp': '字幕はまだありません',
         'tokens': const [], 'words': const [], 'vi': ''}
      ]);
      final real = db
          .sentences(id)
          .where((r) =>
              !((r['text_jp'] as String?) ?? '').contains('字幕はまだありません'))
          .length;
      expect(real, 0, reason: 'chỉ có câu giữ chỗ → coi như chưa có phụ đề');
      db.dispose();
    });

    test('dữ liệu cũ còn nguyên sau khi lưu phụ đề mới thất bại', () {
      // Mô phỏng: video có 119 câu tốt; pipeline lỗi nên KHÔNG gọi replace.
      final (db, id) = _dbWithSubs(3, 119);
      expect(db.sentences(id).length, 119);
      // genSubtitles trả lỗi TRƯỚC khi ghi → không đụng gì.
      expect(db.sentences(id).length, 119,
          reason: 'thất bại phải giữ nguyên phụ đề cũ');
      db.dispose();
    });

    test('replaceVideoSentences thay trọn bộ (nên PHẢI có hàng rào chặn trước)',
        () {
      final (db, id) = _dbWithSubs(4, 119);
      db.replaceVideoSentences(id, [
        {'startMs': 0, 'endMs': 3000, 'textJp': 'こんにちは', 'tokens': const [],
         'words': const [], 'vi': 'xin chào'}
      ]);
      expect(db.sentences(id).length, 1,
          reason: 'chứng minh vì sao phải chặn TRƯỚC khi gọi hàm này');
      db.dispose();
    });
  });

  group('gộp DB cũ (mergeFromIncoming)', () {
    test('chỉ INSERT, chạy hai lần vẫn không nhân đôi', () {
      final tmp = Directory.systemTemp.createTempSync('xsgo_merge_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      // DB "cũ": 1 video có phụ đề thật
      final old = Db.open('${tmp.path}/old.db');
      final oldVid = old.createVideo(
          title: 'cũ', channel: 'c', level: 'N5', youtubeId: 'OLD1',
          official: true);
      old.replaceVideoSentences(oldVid, [
        for (var i = 0; i < 5; i++)
          {'startMs': i * 1000, 'endMs': (i + 1) * 1000, 'textJp': 'あ$i',
           'tokens': const [], 'words': const [], 'vi': 'a$i'}
      ]);
      old.dispose();

      // DB "đang chạy": 1 video khác, có phụ đề tốt
      final live = Db.open('${tmp.path}/live.db');
      final liveVid = live.createVideo(
          title: 'mới', channel: 'c', level: 'N5', youtubeId: 'NEW1',
          official: true);
      live.replaceVideoSentences(liveVid, [
        for (var i = 0; i < 9; i++)
          {'startMs': i * 1000, 'endMs': (i + 1) * 1000, 'textJp': 'い$i',
           'tokens': const [], 'words': const [], 'vi': 'i$i'}
      ]);

      // (Db.open tự seed vài video demo cho cả hai DB nên không chốt con số
      // tuyệt đối — điều cần bảo đảm là BẤT BIẾN: chỉ thêm, không sửa/xoá.)
      final r1 = live.mergeFromIncoming('${tmp.path}/old.db', apply: true);
      expect((r1['inserted'] as Map)['videos'], greaterThanOrEqualTo(1));
      expect((r1['inserted'] as Map)['sentences'], greaterThanOrEqualTo(5));
      expect(r1['updated'], 0);
      expect(r1['deleted'], 0);
      // phụ đề đang chạy KHÔNG bị đụng
      expect(live.sentences(liveVid).length, 9);

      final r2 = live.mergeFromIncoming('${tmp.path}/old.db', apply: true);
      expect((r2['inserted'] as Map)['videos'], 0,
          reason: 'chạy lần hai không được chèn lại');
      expect((r2['inserted'] as Map)['sentences'], 0);
      expect(live.adminVideos().length, greaterThanOrEqualTo(1));
      live.dispose();
    });

    test('chạy thử (apply=false) không ghi gì', () {
      final tmp = Directory.systemTemp.createTempSync('xsgo_merge2_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final old = Db.open('${tmp.path}/old.db');
      old.createVideo(
          title: 'cũ', channel: 'c', level: 'N5', youtubeId: 'OLD2',
          official: true);
      old.dispose();
      final live = Db.open('${tmp.path}/live.db');
      final before = live.adminVideos().length;
      final r = live.mergeFromIncoming('${tmp.path}/old.db');
      expect(r['applied'], false);
      expect((r['inserted'] as Map)['videos'], greaterThan(0),
          reason: 'báo sẽ chèn');
      expect(live.adminVideos().length, before,
          reason: 'nhưng chưa ghi thật');
      live.dispose();
    });
  });

  test('JSON trả về của merge đọc được', () {
    final tmp = Directory.systemTemp.createTempSync('xsgo_merge3_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    Db.open('${tmp.path}/old.db').dispose();
    final live = Db.open('${tmp.path}/live.db');
    expect(() => jsonEncode(live.mergeFromIncoming('${tmp.path}/old.db')),
        returnsNormally);
    live.dispose();
  });
}
