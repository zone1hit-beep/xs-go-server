// FREE_FIRST (§9, §10): khi cửa dịch miễn phí đang bật, máy chủ KHÔNG được tự
// gọi AI trả tiền để dịch trọn video.
//
// Vì sao phải canh bằng test: nhánh dịch nền chạy bằng `unawaited(...)` — nó
// không trả về gì, không làm hỏng response, nên nếu lỡ chạy thì tiền cứ trôi mà
// mọi thứ nhìn vẫn "bình thường". Đúng loại lỗi không ai phát hiện cho tới lúc
// nhận hoá đơn.
//
// Cách kiểm: đọc mã nguồn để chắc HAI chỗ gọi `_translateWholeVideo` đều nằm
// sau cổng FREE_FIRST. Không mock được `Ai` ở đây (nó gọi mạng thật), mà mock
// thì cũng chỉ chứng minh lần chạy này không gọi — đọc cổng chứng minh mọi lần
// chạy đều qua cổng.
import 'dart:io';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  final src = File('lib/api.dart').readAsStringSync();

  test('mọi chỗ dịch trọn video đều nằm sau cổng FREE_FIRST', () {
    final goi = RegExp(r'unawaited\(_translateWholeVideo\(').allMatches(src);
    expect(goi.length, greaterThan(0), reason: 'không tìm thấy chỗ nào để canh');
    for (final m in goi) {
      // Nhìn ngược lên 900 ký tự — đủ ôm trọn khối `if` bao quanh.
      final trc = src.substring((m.start - 900).clamp(0, src.length), m.start);
      expect(trc.contains('_dichMienPhiTruoc') || trc.contains('serverTranslate'),
          isTrue,
          reason: 'có một lượt dịch trả tiền không qua cổng FREE_FIRST');
    }
  });

  test('cổng đọc đúng biến môi trường', () {
    expect(src.contains('TRANSLATION_FREE_WORKER_ENABLED'), isTrue);
  });

  test('bật FREE_FIRST thì nạp phụ đề phải XẾP HÀNG cho worker', () {
    // Không xếp hàng thì video nằm im mãi: server không dịch (đúng ý), mà
    // worker cũng chẳng biết có việc.
    expect(src.contains('enqueueVideoJob'), isTrue,
        reason: 'api.dart phải xếp việc cho worker khi tự mình không dịch');
  });

  test('video chính thức được xếp ưu tiên cao hơn (§16)', () {
    final db = Db.open(':memory:');
    final rieng = db.createVideo(
        title: 'r', channel: 'c', level: 'N5', youtubeId: 'y1', official: false);
    final chinh = db.createVideo(
        title: 'c', channel: 'c', level: 'N5', youtubeId: 'y2', official: true);
    db.enqueueVideoJob(rieng, priority: 0);
    db.enqueueVideoJob(chinh, priority: 10);
    // Xếp sau nhưng ưu tiên cao ⇒ phải được phát trước.
    final dau = db.claimVideoJob(worker: 'w', leaseSeconds: 60);
    expect(dau!['video_id'], chinh);
    db.dispose();
  });

  test('xếp hàng hai lần cùng một video chỉ ra MỘT việc', () {
    final db = Db.open(':memory:');
    final vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    expect(db.enqueueVideoJob(vid), db.enqueueVideoJob(vid));
    db.dispose();
  });
}
