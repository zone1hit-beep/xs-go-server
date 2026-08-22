// ĐƠN VỊ HIỂN THỊ karaoke = TỪ có nghĩa, không phải cụm ruby.
//
// Test iPhone 23/08/2026: `入る` chỉ sáng chữ `入`, `る` rơi ra ngoài. Markup
// `[漢字|かな]` CỐ Ý chỉ bọc phần Hán tự (để ruby không đè okurigana), nên lấy
// cụm ruby làm đơn vị hiển thị là sai. Worker (có SudachiPy) gửi kèm ranh giới
// TỪ; ở đây chỉ việc đánh số nhóm `g` cho từng token.
//
// `g` là trường THÊM VÀO: app build 17 đang chạy ngoài kia bỏ qua nó và hiển
// thị y như cũ. Không được đổi `surface`/`reading` của token.
import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';

void main() {
  group('parseJpUnits', () {
    test('okurigana nằm CÙNG nhóm với Hán tự của nó', () {
      final (tokens, _, plain) = parseJpUnits(['[入|はい]る']);
      expect(plain, '入る');
      expect(tokens.map((t) => t['surface']).toList(), ['入', 'る']);
      expect(tokens.map((t) => t['g']).toList(), [0, 0],
          reason: '入 và る phải chung một đơn vị hiển thị');
      expect(tokens[0]['reading'], 'はい');
      expect(tokens[1].containsKey('reading'), isFalse);
    });

    test('mỗi đơn vị là một nhóm riêng', () {
      final (tokens, _, plain) = parseJpUnits(
          ['インドネシア', 'に', '[入|はい]る', 'ため', 'に', 'は']);
      expect(plain, 'インドネシアに入るためには');
      expect(tokens.map((t) => t['g']).toList(), [0, 1, 2, 2, 3, 4, 5]);
    });

    test('token bấm tra được vẫn đúng như cũ (chỉ cụm Hán tự)', () {
      final (tokens, words, _) = parseJpUnits(['[食|た]べました']);
      expect(tokens.where((t) => t['tappable'] == true).map((t) => t['surface']),
          ['食']);
      expect(words.single['term'], '食');
      expect(words.single['reading'], 'た');
    });

    test('đơn vị không có Hán tự vẫn thành một nhóm', () {
      final (tokens, _, plain) = parseJpUnits(['ありがとう', '。']);
      expect(plain, 'ありがとう。');
      expect(tokens.map((t) => t['g']).toList(), [0, 1]);
    });

    test('nối lại phải ĐÚNG NGUYÊN câu (không mất/đảo chữ)', () {
      const units = ['[見|み]て', 'いきましょう。'];
      final (tokens, _, plain) = parseJpUnits(units);
      expect(tokens.map((t) => t['surface']).join(), plain);
      expect(plain, '見ていきましょう。');
    });

    test('KHÔNG được nuốt dấu cách của chữ latin', () {
      // `Bite size Japanese` từng ra `BitesizeJapanese`: _parseJp cắt theo dấu
      // cách rồi VỨT dấu cách đi, nên chữ latin dính vào nhau trên màn hình.
      final (tokens, _, plain) = parseJpUnits(['Bite size Japanese', 'の']);
      expect(plain, 'Bite size Japaneseの');
      expect(tokens.map((t) => t['surface']).join(), plain,
          reason: 'nối token lại phải ra đúng câu, không mất ký tự nào');
    });

    test('danh sách rỗng → không ném lỗi', () {
      final (tokens, words, plain) = parseJpUnits(const []);
      expect(tokens, isEmpty);
      expect(words, isEmpty);
      expect(plain, '');
    });

    test('kết quả GIỐNG parseSubtitles cũ trừ trường g (build 17 an toàn)', () {
      // Cùng một câu, gửi kiểu cũ (một chuỗi) và kiểu mới (đơn vị) phải ra
      // cùng surface/reading — chỉ khác ở chỗ có thêm `g`.
      final (uTokens, uWords, uPlain) =
          parseJpUnits(['[私|わたし]', 'は', '[学生|がくせい]です']);
      expect(uPlain, '私は学生です');
      expect(uTokens.map((t) => t['surface']).toList(),
          ['私', 'は', '学生', 'です']);
      expect(uTokens.map((t) => t['g']).toList(), [0, 1, 2, 2]);
      expect(uWords.map((w) => w['term']).toList(), ['私', '学生']);
    });
  });
}
