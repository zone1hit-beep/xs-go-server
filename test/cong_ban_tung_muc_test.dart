// Admin phải MỞ/KHOÁ được từng mục bán, không phải cả cụm.
//
// Sếp 21/9: "admin có thể mở hoặc khoá các mục bán mà app có cho học viên".
// Hiện chỉ có một công tắc `selling_enabled_*` bật/tắt TOÀN BỘ việc bán. Muốn
// tạm ngừng bán BJT mà vẫn bán Tokutei thì không có đường nào.
//
// MẶC ĐỊNH LÀ MỞ. Khoá chỉ khi admin chủ động đặt '0'. Nếu mặc định là đóng
// thì lần deploy đầu tiên sau thay đổi này sẽ tắt sạch doanh thu của mọi mục
// cho tới khi có người nhớ ra phải đi bật — một thay đổi thêm tính năng không
// được phép có hậu quả đó.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Map<String, String>> cauHinhCongKhai() async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/config'))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return Map<String, String>.from(b['config'] as Map);
  }

  for (final muc in kMucBan) {
    test('$muc: admin khoá được, và app ĐỌC ĐƯỢC trạng thái khoá', () async {
      db.setConfig(muc, '0');
      expect((await cauHinhCongKhai())[muc], '0',
          reason: 'khoá mà app không đọc được thì vẫn bán như thường');
    });

    test('$muc: chưa đặt gì thì coi như MỞ', () {
      expect(mucDangBan(db.allConfig(), muc), isTrue,
          reason: 'thêm tính năng không được tự tắt doanh thu đang chạy');
    });

    test('$muc: đặt "0" là khoá', () {
      db.setConfig(muc, '0');
      expect(mucDangBan(db.allConfig(), muc), isFalse);
    });

    test('$muc: đặt "1" là mở lại', () {
      db.setConfig(muc, '0');
      db.setConfig(muc, '1');
      expect(mucDangBan(db.allConfig(), muc), isTrue);
    });
  }

  test('khoá mục này KHÔNG ảnh hưởng mục kia', () {
    db.setConfig('ban_bjt', '0');
    final c = db.allConfig();
    expect(mucDangBan(c, 'ban_bjt'), isFalse);
    expect(mucDangBan(c, 'ban_tokutei'), isTrue);
    expect(mucDangBan(c, 'ban_premium'), isTrue);
  });

  test('có đủ ba mục bán app đang có', () {
    expect(kMucBan, ['ban_bjt', 'ban_tokutei', 'ban_premium']);
  });
}
