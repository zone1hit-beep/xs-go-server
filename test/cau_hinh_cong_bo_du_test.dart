// Khoá nào Admin GHI và app ĐỌC thì `/config` phải CÔNG BỐ.
//
// Phát hiện 21/9 khi quét sau sáu lỗi cùng kiểu "hỏng im lặng": Admin trên
// iOS ghi `announce_ios`, app trên iOS đọc `announce_ios` — nhưng khoá đó
// KHÔNG nằm trong `publicConfigKeys`, nên `/config` không bao giờ trả nó.
// Sếp viết thông báo trên iPhone, thấy "Đã lưu ✓", và không một học viên nào
// nhận được. Giá trị nằm yên trong DB mãi mãi.
//
// Android thoát vì nó ghi KÈM khoá không hậu tố (`announce`) và app có đường
// lùi về đó. iOS chỉ đọc đúng một khoá `announce_ios`, không có đường lùi —
// nên nó chết hẳn.
//
// Phép kiểm này chặn CẢ LỚP lỗi chứ không vá một khoá: thêm khoá mới vào
// Admin mà quên công bố là trượt ngay tại đây.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';

/// Mọi khoá app CÓ THỂ đọc từ `/config`.
///
/// Chép tay từ `admin_screen.dart` + `remote_config.dart` là có chủ ý: nếu
/// sinh tự động từ chính mã nguồn thì phép kiểm sẽ "đúng" kể cả khi cả hai
/// bên cùng sai.
const _khoaAppDoc = [
  'freePreview',
  // iOS — KHÔNG có đường lùi, thiếu công bố là chết hẳn.
  'announce_ios', 'announce_my_ios', 'announce_id_ios', 'announce_ne_ios',
  'selling_enabled_ios',
  // Android — có đường lùi về khoá không hậu tố, nhưng vẫn nên công bố.
  'announce', 'announce_my', 'announce_id', 'announce_ne',
  'bjtPrice', 'tokuteiPrice', 'saleBadge', 'selling_enabled',
  // Công tắc từng mục bán.
  'ban_bjt', 'ban_tokutei', 'ban_premium',
];

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Map<String, dynamic>> congKhai() async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/config'))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return Map<String, dynamic>.from(b['config'] as Map);
  }

  for (final khoa in _khoaAppDoc) {
    test('$khoa: admin đặt → /config trả lại', () async {
      db.setConfig(khoa, 'GIA_TRI_THU');
      expect((await congKhai())[khoa], 'GIA_TRI_THU',
          reason: '$khoa lưu được nhưng không bao giờ tới app — '
              'sếp thấy "Đã lưu ✓" mà không có gì thay đổi');
    });
  }

  test('thông báo iOS đi được trọn đường: đặt → công bố', () async {
    db.setConfig('announce_ios', 'Chào học viên iOS!');
    db.setConfig('announce_my_ios', 'မင်္ဂလာပါ');
    final c = await congKhai();
    expect(c['announce_ios'], 'Chào học viên iOS!');
    expect(c['announce_my_ios'], 'မင်္ဂလာပါ');
  });

  test('khoá KHÔNG có trong danh sách vẫn bị chặn — không nới bừa', () async {
    db.setConfig('bi_mat_noi_bo', 'đừng-lộ');
    expect((await congKhai()).containsKey('bi_mat_noi_bo'), isFalse,
        reason: 'công bố phải là danh sách trắng, không phải mở toang');
  });
}
