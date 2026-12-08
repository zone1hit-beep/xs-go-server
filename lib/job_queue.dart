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

/// Có kana/kanji không — dùng để phân biệt "chép nguyên câu Nhật" với những
/// câu vốn giống nhau ở mọi thứ tiếng (số, tên riêng viết Latinh).
bool _coChuNhat(String s) =>
    RegExp(r'[\u3040-\u30ff\u4e00-\u9fff]').hasMatch(s);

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
/// Bảy thứ tiếng được phép ghi qua cửa này. Danh sách ĐÓNG: một mã lạ lọt vào
/// `translations_json` là một cột dữ liệu rác không ai dọn.
const kNgonNguChoPhep = {'vi', 'my', 'ne', 'id', 'si', 'bn', 'fil'};

/// Tiếng được PHÁT RA làm việc. Khác `kNgonNguChoPhep` một cách CÓ CHỦ Ý.
///
/// `kNgonNguChoPhep` là danh sách ĐƯỢC PHÉP GHI — giữ nguyên bảy, để bản dịch
/// si/bn/fil đã có từ trước không bị cửa ghi từ chối.
///
/// Nhưng PHÁT VIỆC thì chỉ phát tiếng đang bật. si/bn/fil đã TẮT HOÀN TOÀN
/// (§83), nên phát chúng ra là giao cho worker thứ nó không được phép làm:
/// worker lọc bỏ, rồi đếm chúng là "câu kẹt". Video 301 báo **553 câu kẹt**
/// trong khi bốn tiếng đang bật đã dịch xong hoàn toàn — công đổ sông, và một
/// con số làm người đọc tưởng có gì hỏng.
///
/// Đi theo `Db.kTiengDich` (E) — tiếng ĐƯỢC ĐEM ĐI DỊCH — chứ không theo
/// `kTiengDangBat` (C) là tiếng cổng xuất bản đòi. Bật thêm một tiếng để dịch
/// KHÔNG được kéo theo việc chặn xuất bản cho tới khi tiếng đó xong cả kho.
Set<String> get _kTiengPhatViec => Db.kTiengDich.toSet();

/// Trần cứng §8: mỗi lượt nộp tối đa 20 câu nguồn — đúng con số đã chứng nhận
/// qua đo đạc. Gửi nhiều hơn nghĩa là worker đang chạy chính sách khác với
/// chính sách đã kiểm, nên từ chối chứ không âm thầm cắt bớt.
const kToiDaCauMoiLuot = 20;

const _kToiDaKyTuMotBanDich = 4000;
const _kToiDaByteThan = 512 * 1024;

/// Trần ô mỗi lượt BACKFILL dấu vết. Rộng hơn trần câu của cửa dịch (20) vì ở
/// đây không có lượt gọi model nào: worker chỉ chạy bộ kiểm tất định trên bản
/// dịch SẴN CÓ. Vẫn phải có trần — một lượt nộp khổng lồ nghĩa là worker đang
/// chạy chính sách khác với chính sách đã kiểm.
const _kToiDaOMoiLuot = 400;

