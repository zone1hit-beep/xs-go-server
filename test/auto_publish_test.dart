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

  test('video BỊ CHẶN ở đầu hàng KHÔNG được chặn video sạch phía sau', () {
    // Sự cố production 3/9: 34 job ở CHỜ DUYỆT, 11 job ĐẦU đều bị chặn
    // (thiếu dấu QA), job sạch đầu tiên nằm ở vị trí thứ 12. `tuXuatBan` lấy
    // `ORDER BY id ASC LIMIT 5`, mà job bị chặn KHÔNG rời khỏi CHỜ DUYỆT —
    // chỉ trạng thái VIDEO đổi. Nên mỗi vòng 7 phút lại soi đúng 5 job hỏng
    // ấy, và 17 video sạch không bao giờ tới lượt. Kẹt đầu hàng, y hệt lỗi đã
    // sửa ở hàng đợi dịch bằng `luot_khong_tien`.
    //
    // Trần mỗi vòng phải giới hạn SỐ LƯỢT PUBLISH, không phải số job được soi.
    for (var i = 0; i < 6; i++) {
      toiChoDuyet(videoSach(duQa: false)); // bị chặn, và chặn vĩnh viễn
    }
    final sach = videoSach();
    toiChoDuyet(sach);

    expect(db.tuXuatBan(gioiHan: 5), 1,
        reason: 'video sạch nằm sau 6 video hỏng vẫn phải được xuất bản');
    expect(db.video(sach)!['published_at'], isNotNull);
  });

  test('trần mỗi vòng đếm số PUBLISH, không đếm số job soi qua', () {
    for (var i = 0; i < 4; i++) {
      toiChoDuyet(videoSach(duQa: false));
    }
    final ds = [for (var i = 0; i < 3; i++) videoSach()];
    for (final v in ds) {
      toiChoDuyet(v);
    }
    expect(db.tuXuatBan(gioiHan: 2), 2, reason: 'đúng trần, không hơn');
    expect(db.tuXuatBan(gioiHan: 2), 1, reason: 'vòng sau lấy nốt cái còn lại');
    expect(db.tuXuatBan(gioiHan: 2), 0);
  });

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
