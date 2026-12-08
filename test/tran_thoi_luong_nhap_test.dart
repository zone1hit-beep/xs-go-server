// Trần thời lượng video riêng — do MÁY CHỦ quyết, theo gói đã mua.
//
// Không tin thời lượng do máy khách khai: đó là tài nguyên tính phí, và một
// con số client tự gửi thì sửa được bằng một dòng lệnh.
//
// Chỗ khó: YouTube oEmbed KHÔNG trả thời lượng, mà đường lấy thời lượng chính
// xác thì cần API trả tiền — `PAID_ALLOWED=false`. Nên trần không chặn được
// lúc THÊM; nó chặn tại lúc thời lượng TRỞ NÊN BIẾT ĐƯỢC, tức khi máy phụ nạp
// phụ đề/nguồn về. Chưa biết thì HOÃN, không đoán.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  group('trần theo gói', () {
    test('Free không được nhập video riêng', () {
      expect(Db.tranThoiLuongGiay(const {}), 0);
    });
    test('Monthly 30 phút', () {
      expect(Db.tranThoiLuongGiay(const {'video_monthly'}), 1800);
    });
    test('Yearly 60 phút', () {
      expect(Db.tranThoiLuongGiay(const {'video_yearly'}), 3600);
    });
    test('All Access 120 phút', () {
      expect(Db.tranThoiLuongGiay(const {'all_access_lifetime'}), 7200);
    });
    test('gói cao hơn thắng khi có nhiều quyền', () {
      expect(
          Db.tranThoiLuongGiay(const {'video_monthly', 'all_access_lifetime'}),
          7200);
    });
    test('BJT/Tokutei KHÔNG cho nhập video riêng', () {
      expect(Db.tranThoiLuongGiay(const {'bjt_lifetime'}), 0);
      expect(Db.tranThoiLuongGiay(const {'tokutei_nn'}), 0);
    });
  });

  group('quyết định theo thời lượng', () {
    const quyen = {'video_monthly'}; // trần 1800

    test('trong trần thì cho chạy', () {
      expect(Db.quyetDinhThoiLuong(quyen, giay: 1799), QuyetDinhNhap.choChay);
      expect(Db.quyetDinhThoiLuong(quyen, giay: 1800), QuyetDinhNhap.choChay);
    });

    test('vượt trần thì TỪ CHỐI', () {
      expect(Db.quyetDinhThoiLuong(quyen, giay: 1801), QuyetDinhNhap.tuChoi);
    });

    test('CHƯA BIẾT thời lượng thì HOÃN, không đoán', () {
      // Đoán "chắc là ngắn" rồi cho chạy là cách một video 4 tiếng lọt vào
      // hàng đợi miễn phí. Đoán "chắc là dài" rồi từ chối là cắt oan người
      // đã trả tiền. Hoãn cho tới khi biết là câu trả lời duy nhất đúng.
      expect(Db.quyetDinhThoiLuong(quyen, giay: null), QuyetDinhNhap.hoan);
      expect(Db.quyetDinhThoiLuong(quyen, giay: 0), QuyetDinhNhap.hoan);
    });

    test('ĐANG PHÁT TRỰC TIẾP thì từ chối — không có điểm kết thúc', () {
      expect(Db.quyetDinhThoiLuong(quyen, giay: 999, dangLive: true),
          QuyetDinhNhap.tuChoi);
    });

    test('không có quyền thì từ chối dù video ngắn', () {
      expect(Db.quyetDinhThoiLuong(const {}, giay: 10), QuyetDinhNhap.tuChoi);
    });

    test('thời lượng ÂM là dữ liệu rác → hoãn, không cho qua', () {
      expect(Db.quyetDinhThoiLuong(quyen, giay: -5), QuyetDinhNhap.hoan);
    });
  });
}