Router buildWorkerJobRouter(Db db,
    {required Guard guard,
    bool Function()? translationIntakeEnabled,
    bool Function()? qaRequeueEnabled,
    void Function(Map<String, dynamic>)? audit}) {
  final r = Router();
  final ghiNhatKy = audit ?? _auditRaStdout;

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

  // HOÃN việc vì hết hạn mức MIỄN PHÍ — không phải vì dịch hỏng.
  //
  // Có route riêng thay vì thêm cờ vào `/fail`, vì hai việc này khác nhau về
  // bản chất: `/fail` nói "đã thử và không được", còn cái này nói "chưa thử
  // được, hẹn lại". Trộn vào một chỗ là sớm muộn có người truyền nhầm cờ và
  // job chết vì lý do không tồn tại.
  //
  // Sự cố 30/8: hết hạn mức Groq bị ghi thành `DICH_LOI`, và mỗi lần như vậy
  // ăn một lượt trong ba lượt thử.
  r.post('/jobs/<id|[0-9]+>/defer', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    final b = await _body(req);
    final worker = (b['workerId'] as String?)?.trim() ?? '';
    if (worker.isEmpty) return _bad('Thiếu workerId');
    // Mã lý do đi kèm để Admin nói ĐÚNG chuyện gì xảy ra. Mã lạ ⇒ 400 chứ
    // không âm thầm rơi về "chờ hạn mức": nhãn sai là thứ đã làm 64 video
    // trông như đang đợi quota trong khi bể còn đầy.
    final ma = ((b['maLoi'] as String?) ?? 'WAIT_FOR_FREE_QUOTA').trim();
    if (!Db.kMaHoan.contains(ma)) {
      return _bad('maLoi lạ: $ma');
    }
    final ok = db.hoanVideoJob(int.parse(id),
        worker: worker, maLoi: ma, ly_do: _sachSe(b['reason'] as String?));
    if (!ok) {
      return _bad('Job không đang chạy dưới worker này', code: 409,
          extra: {'code': 'NOT_LEASE_OWNER'});
    }
    return _ok(_view(db.videoJob(int.parse(id))!));
  });

  // ĐỌC CÂU NGUỒN cho worker.
  //
  // Không có đường này thì cửa nộp ở dưới không dùng được: worker không tự
  // đoán ra `stableId` hay vân tay nguồn, mà hai thứ đó lại là điều kiện để
  // được ghi. Cùng một hàm `Db` sinh ra khoá ở cả hai đầu — nếu tách ra tự
  // tính mỗi bên một kiểu thì sẽ có ngày lệch nhau mà không ai biết.
  //
  // Chỉ trả câu CÒN THIẾU: câu đã đủ bảy thứ tiếng mà vẫn giao cho worker thì
  // vừa tốn hạn mức miễn phí, vừa đẻ ra một lượt nộp bị bỏ qua toàn bộ.
  r.get('/video-jobs/<id|[0-9]+>/source', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    if (!(translationIntakeEnabled?.call() ?? false)) {
      return _bad('Cửa nhận bản dịch đang tắt', code: 404,
          extra: {'code': 'INTAKE_DISABLED'});
    }
    final jobId = int.parse(id);
    final job = db.videoJob(jobId);
    if (job == null) {
      return _bad('Không có job này', code: 404, extra: {'code': 'NO_JOB'});
    }
    final workerId = (req.url.queryParameters['workerId'] ?? '').trim();
    if (workerId.isEmpty) return _bad('Thiếu workerId');
    if (job['status'] != 'PROCESSING' || job['lease_owner'] != workerId) {
      return _bad('Job không thuộc worker này', code: 409,
          extra: {'code': 'NOT_LEASE_OWNER'});
    }
    final videoId = job['video_id'] as int;
    // `afterOrd` để worker ĐI TIẾP qua một cửa sổ đang kẹt.
    //
    // Không có nó thì cửa này luôn trả 20 câu thiếu ĐẦU TIÊN, nên vài câu kẹt
    // ở một thứ tiếng (model nhét sai hệ chữ chẳng hạn) sẽ chặn vĩnh viễn phần
    // còn lại của video: worker lấy về, trượt, vòng sau lấy đúng chỗ đó — lặp
    // vô hạn và đốt hạn mức miễn phí.
    final sau = int.tryParse(req.url.queryParameters['afterOrd'] ?? '');
    // DIỆN DỊCH LẠI: ô CÓ bản dịch nhưng bản đó đã TRƯỢT bộ kiểm tất định.
    // Cửa này vốn chỉ biết "thiếu = rỗng", nên một bản dịch hỏng vĩnh viễn coi
    // như đủ và không ai dịch lại nó bao giờ.
    //
    // Mặc định TẮT: bật lên là thay đổi hành vi của đường ống đang chạy liên
    // tục trên production, và một ô Groq dịch sai mãi sẽ ngốn hạn mức miễn phí.
    // Trần lượt thử nằm trong `oDangCachLy`.
    final cachLy = (qaRequeueEnabled?.call() ?? false)
        ? db.oDangCachLy(videoId)
        : const <int, Set<String>>{};
    final daPhat = <int, Set<String>>{};
    final ra = <Map<String, dynamic>>[];
    // Cắt trong SQL, không nạp cả video rồi bỏ qua trong vòng lặp. Xem
    // `Db.sentences`: bản trước là O(n²) đội lốt phân trang.
    for (final c in db.sentences(videoId, sauOrd: sau)) {
      final da = <String>{};
      final raw = c['translations_json'] as String? ?? '{}';
      try {
        for (final e in (jsonDecode(raw) as Map).entries) {
          // "Có chữ" CHƯA phải "đã dịch". Bản trước chỉ đòi chuỗi không rỗng,
          // nên một ô chứa TIẾNG ANH được tính là xong và không bao giờ được
          // xếp lại vào việc — 166/231 video kẹt như thế ở tiếng Sinhala, và
          // sếp nhìn thấy trên máy thật trước khi số đo nào của tôi kêu lên.
          if (e.value is String &&
              Db.dungHeChuDich(e.key as String, e.value as String)) {
            da.add(e.key as String);
          }
        }
      } catch (_) {/* JSON hỏng ⇒ coi như chưa có gì, dịch lại */}
      // Ô cách ly được xếp ngang hàng với ô rỗng: cả hai đều CHƯA CÓ bản dịch
      // đo được, chỉ khác là một cái đang hiển thị chuỗi hỏng cho học viên.
      final lai = cachLy[c['id'] as int] ?? const <String>{};
      final thieu = _kTiengPhatViec.difference(da.difference(lai)).toList()
        ..sort();
      if (thieu.isEmpty) continue;
      // Câu chỉ có dấu câu (`。`) không có gì để dịch. Đưa nó cho worker thì
      // model trả lại đúng dấu đó, bộ kiểm chặn vì "chép nguyên bản", và video
      // kẹt vĩnh viễn ở hai ô không thể nào điền đúng (ca thật: video 301).
      if (!Db.coChuDeDich(c['text_jp'] as String)) continue;
      ra.add({
        'stableId':
            Db.stableIdCua(videoId, c['ord'] as int, c['text_jp'] as String),
        'ord': c['ord'],
        'jp': c['text_jp'],
        'missing': thieu,
      });
      final phat = lai.intersection(thieu.toSet());
      if (phat.isNotEmpty) daPhat[c['id'] as int] = phat;
      if (ra.length >= kToiDaCauMoiLuot) break;
    }
    // Đếm lượt Ở ĐÂY vì đây là chỗ DUY NHẤT nhìn thấy nó: ô dịch lại mà vẫn
    // trượt thì worker không nộp gì cả, nên nhánh ghi không bao giờ biết vừa
    // tốn thêm một lượt — và ô đó sẽ được phát lại vô hạn.
    if (daPhat.isNotEmpty) db.demLuotCachLy(videoId, daPhat);
    return _ok({
      'jobId': jobId,
      'videoId': videoId,
      // Vân tay đọc CÙNG LÚC với câu. Worker phải gửi lại đúng chuỗi này; nguồn
      // đổi giữa chừng thì lượt nộp bị từ chối chứ không ghi đè nhầm.
      'sourceRevision': db.sourceRevision(videoId),
      'maxSentencesPerSubmit': kToiDaCauMoiLuot,
      // Tiếng worker ĐƯỢC GIAO, không phải tiếng máy chủ chấp nhận ghi.
      'locales': _kTiengPhatViec.toList()..sort(),
      'sentences': ra,
    });
  });

  // NHẬN BẢN DỊCH DO WORKER NGOÀI SINH RA (§3).
  //
  // Đây là đường đầu tiên cho phép dữ liệu ngoài ghi vào nội dung bài học, nên
  // nguyên tắc là **máy chủ không tin worker**: mọi thứ worker khai đều đối
  // chiếu lại với DB trước khi ghi. Đặc biệt là bản nguồn — worker nhận việc
  // xong, phụ đề vẫn có thể bị xử lý lại; nếu không so vân tay nguồn thì bản
  // dịch của văn bản CŨ sẽ lặng lẽ dán vào văn bản MỚI, và không ai phát hiện
  // ra vì mọi câu đều "có bản dịch".
  //
  // Cửa này chỉ GHI BẢN DỊCH. Nó không đổi trạng thái job, và không có đường
  // nào tới publish — đưa video ra cho học viên vẫn là quyết định của admin.
  r.post('/video-jobs/<id|[0-9]+>/translations', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    // Cờ tắt thì cửa coi như không tồn tại (§12) — đường lùi rẻ nhất khi cần
    // ngắt: đổi một biến môi trường, không phải deploy lại code.
    if (!(translationIntakeEnabled?.call() ?? false)) {
      return _bad('Cửa nhận bản dịch đang tắt', code: 404,
          extra: {'code': 'INTAKE_DISABLED'});
    }

    final raw = await req.readAsString();
    if (raw.length > _kToiDaByteThan) {
      return _bad('Thân yêu cầu quá lớn', code: 413,
          extra: {'code': 'PAYLOAD_TOO_LARGE'});
    }
    Map<String, dynamic> b;
    try {
      final v = jsonDecode(raw.trim().isEmpty ? '{}' : raw);
      b = v is Map<String, dynamic> ? v : <String, dynamic>{};
    } catch (_) {
      return _bad('JSON hỏng', extra: {'code': 'BAD_JSON'});
    }

    final jobId = int.parse(id);
    final job = db.videoJob(jobId);
    if (job == null) {
      return _bad('Không có job này', code: 404, extra: {'code': 'NO_JOB'});
    }

    // Chỉ job ĐANG CHẠY mới nhận được kết quả. Job đã hỏng, đã xong, hay đã bị
    // nhả về hàng đợi mà vẫn nhận ghi thì đó là kết quả mồ côi.
    if (job['status'] != 'PROCESSING') {
      return _bad('Job không ở trạng thái đang chạy (${job['status']})',
          code: 409, extra: {'code': 'BAD_STATE'});
    }
    final workerId = (b['workerId'] as String?)?.trim() ?? '';
    if (workerId.isEmpty) return _bad('Thiếu workerId');
    if (job['lease_owner'] != workerId) {
      return _bad('Job không thuộc worker này', code: 409,
          extra: {'code': 'NOT_LEASE_OWNER'});
    }
    final hetHan = (job['lease_expires_at'] as int?) ?? 0;
    if (hetHan <= DateTime.now().millisecondsSinceEpoch) {
      return _bad('Hết hạn thuê — xin nhận việc lại', code: 409,
          extra: {'code': 'LEASE_EXPIRED'});
    }

    final videoId = job['video_id'] as int;
    final khaiVideo = (b['videoId'] as num?)?.toInt();
    if (khaiVideo == null || khaiVideo != videoId) {
      return _bad('videoId không khớp với job', extra: {'code': 'VIDEO_MISMATCH'});
    }

    final items = b['translations'];
    if (items is! List || items.isEmpty) {
      return _bad('Thiếu danh sách translations', extra: {'code': 'EMPTY_PAYLOAD'});
    }
    if (items.length > kToiDaCauMoiLuot) {
      return _bad('Tối đa $kToiDaCauMoiLuot câu mỗi lượt',
          extra: {'code': 'TOO_MANY_SENTENCES'});
    }

    // Vân tay nguồn: kết quả dịch của một bản nguồn cũ bị từ chối thẳng.
    final revHienTai = db.sourceRevision(videoId);
    final revKhai = (b['sourceRevision'] as String?)?.trim() ?? '';
    if (revKhai != revHienTai) {
      return _bad('Bản nguồn đã đổi kể từ lúc nhận việc', code: 409, extra: {
        'code': 'STALE_SOURCE',
        'expected': revHienTai,
      });
    }

    final banDo = db.banDoStableId(videoId);
    final nguonTheoId = {
      for (final c in db.sentences(videoId)) c['id'] as int: c['text_jp'] as String
    };

    // Duyệt SẠCH toàn bộ trước, ghi sau. Một món hỏng thì cả lượt không vào —
    // nửa video có bản dịch còn tệ hơn không có, vì nhìn vào tưởng đã xong.
    final theoCauId = <int, Map<String, String>>{};
    final daThay = <String>{};
    for (final it in items) {
      if (it is! Map) return _bad('Mục không phải object', extra: {'code': 'BAD_ITEM'});
      final sid = (it['stableId'] as String?)?.trim() ?? '';
      if (sid.isEmpty) return _bad('Thiếu stableId', extra: {'code': 'NO_STABLE_ID'});
      if (!daThay.add(sid)) {
        return _bad('stableId lặp trong cùng lượt nộp: $sid',
            extra: {'code': 'DUPLICATE_STABLE_ID'});
      }
      final cauId = banDo[sid];
      if (cauId == null) {
        return _bad('stableId không thuộc video này: $sid',
            extra: {'code': 'UNKNOWN_STABLE_ID'});
      }
      final nguon = nguonTheoId[cauId] ?? '';
      final m = <String, String>{};
      for (final e in it.entries) {
        final k = e.key as String;
        if (k == 'stableId') continue;
        if (!kNgonNguChoPhep.contains(k)) {
          return _bad('Ngôn ngữ không được phép: $k',
              extra: {'code': 'BAD_LOCALE'});
        }
        final v = e.value;
        if (v is! String || v.trim().isEmpty) {
          return _bad('Bản dịch rỗng: $sid/$k', extra: {'code': 'EMPTY_TEXT'});
        }
        if (v.length > _kToiDaKyTuMotBanDich) {
          return _bad('Bản dịch dài bất thường: $sid/$k',
              extra: {'code': 'TEXT_TOO_LONG'});
        }
        // Bất biến nhẹ (§7): bản dịch trùng khít câu Nhật nghĩa là chép nguyên,
        // không phải dịch. Kiểm tra nặng nằm ở worker; đây chỉ là lưới cuối.
        if (v.trim() == nguon.trim() && _coChuNhat(nguon)) {
          return _bad('Bản dịch chép nguyên câu nguồn: $sid/$k',
              extra: {'code': 'COPIED_SOURCE'});
        }
        m[k] = v.trim();
      }
      if (m.isEmpty) {
        return _bad('Mục không có ngôn ngữ nào: $sid',
            extra: {'code': 'NO_LOCALES'});
      }
      theoCauId[cauId] = m;
    }

    // Khoá chống trùng (§5): job + vân tay nguồn + phiên bản chính sách, cộng
    // opId để một job chia nhiều mẻ vẫn phân biệt được mẻ nào là mẻ nào.
    final policy = (b['batchPolicyVersion'] as String?)?.trim() ?? '';
    final opId = (b['opId'] as String?)?.trim() ?? '';
    if (opId.isEmpty) return _bad('Thiếu opId', extra: {'code': 'NO_OP_ID'});
    final idemKey = '$jobId|$revHienTai|$policy|$opId';
    final daCo = db.luotNopDaCo(idemKey);
    if (daCo != null) {
      // Worker gửi lại vì mất mạng giữa chừng là chuyện thường. Trả PASS với
      // đúng con số cũ, KHÔNG ghi thêm lần nữa.
      return _ok({'ok': true, 'duplicate': true, 'written': daCo});
    }

    // Đè CHỈ những ô đang nằm trong diện dịch lại, và chỉ khi băm bản dịch cũ
    // vẫn khớp (`oDangCachLy` lo việc đó). Ai sửa tay ô đó trong lúc chờ thì
    // băm lệch và bản sửa được giữ nguyên.
    final choDe = <String>{};
    if (qaRequeueEnabled?.call() ?? false) {
      for (final e in db.oDangCachLy(videoId).entries) {
        for (final l in e.value) {
          choDe.add('${e.key}|$l');
        }
      }
    }

    final kq = db.ghiBanDich(
      idemKey: idemKey,
      jobId: jobId,
      videoId: videoId,
      sourceRevision: revHienTai,
      theoCauId: theoCauId,
      choDe: choDe,
      provider: b['provider'] as String?,
      model: b['model'] as String?,
      validatorVersion: b['validatorVersion'] as String?,
      batchPolicyVersion: policy.isEmpty ? null : policy,
    );
    // §17: để lại dấu vết cho câu hỏi "bản dịch này ở đâu ra, ai đưa vào, lúc
    // nào". Chỉ CON SỐ và nhãn — không có nội dung bản dịch, không có token:
    // nhật ký hay bị dán vào chat lúc gỡ lỗi, thứ gì lọt vào đây coi như đã
    // công khai.
    ghiNhatKy({
      'hanh_dong': 'worker_translations',
      'jobId': jobId,
      'videoId': videoId,
      'sourceRevision': revHienTai,
      'provider': b['provider'],
      'model': b['model'],
      'validatorVersion': b['validatorVersion'],
      'batchPolicyVersion': policy.isEmpty ? null : policy,
      'sentences': theoCauId.length,
      'written': kq.viet,
      'skippedExisting': kq.boQua,
      'luc': DateTime.now().toUtc().toIso8601String(),
    });
    return _ok({
      'ok': true,
      'duplicate': false,
      'written': kq.viet,
      'skippedExisting': kq.boQua,
      'sentences': theoCauId.length,
    });
  });


  // ---- BACKFILL DẤU VẾT QA (§92) ----
  //
  // Vì sao phải có cửa riêng: hàng nghìn ô vi/id được ghi từ đường AI TRẢ TIỀN
  // cũ (trước 30/8) không mang dấu vết bộ kiểm nào, cộng với những ô mất dấu
  // do lỗi lịch sử ở `replaceVideoSentences`. Cổng xuất bản cứng coi ô không
  // dấu vết là KHÔNG ĐO ĐƯỢC, và không đo được = KHÔNG PUBLISH. Những video đó
  // vì thế không bao giờ tự publish được, dù bản dịch có thể hoàn toàn tốt.
  //
  // Cửa này KHÔNG dịch lại gì cả và KHÔNG gọi nhà cung cấp nào: nó chỉ cho
  // worker đọc bản dịch SẴN CÓ, chạy bộ kiểm tất định đã chứng nhận ở máy nhà,
  // rồi đóng dấu ô nào ĐẠT. Ô TRƯỢT không được đóng dấu — xếp vào diện dịch
  // lại bằng nhà cung cấp miễn phí.
  //
  // Dùng CHUNG cờ với cửa nhận bản dịch: một công tắc cho cả đường ghi nội
  // dung, gạt xuống là đóng hết, không phải nhớ hai cái.

  /// Video nào còn ô thiếu dấu vết, và bao nhiêu ô. CHỈ ĐỌC.
  r.get('/qa-backfill/videos', (Request req) {
    final g = guard(req);
    if (g != null) return g;
    final q = req.url.queryParameters;
    final gioiHan = (int.tryParse(q['limit'] ?? '') ?? 50).clamp(1, 200);
    final sauId = int.tryParse(q['afterVideoId'] ?? '') ?? 0;
    final ds = db.videoCanDauQa(gioiHan: gioiHan, sauId: sauId);
    return _ok({
      'videos': ds,
      // Con số để worker biết đã hết trang hay chưa. KHÔNG phải tổng toàn kho:
      // nói "tổng" cho một trang là đúng kiểu báo cáo sai đã trả giá ở §88.
      'trang': ds.length,
      'locales': Db.kTiengDangBat,
    });
  });

  /// Ô cần đóng dấu của MỘT video, kèm bản dịch để worker chạy bộ kiểm.
  r.get('/qa-backfill/<id|[0-9]+>', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) {
      return _bad('Không có video này', code: 404, extra: {'code': 'NO_VIDEO'});
    }
    final q = req.url.queryParameters;
    final gioiHan = (int.tryParse(q['limit'] ?? '') ?? 100).clamp(1, 300);
    final sau = int.tryParse(q['afterOrd'] ?? '');
    return _ok({
      'videoId': vid,
      // Worker phải gửi lại đúng chuỗi này. Nguồn đổi giữa chừng thì dấu vết
      // sẽ nói về một văn bản khác — im lặng và không ai phát hiện ra.
      'sourceRevision': db.sourceRevision(vid),
      'locales': Db.kTiengDangBat,
      'sentences': db.oCanDauQa(vid, sauOrd: sau, gioiHan: gioiHan),
    });
  });

  /// Nhận kết quả bộ kiểm: đóng dấu ô ĐẠT, xếp ô TRƯỢT vào diện dịch lại.
  r.post('/qa-backfill/<id|[0-9]+>', (Request req, String id) async {
    final g = guard(req);
    if (g != null) return g;
    if (!(translationIntakeEnabled?.call() ?? false)) {
      return _bad('Cửa nhận bản dịch đang tắt', code: 404,
          extra: {'code': 'INTAKE_DISABLED'});
    }
    final vid = int.parse(id);
    if (db.video(vid) == null) {
      return _bad('Không có video này', code: 404, extra: {'code': 'NO_VIDEO'});
    }
    final raw = await req.readAsString();
    if (raw.length > _kToiDaByteThan) {
      return _bad('Thân yêu cầu quá lớn', code: 413,
          extra: {'code': 'PAYLOAD_TOO_LARGE'});
    }
    Map<String, dynamic> b;
    try {
      final v = jsonDecode(raw.trim().isEmpty ? '{}' : raw);
      b = v is Map<String, dynamic> ? v : <String, dynamic>{};
    } catch (_) {
      return _bad('JSON hỏng', extra: {'code': 'BAD_JSON'});
    }
    if (((b['workerId'] as String?)?.trim() ?? '').isEmpty) {
      return _bad('Thiếu workerId');
    }
    final bo = ((b['validatorVersion'] as String?) ?? '').trim();
    if (bo.isEmpty) {
      return _bad('Thiếu validatorVersion — dấu vết không nói được ai đã duyệt',
          extra: {'code': 'NO_VALIDATOR'});
    }
    final revNay = db.sourceRevision(vid);
    if (((b['sourceRevision'] as String?) ?? '').trim() != revNay) {
      return _bad('Bản nguồn đã đổi kể từ lúc đọc', code: 409,
          extra: {'code': 'STALE_SOURCE', 'expected': revNay});
    }
    List<Map<String, dynamic>> ds(String k) {
      final v = b[k];
      if (v is! List) return const [];
      return [
        for (final e in v)
          if (e is Map) Map<String, dynamic>.from(e)
      ];
    }

    final dat = ds('pass');
    final truot = ds('fail');
    if (dat.isEmpty && truot.isEmpty) {
      return _bad('Không có ô nào', extra: {'code': 'EMPTY_PAYLOAD'});
    }
    if (dat.length + truot.length > _kToiDaOMoiLuot) {
      return _bad('Tối đa $_kToiDaOMoiLuot ô mỗi lượt',
          extra: {'code': 'TOO_MANY_CELLS'});
    }

    final kq = db.backfillDauQa(
        videoId: vid, validatorVersion: bo, dat: dat, truot: truot);
    ghiNhatKy({
      'hanh_dong': 'qa_backfill',
      'videoId': vid,
      'sourceRevision': revNay,
      'validatorVersion': bo,
      'nhan': {'pass': dat.length, 'fail': truot.length},
      'dongDau': kq.viet,
      'daCoDau': kq.daCo,
      'cachLy': kq.cachLy,
      'tuChoi': kq.tuChoi,
      'luc': DateTime.now().toUtc().toIso8601String(),
    });
    return _ok({
      'ok': true,
      // CON SỐ THẬT của từng nhánh. Worker phải đọc `stamped`, không phải mã
      // HTTP: 200 kèm `stamped: 0` là "không ghi được gì", và đã hai lần trong
      // phiên 30/8 chuyện đó bị đọc thành "xong".
      'stamped': kq.viet,
      'alreadyStamped': kq.daCo,
      'quarantined': kq.cachLy,
      'rejected': kq.tuChoi,
      'rejectReasons': kq.lyDo,
    });
  });

  /// Diện dịch lại — ô đã trượt bộ kiểm. CHỈ ĐỌC, để báo cáo.
  r.get('/qa-quarantine', (Request req) {
    final g = guard(req);
    if (g != null) return g;
    final ds = db.tomTatCachLy();
    var tong = 0;
    for (final r in ds) {
      tong += (r['so'] as num).toInt();
    }
    return _ok({
      'nhom': ds,
      'tongO': tong,
      // Cửa /source có phát ô cách ly ra để dịch lại hay không.
      'requeueEnabled': qaRequeueEnabled?.call() ?? false,
    });
  });

  /// CỔNG XUẤT BẢN CỨNG — chỉ ĐỌC kết quả, không publish gì cả.
  ///
  /// Cửa worker cố ý KHÔNG có route publish nào (xem đầu tệp). Đây là cửa ĐO:
  /// để trả lời "video này còn vướng gì" bằng dữ liệu LIVE thay vì suy đoán từ
  /// snapshot cũ.
  r.get('/publish-gate/<id|[0-9]+>', (Request req, String id) {
    final g = guard(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) {
      return _bad('Không có video này', code: 404, extra: {'code': 'NO_VIDEO'});
    }
    final r0 = db.congXuatBan(vid);
    return _ok({'videoId': vid, 'ok': r0.ok, 'thieu': r0.thieu});
  });

  r.get('/publish-gate', (Request req) {
    final g = guard(req);
    if (g != null) return g;
    final q = req.url.queryParameters;
    final gioiHan = (int.tryParse(q['limit'] ?? '') ?? 25).clamp(1, 100);
    final sau = int.tryParse(q['afterVideoId'] ?? '') ?? 0;
    final ra = <Map<String, dynamic>>[];
    for (final v in db.videoIdSau(sauId: sau, gioiHan: gioiHan)) {
      final r0 = db.congXuatBan(v);
      ra.add({'videoId': v, 'ok': r0.ok, 'thieu': r0.thieu});
    }
    return _ok({'videos': ra, 'trang': ra.length});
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

  // XẾP HÀNG DỊCH — nút "🌐 Dịch 7 ngôn ngữ" ở trang admin gọi vào đây.
  //
  // Bỏ qua có LÝ DO thay vì đẻ việc rác: một job cho video không có phụ đề thì
  // worker vẫn nhận, vẫn tiêu một lượt hạn mức miễn phí, rồi trả về tay trắng.
  // Nhân với "chọn tất cả 87 video" là mất cả ngày hạn mức.
  //
  // Phân biệt BỎ QUA với LỖI: video đã dịch xong mà bấm lại không phải sếp làm
  // sai — chỉ là không có việc. Còn videoId không tồn tại thì đúng là lỗi, và
  // phải nói ra chứ không nuốt.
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
    final priority = (b['priority'] as num?)?.toInt() ?? 0;

    final jobs = <Map<String, dynamic>>[];
    final boQua = <Map<String, dynamic>>[];
    final loi = <Map<String, dynamic>>[];
    for (final v in ids.toSet()) {
      if (db.video(v) == null) {
        loi.add({'videoId': v, 'reason': 'NOT_FOUND'});
        continue;
      }
      // KHÔNG dùng `sentences(v).isEmpty`: mọi video đều có sẵn một câu giữ
      // chỗ 「字幕はまだありません」 do `createVideo` chèn, nên phép đó không bao
      // giờ đúng. `videoHasRealSubs` là phép kiểm đã có sẵn cho đúng việc này.
      if (!db.videoHasRealSubs(v)) {
        boQua.add({'videoId': v, 'reason': 'NO_SUBTITLES'});
        continue;
      }
      final dangCo = db.videoJobDangSong(v);
      if (dangCo != null) {
        boQua.add({
          'videoId': v, 'reason': 'ALREADY_QUEUED',
          'jobId': dangCo['id'], 'status': dangCo['status'],
        });
        continue;
      }
      if (db.thieuBanDich(v).isEmpty) {
        boQua.add({'videoId': v, 'reason': 'ALREADY_TRANSLATED'});
        continue;
      }
      jobs.add(db.videoJob(db.enqueueVideoJob(v, priority: priority))!);
    }
    for (final j in jobs) {
      ghiNhat('enqueue', j, sang: j['status'] as String?);
    }
    // Dạng MỘT video (`videoId`) giữ nguyên hợp đồng cũ: id không tồn tại là
    // lỗi của phía gọi, và 404 nói điều đó rõ hơn một mảng `errors` rỗng ruột.
    // Dạng LÔ (`videoIds`) thì khác — chọn 50 video mà 1 cái vừa bị xoá không
    // có lý do gì làm hỏng 49 cái còn lại.
    if (b['videoId'] != null && (b['videoIds'] as List?) == null &&
        loi.any((e) => e['reason'] == 'NOT_FOUND')) {
      return _bad('Không tìm thấy video: ${ids.join(', ')}', code: 404);
    }

    // Ngoài ra luôn 200: "0 xếp hàng, 10 bỏ qua" là một câu trả lời, không
    // phải một lỗi.
    final ra = {
      'queued': jobs.length,
      'skipped': boQua,
      'errors': loi,
      'jobs': jobs.map(_view).toList(),
    };
    if (ids.length == 1 && jobs.length == 1) {
      return _ok({..._view(jobs.first), ...ra});
    }
    return _ok(ra);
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
