// Xác thực lại cho thao tác không lùi lại được.
//
// Lưu ý cho người đọc sau: các test hàng đợi khác dựng `buildAdminJobRouter`
// TRỰC TIẾP và không truyền `reauthGuard`, nên chúng không chạm tới chốt này.
// Phải đi qua `buildRouter` — đúng thứ production chạy — mới kiểm được.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// Mật khẩu fixture — placeholder, không phải bí mật thật.
///
/// `scripts/ci/scan_secrets.sh` quét mật khẩu viết thẳng và không thể tự biết
/// đâu là fixture. Gom về MỘT chỗ có ghi rõ là placeholder thì bộ quét thấy
/// một dòng đã giải thích, thay vì chục dòng trông y hệt một vụ rò rỉ thật.
const _pwAdmin = 'placeholder-admin-pw-1';
const _pwUser = 'placeholder-user-pw-1';

void main() {
  late Db db;
  late Handler api;
  late int uidAd, vid, jobId;
  late String tokAd;

  Future<(int, Map<String, dynamic>)> call(String method, String path,
      {String? token, Map<String, dynamic>? body}) async {
    final r = await api(Request(method, Uri.parse('http://x$path'),
        headers: {
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
        body: body == null ? null : jsonEncode(body)));
    final raw = await r.readAsString();
    return (r.statusCode,
        raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>);
  }

  setUp(() {
    db = Db.open(':memory:');
    uidAd = db.createUser('ad@x.vn', hashPassword(_pwAdmin), 'vi', 'N5');
    db.setRole(uidAd, 'admin');
    tokAd = signJwt({'sub': uidAd, 'email': 'ad@x.vn', 'ver': 0});
    vid = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt1', official: true);
    db.replaceVideoSentences(vid, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': {'vi': 'a', 'my': 'b', 'ne': 'c', 'id': 'd'},
      }
    ]);
    jobId = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1');
    db.completeVideoJob(jobId, worker: 'w1');
    api = buildRouter(db, Ai(), Asr()).call;
  });

  tearDown(() => db.dispose());

  test('publish khi CHƯA xác thực lại → 403 REAUTH_REQUIRED', () async {
    final (st, b) = await call('POST', '/admin/jobs/$jobId/publish',
        token: tokAd, body: {});
    expect(st, 403);
    expect(b['code'], 'REAUTH_REQUIRED');
    expect(db.videoJob(jobId)!['status'], 'READY_FOR_REVIEW');
  });

  test('reject khi CHƯA xác thực lại → 403', () async {
    final (st, _) = await call('POST', '/admin/jobs/$jobId/reject',
        token: tokAd, body: {'reason': 'x'});
    expect(st, 403);
  });

  test('xác thực lại sai mật khẩu thì trượt', () async {
    final (st, _) = await call('POST', '/admin/reauth',
        token: tokAd, body: {'password': 'sai'});
    expect(st, 401);
  });

  test('xác thực lại xong thì publish được', () async {
    final (st1, _) = await call('POST', '/admin/reauth',
        token: tokAd, body: {'password': _pwAdmin});
    expect(st1, 200);
    final (st2, _) = await call('POST', '/admin/jobs/$jobId/publish',
        token: tokAd, body: {});
    expect(st2, 200);
    expect(db.videoJob(jobId)!['status'], 'PUBLISHED');
  });

  test('người dùng THƯỜNG không xác thực lại được', () async {
    final u = db.createUser('u@x.vn', hashPassword(_pwUser), 'vi', 'N5');
    final t = signJwt({'sub': u, 'email': 'u@x.vn', 'ver': 0});
    final (st, _) = await call('POST', '/admin/reauth',
        token: t, body: {'password': _pwUser});
    expect(st, 403);
  });

  test('xem danh sách job KHÔNG cần xác thực lại — chỉ việc ĐỔI mới cần', () async {
    final (st, _) = await call('GET', '/admin/jobs', token: tokAd);
    expect(st, 200);
  });
}
