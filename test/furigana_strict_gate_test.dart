// Cổng xuất bản CHẶT: chỉ COMPLETE / NOT_APPLICABLE mới qua chốt furigana.
//
// Cờ `FURIGANA_STRICT_GATE` mặc định TẮT có chủ ý — siết cổng trước khi backlog
// tự vá xong sẽ đẩy hàng loạt video sang `needs_attention` và làm đường ống
// zero-touch đứng im. Test này chứng minh cả HAI trạng thái của cờ đều xử sự
// đúng, bằng cách dựng tiến trình thật chứ không soi chuỗi mã nguồn.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

Future<Map<String, dynamic>> _do({required bool chat}) async {
  final r = await Process.run(
      Platform.resolvedExecutable, ['run', 'test/strict_gate_probe.dart'],
      environment: {if (chat) 'FURIGANA_STRICT_GATE': '1'},
      workingDirectory: Directory.current.path);
  if (r.exitCode != 0) {
    throw StateError('probe hỏng (${r.exitCode}): ${r.stderr}');
  }
  final dong = const LineSplitter()
      .convert(r.stdout as String)
      .lastWhere((l) => l.trim().startsWith('{'));
  return jsonDecode(dong) as Map<String, dynamic>;
}

void main() {
  test('cờ TẮT: chỉ chặn khi ruby rỗng hoàn toàn', () async {
    final k = await _do(chat: false);
    expect(k['du'], isEmpty, reason: 'đủ ruby ⇒ qua cổng');
    expect(k['thieu'], isEmpty,
        reason: '1/10 câu có ruby vẫn qua — yếu, và cố ý yếu cho tới khi drain xong');
    expect(k['khong'], contains('FURIGANA_RONG'));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('cờ BẬT: PARTIAL và MISSING đều fail-closed, kèm số câu còn thiếu',
      () async {
    final k = await _do(chat: true);
    expect(k['du'], isEmpty, reason: 'COMPLETE vẫn phải qua');
    expect((k['thieu'] as List).join(' '), contains('FURIGANA_THIEU:9'),
        reason: 'PARTIAL bị chặn, và nói rõ còn thiếu bao nhiêu câu');
    expect((k['khong'] as List).join(' '), contains('FURIGANA_THIEU:10'));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
