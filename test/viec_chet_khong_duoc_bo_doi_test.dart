// Việc CHẾT không được bỏ đói việc SỐNG — kể cả khi nó ưu tiên cao hơn.
//
// Đo trên production 27/9/2026 (bản sao KNOWN_GOOD 26/9):
//
//   ưu tiên 10 · 32 việc · luot_khong_tien = 863–864
//   ưu tiên  0 ·  2 việc · luot_khong_tien = 0
//
// 32 việc kia đã được xin lại ~864 lần MỖI việc và không tiến được một ô nào
// lần nào — mọi ô của chúng đều đã trượt bộ kiểm ≥6 lần nên bị treo. Hai việc
// ưu tiên 0 giữ **564 ô nguồn SẠCH** (video 327 + 309, chữ latin thường chỉ 1%,
// thấp hơn cả mức 3% của toàn bộ phần đã dịch xong) và CHƯA được xin một lần.
//
// Đây là con bug 31/8 quay lại qua khe hở mà bản vá hôm đó để lại. Chú thích
// tại chỗ nhận việc kể chính nó: video 225 còn một ô không bao giờ qua bộ kiểm,
// "nó thắng MỌI lượt, và video sếp vừa thêm không bao giờ tới lượt". Bản vá khi
// ấy thêm `luot_khong_tien ASC` — nhưng ĐẶT SAU `priority DESC`, nên nó chỉ gỡ
// được bỏ đói TRONG CÙNG một bậc ưu tiên. Giữa hai bậc thì không.
//
// Bộ đếm đã hô 864 suốt bao lâu không ai biết, và không chỗ nào đọc nó để hành
// động. Một con số không ai đọc thì bằng không có.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int videoCoCau(String yt, {int n = 1}) {
    final v = db.createVideo(
        title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < n; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。',
          'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    return v;
  }

  /// Đặt bộ đếm không-tiến, mô phỏng việc đã bị xin lại N lần mà không tiến.
  void datKhongTien(int jobId, int n) => db.raw(
      'UPDATE video_jobs SET luot_khong_tien = ? WHERE id = ?', [n, jobId]);

  test('việc CHẾT ưu tiên cao KHÔNG được chặn việc SỐNG ưu tiên thấp', () {
    final chet = db.enqueueVideoJob(videoCoCau('yt-chet'), priority: 10);
    final song = db.enqueueVideoJob(videoCoCau('yt-song'), priority: 0);
    datKhongTien(chet, 864);   // đúng con số đo trên production

    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], song,
        reason: 'việc 864 lượt không tiến phải nhường chỗ cho việc còn dịch được');
  });

  test('ưu tiên VẪN có tác dụng khi cả hai còn sống', () {
    final cao = db.enqueueVideoJob(videoCoCau('yt-cao'), priority: 10);
    db.enqueueVideoJob(videoCoCau('yt-thap'), priority: 0);
    // Không đặt bộ đếm: cả hai đều còn tiến được.
    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], cao,
        reason: 'video chính thức vẫn phải đi trước — thu hồi ưu tiên CHỈ áp '
            'cho việc đã chứng minh là không tiến được');
  });

  test('vài lượt không tiến KHÔNG đủ để mất ưu tiên', () {
    final cao = db.enqueueVideoJob(videoCoCau('yt-cao2'), priority: 10);
    db.enqueueVideoJob(videoCoCau('yt-thap2'), priority: 0);
    // Hết hạn mức miễn phí hay dính 429 làm bộ đếm tăng mà việc KHÔNG chết.
    datKhongTien(cao, 3);
    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], cao,
        reason: 'hết hạn mức tạm thời không phải là việc chết');
  });

  test('TỰ LÀNH: tiến được một ô là lấy lại ưu tiên ngay', () {
    final cao = db.enqueueVideoJob(videoCoCau('yt-lanh'), priority: 10);
    db.enqueueVideoJob(videoCoCau('yt-thap3'), priority: 0);
    datKhongTien(cao, 864);
    // Bộ đếm về 0 khi có tiến triển thật (đường `luuBanDich`/QA đã làm việc
    // này). Không có trạng thái riêng nào phải dọn.
    datKhongTien(cao, 0);
    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], cao,
        reason: 'thu hồi ưu tiên phải tự đảo lại, không cần ai gỡ tay');
  });

  test('nhiều việc chết thì việc sống vẫn ra trước tất cả', () {
    // Đúng hình dạng production: 32 chết ưu tiên 10, 2 sống ưu tiên 0.
    for (var i = 0; i < 32; i++) {
      datKhongTien(
          db.enqueueVideoJob(videoCoCau('yt-c$i'), priority: 10), 863 + i % 2);
    }
    final song = db.enqueueVideoJob(videoCoCau('yt-s1'), priority: 0);
    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], song, reason: '564 ô sạch không được chờ sau 32 việc chết');
  });

  test('giữa các việc CHẾT với nhau vẫn theo thứ tự cũ', () {
    // Không có việc sống nào ⇒ vẫn phải giao một việc chết chứ không trả rỗng:
    // ô của chúng có thể được cứu nếu bộ kiểm được vá, và hạ ngưỡng treo là
    // cách sếp gỡ tay.
    final a = db.enqueueVideoJob(videoCoCau('yt-d1'), priority: 10);
    final b = db.enqueueVideoJob(videoCoCau('yt-d2'), priority: 10);
    datKhongTien(a, 900);
    datKhongTien(b, 870);
    final j = db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(j?['id'], b, reason: 'ít lượt không tiến hơn thì đi trước');
  });
}
