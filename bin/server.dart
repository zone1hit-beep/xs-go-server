import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;

import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/apple_verifier_http.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// CORS cho phép app Flutter web/mobile gọi vào.
Middleware _cors() => (Handler inner) => (Request req) async {
      const headers = {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
        'Access-Control-Allow-Headers': 'Origin, Content-Type, Authorization',
      };
      if (req.method == 'OPTIONS') {
        return Response.ok('', headers: headers);
      }
      final res = await inner(req);
      return res.change(headers: headers);
    };

/// CACHE 20s cho các GET công khai nóng — 100k user mở Home cùng lúc thì
/// /playlists + /config chỉ chạm DB vài lần/phút thay vì mỗi request.
/// ⚠️ CHỈ cache route KHÔNG phụ thuộc người dùng: /playlists, /config luôn
/// public; /discover chỉ cache khi KHÔNG gửi token (có token thì kết quả lọc
/// theo danh sách chặn của từng người).
final Map<String, (int, String)> _hotCache = {};
Middleware _publicCache() => (Handler inner) => (Request req) async {
      final path = '/${req.url.path}';
      final cacheable = req.method == 'GET' &&
          (path == '/playlists' ||
              path == '/config' ||
              (path == '/discover' &&
                  req.headers['authorization'] == null));
      if (!cacheable) return inner(req);
      // Key gồm CẢ query (?lang=...) — /discover trả kết quả KHÁC NHAU theo
      // ngôn ngữ, cache theo path trần sẽ trộn lẫn ngôn ngữ giữa các khách.
      final key = req.url.query.isEmpty ? path : '$path?${req.url.query}';
      final now = DateTime.now().millisecondsSinceEpoch;
      final hit = _hotCache[key];
      if (hit != null && now - hit.$1 < 20000) {
        return Response.ok(hit.$2, headers: const {
          'content-type': 'application/json; charset=utf-8',
          'x-cache': 'hit',
        });
      }
      final res = await inner(req);
      if (res.statusCode == 200) {
        final body = await res.readAsString();
        // Chặn map phình vô hạn (query rác do khách gửi tuỳ ý).
        if (_hotCache.length > 64) {
          _hotCache.removeWhere((_, v) => now - v.$1 >= 20000);
          if (_hotCache.length > 64) _hotCache.clear();
        }
        _hotCache[key] = (now, body);
        return Response.ok(body, headers: const {
          'content-type': 'application/json; charset=utf-8',
        });
      }
      return res;
    };

/// NÉN GZIP các phản hồi JSON lớn (phụ đề video vài trăm KB → còn ~15-20%):
/// tiết kiệm băng thông máy chủ + tải nhanh hẳn trên mạng di động.
Middleware _gzip() => (Handler inner) => (Request req) async {
      final res = await inner(req);
      final accept = req.headers['accept-encoding'] ?? '';
      if (!accept.contains('gzip')) return res;
      final type = res.headers['content-type'] ?? '';
      if (!type.contains('json')) return res;
      final body = await res.readAsString();
      if (body.length < 1024) {
        return res.change(body: body);
      }
      final packed = gzip.encode(utf8.encode(body));
      return Response(res.statusCode,
          body: packed,
          headers: {
            ...res.headers,
            'content-encoding': 'gzip',
            'content-length': '${packed.length}',
          });
    };

/// Bắt lỗi để không lộ stack trace và trả JSON gọn: JSON hỏng → 400, còn lại 500.
/// Gắn LÝ DO vào mọi phản hồi 401.
///
/// Các route trả 401 rải rác khắp nơi bằng `bad('Cần đăng nhập', code: 401)`,
/// nên thay vì sửa hàng trăm chỗ, làm một lần ở đây: nếu phản hồi là 401 và
/// đây là lượt gọi CÓ token, bổ sung `reason` để app nói đúng chuyện gì xảy
/// ra — "có người đăng nhập ở thiết bị khác" khác hẳn "hết hạn".
///
/// Chỉ THÊM một trường; thân JSON cũ giữ nguyên nên app cũ không vỡ.
Middleware _lyDoPhien(Db db) => (Handler inner) => (Request req) async {
      final res = await inner(req);
      if (res.statusCode != 401) return res;
      final than = await res.readAsString();
      Map<String, dynamic> m;
      try {
        final d = jsonDecode(than);
        m = d is Map<String, dynamic> ? d : {'error': than};
      } catch (_) {
        m = {'error': than};
      }
      if (m['reason'] == null) m['reason'] = maLyDoPhien(db, req);
      return res.change(body: jsonEncode(m));
    };

