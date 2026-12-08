// Chốt chặn: mã máy chủ KHÔNG được trỏ ra ngoài repo bằng đường dẫn tuyệt đối.
//
// Sếp đã quyết Antigravity bị gỡ vĩnh viễn khỏi XS GO. Nhưng lệnh miệng không
// tự canh được — một lần "tạm để đó cho tiện" là nó quay lại. Test này canh
// bằng mã nguồn: bất kỳ đường dẫn /Users/... nào trong lib/ hay bin/ đều đỏ.
//
// Vì sao rộng hơn chỉ mỗi chữ "antigravity": vấn đề không nằm ở cái tên, mà ở
// việc production chạy một chương trình nằm ngoài repo, không ai kiểm phiên
// bản, không có trong image Docker — nên nhánh đó vừa chết vừa là chỗ chèn
// lệnh. Cấm cả họ, không cấm mỗi một cái tên.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final files = [
    for (final d in ['lib', 'bin'])
      ...Directory(d)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
  ];

  test('có quét được file, không phải danh sách rỗng', () {
    expect(files.length, greaterThan(5));
  });

  for (final f in files) {
    test('${f.path} không trỏ ra đường dẫn tuyệt đối ngoài repo', () {
      final src = f.readAsStringSync();
      expect(RegExp(r'/Users/[A-Za-z0-9._-]+/').hasMatch(src), isFalse,
          reason: 'đường dẫn máy cá nhân không chạy được trên production');
      expect(src.toLowerCase().contains('antigravity'), isFalse,
          reason: 'Antigravity đã bị gỡ vĩnh viễn khỏi XS GO');
      expect(src.contains('.gemini/'), isFalse);
    });
  }
}
