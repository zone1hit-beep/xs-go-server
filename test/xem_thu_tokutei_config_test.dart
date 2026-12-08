// Cấu hình xem thử Tokutei đọc từ máy chủ, mặc định TẮT.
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

  Future<Map<String, dynamic>> doc() async {
    final r = await Future.sync(
        () => api(Request('GET', Uri.parse('http://x/config'))));
    return (jsonDecode(await r.readAsString()) as Map)['tokuteiPreview']
        as Map<String, dynamic>;
  }

  test('mặc định TẮT — mở nhầm nội dung đã bán thì không lấy lại được', () async {
    expect((await doc())['bat'], false);
  });

  test('admin bật và chọn được bài nào là bài xem thử', () async {
    db.setConfig('tokutei_preview_enabled', '1');
    db.setConfig('tokutei_preview_lesson', '5');
    db.setConfig('tokutei_preview_questions', '4');
    final c = await doc();
    expect(c['bat'], true);
    expect(c['baiXemThu'], 5);
    expect(c['soCauLuyenTap'], 4);
  });

  test('giá trị rác lùi về mặc định an toàn, số âm kẹp về 0', () async {
    db.setConfig('tokutei_preview_enabled', '1');
    db.setConfig('tokutei_preview_lesson', 'bài đầu');
    db.setConfig('tokutei_preview_questions', '-9');
    final c = await doc();
    expect(c['baiXemThu'], 0);
    expect(c['soCauLuyenTap'], 0);
  });
}