Middleware _jsonErrors() => (Handler inner) => (Request req) async {
      const h = {'content-type': 'application/json; charset=utf-8'};
      try {
        return await inner(req);
      } on FormatException catch (e) {
        return Response(400,
            body: jsonEncode({'error': 'Dữ liệu không hợp lệ: ${e.message}'}),
            headers: h);
      } catch (e, st) {
        stderr.writeln('Lỗi máy chủ: $e\n$st');
        return Response(500, body: jsonEncode({'error': 'Lỗi máy chủ'}), headers: h);
      }
    };

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  configureSecurity(env);

  // BẢO MẬT: không cho chạy production với JWT secret mặc định (ai cũng biết →
  // tự làm giả token, mạo danh mọi tài khoản). Muốn chạy dev với secret mặc định
  // thì đặt XSGO_ALLOW_INSECURE=1 để xác nhận là cố ý.
  if (usingDefaultJwtSecret && env['XSGO_ALLOW_INSECURE'] != '1') {
    stderr.writeln('❌ TỪ CHỐI KHỞI ĐỘNG: chưa đặt XSGO_JWT_SECRET.\n'
        '   Đang dùng secret MẶC ĐỊNH (public) → bất kỳ ai cũng có thể làm giả JWT.\n'
        '   • Production: đặt biến môi trường XSGO_JWT_SECRET = một chuỗi ngẫu nhiên dài.\n'
        '   • Dev (chấp nhận rủi ro): đặt XSGO_ALLOW_INSECURE=1.');
    exitCode = 78; // EX_CONFIG
    return;
  }
  if (usingDefaultJwtSecret) {
    stderr.writeln('⚠️  CẢNH BÁO: đang dùng JWT secret mặc định (chế độ dev). '
        'KHÔNG dùng cấu hình này cho production.');
  }

  final dbPath = env['XSGO_DB'] ?? 'xs_go.db';
  final db = Db.open(dbPath);

  final ai = Ai(
    apiKey: env['ANTHROPIC_API_KEY'],
    model: env['XSGO_AI_MODEL'] ?? 'claude-opus-4-8',
    // Model RẺ cho dịch phụ đề (Haiku rẻ ~5x Opus); furigana giữ model chính.
    translateModel: env['XSGO_AI_MODEL_TRANSLATE'] ?? 'claude-opus-4-8',
  );

  final asr = Asr(
    apiKey: env['GROQ_API_KEY'],
    model: env['XSGO_ASR_MODEL'] ?? 'whisper-large-v3-turbo',
  );

  final appleVerifier = appleVerifierFromEnvironment(env);

  final handler = const Pipeline()
      .addMiddleware(_cors())
      .addMiddleware(_gzip()) // nén NGOÀI cùng (sau cache) — cache giữ bản thô
      .addMiddleware(_jsonErrors())
      .addMiddleware(_lyDoPhien(db))
      .addMiddleware(logRequests())
      .addMiddleware(_publicCache())
      .addHandler(buildRouter(db, ai, asr, appleVerifier: appleVerifier).call);

  // BỘ XẾP LỊCH TỰ ĐỘNG (§3, §12 zero-touch).
  //
  // Sếp chỉ thêm video; không phải bấm "Dịch" cho từng cái. Cứ vài phút, máy
  // chủ tự xếp hàng những video CÓ PHỤ ĐỀ THẬT và còn thiếu tiếng đang bật,
  // gần-xong-trước.
  //
  // Buộc phải sau cờ FREE_FIRST: cờ tắt nghĩa là đường dịch miễn phí chưa mở,
  // và dựng việc cho một hàng đợi không ai xử lý chỉ tạo rác.
  //
  // Trần mỗi vòng cố ý nhỏ: hàng đợi dài không giúp gì (worker lấy từng việc),
  // mà lại làm bảng job khó đọc.
  if ((env['TRANSLATION_FREE_WORKER_ENABLED'] ?? '').trim() == '1') {
    Timer.periodic(const Duration(minutes: 5), (_) {
      try {
        db.releaseStaleVideoJobs();
        final n = db.tuXepHangDich(gioiHan: 20);
        if (n > 0) {
          stdout.writeln('AUTO_ENQUEUE {"them":$n,'
              '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
        }
      } catch (e) {
        // Bộ xếp lịch hỏng KHÔNG được kéo sập máy chủ: học viên vẫn phải xem
        // được bài. Ghi log rồi thử lại vòng sau.
        stderr.writeln('[AUTO_ENQUEUE] lỗi: $e');
      }
    });
    // TỰ XUẤT BẢN (§13) — chỉ khi cổng cứng ĐẠT.
    //
    // Đây là chỗ máy tự đưa bài ra trước mặt học viên, nên nó KHÔNG có chế độ
    // "cứ publish đi": mọi lý do trượt đều chặn, kể cả "không đo được".
    Timer.periodic(const Duration(minutes: 7), (_) {
      try {
        // Nối lại dòng cách ly MỒ CÔI. Chỉ đổi CON TRỎ về câu mang đúng bản
        // dịch ấy — không xoá dòng nào, không chạm vào chữ của học viên, và
        // bỏ qua mọi trường hợp mơ hồ. Mồ côi sinh ra mỗi khi một video bị
        // thay câu (xoá rồi chèn lại, cấp id mới), nên dọn một lần là không
        // đủ: nó phải chạy đều như quét nhà.
        final noi = db.noiLaiCachLyMoCoi();
        if (noi > 0) {
          stdout.writeln('QUARANTINE_RELINK {"noi":$noi,'
              '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
        }
        final n = db.tuXuatBan(gioiHan: 5);
        if (n > 0) {
          stdout.writeln('AUTO_PUBLISH {"so":$n,'
              '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
        }
      } catch (e) {
        stderr.writeln('[AUTO_PUBLISH] lỗi: $e');
      }
    });

    stdout.writeln('Bộ xếp lịch dịch tự động: BẬT (5 phút/vòng, tối đa 20 việc)');
    stdout.writeln('Zero-touch: tự xuất bản (7 phút/vòng, cổng cứng)');
  }

  final port = int.parse(env['PORT'] ?? '8091');
  final server = await io.serve(handler, '0.0.0.0', port);
  stdout.writeln('XS GO backend chạy ở http://${server.address.host}:${server.port}'
      ' (AI: ${ai.enabled ? "bật (${ai.model} · dịch: ${ai.translateModel})" : "OFF - dùng fallback"}'
      ', ASR: ${asr.enabled ? "bật (${asr.model})" : "OFF"}, DB: $dbPath)');
}
