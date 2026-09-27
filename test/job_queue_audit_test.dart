// Nhật ký kiểm toán cho những việc admin làm đổi số phận một video.
//
// Vì sao cần: `publish` đưa video ra trước mặt học viên, `reject` chôn nó,
// `retry` cho chạy lại tốn tiền. Ba việc này mà không để lại dấu vết thì câu
// hỏi "ai cho video này lên, lúc nào" không có ai trả lời được.
//
// Cố ý ghi ra stdout chứ KHÔNG tạo bảng mới: đổi schema production là việc
// phải xin phép, còn stdout thì Fly đã thu sẵn.
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

/// Nạp câu có ĐỦ bốn ngôn ngữ — xem ghi chú ở `video_jobs_test.dart`.
void _seedDuBonNgonNgu(Db db, int videoId, {int n = 3}) {
  db.replaceVideoSentences(videoId, [
    for (var i = 0; i < n; i++)
      {
        'ord': i,
        'startMs': i * 1000,
        'endMs': i * 1000 + 900,
        'textJp': '文$i。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': {'vi': 'vi$i', 'my': 'my$i', 'ne': 'ne$i', 'id': 'id$i'},
      }
  ]);
}

/// Video CÒN VIỆC — thiếu một tiếng chính, nên cửa xếp hàng phải nhận.
///
/// Từ 27/9/2026 cửa `/jobs` bỏ qua video đã đủ BỐN tiếng. Trước đó nó vẫn nhận
/// video như thế, vì "còn thiếu" khi ấy tính cả si/bn/fil — và đó chính là chỗ
/// 47 video đã xong cả bốn tiếng chính vẫn bị xếp việc mãi không dứt.
///
/// Các test dùng hàm này nói về CỬA XẾP HÀNG, không nói về chính sách ngôn
/// ngữ, nên phải dựng video còn việc THẬT thay vì nới cổng cho vừa test.
int _videoConViec(Db db, String ytId) {
  final v = db.createVideo(
      title: 'còn việc', channel: 'c', level: 'N5', youtubeId: ytId,
      official: true);
  db.replaceVideoSentences(v, [
    {
      'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文0。',
      'tokens': const <Map<String, dynamic>>[],
      'words': const <Map<String, dynamic>>[],
      // `id` để TRỐNG — đây là phần việc còn lại.
      'translations': const {'vi': 'vi0', 'my': 'my0', 'ne': 'ne0'},
    }
  ]);
  return v;
}

void main() {
  late Db db;
  late int vid;
  late List<Map<String, dynamic>> nhatKy;
  late Router r;

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    nhatKy = [];
    r = buildAdminJobRouter(db, guard: (_) => null, audit: nhatKy.add);
    _seedDuBonNgonNgu(db, vid);
  });

  tearDown(() => db.dispose());

  Future<Response> post(String path, [String body = '{}']) => r.call(Request(
      'POST', Uri.parse('http://x$path'),
      headers: {'content-type': 'application/json'}, body: body));

  int _san() {
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    db.completeVideoJob(id, worker: 'w1');
    return id;
  }

  test('publish để lại dấu vết', () async {
    final id = _san();
    await post('/jobs/$id/publish');
    final v = nhatKy.where((e) => e['hanh_dong'] == 'publish').toList();
    expect(v, hasLength(1));
    expect(v.first['jobId'], id);
    expect(v.first['videoId'], vid);
    expect(v.first['tu'], 'READY_FOR_REVIEW');
    expect(v.first['sang'], 'PUBLISHED');
  });

  test('reject để lại dấu vết KÈM lý do', () async {
    final id = _san();
    await post('/jobs/$id/reject', '{"reason":"dịch tiếng Miến sai số"}');
    final v = nhatKy.firstWhere((e) => e['hanh_dong'] == 'reject');
    expect(v['ly_do'], contains('Miến'));
    expect(v['sang'], 'FAILED');
  });

  test('retry để lại dấu vết', () async {
    final id = _san();
    await post('/jobs/$id/retry');
    final v = nhatKy.firstWhere((e) => e['hanh_dong'] == 'retry');
    expect(v['tu'], 'READY_FOR_REVIEW');
    expect(v['sang'], 'PENDING');
  });

  test('xếp hàng để lại dấu vết', () async {
    // Video phải CÒN VIỆC, không thì cửa bỏ qua và chẳng có gì để ghi: `vid`
    // trong `setUp` đủ bốn tiếng nên từ 27/9 nó không còn được xếp.
    final v2 = _videoConViec(db, 'yt-audit-cv');
    await post('/jobs', '{"videoId":$v2}');
    final v = nhatKy.firstWhere((e) => e['hanh_dong'] == 'enqueue');
    expect(v['videoId'], v2);
  });

  test('việc BỊ TỪ CHỐI cũng được ghi — đó mới là thứ đáng ngờ', () async {
    // Ai đó bấm publish một job chưa duyệt xong là tín hiệu cần thấy, chứ
    // không phải chuyện im lặng bỏ qua.
    final id = db.enqueueVideoJob(vid);
    final res = await post('/jobs/$id/publish');
    expect(res.statusCode, 409);
    final v = nhatKy.firstWhere((e) => e['hanh_dong'] == 'publish');
    expect(v['tu_choi'], isTrue);
    expect(v['sang'], isNull);
  });

  test('nhật ký KHÔNG chứa bí mật', () async {
    final id = _san();
    await post('/jobs/$id/reject', '{"reason":"token: abc123 lộ trong log"}');
    final s = nhatKy.toString().toLowerCase();
    expect(s.contains('abc123'), isFalse);
  });

  test('không truyền audit thì router vẫn chạy bình thường', () async {
    final r2 = buildAdminJobRouter(db, guard: (_) => null);
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    db.completeVideoJob(id, worker: 'w1');
    final res = await r2.call(Request(
        'POST', Uri.parse('http://x/jobs/$id/publish'),
        headers: {'content-type': 'application/json'}, body: '{}'));
    expect(res.statusCode, 200);
  });

  test('đọc danh sách KHÔNG ghi nhật ký — chỉ việc làm ĐỔI trạng thái', () async {
    await r.call(Request('GET', Uri.parse('http://x/jobs')));
    expect(nhatKy, isEmpty);
  });
}
