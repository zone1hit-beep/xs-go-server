/// Hàng đợi video: cửa WORKER và cửa ADMIN, tách hẳn nhau.
///
/// File RIÊNG chứ không nhét vào `api.dart` vì hai lý do: `api.dart` đang được
/// sửa song song ở phiên khác (§38), và ranh giới quyền ở đây phải nhìn thấy
/// được bằng mắt — **cửa worker KHÔNG có route publish nào cả**, không phải
/// "có nhưng chặn". Việc của worker dừng ở READY_FOR_REVIEW; đưa video ra cho
/// học viên là quyết định của admin.
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'db.dart';

typedef Guard = Response? Function(Request req);

Response _ok(Object body) => Response.ok(jsonEncode(body),
    headers: {'content-type': 'application/json; charset=utf-8'});

Response _bad(String msg, {int code = 400}) => Response(code,
    body: jsonEncode({'error': msg}),
    headers: {'content-type': 'application/json; charset=utf-8'});

Future<Map<String, dynamic>> _body(Request req) async {
  final raw = await req.readAsString();
  if (raw.trim().isEmpty) return {};
  try {
    final v = jsonDecode(raw);
    return v is Map<String, dynamic> ? v : {};
  } catch (_) {
    return {};
  }
}

Map<String, dynamic> _view(Map<String, dynamic> job) => {
      'id': job['id'],
      'videoId': job['video_id'],
      'status': job['status'],
      'stage': job['stage'],
      'attempt': job['attempt'],
      'maxAttempts': job['max_attempts'],
      'leaseOwner': job['lease_owner'],
      'leaseExpiresAt': job['lease_expires_at'],
      'lastError': job['last_error'],
      'errorCode': job['error_code'],
      'qaSummary': job['qa_summary'],
      'createdAt': job['created_at'],
      'startedAt': job['started_at'],
      'completedAt': job['completed_at'],
    };

/// Cửa WORKER — chỉ đủ để làm việc, không hơn.
Router buildWorkerJobRouter(Db db, {required Guard guard}) {
  final r = Router();

  r.post('/jobs/claim', (Request req) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final worker = (b['workerId'] as String?)?.trim() ?? '';
    if (worker.isEmpty) return _bad('Thiếu workerId');
    // Dọn job của worker đã chết TRƯỚC khi phát việc mới — nếu không, job kẹt
    // PROCESSING vĩnh viễn và hàng đợi cứ thế cạn dần.
    db.releaseStaleVideoJobs();
    final lease = ((b['leaseSeconds'] as num?)?.toInt() ?? 900).clamp(30, 7200);
    final job = db.claimVideoJob(worker: worker, leaseSeconds: lease);
    if (job == null) return Response(204); // hàng đợi rỗng — KHÔNG phải lỗi
    return _ok(_view(job));
  });

  r.post('/jobs/<id|[0-9]+>/heartbeat', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final worker = (b['workerId'] as String?)?.trim() ?? '';
    if (worker.isEmpty) return _bad('Thiếu workerId');
    final lease = ((b['leaseSeconds'] as num?)?.toInt() ?? 900).clamp(30, 7200);
    final ok = db.heartbeatVideoJob(int.parse(id),
        worker: worker, leaseSeconds: lease, stage: b['stage'] as String?);
    if (!ok) {
      return _bad('Job không còn thuộc worker này (hết hạn thuê hoặc đã xong)',
          code: 409);
    }
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/complete', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final worker = (b['workerId'] as String?)?.trim() ?? '';
    if (worker.isEmpty) return _bad('Thiếu workerId');
    final qa = b['qaSummary'];
    final ok = db.completeVideoJob(int.parse(id),
        worker: worker, qaSummary: qa == null ? null : jsonEncode(qa));
    // Gọi lại lần hai vẫn 200: mạng chập chờn thì worker đẩy trùng là chuyện
    // thường, coi đó là lỗi thì nó sẽ đi thử lại cả video đã xong.
    if (!ok) return _bad('Job không còn thuộc worker này', code: 409);
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/fail', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final worker = (b['workerId'] as String?)?.trim() ?? '';
    if (worker.isEmpty) return _bad('Thiếu workerId');
    final ok = db.failVideoJob(int.parse(id),
        worker: worker,
        errorCode: (b['errorCode'] as String?) ?? 'UNKNOWN',
        message: b['message'] as String?,
        stage: b['stage'] as String?,
        retryable: (b['retryable'] as bool?) ?? true);
    if (!ok) return _bad('Job không còn thuộc worker này', code: 409);
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  return r;
}

/// Cửa ADMIN — nơi DUY NHẤT có publish.
Router buildAdminJobRouter(Db db, {required Guard guard}) {
  final r = Router();

  r.post('/jobs', (Request req) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final ids = <int>[
      if (b['videoId'] != null) (b['videoId'] as num).toInt(),
      for (final v in (b['videoIds'] as List?) ?? const [])
        (v as num).toInt(),
    ];
    if (ids.isEmpty) return _bad('Thiếu videoId hoặc videoIds');
    final missing = ids.where((v) => db.video(v) == null).toList();
    if (missing.isNotEmpty) {
      return _bad('Không tìm thấy video: ${missing.join(', ')}', code: 404);
    }
    final priority = (b['priority'] as num?)?.toInt() ?? 0;
    final jobs = [
      for (final v in ids)
        db.videoJob(db.enqueueVideoJob(v, priority: priority))!
    ];
    if (jobs.length == 1) return _ok(_view(jobs.first));
    return _ok({'queued': jobs.length, 'jobs': jobs.map(_view).toList()});
  });

  r.get('/jobs', (Request req) {
    final g = guard(req);
    if (g != null) return g;
    final status = req.url.queryParameters['status'];
    final limit =
        int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 100;
    final jobs = db.listVideoJobs(status: status, limit: limit.clamp(1, 500));
    return _ok({'jobs': jobs.map(_view).toList()});
  });

  r.post('/jobs/reap', (Request req) {
    final g = guard(req);
    if (g != null) return g;
    return _ok({'released': db.releaseStaleVideoJobs()});
  });

  r.get('/jobs/<id|[0-9]+>', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    return _ok(_view(job));
  });

  r.post('/jobs/<id|[0-9]+>/retry', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    // Từ chối chạy lại job đã PUBLISHED (video đang phát cho học viên) hoặc
    // job đang có worker giữ thuê còn hạn (sẽ thành chạy TRÙNG).
    if (!db.retryVideoJob(int.parse(id))) {
      return _bad(
          'Không cho chạy lại job đang ở trạng thái ${job['status']}'
          '${job['status'] == 'PUBLISHED' ? ' — gỡ xuất bản trước đã' : ''}'
          '${job['status'] == 'PROCESSING' ? ' — worker vẫn đang giữ, chờ hết hạn thuê' : ''}',
          code: 409);
    }
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/publish', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    // Chỉ publish được từ READY_FOR_REVIEW: chưa ai xem thì chưa được đưa ra
    // cho học viên.
    if (job['status'] != 'READY_FOR_REVIEW') {
      return _bad('Chỉ publish được job đang CHỜ DUYỆT '
          '(hiện tại: ${job['status']})', code: 409);
    }
    if (!db.publishVideoJob(int.parse(id))) {
      return _bad('Trạng thái job vừa đổi, thử lại', code: 409);
    }
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/reject', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    if (!db.rejectVideoJob(int.parse(id),
        reason: (b['reason'] as String?) ?? 'Admin từ chối')) {
      return _bad('Không từ chối được job đã PUBLISHED — gỡ xuất bản trước đã',
          code: 409);
    }
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  return r;
}
