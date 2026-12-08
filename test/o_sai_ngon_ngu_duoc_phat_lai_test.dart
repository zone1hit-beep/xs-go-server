// Ô dịch SAI NGÔN NGỮ phải được xếp lại vào việc.
//
// Sếp chụp iPhone thật 7/9: chọn tiếng Sinhala, trình phát hiện tiếng Anh.
// Đo được 166/231 video như vậy ở si, 165/231 ở bn.
//
// Gốc lỗi KHÔNG phải fallback — cột `si` trong DB chứa sẵn tiếng Anh (dữ liệu
// cũ, ghi trước khi có bộ kiểm hệ chữ). Cái làm nó không thể tự lành là hàng
// đợi: nó coi "ô không rỗng" là "đã dịch", nên ô tiếng Anh vừa SAI vừa KHÔNG
// BAO GIỜ được phát lại. Không cảnh báo nào, không tự khỏi.
import 'dart:convert';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;

  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int dungVideo() {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'abc',
        official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': 'はい皆さん、こんにちは。'},
    ]);
    return v;
  }

  Set<String> daDich(int v) {
    final raw = db.sentences(v).first['translations_json'] as String? ?? '{}';
    final m = jsonDecode(raw) as Map;
    return {
      for (final e in m.entries)
        if (Db.dungHeChuDich(e.key as String, e.value as String))
          e.key as String
    };
  }

  test('tiếng ANH trong ô si → KHÔNG tính là đã dịch', () {
    final v = dungVideo();
    final sid = db.sentences(v).first['id'] as int;
    // Đúng chuỗi sếp chụp được trên máy thật.
    db.cacheTranslation(sid, 'si', 'Yes everyone, hello.');
    expect(daDich(v).contains('si'), isFalse,
        reason: 'ô này phải được xếp lại vào việc, không được coi là xong');
  });

  test('tiếng SINHALA thật → tính là đã dịch, KHÔNG dịch lại', () {
    final v = dungVideo();
    final sid = db.sentences(v).first['id'] as int;
    db.cacheTranslation(sid, 'si', 'ඔව් හැමෝටම, ආයුබෝවන්.');
    expect(daDich(v).contains('si'), isTrue,
        reason: 'bản dịch ĐÚNG không được đem dịch lại — mất công và mất tiền');
  });

  test('một ô sai KHÔNG kéo theo ô đúng của tiếng khác', () {
    // Cách ly theo từng ô: đây là điều kiện để một câu hỏng không chặn việc
    // không liên quan (mục 6 sếp đặt 7/9).
    final v = dungVideo();
    final sid = db.sentences(v).first['id'] as int;
    db.cacheTranslation(sid, 'si', 'Yes everyone, hello.');       // SAI
    db.cacheTranslation(sid, 'vi', 'Chào mọi người, xin chào.');  // ĐÚNG
    db.cacheTranslation(sid, 'bn', 'সবাইকে হ্যালো।');              // ĐÚNG
    final xong = daDich(v);
    expect(xong, containsAll(<String>['vi', 'bn']));
    expect(xong.contains('si'), isFalse);
  });

  test('ô rỗng và ô sai ngôn ngữ được đối xử NHƯ NHAU', () {
    final v = dungVideo();
    final sid = db.sentences(v).first['id'] as int;
    db.cacheTranslation(sid, 'bn', '');
    expect(daDich(v).contains('bn'), isFalse);
    db.cacheTranslation(sid, 'bn', 'Yes everyone, hello.');
    expect(daDich(v).contains('bn'), isFalse,
        reason: 'cả hai đều là "chưa có bản dịch đọc được"');
  });
}
