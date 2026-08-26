/// Hàng đợi video: cửa WORKER và cửa ADMIN, tách hẳn nhau.
///
/// File RIÊNG chứ không nhét vào `api.dart` vì hai lý do: `api.dart` đang được
/// sửa song song ở phiên khác (§38), và ranh giới quyền ở đây phải nhìn thấy
/// được bằng mắt — **cửa worker KHÔNG có route publish nào cả**, không phải
/// "có nhưng chặn". Việc của worker dừng ở READY_FOR_REVIEW; đưa video ra cho
/// học viên là quyết định của admin.
library;

import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'db.dart';

typedef Guard = Response? Function(Request req);

Response _ok(Object body) => Response.ok(jsonEncode(body),
    headers: {'content-type': 'application/json; charset=utf-8'});

Response _bad(String msg, {int code = 400, Map<String, dynamic>? extra}) =>
    Response(code,
        body: jsonEncode({'error': msg, ...?extra}),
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

/// Những gì nhìn thấy được về một job.
///
/// Cố ý KHÔNG có: token, tiêu đề xác thực, hay bất cứ thứ gì đọc từ môi
/// trường. Bảng này hay được dán vào chat lúc gỡ lỗi, nên thứ gì lọt vào đây
/// là coi như đã công khai.
Map<String, dynamic> _view(Map<String, dynamic> job) {
  final started = job['started_at'] as int?;
  final completed = job['completed_at'] as int?;
  return {
    'id': job['id'],
    'videoId': job['video_id'],
    'status': job['status'],
    'stage': job['stage'],
    'attempt': job['attempt'],
    'maxAttempts': job['max_attempts'],
    'leaseOwner': job['lease_owner'],
    'leaseExpiresAt': job['lease_expires_at'],
    // Chỉ có nghĩa khi job ĐANG CHẠY. Không có cột nhịp tim riêng, nhưng với
    // một job PROCESSING thì lần ghi gần nhất chính là nhịp tim — claim rồi
    // sau đó chỉ có nhịp tim đụng vào nó. Với job đã yên vị thì con số đó là
    // lần đổi trạng thái, không phải nhịp tim, nên trả null còn hơn nói dối.
    'lastHeartbeatAt':
        job['status'] == 'PROCESSING' ? job['updated_at'] : null,
    // Đếm từ lúc NHẬN VIỆC. Job nằm chờ ba ngày rồi chạy 20 phút thì thời
    // gian xử lý là 20 phút — trộn thời gian xếp hàng vào làm con số vô nghĩa.
    'durationMs': started == null
        ? null
        : (completed ?? DateTime.now().millisecondsSinceEpoch) - started,
    'lastError': job['last_error'],
    'errorCode': job['error_code'],
    'errorStage': job['error_stage'],
    'qaSummary': job['qa_summary'],
    'createdAt': job['created_at'],
    'startedAt': started,
    'completedAt': completed,
  };
}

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
    final r0 = db.completeVideoJob(int.parse(id),
        worker: worker, qaSummary: qa == null ? null : jsonEncode(qa));
    // Thiếu ngôn ngữ bắt buộc: KHÔNG cho lên CHỜ DUYỆT. Nói rõ thiếu những gì
    // để worker (hoặc người) đi dịch nốt rồi báo lại, thay vì phải đoán.
    if (r0.missingLocales.isNotEmpty) {
      return _bad('Thiếu ngôn ngữ bắt buộc: ${r0.missingLocales.join(', ')}',
          code: 409,
          extra: {
            'code': 'INCOMPLETE_REQUIRED_LOCALES',
            'missingLocales': r0.missingLocales,
          });
    }
    // Gọi lại lần hai vẫn 200: mạng chập chờn thì worker đẩy trùng là chuyện
    // thường, coi đó là lỗi thì nó sẽ đi thử lại cả video đã xong.
    if (!r0.ok) return _bad('Job không còn thuộc worker này', code: 409);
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
/// Ghi lại một việc admin vừa làm. Mặc định in ra stdout — Fly thu sẵn, và
/// không phải thêm bảng vào production chỉ để có dấu vết.
typedef Audit = void Function(Map<String, dynamic> ban_ghi);

void _auditRaStdout(Map<String, dynamic> e) =>
    stdout.writeln('AUDIT ${jsonEncode(e)}');

/// Cắt bỏ thứ trông giống credential trước khi ghi.
///
/// Lý do rất cụ thể: ô "lý do từ chối" là ô văn bản tự do. Người ta dán vào đó
/// đủ thứ, kể cả đoạn lỗi có token trong đó, mà không nghĩ là mình đang ghi
/// vĩnh viễn vào nhật ký.
String? _sachSe(String? s) {
  if (s == null) return null;
  return s.replaceAll(
      // Dart không nhận cờ nội tuyến `(?i)` — phải khai báo bằng tham số,
      // nếu không nó ném lỗi ngay lúc dựng regex và làm hỏng cả route.
      RegExp(r'\b(token|secret|password|bearer|api_?key)\b\s*[:=]?\s*\S+',
          caseSensitive: false),
      '‹đã che›');
}

/// [reauthGuard] chặn những việc KHÔNG LÙI LẠI ĐƯỢC: publish đưa video ra
/// trước mặt học viên, reject chôn nó. Token admin sống 12 tiếng, và trong 12
/// tiếng đó máy có thể bị mượn — nên hai việc này đòi chứng minh lại gần thời
/// điểm bấm, không chỉ dựa vào "đã đăng nhập từ sáng".
Router buildAdminJobRouter(Db db,
    {required Guard guard, Audit? audit, Guard? reauthGuard}) {
  final ghi = audit ?? _auditRaStdout;
  void ghiNhat(String hanhDong, Map<String, dynamic>? truoc,
      {String? sang, String? lyDo, bool tuChoi = false, int? videoId}) {
    ghi({
      'hanh_dong': hanhDong,
      'jobId': truoc?['id'],
      'videoId': videoId ?? truoc?['video_id'],
      'tu': truoc?['status'],
      'sang': tuChoi ? null : sang,
      if (lyDo != null) 'ly_do': _sachSe(lyDo),
      'tu_choi': tuChoi,
      'luc': DateTime.now().toUtc().toIso8601String(),
    });
  }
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
    for (final j in jobs) {
      ghiNhat('enqueue', j, sang: j['status'] as String?);
    }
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
    // Phơi luôn ngôn ngữ còn thiếu: harness và người vận hành đều cần biết
    // vì sao job chưa lên CHỜ DUYỆT, và để máy chủ tính MỘT lần thay vì mỗi
    // nơi tự đếm một kiểu.
    return _ok({
      ..._view(job),
      'missingLocales': db.missingRequiredLocales(job['video_id'] as int),
    });
  });

  r.post('/jobs/<id|[0-9]+>/retry', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    // Từ chối chạy lại job đã PUBLISHED (video đang phát cho học viên) hoặc
    // job đang có worker giữ thuê còn hạn (sẽ thành chạy TRÙNG).
    if (!db.retryVideoJob(int.parse(id))) {
      ghiNhat('retry', job, tuChoi: true);
      return _bad(
          'Không cho chạy lại job đang ở trạng thái ${job['status']}'
          '${job['status'] == 'PUBLISHED' ? ' — gỡ xuất bản trước đã' : ''}'
          '${job['status'] == 'PROCESSING' ? ' — worker vẫn đang giữ, chờ hết hạn thuê' : ''}',
          code: 409);
    }
    ghiNhat('retry', job, sang: 'PENDING');
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/publish', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final ra = reauthGuard?.call(req);
    if (ra != null) return ra;
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    // Chỉ publish được từ READY_FOR_REVIEW: chưa ai xem thì chưa được đưa ra
    // cho học viên.
    if (job['status'] != 'READY_FOR_REVIEW') {
      ghiNhat('publish', job, tuChoi: true);
      return _bad('Chỉ publish được job đang CHỜ DUYỆT '
          '(hiện tại: ${job['status']})', code: 409);
    }
    if (!db.publishVideoJob(int.parse(id))) {
      ghiNhat('publish', job, tuChoi: true);
      return _bad('Trạng thái job vừa đổi, thử lại', code: 409);
    }
    ghiNhat('publish', job, sang: 'PUBLISHED');
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  r.post('/jobs/<id|[0-9]+>/reject', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final ra = reauthGuard?.call(req);
    if (ra != null) return ra;
    final b = await _body(req);
    final job = db.videoJob(int.parse(id));
    if (job == null) return _bad('Không tìm thấy job', code: 404);
    final lyDo = (b['reason'] as String?) ?? 'Admin từ chối';
    if (!db.rejectVideoJob(int.parse(id), reason: lyDo)) {
      ghiNhat('reject', job, lyDo: lyDo, tuChoi: true);
      return _bad('Không từ chối được job đã PUBLISHED — gỡ xuất bản trước đã',
          code: 409);
    }
    ghiNhat('reject', job, sang: 'FAILED', lyDo: lyDo);
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  return r;
}
