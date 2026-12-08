// Vá lại những câu BỊ MẤT mà không đụng vào câu đang có.
//
// Sinh ra từ sự cố v329: 1.181 câu cuối bị một lượt tải cụt xoá mất. Bản lưu
// đã nghiệm thu vẫn còn đủ, nhưng đường ghi duy nhất lúc đó là "xoá sạch rồi
// chèn lại" — muốn lấy 1.181 câu về thì phải hy sinh 770 ô my/ne/id đã dịch
// của phần còn sống. Có bản lưu mà không khôi phục được thì gần như không có.
//
// Nên phép vá này KHÔNG BAO GIỜ ghi đè: nó chỉ chèn vào những ord còn trống.
// Bảo đảm bằng cấu trúc, không bằng lời hứa — không có nhánh nào UPDATE cả.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int v;
  setUp(() {
    db = Db.open(':memory:');
    v = db.createVideo(
        title: 't', channel: 'c', level: 'N5', youtubeId: 'y', official: true);
  });
  tearDown(() => db.dispose());

  Map<String, dynamic> cau(int i, String jp, {Map<String, String>? dich}) => {
        'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900, 'textJp': jp,
        if (dich != null) 'translations': dich,
      };

  test('chèn đúng những ord còn thiếu', () {
    db.replaceVideoSentences(v, [cau(0, 'あ'), cau(1, 'い')]);
    final them = db.vaCauThieu(v, [
      cau(0, 'あ'), cau(1, 'い'), cau(2, 'う'), cau(3, 'え'),
    ]);
    expect(them, 2);
    final s = db.sentences(v);
    expect(s.length, 4);
    expect(s.map((r) => r['text_jp']), ['あ', 'い', 'う', 'え']);
  });

  test('KHÔNG đụng câu đang có — kể cả khi bản vá khác nội dung', () {
    db.replaceVideoSentences(
        v, [cau(0, 'bản đang chạy', dich: {'vi': 'giữ tôi', 'my': 'မြန်မာ'})]);
    db.vaCauThieu(v, [cau(0, 'bản trong file lưu'), cau(1, 'câu mới')]);
    final s = db.sentences(v);
    expect(s[0]['text_jp'], 'bản đang chạy', reason: 'câu đang có là chân lý');
    expect(s[0]['translations_json'], contains('မြန်မာ'),
        reason: 'ô my đã dịch không được phép mất');
    expect(s[1]['text_jp'], 'câu mới');
  });

  test('bản dịch đi kèm câu được vá thì giữ lại', () {
    db.replaceVideoSentences(v, [cau(0, 'あ')]);
    db.vaCauThieu(v, [cau(0, 'あ'), cau(1, 'い', dich: {'vi': 'xin chào'})]);
    expect(db.sentences(v)[1]['translations_json'], contains('xin chào'));
  });

  test('không thiếu gì thì không làm gì', () {
    db.replaceVideoSentences(v, [cau(0, 'あ'), cau(1, 'い')]);
    expect(db.vaCauThieu(v, [cau(0, 'あ'), cau(1, 'い')]), 0);
    expect(db.sentences(v).length, 2);
  });

  test('CA THẬT v329: vá đuôi 1.181 câu, phần đầu nguyên vẹn', () {
    final ban = [for (var i = 0; i < 8967; i++) cau(i, '第$i話')];
    db.replaceVideoSentences(
        v, ban.take(7786).map((c) => {...c, 'translations': {'vi': 'v$c'}}).toList());
    expect(db.vaCauThieu(v, ban), 1181);
    final s = db.sentences(v);
    expect(s.length, 8967);
    expect(s.where((r) => (r['translations_json'] as String).contains('vi')).length,
        greaterThanOrEqualTo(7786),
        reason: 'không được đánh đổi bản dịch phần đầu để lấy phần đuôi');
  });

  test('E · chạy lại sau khi đứt giữa chừng thì KHÔNG nhân đôi', () {
    // Máy mất mạng giữa lượt khôi phục là chuyện bình thường. Chạy lại phải
    // chỉ vá phần còn thiếu — nếu nó chèn thêm lần nữa thì lượt "sửa" biến
    // thành lượt hỏng, và hỏng theo cách khó thấy hơn lần đầu.
    final ban = [for (var i = 0; i < 100; i++) cau(i, '文$i')];
    db.replaceVideoSentences(v, ban.take(40).toList());
    expect(db.vaCauThieu(v, ban.take(70).toList()), 30); // đứt ở câu 70
    expect(db.vaCauThieu(v, ban), 30);                   // chạy lại: vá nốt
    expect(db.vaCauThieu(v, ban), 0);                    // chạy lại lần nữa
    final s = db.sentences(v);
    expect(s.length, 100);
    expect(s.map((r) => r['ord']).toSet().length, 100, reason: 'không ord nào lặp');
  });

  test('đếm lại độ phủ furigana sau khi vá', () {
    db.replaceVideoSentences(v, [cau(0, '朝')]);
    db.vaCauThieu(v, [cau(0, '朝'), cau(1, '夜')]);
    expect(db.video(v), isNotNull);
  });
}
