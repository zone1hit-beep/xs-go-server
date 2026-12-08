// Cấu hình quảng cáo đọc từ MÁY CHỦ, đổi được mà không phải phát hành app mới.
//
// Một thiết lập quảng cáo chỉ sửa được bằng bản app mới nghĩa là mỗi lần điều
// chỉnh phải chờ Apple duyệt — và cái van đóng khẩn cấp thì lại càng không
// được phụ thuộc vào hàng đợi duyệt của người khác.
//
// Mặc định khi máy chủ chưa nói gì: TẮT. Fail-closed — im lặng còn hơn tự bật
// quảng cáo bằng một giá trị đoán.
import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  test('chưa cấu hình gì → TẮT', () {
    final c = cauHinhQuangCao(db);
    expect(c['bat'], false);
    expect(c['toiDaMoiNgay'], 0);
  });

  test('bật được từ máy chủ', () {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_mid_every_min', '10');
    db.setConfig('ads_max_per_video', '3');
    db.setConfig('ads_max_per_day', '20');
    final c = cauHinhQuangCao(db);
    expect(c['bat'], true);
    expect(c['phutMoiLanGiua'], 10);
    expect(c['toiDaMoiVideo'], 3);
    expect(c['toiDaMoiNgay'], 20);
  });

  test('CÔNG TẮC KHẨN: ads_kill=1 đè lên mọi thứ', () {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_kill', '1');
    expect(cauHinhQuangCao(db)['bat'], false,
        reason: 'van đóng khẩn phải thắng mọi thiết lập khác');
  });

  test('giá trị rác không làm vỡ, lùi về mặc định an toàn', () {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_mid_every_min', 'mười phút');
    db.setConfig('ads_max_per_day', '');
    final c = cauHinhQuangCao(db);
    expect(c['phutMoiLanGiua'], 10, reason: 'chuỗi không đọc được → mặc định');
    expect(c['toiDaMoiNgay'], 0, reason: 'rỗng → 0, tức không chiếu');
  });

  test('số âm bị kẹp về 0, không thành chiếu vô hạn', () {
    db.setConfig('ads_enabled', '1');
    db.setConfig('ads_max_per_video', '-3');
    expect(cauHinhQuangCao(db)['toiDaMoiVideo'], 0);
  });

  test('khoá cấu hình quảng cáo nằm trong danh sách CÔNG KHAI', () {
    // App phải đọc được, nếu không thì cấu hình máy chủ vô nghĩa.
    for (final k in [
      'ads_enabled', 'ads_start', 'ads_mid', 'ads_near_end',
      'ads_mid_every_min', 'ads_duration_sec',
      'ads_max_per_video', 'ads_max_per_day', 'ads_kill',
    ]) {
      expect(khoaCauHinhCongKhai.contains(k), isTrue, reason: 'thiếu $k');
    }
  });
}
