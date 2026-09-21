// Bóc danh sách nước từ trang YouTube.
//
// Không gọi mạng: cho thẳng đoạn HTML thật đã lưu, vì phép kiểm phụ thuộc
// mạng là phép kiểm không tin được.
import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';

void main() {
  test('bóc được danh sách nước', () {
    expect(
        docNuocTuTrang('...{"availableCountries":["JP"]}...'), ['JP']);
  });

  test('nhiều nước', () {
    expect(docNuocTuTrang('x{"availableCountries":["AD","AE","VN"]}y'),
        ['AD', 'AE', 'VN']);
  });

  test('không có trường đó → null, KHÔNG phải danh sách rỗng', () {
    expect(docNuocTuTrang('trang không liên quan'), isNull,
        reason: 'rỗng nghĩa là "không nước nào xem được" — sai hẳn nghĩa');
  });

  test('trang rỗng → null', () {
    expect(docNuocTuTrang(''), isNull);
  });

  test('chỉ lấy LẦN ĐẦU, không gộp nhiều khối', () {
    expect(
        docNuocTuTrang('{"availableCountries":["JP"]} '
            '{"availableCountries":["US","VN"]}'),
        ['JP']);
  });

  test('mã nước phải đúng 2 chữ hoa — bỏ rác', () {
    expect(docNuocTuTrang('{"availableCountries":["JP","xx","USA",""]}'),
        ['JP']);
  });
}
