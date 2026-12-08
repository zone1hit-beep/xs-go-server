// Bản dịch phải ĐÚNG NGÔN NGỮ, và ô sai ngôn ngữ phải được xếp lại vào việc.
//
// Sếp chụp iPhone thật 7/9: chọn tiếng Sinhala mà trình phát hiện tiếng Anh.
// Đo được 166/231 video như vậy ở si, 165/231 ở bn.
//
// Hai lỗi chồng nhau, và lỗi thứ hai mới là lỗi làm nó không tự lành:
//   1. Cột `si` trong DB chứa sẵn tiếng Anh (dữ liệu cũ, ghi trước khi có bộ
//      kiểm hệ chữ).
//   2. Hàng đợi coi "ô không rỗng" là "đã dịch" — nên ô tiếng Anh vừa SAI vừa
//      KHÔNG BAO GIỜ được xếp lại vào việc.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  group('nhận ra bản dịch sai ngôn ngữ', () {
    test('tiếng Anh trong ô Sinhala → KHÔNG tính là đã dịch', () {
      expect(Db.dungHeChuDich('si', 'Yes everyone, hello.'), isFalse,
          reason: 'đây đúng câu sếp chụp được trên máy thật');
    });

    test('tiếng Sinhala thật → tính là đã dịch', () {
      expect(Db.dungHeChuDich('si', 'ඔව් හැමෝටම, ආයුබෝවන්.'), isTrue);
    });

    test('tiếng Việt trong ô Bengali → KHÔNG tính là đã dịch', () {
      expect(Db.dungHeChuDich('bn', 'Chào mọi người, xin chào.'), isFalse);
    });

    test('Bengali/Myanmar/Nepali thật đều được nhận', () {
      expect(Db.dungHeChuDich('bn', 'সবাইকে হ্যালো।'), isTrue);
      expect(Db.dungHeChuDich('my', 'မင်္ဂလာပါ။'), isTrue);
      expect(Db.dungHeChuDich('ne', 'सबैलाई नमस्कार।'), isTrue);
    });

    test('ô rỗng luôn là CHƯA dịch', () {
      for (final l in ['si', 'bn', 'my', 'ne', 'vi', 'id', 'fil']) {
        expect(Db.dungHeChuDich(l, ''), isFalse, reason: l);
        expect(Db.dungHeChuDich(l, '   '), isFalse, reason: l);
        expect(Db.dungHeChuDich(l, null), isFalse, reason: l);
      }
    });
  });

  group('tiếng dùng chữ Latin: thà bỏ sót còn hơn xoá nhầm', () {
    // vi/id/fil đều viết bằng chữ Latin nên không phân biệt được bằng hệ chữ.
    // Ở đây CỐ Ý trả true: một bản dịch Indonesia đúng mà bị coi là sai thì
    // hệ thống sẽ xoá và dịch lại — mất một bản dịch tốt để chữa một lỗi
    // không có thật.
    test('id/fil/vi luôn được coi là hợp lệ nếu không rỗng', () {
      for (final l in ['vi', 'id', 'fil']) {
        expect(Db.dungHeChuDich(l, 'Yes everyone, hello.'), isTrue,
            reason: '$l: không đủ căn cứ để kết luận sai');
      }
    });

    test('nhưng rỗng thì vẫn là chưa dịch', () {
      expect(Db.dungHeChuDich('fil', ''), isFalse);
    });
  });

  test('mọi tiếng có bảng chữ riêng đều được canh', () {
    expect(Db.heChuDich.keys.toSet(), {'my', 'ne', 'si', 'bn'});
  });

  kiemBonMuc();
}

// --- Bốn mức tin cậy cho tiếng dùng chữ Latin (mục 2, 7/9) ---
//
// vi/id/fil đều viết bằng chữ Latin, nên tiếng Anh lọt vào ô Indonesia trông
// y hệt một bản dịch Indonesia đúng. Gộp "không biết" vào "đúng" thì tiếng
// Anh ở lại vĩnh viễn; gộp vào "sai" thì hệ thống xoá hàng chục nghìn bản
// dịch tốt. Nên phải có mức thứ tư.
void kiemBonMuc() {
  group('tiếng có bảng chữ riêng: bằng chứng chắc', () {
    test('đúng hệ chữ → DUNG', () {
      expect(Db.xepLoaiDich('si', 'ඔව් හැමෝටම.'), Db.dichDUNG);
      expect(Db.xepLoaiDich('bn', 'সবাইকে হ্যালো।'), Db.dichDUNG);
    });
    test('tiếng Anh trong ô Sinhala → SAI', () {
      expect(Db.xepLoaiDich('si', 'Yes everyone, hello.'), Db.dichSAI);
    });
  });

  group('tiếng dùng chữ Latin: thận trọng', () {
    test('có từ đặc trưng của tiếng đích → DUNG', () {
      expect(Db.xepLoaiDich('id', 'Ini adalah pelajaran yang baru.'),
          Db.dichDUNG);
      expect(Db.xepLoaiDich('fil', 'Ang aralin ay para sa mga bagong mag-aaral.'),
          Db.dichDUNG);
      expect(Db.xepLoaiDich('vi', 'Đây là bài học của bạn.'), Db.dichDUNG);
    });

    test('đầy từ tiếng Anh mà không có từ đặc trưng → NGHI', () {
      expect(
          Db.xepLoaiDich('id', 'This is the lesson that you have for today.'),
          Db.dichNGHI,
          reason: 'nghi ngờ thôi — chưa đủ để xoá một bản dịch');
    });

    test('câu quá ngắn để kết luận → KHONG_RO', () {
      expect(Db.xepLoaiDich('fil', 'Tapos.'), Db.dichKHONG_RO);
    });

    test('KHONG_RO KHÔNG được ngầm tính là xong', () {
      // Đây là luật quan trọng nhất của mục 2: không biết thì phải nói không
      // biết, chứ không được im lặng đếm là đã dịch.
      expect(Db.xepLoaiDich('fil', 'Tapos.'), isNot(Db.dichDUNG));
    });

    test('rỗng luôn là SAI', () {
      for (final l in ['vi', 'id', 'fil']) {
        expect(Db.xepLoaiDich(l, ''), Db.dichSAI, reason: l);
        expect(Db.xepLoaiDich(l, null), Db.dichSAI, reason: l);
      }
    });
  });

  test('bốn mức là bốn giá trị khác nhau', () {
    expect({Db.dichDUNG, Db.dichNGHI, Db.dichSAI, Db.dichKHONG_RO}.length, 4);
  });
}
