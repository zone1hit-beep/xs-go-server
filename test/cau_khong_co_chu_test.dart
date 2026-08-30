// Câu KHÔNG có chữ Nhật nào thì không đòi bản dịch.
//
// Ca thật (video 301, ord 39): câu phụ đề là đúng một dấu `。`. Model trả `。`
// — đúng, chẳng có gì để dịch. Bộ kiểm chặn — cũng đúng, đó là "chép nguyên
// bản". Nhưng cổng hoàn thành vẫn đòi đủ vi/id cho câu đó, nên video kẹt vĩnh
// viễn vì HAI ô không thể nào điền đúng.
//
// Lỗi không nằm ở model cũng không ở bộ kiểm: nằm ở chỗ coi một dấu câu là
// câu cần dịch. Sửa ở đó, KHÔNG nới bộ kiểm.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  test('nhận diện câu không có chữ Nhật', () {
    expect(Db.coChuDeDich('。'), isFalse);
    expect(Db.coChuDeDich('、'), isFalse);
    expect(Db.coChuDeDich('  '), isFalse);
    expect(Db.coChuDeDich('...'), isFalse);
    expect(Db.coChuDeDich('？！'), isFalse);
    expect(Db.coChuDeDich('日本語。'), isTrue);
    expect(Db.coChuDeDich('はい'), isTrue);
    expect(Db.coChuDeDich('コーヒー'), isTrue);
    expect(Db.coChuDeDich('2024年'), isTrue, reason: '年 là chữ Hán');
  });

  test('cổng hoàn thành KHÔNG đòi dịch cho câu chỉ có dấu câu', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語です。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': {for (final l in Db.kTiengDangBat) l: '$l-ok'},
      },
      {
        'ord': 1, 'startMs': 1000, 'endMs': 1900, 'textJp': '。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
    ]);
    expect(db.missingRequiredLocales(v), isEmpty,
        reason: 'câu chỉ có dấu chấm không cần bản dịch nào');
  });

  test('câu CÓ chữ mà thiếu dịch thì vẫn bị đòi', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt2', official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語です。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
    ]);
    expect(db.missingRequiredLocales(v), isNotEmpty,
        reason: 'không được nới cho câu có chữ thật');
  });

  test('câu chỉ có dấu câu KHÔNG được đưa cho worker dịch', () {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt3', official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
    ]);
    expect(db.thieuBanDich(v, locales: Db.kTiengDangBat), isEmpty);
  });
}
