// Nhìn được job đang làm gì — nếu không thì lúc nó chạy 6 tiếng không ai biết
// là đang dịch hay đã treo.
//
// Bảng Owner yêu cầu cho MỖI job: id · video · trạng thái · chặng · worker ·
// số lần thử · hạn thuê · nhịp tim cuối · thời gian xử lý · lỗi · tóm tắt QA.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'dart:convert';

void main() {
  late Db db;
  late int vid;
  late Router r;

  Future<Map<String, dynamic>> get(String path) async {
    final res = await r.call(Request('GET', Uri.parse('http://x$path')));
    return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
  }

  setUp(() {
    db = Db.open(':memory:');
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    r = buildAdminJobRouter(db, guard: (_) => null);
  });

  tearDown(() => db.dispose());

  test('job đang chạy phơi đủ mọi thứ cần nhìn', () async {
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'mac-local');
    db.heartbeatVideoJob(id, worker: 'mac-local', leaseSeconds: 900,
        stage: 'TRANSLATION');

    final j = await get('/jobs/$id');
    for (final k in ['id', 'videoId', 'status', 'stage', 'leaseOwner',
                     'attempt', 'maxAttempts', 'leaseExpiresAt',
                     'lastHeartbeatAt', 'durationMs', 'errorCode',
                     'errorStage', 'lastError', 'qaSummary']) {
      expect(j.containsKey(k), isTrue, reason: 'thiếu trường $k');
    }
    expect(j['stage'], 'TRANSLATION');
    expect(j['leaseOwner'], 'mac-local');
  });

  test('CHẶNG hỏng được phơi ra, không chỉ nằm trong DB', () async {
    // Biết job hỏng ở chặng DỊCH hay chặng CAPTION quyết định mình đi sửa gì.
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    db.failVideoJob(id,
        worker: 'w1', errorCode: 'QA', stage: 'QA',
        message: 'my thiếu số lượng', retryable: false);

    final j = await get('/jobs/$id');
    expect(j['errorStage'], 'QA');
    expect(j['errorCode'], 'QA');
    expect(j['lastError'], contains('số lượng'));
  });

  test('thời gian xử lý đếm từ lúc NHẬN VIỆC, không phải lúc xếp hàng', () async {
    // Job nằm chờ 3 ngày rồi chạy 20 phút thì "thời gian xử lý" là 20 phút.
    final id = db.enqueueVideoJob(vid);
    var j = await get('/jobs/$id');
    expect(j['durationMs'], isNull, reason: 'chưa chạy thì chưa có thời gian');

    db.claimVideoJob(worker: 'w1');
    j = await get('/jobs/$id');
    expect(j['durationMs'], isNotNull);
    expect(j['durationMs'], greaterThanOrEqualTo(0));
  });

  test('job xong thì thời gian xử lý ĐỨNG LẠI, không đếm tiếp mãi', () async {
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    db.completeVideoJob(id, worker: 'w1', qaSummary: '{"vi":131}');

    final a = await get('/jobs/$id');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final b = await get('/jobs/$id');
    expect(b['durationMs'], a['durationMs']);
    expect(b['qaSummary'], '{"vi":131}');
  });

  test('KHÔNG phơi token hay bí mật nào trong phần nhìn được', () async {
    final id = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'mac-local');
    final raw = jsonEncode(await get('/jobs/$id')).toLowerCase();
    for (final cam in ['token', 'password', 'secret', 'authorization',
                       'bearer', 'api_key', 'apikey']) {
      expect(raw.contains(cam), isFalse, reason: 'lộ "$cam" trong job view');
    }
  });

  test('danh sách job cũng phơi đủ như chi tiết', () async {
    db.claimVideoJob(worker: 'w1');
    db.enqueueVideoJob(vid);
    final list = (await get('/jobs'))['jobs'] as List;
    expect(list, isNotEmpty);
    for (final k in ['id', 'status', 'stage', 'durationMs', 'lastHeartbeatAt']) {
      expect((list.first as Map).containsKey(k), isTrue, reason: 'thiếu $k');
    }
  });
}
