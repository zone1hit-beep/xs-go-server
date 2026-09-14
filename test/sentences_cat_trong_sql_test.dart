// `afterOrd` phải cắt trong SQL, không nạp cả video rồi bỏ qua ở Dart.
//
// Sự cố 14/9: `/source` nạp TOÀN BỘ câu của video rồi mới `continue` qua
// những câu <= afterOrd, và jsonDecode `translations_json` cho từng câu.
// Video 329 có 8.967 câu, worker quét 200 trang ⇒ 1,76 triệu lần jsonDecode
// cho MỘT lần quét.
//
// Máy chủ Dart chạy MỘT luồng, nên mỗi lượt gọi 2,5 giây khoá cứng cả tiến
// trình. Đo được: 23% lượt kiểm `/health` hết giờ khi worker chạy, 0% khi
// worker dừng — tức học viên mở app cứ bốn lần thì một lần không lên.
//
// Đây là O(n²) đội lốt phân trang: mỗi trang làm lại việc của mọi trang trước.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int vid;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1',
        official: true);
    db.replaceVideoSentences(vid, [
      for (var i = 0; i < 500; i++)
        {'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
         'textJp': 'これは$i番目の文です。'}
    ]);
  });


  test('không truyền sauOrd ⇒ trả đủ, như cũ', () {
    expect(db.sentences(vid).length, 500);
  });

  test('sauOrd cắt đúng, và chỉ trả phần SAU nó', () {
    final r = db.sentences(vid, sauOrd: 480);
    expect(r.length, 19, reason: 'ord 481..499');
    expect(r.first['ord'], 481);
    expect(r.last['ord'], 499);
  });

  test('sauOrd ở cuối ⇒ rỗng, không trả lại câu cũ', () {
    expect(db.sentences(vid, sauOrd: 499), isEmpty);
    expect(db.sentences(vid, sauOrd: 9999), isEmpty);
  });

  test('vẫn đúng thứ tự ord', () {
    final r = db.sentences(vid, sauOrd: 100);
    final ords = [for (final c in r) c['ord'] as int];
    expect(ords, equals([...ords]..sort()));
  });

  test('phân trang hết video KHÔNG bỏ sót, KHÔNG lặp', () {
    // Chính vòng lặp mà `/source` dùng. Nếu cắt sai thì hoặc mất câu, hoặc
    // worker nhận lại câu cũ và dịch đi dịch lại mãi.
    final thay = <int>[];
    int? sau;
    for (var trang = 0; trang < 100; trang++) {
      final r = db.sentences(vid, sauOrd: sau).take(20).toList();
      if (r.isEmpty) break;
      thay.addAll([for (final c in r) c['ord'] as int]);
      sau = r.last['ord'] as int;
    }
    expect(thay.length, 500);
    expect(thay.toSet().length, 500, reason: 'không được lặp câu nào');
    expect(thay, equals([for (var i = 0; i < 500; i++) i]));
  });

  test('có index (video_id, ord) để không phải sắp xếp lại', () {
    final r = db.raw(
        "SELECT name FROM sqlite_master WHERE type='index' "
        "AND tbl_name='sentences'");
    final ten = [for (final x in r) x['name'] as String];
    expect(ten, contains('idx_sentences_video_ord'),
        reason: 'thiếu index thì SQLite vẫn quét và sắp xếp cả video');
  });
}
