import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'ai.dart';
import 'apple_billing.dart';
import 'asr.dart';
import 'billing.dart';
import 'db.dart';
import 'job_queue.dart';
import 'management_api.dart';
import 'operational_telemetry.dart';
import 'security.dart';
import 'totp.dart';
import 'social_auth.dart';

/// oEmbed YouTube: vừa kiểm tra CHO PHÉP NHÚNG, vừa lấy TIÊU ĐỀ + KÊNH.
/// ok=true (nhúng được, kèm title/author) · ok=false (private/tắt nhúng) ·
/// ok=null (lỗi mạng — không kết luận được, để caller tự quyết).
class YtInfo {
  final bool? ok;
  final String? title;
  final String? author;

  /// Mã nước YouTube CHO PHÉP xem video này. `null` = không đo được.
  ///
  /// oEmbed không nói gì về vùng: video khoá vùng vẫn trả 200, nên cổng cũ
  /// cho qua. Sếp đăng ba tập 墓場鬼太郎 của TOEI — đo được ngày 21/9 là chúng
  /// chỉ phát ở ĐÚNG MỘT nước (JP), trong khi video thường cho 249 nước. Học
  /// viên ở VN mở ra thì màn học lên đủ, phụ đề nạp xong, nút hiện ⏸ — và
  /// hình đứng im.
  final List<String>? nuoc;

  const YtInfo(this.ok, [this.title, this.author, this.nuoc]);
}

/// Bảy nước XS GO đang phục vụ học viên.
///
/// Dùng để nói CỤ THỂ ai xem được ai không, thay vì một câu chung chung.
const kNuocHocVien = ['VN', 'ID', 'MM', 'NP', 'LK', 'BD', 'PH', 'JP'];

/// Câu cảnh báo nếu video bị khoá vùng — `null` khi không có gì phải nói.
///
/// CẢNH BÁO chứ không CHẶN: XS GO dạy tiếng Nhật cho người đi làm ở Nhật, nên
/// một phần học viên ĐANG Ở NHẬT và xem được bình thường. Chặn là tự bỏ nội
/// dung dùng được.
///
/// Ngưỡng 200 nước: YouTube phát toàn cầu liệt kê ~249 nước. Một danh sách
/// ngắn hơn nhiều là khoá vùng thật, không phải vài nước lẻ bị cấm vận.
String? canhBaoVung(List<String>? nuoc) {
  if (nuoc == null || nuoc.length >= 200) return null;
  final thieu =
      kNuocHocVien.where((n) => !nuoc.contains(n)).toList();
  final co = kNuocHocVien.where(nuoc.contains).toList();
  return 'Video này chỉ xem được ở ${nuoc.length} nước '
      '(${nuoc.take(6).join(", ")}${nuoc.length > 6 ? "…" : ""}). '
      '${co.isEmpty ? "KHÔNG học viên nào của mình xem được." : "Học viên ở ${co.join(", ")} xem được"}'
      '${thieu.isEmpty ? "" : "; ở ${thieu.join(", ")} sẽ thấy hình đứng im."}';
}

/// Bóc danh sách nước cho phép từ HTML trang xem YouTube.
///
/// `null` = trang không có trường đó (KHÔNG phải danh sách rỗng — rỗng nghĩa
/// là "không nước nào xem được", sai hẳn nghĩa và sẽ cảnh báo nhầm cho mọi
/// video).
///
/// Đọc thẳng HTML thay vì gọi Data API: không tốn khoá, không dính hạn mức
/// quota, và `availableCountries` là dữ liệu tĩnh của video chứ không đổi
/// theo người hỏi.
List<String>? docNuocTuTrang(String html) {
  final m = RegExp(r'"availableCountries":\[([^\]]*)\]').firstMatch(html);
  if (m == null) return null;
  final ra = RegExp(r'"([A-Z]{2})"')
      .allMatches(m.group(1) ?? '')
      .map((x) => x.group(1)!)
      .toList();
  return ra;
}

/// Hỏi YouTube video này phát được ở những nước nào.
///
/// Mọi lỗi → `null` (không đo được), KHÔNG phải danh sách rỗng: mạng hỏng
/// không được biến thành "video này chẳng ai xem được".
Future<List<String>?> _nuocChoPhep(String id) async {
  HttpClient? client;
  try {
    client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final req = await client
        .getUrl(Uri.parse('https://www.youtube.com/watch?v=$id'));
    req.headers.set('accept-language', 'en');
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return null;
    }
    // Trang xem YouTube rất lớn; chỉ cần phần đầu chứa `microformat`.
    final buf = StringBuffer();
    await for (final chunk in resp.transform(utf8.decoder)) {
      buf.write(chunk);
      if (buf.length > 900000) break;
    }
    return docNuocTuTrang(buf.toString());
  } catch (_) {
    return null;
  } finally {
    client?.close(force: true);
  }
}

/// Lối vào để kiểm tay phép dò thật (không dùng trong luồng chạy).
Future<YtInfo> ytInfoChoThu(String id) => _youtubeInfo(id);

Future<YtInfo> _youtubeInfo(String id) async {
  HttpClient? client;
  try {
    client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    final uri = Uri.parse(
        'https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=$id&format=json');
    final req = await client.getUrl(uri);
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return const YtInfo(false);
    }
    final body = await resp.transform(utf8.decoder).join();
    final j = jsonDecode(body) as Map<String, dynamic>;
    // Hỏi vùng SAU khi biết video hợp lệ — một lượt tải trang nữa, nhưng chỉ
    // xảy ra lúc đăng video chứ không phải mỗi lần học viên mở app.
    final nuoc = await _nuocChoPhep(id);
    return YtInfo(true, (j['title'] as String?)?.trim(),
        (j['author_name'] as String?)?.trim(), nuoc);
  } catch (_) {
    return const YtInfo(null); // mạng lỗi — không chặn
  } finally {
    client?.close(force: true);
  }
}

/// Liệt kê videoId trong 1 playlist YouTube qua Data API v3 (cần biến môi
/// trường YOUTUBE_API_KEY). Trả null nếu thiếu key; ném String nếu API lỗi
/// (key sai, playlist private...).
Future<List<String>?> _playlistVideoIds(String playlistId) async {
  final key = Platform.environment['YOUTUBE_API_KEY'];
  if (key == null || key.isEmpty) return null;
  final out = <String>[];
  String? pageToken;
  HttpClient? client;
  try {
    client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    for (var page = 0; page < 8; page++) {
      // tối đa ~400 video/playlist
      final uri = Uri.parse(
          'https://www.googleapis.com/youtube/v3/playlistItems'
          '?part=contentDetails&maxResults=50&playlistId=$playlistId&key=$key'
          '${pageToken != null ? '&pageToken=$pageToken' : ''}');
      final req = await client.getUrl(uri);
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        throw 'YouTube API lỗi ${resp.statusCode} (kiểm tra YOUTUBE_API_KEY và playlist có công khai không)';
      }
      final j = jsonDecode(body) as Map<String, dynamic>;
      for (final it in (j['items'] as List? ?? const [])) {
        final vid = ((it as Map)['contentDetails'] as Map?)?['videoId'];
        if (vid is String && vid.length == 11) out.add(vid);
      }
      pageToken = j['nextPageToken'] as String?;
      if (pageToken == null) break;
    }
    return out;
  } finally {
    client?.close(force: true);
  }
}

/// Đổi mốc thời gian phụ đề ("mm:ss", "h:mm:ss", "mm:ss.d" hoặc số giây) → ms.
int? _parseSubTime(String s) {
  final parts = s.trim().split(':');
  try {
    double total;
    if (parts.length == 3) {
      total = int.parse(parts[0]) * 3600 +
          int.parse(parts[1]) * 60 +
          double.parse(parts[2]);
    } else if (parts.length == 2) {
      total = int.parse(parts[0]) * 60 + double.parse(parts[1]);
    } else {
      total = double.parse(parts[0]);
    }
    return (total * 1000).round();
  } catch (_) {
    return null;
  }
}

/// Phân tích chữ Nhật có ký hiệu furigana `[漢字|かな]` thành (tokens, words, plain).
/// - tokens: để hiển thị (phần trong ngoặc → tappable kèm reading).
/// - words: từ tra được (mỗi cặp [từ|đọc]).
/// - plain: câu trơn (bỏ ngoặc) để lưu text_jp.
/// Cắt đoạn chữ KHÔNG có ruby thành token để chữ tự xuống dòng được.
///
/// Dấu cách đi THEO token đứng trước chứ không bị vứt đi: bản cũ `split(' ')`
/// rồi bỏ mảnh rỗng làm `Bite size Japanese` hiện thành `BitesizeJapanese`.
void _addPlainTokens(List<Map<String, dynamic>> tokens, String sub) {
  for (final m in RegExp(r'\S+\s*|\s+').allMatches(sub)) {
    final part = m.group(0)!;
    if (part.isNotEmpty) tokens.add({'surface': part, 'tappable': false});
  }
}

(List<Map<String, dynamic>>, List<Map<String, dynamic>>, String) _parseJp(
    String text) {
  final tokens = <Map<String, dynamic>>[];
  final words = <Map<String, dynamic>>[];
  final re = RegExp(r'\[([^\|\]]+)\|([^\]]+)\]');
  var last = 0;
  for (final m in re.allMatches(text)) {
    if (m.start > last) {
      _addPlainTokens(tokens, text.substring(last, m.start));
    }
    final surface = m.group(1)!;
    final reading = m.group(2)!;
    tokens.add({'surface': surface, 'reading': reading, 'tappable': true});
    words.add({'term': surface, 'reading': reading, 'meaning': '', 'jlpt': ''});
    last = m.end;
  }
  if (last < text.length) {
    _addPlainTokens(tokens, text.substring(last));
  }
  final plain = text.replaceAllMapped(re, (m) => m.group(1)!);
  return (tokens, words, plain);
}

/// Như [_parseJp] nhưng nhận SẴN ranh giới TỪ do worker (SudachiPy) cắt, và
/// đánh số nhóm `g` cho từng token.
///
/// Markup `[漢字|かな]` cố ý chỉ bọc phần Hán tự để ruby không đè lên okurigana.
/// Lấy luôn cụm ruby làm đơn vị HIỂN THỊ thì `入る` sáng mỗi chữ `入` còn `る`
/// rơi ra ngoài — lỗi test iPhone 23/08/2026. `g` gom chúng lại thành một từ.
///
/// `g` là trường THÊM VÀO: app build 17 ngoài kia không đọc nên hiển thị y như
/// cũ. `surface`/`reading`/`tappable` giữ nguyên nghĩa.
(List<Map<String, dynamic>>, List<Map<String, dynamic>>, String) parseJpUnits(
    List<String> units) {
  final tokens = <Map<String, dynamic>>[];
  final words = <Map<String, dynamic>>[];
  final plain = StringBuffer();
  for (var g = 0; g < units.length; g++) {
    final (uTokens, uWords, uPlain) = _parseJp(units[g]);
    for (final t in uTokens) {
      tokens.add({...t, 'g': g});
    }
    words.addAll(uWords);
    plain.write(uPlain);
  }
  return (tokens, words, plain.toString());
}

/// Phân tích khối phụ đề admin dán vào. Mỗi dòng:
///   `mm:ss  <câu tiếng Nhật, có thể [漢字|かな]>  [ | bản dịch tiếng Việt]`
/// endMs = mốc dòng kế tiếp (dòng cuối +4s).
List<Map<String, dynamic>> parseSubtitles(String raw) {
  final out = <Map<String, dynamic>>[];
  for (final ln in const LineSplitter().convert(raw)) {
    final line = ln.trim();
    if (line.isEmpty) continue;
    final sp = line.indexOf(RegExp(r'\s'));
    if (sp < 0) continue;
    final startMs = _parseSubTime(line.substring(0, sp));
    if (startMs == null) continue;
    var rest = line.substring(sp + 1).trim();
    var vi = '';
    final bar = rest.indexOf(
        ' | '); // dấu tách bản dịch (furigana dùng | KHÔNG có khoảng trắng)
    if (bar >= 0) {
      vi = rest.substring(bar + 3).trim();
      rest = rest.substring(0, bar).trim();
    }
    final (tokens, words, plain) = _parseJp(rest);
    out.add({
      'startMs': startMs,
      'textJp': plain,
      'tokens': tokens,
      'words': words,
      'vi': vi,
    });
  }
  for (var i = 0; i < out.length; i++) {
    out[i]['endMs'] = i + 1 < out.length
        ? out[i + 1]['startMs']
        : (out[i]['startMs'] as int) + 4000;
  }
  return out;
}

/// Ngôn ngữ đích được phép dịch (chống spam ngôn ngữ lạ → gọi AI vô tội vạ).
/// Ngôn ngữ UI/hồ sơ máy chủ chấp nhận = BẢY locale sản phẩm + en/ja trung
/// tính. Trước 2/9 danh sách này chỉ có bốn, nên người dùng si/bn/fil bị coi
/// là "không hỗ trợ" rồi bị ép ngầm về tiếng Việt.
final _supportedLangs = {...Db.kLocaleSanPham, 'en', 'ja'};

/// Giới hạn tần suất đơn giản (in-memory) cho các endpoint gọi AI —
/// chống lạm dụng/tốn tiền API. Tối đa [_aiMaxPerWindow] request / [_aiWindowMs] / IP.
final Map<String, List<int>> _aiHits = {};
const _aiMaxPerWindow = 40;
const _aiWindowMs = 60 * 1000;

bool _aiRateLimited(String ip) =>
    _limited('ai:$ip', _aiMaxPerWindow, _aiWindowMs);

/// Bộ đếm cửa sổ trượt dùng chung (rate limit theo key bất kỳ: IP, email...).
/// Xoá toàn bộ bộ đếm tần suất. **CHỈ dùng trong test** — bộ đếm là biến cấp
/// module nên các test chạy chung tiến trình sẽ ăn hạn mức của nhau.
@visibleForTesting
void resetRateLimitsForTest() => _aiHits.clear();

bool _limited(String key, int max, int windowMs) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final list = _aiHits.putIfAbsent(key, () => <int>[]);
  list.removeWhere((t) => now - t > windowMs);
  if (list.length >= max) return true;
  list.add(now);
  // Dọn bớt key cũ để map không phình vô hạn.
  if (_aiHits.length > 5000) {
    _aiHits.removeWhere((_, v) => v.isEmpty || now - v.last > windowMs);
  }
  return false;
}

int _billingSeq = 0;

/// ID ngắn để nối các dòng log của cùng một request billing.
String _billingRequestId() {
  _billingSeq = (_billingSeq + 1) & 0xFFFFFF;
  return 'b${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'
      '-${_billingSeq.toRadixString(36)}';
}

/// Băm ID giao dịch để log truy vết được mà KHÔNG ghi số thật ra file log.
String _hashTx(String transactionId) => transactionId.isEmpty
    ? '-'
    : sha256.convert(utf8.encode(transactionId)).toString().substring(0, 12);

/// Log có cấu trúc cho luồng billing. **Không bao giờ ghi JWS / receipt.**
void _logBilling(
  String requestId,
  String endpoint,
  int? userId, {
  String? productId,
  String? transactionId,
  required String outcome,
  int? retryAfter,
}) {
  final parts = <String>[
    'rid=$requestId',
    'ep=$endpoint',
    'uid=${userId ?? '-'}',
    if (productId != null) 'product=$productId',
    'tx=${_hashTx(transactionId ?? '')}',
    'outcome=$outcome',
    if (retryAfter != null) 'retryAfter=${retryAfter}s',
  ];
  stdout.writeln('[billing] ${parts.join(' ')}');
}

/// Tra sổ giao dịch: dòng nào thuộc CHÍNH [userId] và còn hiệu lực thì trả về.
///
/// Khớp cả `transaction_id` và `original_transaction_id` (subscription gia hạn
/// sinh transaction mới nhưng cùng original). Trả null nếu:
///  * không có dòng nào của user này khớp ID, hoặc
///  * trạng thái không còn active/grace, hoặc
///  * là subscription đã quá hạn — trường hợp này PHẢI gọi Apple lại để biết
///    đã gia hạn hay đã rơi quyền, không được cache vô thời hạn.
Map<String, dynamic>? _ledgerHit(Db db, int userId, String idHint) {
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final row in db.storeTransactionsForUser(userId)) {
    if (row['store'] != 'apple') continue;
    if (row['transaction_id'] != idHint &&
        row['original_transaction_id'] != idHint) {
      continue;
    }
    final status = '${row['status']}';
    if (status != 'active' && status != 'grace') return null;
    final expiresAt = (row['expires_at'] as int?) ?? 0;
    if (row['kind'] == 'subscription') {
      // Subscription: hết hạn ghi nhận thì phải hỏi lại Apple.
      if (expiresAt == 0 || expiresAt <= now) return null;
    } else if (expiresAt != 0 && expiresAt <= now) {
      return null;
    }
    return row;
  }
  return null;
}

String _clientIp(Request req) {
  // Fly.io đặt Fly-Client-IP — client KHÔNG giả được. KHÔNG tin X-Forwarded-For
  // (client tự gửi phần tử đầu → vượt rate limit).
  final fly = req.headers['fly-client-ip'];
  if (fly != null && fly.isNotEmpty) return fly.trim();
  final ci = req.context['shelf.io.connection_info'];
  if (ci is HttpConnectionInfo) return ci.remoteAddress.address;
  return 'unknown';
}

class _RequestBodyTooLarge implements Exception {
  const _RequestBodyTooLarge();
}

/// Reads a JSON object while enforcing the byte ceiling during streaming, so
/// an attacker cannot force the whole request into memory first.
Future<Map<String, dynamic>> _readJsonWithByteLimit(
    Request req, int maxBytes) async {
  final declared = int.tryParse(req.headers['content-length'] ?? '');
  if (declared != null && declared > maxBytes) {
    throw const _RequestBodyTooLarge();
  }
  final bytes = <int>[];
  await for (final chunk in req.read()) {
    if (bytes.length + chunk.length > maxBytes) {
      throw const _RequestBodyTooLarge();
    }
    bytes.addAll(chunk);
  }
  if (bytes.isEmpty) return {};
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('JSON phải là object');
  }
  return decoded;
}

/// Xây router API cho XS GO.
/// Tải audio của 1 video YouTube về file tạm bằng yt-dlp (+ ffmpeg). Trả file
/// mp3, hoặc null nếu thiếu công cụ / YouTube chặn / lỗi. Chỉ chạy trên server
/// đã cài yt-dlp & ffmpeg (xem Dockerfile).
Future<File?> _downloadYoutubeAudio(String ytId) async {
  Directory? dir;
  try {
    dir = await Directory.systemTemp.createTemp('xsgo_asr_');
    final outTpl = '${dir.path}/audio.%(ext)s';
    // Proxy dân cư (nếu có) để lách chặn 403 của YouTube với IP máy chủ.
    // Đặt secret XSGO_PROXY=http://user:pass@host:port trên Fly.
    final proxy = Platform.environment['XSGO_PROXY'] ?? '';
    final res = await Process.run('yt-dlp', [
      '-f',
      'bestaudio/best',
      '-x',
      '--audio-format',
      'mp3',
      '--audio-quality',
      '5',
      '--extractor-args',
      'youtube:player_client=android,ios,tv,web',
      if (proxy.isNotEmpty) ...['--proxy', proxy],
      '--no-playlist',
      '--no-warnings',
      '--quiet',
      '-o',
      outTpl,
      'https://www.youtube.com/watch?v=$ytId',
    ]);
    if (res.exitCode != 0) {
      final err = res.stderr.toString();
      stderr.writeln('[ASR] yt-dlp exit ${res.exitCode}: $err');
      if (err.contains('403') || err.contains('Forbidden')) {
        throw Exception('YouTube 403 Forbidden - IP blocked by YouTube');
      }
      throw Exception('yt-dlp error: $err');
    }
    final mp3 = File('${dir.path}/audio.mp3');
    if (mp3.existsSync()) return mp3;
    // Phòng khi định dạng khác: lấy file đầu tiên trong thư mục.
    final files = dir.listSync().whereType<File>().toList();
    return files.isEmpty ? null : files.first;
  } catch (e) {
    stderr.writeln('[ASR] download error: $e');
    return null;
  }
}

/// Lấy phụ đề tiếng Nhật CÓ SẴN của video YouTube (KHÔNG tải media → nhẹ, né
/// chặn 403). Trả list {startMs, endMs, text}; rỗng nếu video không có caption
/// hoặc bị chặn. Ưu tiên dùng cái này trước Whisper (nhẹ + miễn phí).
/// So sánh chuỗi constant-time (chống dò secret theo thời gian phản hồi).
bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return d == 0;
}

/// Nguyên văn lỗi của lượt lấy nguồn gần nhất — để phân loại "YouTube chặn"
/// với "video hỏng thật". Chỉ đọc ngay sau lượt gọi, không phải trạng thái
/// lâu dài.
String _loiNguonGanNhat = '';

Future<List<Map<String, dynamic>>> _fetchYoutubeCaptions(String ytId) async {
  Directory? dir;
  try {
    dir = await Directory.systemTemp.createTemp('xsgo_sub_');
    final proxy = Platform.environment['XSGO_PROXY'] ?? '';
    final res = await Process.run('yt-dlp', [
      '--skip-download',
      '--write-subs',
      '--write-auto-subs',
      '--sub-langs',
      'ja',
      '--sub-format',
      'json3',
      '--extractor-args',
      'youtube:player_client=android,ios,tv,web',
      if (proxy.isNotEmpty) ...['--proxy', proxy],
      '--no-playlist',
      '--no-warnings',
      '--quiet',
      '-o',
      '${dir.path}/sub',
      'https://www.youtube.com/watch?v=$ytId',
    ]);
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json3'))
        .toList();
    if (files.isEmpty) {
      // Giữ nguyên văn để phía trên phân loại được: bị chặn thì máy nhà làm
      // được, còn video bị xoá thì máy nào cũng chịu.
      _loiNguonGanNhat = res.stderr.toString().trim();
      stderr.writeln('[SUB] không có caption ja (exit ${res.exitCode}): '
          '${res.stderr.toString().trim()}');
      return const [];
    }
    final data =
        jsonDecode(await files.first.readAsString()) as Map<String, dynamic>;
    return parseJson3Captions(data);
  } catch (e) {
    stderr.writeln('[SUB] caption error: $e');
    return const [];
  } finally {
    try {
      dir?.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Phân tích caption YouTube định dạng **json3** thành danh sách CÂU, giữ
/// **mốc thời gian TỪNG TỪ** (để tô sáng chữ đang đọc chính xác).
///
/// Định dạng json3 (đã kiểm chứng bằng dữ liệu thật):
/// - `events` xen kẽ: event `aAppend=1` chỉ chứa `"\n"` (xoá dòng) → BỎ QUA;
///   event nội dung có `segs`, mỗi seg là MỘT TỪ kèm `tOffsetMs` (lệch so với
///   `tStartMs` của event).
/// - `dDurationMs` của các event CHỒNG LẤN nhau → KHÔNG dùng để tính kết thúc.
/// - Các event là mảnh vụn cắt giữa câu (`てい` + `ます…`) → gộp lại thành câu
///   trọn vẹn theo dấu câu 。！？ (hoặc khi quá dài) cho dễ học.

/// Đuôi KẾT THÚC VẾ CÂU — cắt NGAY SAU chúng nghe rất tự nhiên.
final _endTail = RegExp(r'(ます|ました|ません|ませんでした|でした|です|だった|ください|'
    r'ましょう|でしょう|ですね|ますね|ますが|た|る|よ|ね|な)$');

/// Đuôi NỐI VẾ — cắt sau chúng chấp nhận được (nghỉ ngắn giữa câu).
final _joinTail = RegExp(r'(て|で|が|けど|けれど|から|ので|のに|し|たら|ば|と)$');

/// Mảnh MỞ ĐẦU bằng đuôi động từ / TRỢ TỪ / danh từ phụ thuộc — TUYỆT ĐỐI
/// không cắt ngay trước nó. Tiếng Nhật gắn đuôi và trợ từ vào từ ĐỨNG TRƯỚC,
/// nên cắt ở đây là cắt vào giữa một cụm đang đọc liền:
///   「始め | ます」「ジャパニーズ | のレーラ」「行った | 時の話」
/// — đây chính là lỗi làm phụ đề lệch nhịp đọc.
final _startTail = RegExp(r'^(ます|ました|ません|ませんでした|でした|です|ている|ています|'
    r'ていました|た|て|られ|させ|そう|ながら|' // đuôi động từ
    r'の|を|が|は|に|へ|と|で|も|か|ね|よ|な|ら|ば|し|や|から|まで|より|'
    r'ので|のに|けど|けれど|' // trợ từ (luôn dính từ trước)
    r'時|こと|もの|ため|よう|はず|わけ|つもり|ところ)'); // danh từ phụ thuộc

/// Chia một cụm từ liền mạch (không có chỗ nghỉ) thành các dòng phụ đề, cắt ở
/// điểm TỰ NHIÊN nhất: ưu tiên khoảng nghỉ dài nhất + ranh giới vế câu, và
/// tránh cắt vào giữa một từ đang chia đuôi.
List<List<Map<String, dynamic>>> _splitRunNaturally(
    List<Map<String, dynamic>> run, int maxChars, int maxSpanMs) {
  final chars = run.fold<int>(0, (a, w) => a + (w['text'] as String).length);
  final span = (run.last['tMs'] as int) - (run.first['tMs'] as int);
  if (run.length < 2 || (chars <= maxChars && span <= maxSpanMs)) {
    return [run];
  }

  var bestAt = -1;
  var bestScore = -1 << 30;
  var before = (run.first['text'] as String).length;
  for (var i = 1; i < run.length; i++) {
    final prev = run[i - 1]['text'] as String;
    final next = run[i]['text'] as String;
    final gap = (run[i]['tMs'] as int) - (run[i - 1]['tMs'] as int);
    final after = chars - before;

    var score = gap; // nghỉ càng dài, cắt càng hợp tai
    if (_endTail.hasMatch(prev)) score += 1500; // hết một vế câu
    if (_joinTail.hasMatch(prev)) score += 600; // nối vế, nghỉ nhẹ
    if (_startTail.hasMatch(next)) score -= 3000; // ĐỪNG tách đuôi khỏi thân
    // Ưu tiên chia cân đối để không ra dòng 2 chữ.
    score -= ((before - after).abs() * 8);
    // Tránh cắt sát đầu/cuối cụm.
    if (before < 4 || after < 4) score -= 2000;

    if (score > bestScore) {
      bestScore = score;
      bestAt = i;
    }
    before += next.length;
  }

  if (bestAt <= 0) return [run];
  return [
    ..._splitRunNaturally(run.sublist(0, bestAt), maxChars, maxSpanMs),
    ..._splitRunNaturally(run.sublist(bestAt), maxChars, maxSpanMs),
  ];
}

/// Dấu ĐÓNG ngoặc: đứng ngay sau `！`/`？`/`。` thì câu CHƯA hết — dấu kết câu
/// đó nằm BÊN TRONG lời thoại. Cắt ở đó sinh mảnh rác `」…` thừa hưởng mốc thời
/// gian cũ → phụ đề trước vẫn sáng đè khi câu sau đã bắt đầu (QA pilot
/// 23/08/2026: 16/913 câu chồng lấn, tất cả lệch đúng 1200ms).
const _closingAfterPunct = '」』）】〉》］｝”’"\')]}';

/// Tách một chuỗi caption thành các mảnh KẾT THÚC bằng dấu câu tiếng Nhật.
/// "です。それで" → ["です。", "それで"]. Không có dấu câu ở giữa → trả nguyên.
/// KHÔNG cắt khi ngay sau dấu câu là dấu đóng ngoặc: `「それだ！」と思って…` là
/// MỘT câu, không phải hai.
List<String> _splitAfterPunct(String t) {
  final out = <String>[];
  final buf = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    final ch = t[i];
    buf.write(ch);
    if ('。．！？!?'.contains(ch) &&
        i < t.length - 1 &&
        // `!?` / `!!` / `？？` là MỘT đơn vị — cắt vào giữa là cắt nát dấu câu.
        !'。．！？!?'.contains(t[i + 1]) &&
        !_closingAfterPunct.contains(t[i + 1])) {
      out.add(buf.toString());
      buf.clear();
    }
  }
  if (buf.isNotEmpty) out.add(buf.toString());
  return out.isEmpty ? [t] : out;
}

///
/// Trả list: `{startMs, endMs, text, words: [{tMs, text}]}`.
List<Map<String, dynamic>> parseJson3Captions(Map<String, dynamic> data) {
  final events = (data['events'] as List?) ?? const [];
  // 1) Gom TỪNG TỪ kèm mốc tuyệt đối.
  final words = <Map<String, dynamic>>[]; // {tMs, text}
  // Mốc bắt đầu của event CÓ CHỮ kế tiếp — trần cứng khi rải mốc cho các mảnh
  // tách ra, để không mảnh nào nhảy qua event sau (sort sẽ đảo chữ).
  int? nextTextEventStart(int from) {
    for (var j = from + 1; j < events.length; j++) {
      final ej = events[j];
      if (ej is! Map) continue;
      final sj = (ej['segs'] as List?) ?? const [];
      final hasText = sj.any((x) =>
          x is Map &&
          (((x['utf8'] as String?) ?? '').replaceAll('\n', '').trim())
              .isNotEmpty);
      if (hasText) return (ej['tStartMs'] as num?)?.round() ?? 0;
    }
    return null;
  }

  for (var ei = 0; ei < events.length; ei++) {
    final e = events[ei];
    if (e is! Map) continue;
    final segs = (e['segs'] as List?) ?? const [];
    if (segs.isEmpty) continue;
    final base = (e['tStartMs'] as num?)?.round() ?? 0;
    final eventDur = (e['dDurationMs'] as num?)?.round() ?? 0;
    final nextStart = nextTextEventStart(ei);

    /// Độ dài của seg thứ [k] (bắt đầu ở [off]). Caption thật hay ĐỂ
    /// `dDurationMs` ở EVENT chứ không ở seg — bỏ qua là mọi mảnh tách ra nhận
    /// chung một mốc, câu sau bắt đầu đúng lúc câu trước, sinh chồng lấn 1200ms.
    int segDuration(int k, int off) {
      final own = (segs[k] as Map)['dDurationMs'];
      final ownMs = (own as num?)?.round() ?? 0;
      if (ownMs > 0) return ownMs;
      for (var j = k + 1; j < segs.length; j++) {
        final sj = segs[j];
        if (sj is! Map) continue;
        final nextOff = (sj['tOffsetMs'] as num?)?.round() ?? 0;
        if (nextOff > off) return nextOff - off;
      }
      return eventDur > off ? eventDur - off : 0;
    }

    for (var si = 0; si < segs.length; si++) {
      final s = segs[si];
      if (s is! Map) continue;
      final raw = (s['utf8'] as String?) ?? '';
      // Bỏ marker xuống dòng / khoảng trắng thuần (event aAppend).
      final t = raw.replaceAll('\n', '').trim();
      if (t.isEmpty) continue;
      final off = (s['tOffsetMs'] as num?)?.round() ?? 0;
      // 'seq' = thứ tự xuất hiện — khóa phụ khi sort để KHÔNG đảo chữ lúc
      // 2 từ trùng mốc thời gian (List.sort của Dart không ổn định với list
      // >32 phần tử; trùng mốc là có thật vì các event json3 chồng lấn nhau).
      // TÁCH TỪ CHỨA DẤU KẾT CÂU Ở GIỮA. Caption hay gộp kiểu "です。それで"
      // — nếu để nguyên thì bước gom câu (chỉ ngắt khi dấu câu ở CUỐI từ)
      // sẽ dính 2 câu vào một dòng, đọc rất mệt. Chia mốc thời gian theo tỉ
      // lệ ký tự để mảnh sau vẫn khớp giọng đọc.
      final parts = _splitAfterPunct(t);
      if (parts.length == 1) {
        words.add({
          'tMs': base + off,
          'text': t,
          'seq': words.length,
          'dDurationMs': s['dDurationMs']
        });
      } else {
        // Tách nhưng không dùng fake delay 400ms nữa, chia tỉ lệ theo length
        // hoặc giữ nguyên. Vòng MeCab/Python đã chuẩn bị sẵn word-level rồi.
        var acc = 0;
        final totalLen = t.length;
        var totalDur = segDuration(si, off);
        // KẸP TRẦN: mốc mảnh cuối phải còn nằm TRƯỚC event kế tiếp, nếu không
        // bước sort sẽ trộn chữ của 2 event vào nhau.
        if (nextStart != null) {
          final room = nextStart - (base + off) - 1;
          if (room < totalDur) totalDur = room;
        }
        if (totalDur < 0) totalDur = 0;
        for (final part in parts) {
          final shiftDur =
              totalDur > 0 ? (totalDur * acc / totalLen).round() : 0;
          words.add({
            'tMs': base + off + shiftDur,
            'text': part,
            'seq': words.length,
            'dDurationMs':
                totalDur > 0 ? (totalDur * part.length / totalLen).round() : 0,
          });
          acc += part.length;
        }
      }
    }
  }
  if (words.isEmpty) return const [];
  words.sort((a, b) {
    final c = (a['tMs'] as int).compareTo(b['tMs'] as int);
    return c != 0 ? c : (a['seq'] as int).compareTo(b['seq'] as int);
  });

  // 2) Gộp từ thành CÂU/DÒNG phụ đề — NGẮT THEO NHỊP NGHỈ CỦA GIỌNG ĐỌC.
  //
  //    Nguyên tắc: dòng phụ đề phải trùng với chỗ người nói NGHỈ, không được
  //    cắt cứng theo số chữ. Cắt giữa chừng (vd tách đuôi「ます」khỏi động từ)
  //    làm người học đọc theo bị hụt và chữ nhảy sai nhịp.
  //    Ngưỡng đo từ dữ liệu thật (1531 từ): 2 từ liền mạch cách nhau p50=360ms,
  //    p80=600ms → nghỉ ≥800ms là ngắt ý thật.
  const gapMs = 800; // nghỉ ≥0,8s = ngắt ý → sang dòng mới
  // Trần MỀM: vượt thì đi tìm chỗ ngắt tự nhiên nhất bên trong, KHÔNG chặt ngay.
  const softMaxChars = 26;
  const softMaxSpanMs = 6500;

  final sentences = <Map<String, dynamic>>[];

  // Gom thô: chỉ ngắt ở chỗ NGHỈ THẬT hoặc sau dấu kết câu.
  final runs = <List<Map<String, dynamic>>>[];
  var cur = <Map<String, dynamic>>[];
  for (final w in words) {
    if (cur.isNotEmpty &&
        (w['tMs'] as int) - (cur.last['tMs'] as int) >= gapMs) {
      runs.add(cur);
      cur = [];
    }
    cur.add(w);
    if (RegExp(r'[。．！？!?]$').hasMatch(w['text'] as String)) {
      runs.add(cur);
      cur = [];
    }
  }
  if (cur.isNotEmpty) runs.add(cur);

  // Cụm quá dài (người nói liền một mạch) → chia tại điểm TỰ NHIÊN nhất.
  for (final run in runs) {
    for (final piece in _splitRunNaturally(run, softMaxChars, softMaxSpanMs)) {
      final text = piece.map((w) => w['text'] as String).join();
      if (text.trim().isEmpty) continue;
      sentences.add({
        'startMs': piece.first['tMs'],
        // endMs tạm = mốc từ cuối; sẽ chỉnh lại bằng mốc câu kế ở bước 3.
        'endMs': piece.last['tMs'],
        'text': text,
        'words': List<Map<String, dynamic>>.from(piece),
      });
    }
  }

  const maxChars = softMaxChars; // dùng lại cho bước gộp dòng vụn bên dưới
  const maxSpanMs = softMaxSpanMs;

  // 2b) GỘP DÒNG VỤN: auto-caption hay cắt lệch (vd "ましょう" đứng một mình).
  //     Dòng quá ngắn thì nhập vào dòng liền kề — NHƯNG chỉ khi hai dòng thực
  //     sự liền mạch: nghỉ giữa chúng < [mergeGapMs]. Nghỉ dài = ngắt ý thật,
  //     gộp vào sẽ làm phụ đề lệch tiếng nói.
  const minChars = 6; // dòng ngắn hơn 6 chữ mới coi là vụn (trần 22 chữ)
  const mergeGapMs = 1200;
  int gapBetween(Map<String, dynamic> a, Map<String, dynamic> b) {
    final aw = (a['words'] as List).cast<Map<String, dynamic>>();
    final bw = (b['words'] as List).cast<Map<String, dynamic>>();
    if (aw.isEmpty || bw.isEmpty) return 1 << 30;
    return (bw.first['tMs'] as int) - (aw.last['tMs'] as int);
  }

  for (var i = 0; i < sentences.length; i++) {
    final s = sentences[i];
    final text = s['text'] as String;
    if (text.length >= minChars) continue;
    final ws = (s['words'] as List).cast<Map<String, dynamic>>();
    // Ưu tiên gộp về SAU (câu vụn thường là đuôi/đầu của ý kế tiếp).
    Map<String, dynamic>? pick;
    var toNext = false;
    if (i + 1 < sentences.length) {
      final n = sentences[i + 1];
      final span = (n['endMs'] as int) - (s['startMs'] as int);
      if ((text.length + (n['text'] as String).length) <= maxChars &&
          span <= maxSpanMs &&
          gapBetween(s, n) < mergeGapMs) {
        pick = n;
        toNext = true;
      }
    }
    if (pick == null && i > 0) {
      final p = sentences[i - 1];
      final span = (s['endMs'] as int) - (p['startMs'] as int);
      if (((p['text'] as String).length + text.length) <= maxChars &&
          span <= maxSpanMs &&
          gapBetween(p, s) < mergeGapMs) {
        pick = p;
      }
    }
    if (pick == null) continue;
    final pw = (pick['words'] as List).cast<Map<String, dynamic>>();
    if (toNext) {
      pick['text'] = text + (pick['text'] as String);
      pick['startMs'] = s['startMs'];
      pick['words'] = [...ws, ...pw];
    } else {
      pick['text'] = (pick['text'] as String) + text;
      pick['endMs'] = s['endMs'];
      pick['words'] = [...pw, ...ws];
    }
    sentences.removeAt(i);
    i--; // xét lại vị trí hiện tại sau khi bỏ phần tử
  }

  // 3) endMs = mốc bắt đầu câu kế (phụ đề hiện tới khi câu sau bắt đầu).
  for (var i = 0; i < sentences.length; i++) {
    final s = sentences[i];
    final nextStart =
        i + 1 < sentences.length ? sentences[i + 1]['startMs'] as int : null;
    final lastWordMs = s['endMs'] as int;
    s['endMs'] = nextStart ?? (lastWordMs + 2500);
    // Phòng dữ liệu lỗi: đảm bảo end > start.
    if ((s['endMs'] as int) <= (s['startMs'] as int)) {
      s['endMs'] = (s['startMs'] as int) + 1200;
    }
  }
  return sentences;
}

/// Gán mốc thời gian cho từng TOKEN hiển thị (sau khi thêm furigana) dựa trên
/// mốc TỪNG TỪ của caption. Căn theo VỊ TRÍ KÝ TỰ trong câu trơn.
///
/// [tokens] là kết quả `_parseJp` (mỗi phần tử có `surface`), [plain] là câu
/// trơn tương ứng, [words] là `[{tMs, text}]` của câu. Ghi thêm `tMs` vào token.
/// Nếu dữ liệu không khớp (AI đổi chữ) → bỏ qua, app tự ước lượng theo tỉ lệ.
void alignTokenTimings(List<Map<String, dynamic>> tokens, String plain,
    List<Map<String, dynamic>> words) {
  if (words.isEmpty || tokens.isEmpty) return;
  final joined = words.map((w) => w['text'] as String).join();
  // Bỏ furigana tags [Term|Reading] để so sánh
  final joinedPlain = joined.replaceAllMapped(
      RegExp(r'\[([^\|\]]+)\|([^\]]+)\]'), (m) => m.group(1)!);
  // Chỉ căn khi câu trơn khớp chuỗi từ (bỏ khoảng trắng để chịu sai lệch nhỏ).
  String norm(String s) => s.replaceAll(RegExp(r'\s+'), '');
  if (norm(joinedPlain) != norm(plain)) return;
  // Bảng: vị trí ký tự bắt đầu của mỗi từ → mốc thời gian.
  final startChar = <int>[];
  final startMs = <int>[];
  var pos = 0;
  for (final w in words) {
    startChar.add(pos);
    startMs.add(w['tMs'] as int);
    final textPlain = (w['text'] as String).replaceAllMapped(
        RegExp(r'\[([^\|\]]+)\|([^\]]+)\]'), (m) => m.group(1)!);
    pos += norm(textPlain).length;
  }
  var tokenPos = 0;
  for (final t in tokens) {
    final surface = norm((t['surface'] as String?) ?? '');
    if (surface.isEmpty) continue;
    // Từ cuối cùng có vị trí bắt đầu <= vị trí token.
    var idx = 0;
    for (var i = 0; i < startChar.length; i++) {
      if (startChar[i] <= tokenPos) {
        idx = i;
      } else {
        break;
      }
    }
    t['tMs'] = startMs[idx];
    tokenPos += surface.length;
  }
}

/// Đang dịch nền cho video nào (tránh chạy trùng nhiều lượt cùng lúc).
final Set<String> _bgTranslating = <String>{};

/// Đang chạy tạo phụ đề HÀNG LOẠT (admin) — chỉ cho 1 lượt tại một thời điểm.
bool _bulkSubsRunning = false;
final List<int> _batchQueue = <int>[];

/// Bản dịch THẬT hay placeholder lỗi? `ai.translate` khi fail/mock trả
/// "[VI] <câu gốc>" (không rỗng) — tuyệt đối KHÔNG được cache thứ này, nếu
/// không câu đó hỏng vĩnh viễn (cache non-empty sẽ không bao giờ dịch lại).
bool _realTranslation(String s) {
  final t = s.trim();
  return t.isNotEmpty && !RegExp(r'^\[[A-Z]{2,3}\]\s').hasMatch(t);
}

/// DỊCH TRỌN VIDEO ở nền, ngay trên máy chủ — chạy tới khi HẾT video, không
/// phụ thuộc app còn mở hay không. Dịch theo lô (SQL chỉ lấy câu còn thiếu),
/// có backoff khi AI lỗi, phần đã dịch cache từng câu nên dừng giữa chừng
/// không mất gì.
/// FREE_FIRST (§9): bản dịch do worker MIỄN PHÍ làm ra.
///
/// Bật cờ này thì máy chủ thôi tự gọi AI trả tiền để dịch trọn video — việc đó
/// chuyển cho worker, kết quả về qua `POST /worker/video-jobs/<id>/translations`.
/// Cố ý KHÔNG có nhánh "worker hỏng thì quay lại gọi Claude": tự động rơi về
/// đường trả tiền nghĩa là tiền trôi mà không ai bấm nút nào cả.
///
/// Đặt ở mức TỆP chứ không lồng trong `buildRouter` vì cả route học viên lẫn
/// route nạp phụ đề đều phải qua nó.
bool _dichMienPhiTruoc() =>
    (Platform.environment['TRANSLATION_FREE_WORKER_ENABLED'] ?? '').trim() == '1';

/// Có phát ô ĐÃ TRƯỢT bộ kiểm ra để dịch lại hay không.
///
/// Cờ RIÊNG, mặc định TẮT, cố ý không đi kèm `TRANSLATION_FREE_WORKER_ENABLED`.
/// Bật nó là cho cửa `/source` phát ra những ô đang CÓ bản dịch — tức là đổi
/// hành vi của một đường ống đang chạy liên tục trên production, và nếu nhà
/// cung cấp miễn phí dịch sai mãi thì đó là hạn mức đốt vào chỗ không về đích.
/// Quyết định như thế phải có người gạt công tắc, không được đi ké cờ khác.
bool _dichLaiOTruot() =>
    (Platform.environment['TRANSLATION_QA_REQUEUE_ENABLED'] ?? '').trim() == '1';

Future<void> _translateWholeVideo(Db db, Ai ai, int vid, String lang) async {
  final key = '$vid|$lang';
  if (_bgTranslating.contains(key)) return; // đã có lượt đang chạy
  if (!ai.enabled) return;
  if (_bgTranslating.length >= 3) return; // trần đồng thời toàn máy chủ
  _bgTranslating.add(key);
  try {
    var failStreak = 0;
    // Vòng lặp có trần để không chạy vô hạn nếu AI liên tục lỗi.
    for (var round = 0; round < 200; round++) {
      final pending = db.pendingSentences(vid, lang, 25);
      if (pending.isEmpty) {
        // đã dịch hết video
        final args = <String, String>{};
        if (lang == 'vi') args['transViStatus'] = 'completed';
        if (lang == 'id') args['transIdStatus'] = 'completed';
        if (lang == 'my') args['transMyStatus'] = 'completed';
        if (lang == 'ne') args['transNeStatus'] = 'completed';
        db.updateVideoStatus(vid,
            transViStatus: args['transViStatus'],
            transIdStatus: args['transIdStatus'],
            transMyStatus: args['transMyStatus'],
            transNeStatus: args['transNeStatus']);
        return;
      }
      final texts = [for (final s in pending) s['text_jp'] as String];
      final out = await ai.translate(texts, lang);
      var wrote = 0;
      for (var i = 0; i < pending.length && i < out.length; i++) {
        if (!_realTranslation(out[i])) continue; // KHÔNG cache placeholder lỗi
        db.cacheTranslation(pending[i]['id'] as int, lang, out[i]);
        wrote++;
      }
      if (wrote == 0) {
        // AI đang lỗi → backoff lũy tiến, quá 3 lần thì dừng (lượt gọi
        // /translate sau sẽ kích lại job, không mất gì).
        failStreak++;
        if (failStreak >= 3) {
          final args = <String, String>{};
          if (lang == 'vi') args['transViStatus'] = 'failed';
          if (lang == 'id') args['transIdStatus'] = 'failed';
          if (lang == 'my') args['transMyStatus'] = 'failed';
          if (lang == 'ne') args['transNeStatus'] = 'failed';
          db.updateVideoStatus(vid,
              transViStatus: args['transViStatus'],
              transIdStatus: args['transIdStatus'],
              transMyStatus: args['transMyStatus'],
              transNeStatus: args['transNeStatus']);
          return;
        }
        await Future.delayed(Duration(seconds: 5 * failStreak));
      } else {
        failStreak = 0;
        // Nhường event loop giữa các lô (sqlite đồng bộ, server 1 isolate).
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
  } catch (e) {
    stderr.writeln('[BG-TRANSLATE] video $vid ($lang): $e');
    final args = <String, String>{};
    if (lang == 'vi') args['transViStatus'] = 'failed';
    if (lang == 'id') args['transIdStatus'] = 'failed';
    if (lang == 'my') args['transMyStatus'] = 'failed';
    if (lang == 'ne') args['transNeStatus'] = 'failed';
    db.updateVideoStatus(vid,
        transViStatus: args['transViStatus'],
        transIdStatus: args['transIdStatus'],
        transMyStatus: args['transMyStatus'],
        transNeStatus: args['transNeStatus']);
  } finally {
    _bgTranslating.remove(key);
  }
}

/// Ký tự ngăn cách `meaning` và `reading` trong một ô cache tra từ.
const String _dictSep = '\u0001';

/// Có PHẢI CHẶN lượt đăng nhập social này vì đụng email admin không.
///
/// Cho phép đúng MỘT khe cho chính chủ: (1) nhà cung cấp khẳng định email đã
/// xác minh — Apple/Google đều bắt nhập mã gửi về hộp thư khi gắn email vào
/// tài khoản, nên "đã xác minh" = người đó sở hữu hộp thư admin; và (2) tài
/// khoản admin đã tồn tại sẵn trong DB — đường social chỉ GẮN THÊM cách đăng
/// nhập, không bao giờ TẠO MỚI tài khoản mang email admin (tạo mới chỉ qua
/// /auth/register có XSGO_ADMIN_BOOTSTRAP). Email khác admin: không chặn.
/// Vì sao một lượt gọi bị coi là chưa đăng nhập.
///
/// Ba tình huống này rất khác nhau với người dùng, mà bản cũ gộp hết thành
/// một câu "phiên đã hết hạn": chưa đăng nhập bao giờ, token hỏng/hết hạn, và
/// "vừa có người đăng nhập ở thiết bị khác". Câu thứ ba mà nói thành "hết
/// hạn" thì người dùng tưởng app hỏng — và nếu thật sự có người khác vào được
/// tài khoản, họ mất luôn dấu hiệu duy nhất.
enum LyDoPhien {
  chuaDangNhap('LOGIN_REQUIRED'),
  tokenHong('SESSION_INVALID'),
  thietBiKhac('DEVICE_REPLACED');

  const LyDoPhien(this.ma);

  /// Mã gửi cho app. ỔN ĐỊNH: app map mã sang câu đã dịch, đổi mã là làm bản
  /// app cũ hiện chữ lạ.
  final String ma;
}

/// Phân loại lý do. [phien] = null nghĩa là không đọc nổi token.
///
/// Tách khỏi `authUserId` có chủ ý: hàm kia trả `int?` và được gọi ở khắp
/// nơi, đổi chữ ký của nó để mang thêm lý do là sửa hàng trăm chỗ cho một
/// việc chỉ cần biết ở đúng lúc trả 401.
LyDoPhien? lyDoPhienHong(
    String? header, ({int verToken, int verHienTai})? phien) {
  if (header == null || !header.startsWith('Bearer ')) {
    return LyDoPhien.chuaDangNhap;
  }
  if (phien == null) return LyDoPhien.tokenHong;
  if (phien.verToken < phien.verHienTai) return LyDoPhien.thietBiKhac;
  return null;
}

/// Mã lý do cho MỘT yêu cầu cụ thể — dùng ở middleware gắn vào phản hồi 401.
///
/// Ở cấp cao (không phải phương thức của router) để `bin/server.dart` gọi được
/// mà không phải dựng router.
String maLyDoPhien(Db db, Request req) {
  final h = req.headers['authorization'];
  if (h == null || !h.startsWith('Bearer ')) return LyDoPhien.chuaDangNhap.ma;
  final claims = verifyJwt(h.substring(7));
  final uid = claims?['sub'] as int?;
  if (uid == null || db.userById(uid) == null) return LyDoPhien.tokenHong.ma;
  return (lyDoPhienHong(h, (
            verToken: (claims!['ver'] as int?) ?? 0,
            verHienTai: db.tokenVersion(uid),
          )) ??
          LyDoPhien.tokenHong)
      .ma;
}

/// Khoá cấu hình mà app được đọc qua `GET /config`.
///
/// Quảng cáo nằm ở đây có chủ ý: một thiết lập chỉ sửa được bằng bản app mới
/// nghĩa là mỗi lần điều chỉnh phải chờ Apple duyệt — và cái van đóng khẩn
/// cấp thì càng không được phụ thuộc vào hàng đợi duyệt của người khác.
const khoaCauHinhCongKhai = <String>{
  'ads_enabled',
  'ads_start',
  'ads_mid',
  'ads_near_end',
  'ads_mid_every_min',
  'ads_duration_sec',
  'ads_max_per_video',
  'ads_max_per_day',
  'ads_kill',
};

/// Khoá cấu hình XEM THỬ Tokutei — app đọc qua `GET /config`.
const khoaXemThuCongKhai = <String>{
  'tokutei_preview_enabled',
  'tokutei_preview_lesson',
  'tokutei_preview_questions',
};

/// Cấu hình xem thử Tokutei. Mặc định TẮT — fail-closed.
///
/// Mở nhầm nội dung đã bán vì một giá trị đoán thì không lấy lại được; đóng
/// nhầm thì chỉ là một lượt hỏi máy chủ nữa.
Map<String, dynamic> cauHinhXemThu(Db db) {
  final c = db.allConfig();
  int so(String k, int mac) {
    final v = int.tryParse((c[k] ?? '').trim());
    if (v == null) return mac;
    return v < 0 ? 0 : v;
  }

  return {
    'bat': (c['tokutei_preview_enabled'] ?? '0') == '1',
    'baiXemThu': so('tokutei_preview_lesson', 0),
    'soCauLuyenTap': so('tokutei_preview_questions', 3),
  };
}

/// Cấu hình quảng cáo cho app, dựng từ bảng config.
///
/// Mặc định TẮT khi máy chủ chưa nói gì — fail-closed. Im lặng còn hơn tự bật
/// quảng cáo bằng một giá trị đoán.
///
/// `ads_kill` là VAN ĐÓNG KHẨN: bật lên là tắt hết, đè mọi thiết lập khác.
/// Nó tồn tại riêng thay vì bảo sếp sửa `ads_enabled` vì lúc có sự cố người ta
/// cần một công tắc không phải nghĩ.
Map<String, dynamic> cauHinhQuangCao(Db db) {
  final c = db.allConfig();
  bool co(String k) => (c[k] ?? '0') == '1';
  int so(String k, int mac) {
    final v = int.tryParse((c[k] ?? '').trim());
    if (v == null) return mac;
    return v < 0 ? 0 : v; // số âm kẹp về 0, không thành chiếu vô hạn
  }

  final bat = co('ads_enabled') && !co('ads_kill');
  return {
    'bat': bat,
    'moDau': bat && co('ads_start'),
    'giua': bat && co('ads_mid'),
    'ganCuoi': bat && co('ads_near_end'),
    'phutMoiLanGiua': so('ads_mid_every_min', 10),
    'giayMoiQuangCao': so('ads_duration_sec', 30),
    'toiDaMoiVideo': so('ads_max_per_video', 0),
    'toiDaMoiNgay': so('ads_max_per_day', 0),
  };
}

bool blockAdminSocial({
  required String? email,
  required bool emailVerified,
  required String adminEmail,
  required bool adminAccountExists,
}) {
  if (email == null || email != adminEmail) return false;
  return !emailVerified || !adminAccountExists;
}

/// Ba khu mà một danh sách phát có thể hiện ra trong app.
///
/// 'home'    → mục "Danh sách phát" trên Trang chủ
/// 'explore' → khu Khám phá
/// 'anime'   → khu Anime. Thêm 20/9 theo yêu cầu của sếp: một bộ anime trước
///             đây là 24 video rời gắn cờ `is_anime`, giờ gom được thành MỘT
///             danh sách gọn như hai khu kia.
const kKhuDanhSach = ['home', 'explore', 'anime'];

/// Ba mục app đang BÁN cho học viên — mỗi mục một công tắc riêng.
///
/// Sếp 21/9: "admin có thể mở hoặc khoá các mục bán". Trước đây chỉ có
/// `selling_enabled_*` bật/tắt TOÀN BỘ; muốn tạm ngừng bán BJT mà vẫn bán
/// Tokutei thì không có đường nào.
///
/// Công tắc này nằm DƯỚI `selling_enabled_*`: cổng tổng tắt thì không mục
/// nào bán được, bật rồi mới xét từng mục.
const kMucBan = ['ban_bjt', 'ban_tokutei', 'ban_premium'];

/// Mục [khoa] còn đang bán không.
///
/// MẶC ĐỊNH MỞ — chỉ khoá khi admin chủ động đặt '0'. Nếu mặc định là đóng
/// thì lần deploy đầu tiên sau thay đổi này sẽ tắt sạch doanh thu của mọi mục
/// cho tới khi có người nhớ ra phải đi bật.
bool mucDangBan(Map<String, String> cauHinh, String khoa) =>
    cauHinh[khoa] != '0';



Router buildRouter(Db db, Ai ai, Asr asr,
    {AppleVerifier? appleVerifier,
    ManagementRuntime? managementRuntime,
    OperationalTelemetry? operationalTelemetry,
    /// Thay cờ dịch-lại-ô-trượt trong TEST.
    ///
    /// Cờ thật đọc từ biến môi trường, mà test không đặt được biến môi trường
    /// của tiến trình đang chạy — nên bộ test toàn phần sẽ trượt trong khi
    /// chạy riêng tệp đó lại đạt. Test phụ thuộc môi trường là test không tin
    /// được. Production KHÔNG truyền tham số này.
    bool Function()? qaRequeueOverride,

    /// Thay phép dò oEmbed YouTube trong TEST.
    ///
    /// Route đăng video hỏi YouTube xem video có cho nhúng không. Hỏi thật
    /// thì test phụ thuộc mạng VÀ phụ thuộc một video cụ thể còn sống trên
    /// YouTube — hai thứ đều ngoài tầm với của bộ test. Production KHÔNG
    /// truyền tham số này.
    Future<YtInfo> Function(String)? ytInfoOverride}) {
  final ytInfo = ytInfoOverride ?? _youtubeInfo;
  final operations = operationalTelemetry ??
      OperationalTelemetry(
        workerId: 'backend-subtitle-worker',
        workerType: 'IN_PROCESS',
      );
  final appleBilling =
      AppleBillingService(db, appleVerifier ?? UnconfiguredAppleVerifier());
  final r = Router();
  r.mount(
      '/management/xsgo/v1/',
      buildManagementRouter(
              db,
              managementRuntime ??
                  ManagementRuntime.fromEnvironment(Platform.environment),
              telemetry: operations)
          .call);

  Response ok(Object body) => Response.ok(jsonEncode(body),
      headers: {'content-type': 'application/json; charset=utf-8'});

  /// [retryAfterSec] gửi header `Retry-After` — BẮT BUỘC với mọi 429 để client
  /// biết chờ bao lâu thay vì tự đoán hoặc gọi dồn lại ngay.
  /// Nhật ký các việc NHẠY CẢM về bảo mật.
  ///
  /// Cùng khuôn `AUDIT` với nhật ký hàng đợi video (§54g) để đọc chung một chỗ.
  /// **Không bao giờ** ghi secret, mã OTP, hay mã khôi phục — chỉ ghi việc gì
  /// xảy ra với ai, lúc nào. Một dòng "sai mã MFA" có kèm mã bị gõ sai là đã
  /// tự tay đưa nửa bí mật vào log.
  void _auditBaoMat(String hanhDong, {int? userId, String? chiTiet}) {
    stdout.writeln('AUDIT ${jsonEncode({
          'hanh_dong': hanhDong,
          'userId': userId,
          if (chiTiet != null) 'chi_tiet': chiTiet,
          'luc': DateTime.now().toUtc().toIso8601String(),
        })}');
  }

  Response bad(String msg,
          {int code = 400,
          int? retryAfterSec,
          Map<String, dynamic>? extra}) =>
      Response(code, body: jsonEncode({'error': msg, ...?extra}), headers: {
        'content-type': 'application/json; charset=utf-8',
        if (retryAfterSec != null) 'retry-after': '$retryAfterSec',
      });

  /// Trần mặc định 1 MB cho MỌI cửa công khai. Cửa nào cần lớn hơn phải nói
  /// rõ, và chỉ khi đã có xác thực — nới toàn cục là mở đường nhồi payload.
  ///
  /// Caption json3 của video dài vượt 1 MB (đo được: video 328 bị chặn ở đây,
  /// làm đứt chuỗi zero-touch). Cửa đó có token worker/admin nên rủi ro bị
  /// chặn bởi chính token.
  Future<Map<String, dynamic>> readJson(Request req, {int? tranByte}) async {
    final tran = tranByte ?? (1 << 20);
    // Chặn body quá lớn TRƯỚC khi đọc vào RAM (chống nhồi payload khổng lồ).
    final cl = int.tryParse(req.headers['content-length'] ?? '');
    if (cl != null && cl > tran) throw const FormatException('Body quá lớn');
    final s = await req.readAsString();
    if (s.isEmpty) return {};
    if (s.length > tran) throw const FormatException('Body quá lớn');
    final decoded = jsonDecode(s);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('JSON phải là object');
    }
    return decoded;
  }

  // Email được tự cấp quyền admin (đặt qua env, mặc định admin@xsgo.app).
  final adminEmail =
      (Platform.environment['XSGO_ADMIN_EMAIL'] ?? 'admin@xsgo.app')
          .trim()
          .toLowerCase();

  Map<String, dynamic> publicUser(Map<String, dynamic> u) => {
        'id': u['id'],
        'email': u['email'],
        'displayName': u['display_name'],
        
        'nativeLang': u['native_lang'],
        'level': u['level'],
        'role': u['role'] ?? 'user',
        'entitlements': db.userEntitlements(u['id'] as int),
      };

  /// Tự nâng quyền admin nếu email khớp cấu hình. Trả về user (đã cập nhật).
  Map<String, dynamic> ensureRole(Map<String, dynamic> u) {
    if ((u['email'] as String).toLowerCase() == adminEmail &&
        u['role'] != 'admin') {
      db.setRole(u['id'] as int, 'admin');
      return db.userById(u['id'] as int)!;
    }
    return u;
  }

  Map<String, dynamic> publicProgress(Map<String, dynamic> p) => {
        'goalWords': p['goal_words'],
        'todayWords': p['today_words'],
        'totalWords': p['total_words'],
        'streak': p['streak'],
        'lastStudyDay': p['last_study_day'],
      };

  /// Id người dùng từ token, HOẶC null nếu phiên đã bị thu hồi.
  ///
  /// Chữ ký đúng và chưa hết hạn vẫn chưa đủ: token còn phải thuộc về phiên
  /// đang hoạt động. Không có bước này thì một token lọt ra ngoài sống trọn
  /// 30 ngày và không có cách nào cắt, ngoài việc đổi khoá ký — mà đổi khoá là
  /// đăng xuất tất cả mọi người.
  int? authUserId(Request req) {
    final h = req.headers['authorization'];
    if (h == null || !h.startsWith('Bearer ')) return null;
    final claims = verifyJwt(h.substring(7));
    final uid = claims?['sub'] as int?;
    if (uid == null) return null;
    // Token còn hạn nhưng tài khoản đã bị khoá/xoá → coi như chưa đăng nhập
    // (admin khoá là chặn NGAY, không đợi token hết hạn 30 ngày).
    final u = db.userById(uid);
    if (u == null || (u['disabled'] as int? ?? 0) == 1) return null;
    // Phiên còn hiệu lực không? Token CŨ (không có claim `ver`) hiểu là 0, nên
    // người dùng đang ở version 0 vẫn dùng tiếp — bản deploy không đá ai ra.
    if (!db.sessionValid(uid, claims!)) return null;
    return uid;
  }

  /// Trả về Response 429 nếu IP vượt giới hạn gọi AI, ngược lại null.
  /// Gồm 2 tầng: theo PHÚT (chống dồn dập) + theo NGÀY (trần cứng chống đốt
  /// tiền Claude API — kể cả khi premium_enabled tắt; khách chặt hơn user).
  Response? aiGuard(Request req) {
    if (_aiRateLimited(_clientIp(req))) {
      return bad('Quá nhiều yêu cầu, thử lại sau', code: 429);
    }
    final uid = authUserId(req);
    final who = uid != null ? 'u$uid' : 'ip:${_clientIp(req)}';
    final maxPerDay = uid != null ? 400 : 60;
    if (_limited('aiday:$who', maxPerDay, 24 * 3600 * 1000)) {
      return bad('Đã hết lượt dùng AI hôm nay, mai quay lại nhé', code: 429);
    }
    return null;
  }

  /// Trả về user admin nếu token hợp lệ & là admin, ngược lại null.
  Map<String, dynamic>? adminUser(Request req) {
    final uid = authUserId(req);
    if (uid == null) return null;
    final u = db.userById(uid);
    if (u == null || u['role'] != 'admin') return null;
    return u;
  }

  // -------- Premium / hạn mức AI (hạn mức + cờ đều CHỈNH TỪ SERVER) --------
  const premiumLifetime = 4102444800000; // 2100-01-01 = "vĩnh viễn"
  int cfgInt(String key, int dflt) {
    final v = db.allConfig()[key];
    return v == null ? dflt : (int.tryParse(v) ?? dflt);
  }

  bool premiumEnabled() => (db.allConfig()['premium_enabled'] ?? '0') == '1';

  /// Nguồn CHÂN LÝ DUY NHẤT về gói của 1 user: cờ bật, premium hay không, hạn
  /// mức AI còn lại (free đo theo THÁNG, premium theo NGÀY).
  Map<String, dynamic> planFor(int uid) {
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final u = db.userById(uid);
    final until = (u?['premium_until'] as int?) ?? 0;
    final isPremium = until > nowMs;
    final plan = !isPremium
        ? 'free'
        : (until >= premiumLifetime ? 'lifetime' : 'premium');
    String two(int n) => n.toString().padLeft(2, '0');
    final periodKey = isPremium
        ? 'D:${now.year}-${two(now.month)}-${two(now.day)}'
        : 'M:${now.year}-${two(now.month)}';
    final limitSec = isPremium
        ? cfgInt('premium_ai_day_sec', 3600)
        : cfgInt('free_ai_month_sec', 3600);
    final usedSec = db.aiUsedSec(uid, periodKey);
    final remaining = (limitSec - usedSec).clamp(0, limitSec);
    return {
      'premiumEnabled': premiumEnabled(),
      'isPremium': isPremium,
      'premiumUntil': until,
      'plan': plan,
      'trialUsed': ((u?['trial_used'] as int?) ?? 0) == 1,
      'limitSec': limitSec,
      'usedSec': usedSec,
      'remainingSec': remaining,
      'period': periodKey,
      'costTranslateSec': cfgInt('ai_cost_translate_sec', 20),
    };
  }

  // ============================================================
  //  GOOGLE PLAY BILLING — helpers (routes ở dưới, sau /me/*)
  // ============================================================
  final gplay = GooglePlayVerifier(Platform.environment);
  final catalog = BillingCatalog(Platform.environment);
  // Công tắc BÁN HÀNG phía server (đồng bộ với kSellingEnabled trong app):
  // bật = enforce quota xem/nhập video. Đặt: POST /admin/config {selling_enabled:'1'}
  bool sellingEnabled() => (db.allConfig()['selling_enabled'] ?? '0') == '1';
  String pad2(int n) => n.toString().padLeft(2, '0');
  String videoPeriodKey() {
    final n = DateTime.now();
    return 'V:${n.year}-${pad2(n.month)}';
  }

  String dayKey() {
    final n = DateTime.now();
    return '${n.year}-${pad2(n.month)}-${pad2(n.day)}';
  }

  /// Xác minh 1 giao dịch với Google rồi ghi kết quả vào DB (purchases +
  /// entitlements). Trả về state cuối cùng ('active'/'pending'/...).
  Future<String> applyVerified(int uid, String productId, String token) async {
    final isSub = catalog.isSubscription(productId);
    final entKey = catalog.entitlementOf(productId)!;
    final v = isSub
        ? await gplay.verifySubscription(token)
        : await gplay.verifyProduct(productId, token);
    db.upsertPurchase(
      token: token,
      userId: uid,
      productId: productId,
      kind: isSub ? 'subs' : 'inapp',
      state: v.state,
      orderId: v.orderId,
      expiryMs: v.expiryMs,
    );
    if (v.state == 'active') {
      // Mua đứt: trọn đời (expires 0). Subscription: hết hạn theo Google —
      // gia hạn thành công thì lần verify sau đẩy mốc mới.
      db.grantEntitlement(uid, entKey,
          expiresAt: isSub ? v.expiryMs : 0, source: 'google_play');
      if (v.needsAck) {
        // Lưới an toàn: Google TỰ HOÀN TIỀN sau 3 ngày nếu không acknowledge.
        try {
          if (isSub) {
            await gplay.acknowledgeSubscription(productId, token);
          } else {
            await gplay.acknowledgeProduct(productId, token);
          }
        } catch (e) {
          stderr.writeln('[billing] ack lỗi (client sẽ tự ack): $e');
        }
      }
    } else if (isSub) {
      // Sub hết hạn/hold → hạ mốc hết hạn (quyền tự rơi khỏi userEntitlements).
      db.grantEntitlement(uid, entKey,
          expiresAt: v.expiryMs > 0 ? v.expiryMs : 1, source: 'google_play');
    }
    return v.state;
  }

  /// Guard hạn mức route AI: cờ TẮT hoặc khách → không chặn (ra mắt free chạy
  /// như cũ). Cờ BẬT & hết hạn mức → 429 (code ai_limit); còn thì ghi usage.
  Response? aiLimitGuard(int? uid, int costSec) {
    if (uid == null || !premiumEnabled()) return null;
    final p = planFor(uid);
    if ((p['remainingSec'] as int) < costSec) {
      return Response(429,
          body: jsonEncode({
            'error':
                'Đã hết hạn mức AI hôm nay. Nâng cấp Premium để dùng tiếp.',
            'code': 'ai_limit',
          }),
          headers: {'content-type': 'application/json'});
    }
    db.addAiUsage(uid, p['period'] as String, costSec);
    return null;
  }

  // -------- health --------
  r.get('/health', (Request req) => ok({'ok': true, 'ai': ai.enabled}));

  // -------- trang pháp lý CÔNG KHAI (URL cho hồ sơ App Store / Google Play) --------
  // Email hỗ trợ hiển thị công khai. Đổi KHÔNG cần sửa code:
  //   fly secrets set XSGO_SUPPORT_EMAIL=... -a xs-go-server
  final supportEmail =
      (Platform.environment['XSGO_SUPPORT_EMAIL'] ?? 'zone1hit@gmail.com')
          .trim();

  Response htmlPage(String title, String body) => Response.ok(
        '<!doctype html><html lang="vi"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>$title — XS GO</title>'
        '<style>body{font-family:-apple-system,Segoe UI,Roboto,sans-serif;'
        'max-width:720px;margin:40px auto;padding:0 20px;line-height:1.6;color:#1a2233}'
        'h1{color:#2563EB}h2{margin-top:28px;font-size:1.15rem}'
        'a{color:#2563EB}</style></head><body>$body'
        '<hr style="margin:32px 0;border:none;border-top:1px solid #ddd">'
        '<p style="color:#888;font-size:.85rem">XS GO — Học tiếng Nhật. '
        'Nhà phát triển: XS GO. Liên hệ: '
        '<a href="mailto:$supportEmail">$supportEmail</a></p></body></html>',
        headers: {'content-type': 'text/html; charset=utf-8'},
      );

  r.get('/support', (Request req) => htmlPage('Hỗ trợ', '''
    <h1>Hỗ trợ XS GO</h1><p>Cập nhật: 08/12/2026</p>
    <p>Nếu bạn cần trợ giúp về tài khoản, nội dung học, đồng bộ tiến độ hoặc
    giao dịch trong ứng dụng, hãy gửi email tới
    <a href="mailto:$supportEmail">$supportEmail</a>.</p>
    <h2>Thông tin nên gửi kèm</h2>
    <ul>
      <li>Email tài khoản XS GO (nếu có)</li>
      <li>Thiết bị, phiên bản hệ điều hành và mô tả vấn đề</li>
      <li>Ảnh chụp màn hình không chứa mật khẩu hoặc thông tin nhạy cảm</li>
    </ul>
    <h2>Câu hỏi thường gặp</h2>
    <p><strong>Đổi thiết bị:</strong> đăng nhập cùng tài khoản để khôi phục dữ
    liệu đã đồng bộ. Nếu giao dịch hợp lệ chưa xuất hiện, dùng chức năng khôi
    phục mua hàng trong ứng dụng hoặc liên hệ hỗ trợ.</p>
    <p><strong>Xoá tài khoản:</strong> xem hướng dẫn tại
    <a href="/delete-account">Xoá tài khoản &amp; dữ liệu</a>.</p>
    <p><a href="/privacy">Chính sách bảo mật</a> ·
    <a href="/terms">Điều khoản sử dụng</a></p>'''));

  r.get('/privacy', (Request req) => htmlPage('Chính sách bảo mật', '''
    <h1>Chính sách bảo mật</h1><p>Cập nhật: 08/12/2026</p>
    <p><strong>Nhà phát triển:</strong> XS GO. <strong>Liên hệ:</strong>
    <a href="mailto:$supportEmail">$supportEmail</a></p>
    <h2>1. Thông tin thu thập</h2><p>Email (khi đăng ký), ngôn ngữ mẹ đẻ, trình độ,
    tiến độ học (streak, số từ, bài đã học), kho từ vựng bạn lưu,
    <strong>lịch sử xem video</strong> (để tiếp tục xem và đo hạn mức gói Free),
    <strong>video YouTube bạn tự thêm</strong>, <strong>nội dung bạn nhập khi luyện
    nói với AI</strong>, và <strong>lịch sử mua hàng</strong> (do Google Play / App Store xử lý).
    Đăng nhập bằng Google/Apple: nhận email và mã định danh do nhà cung cấp cấp.</p>
    <p>Chúng tôi <strong>KHÔNG</strong> thu thập vị trí chính xác, danh bạ hay ảnh.</p>
    <h2>Quảng cáo</h2><p>Gói Free có hiển thị quảng cáo do <strong>Google AdMob</strong>
    cung cấp; gói Premium/All Access không có quảng cáo. AdMob có thể dùng mã
    định danh quảng cáo của thiết bị (Advertising ID trên Android, IDFA trên iOS),
    địa chỉ IP và thông tin tương tác với quảng cáo để hiển thị, đo lường và
    chống gian lận quảng cáo. Trên iOS, ứng dụng chỉ dùng IDFA khi bạn cho phép
    ở hộp thoại "Cho phép theo dõi"; bạn có thể đổi trong Cài đặt → Quyền riêng tư.
    Trên Android, bạn có thể xoá hoặc đặt lại Advertising ID trong Cài đặt → Google
    → Quảng cáo. Xem <a href="https://policies.google.com/technologies/ads">cách
    Google sử dụng dữ liệu cho quảng cáo</a>.</p>
    <h2>2. Mục đích</h2><p>Đồng bộ tiến độ giữa các thiết bị, cá nhân hoá nội dung,
    dịch nội dung sang ngôn ngữ của bạn, áp dụng hạn mức gói, cải thiện khóa học.
    Chúng tôi KHÔNG bán dữ liệu học tập của bạn. Dữ liệu học tập (tiến độ, từ
    vựng, video đã xem) không được chia sẻ cho mạng quảng cáo.</p>
    <h2>3. Nội dung bạn tạo</h2><p>Video YouTube bạn tự thêm có thể hiển thị ở mục
    Khám phá cộng đồng cho học viên dùng cùng ngôn ngữ (hiển thị theo tiêu đề gốc
    YouTube); video vi phạm hoặc bị báo cáo sẽ bị ẩn/gỡ.
    Phản hồi bạn gửi được lưu để xử lý.</p>
    <h2>4. Chia sẻ với bên thứ ba</h2><p>Chúng tôi gửi phần <em>văn bản cần xử lý</em>
    tới các nhà cung cấp sau, không kèm danh tính của bạn:</p>
    <ul>
      <li><strong>Anthropic</strong> (dịch, giải thích, luyện nói bằng AI)</li>
      <li><strong>Groq</strong> (nhận dạng giọng nói để tạo phụ đề)</li>
      <li><strong>Google / YouTube</strong> (phát video nhúng, đăng nhập Google)</li>
      <li><strong>Apple</strong> (đăng nhập Apple, nếu bạn chọn; thanh toán App Store)</li>
      <li><strong>Google AdMob</strong> (quảng cáo ở gói Free, xem mục Quảng cáo)</li>
      <li><strong>Google Play / App Store</strong> (thanh toán trong ứng dụng —
          chúng tôi không nhận và không lưu thông tin thẻ của bạn)</li>
    </ul>
    <h2>5. Lưu trữ &amp; bảo mật</h2><p>Dữ liệu lưu trên máy chủ XS GO (Fly.io,
    khu vực Hoa Kỳ); mật khẩu được băm; toàn bộ kết nối dùng HTTPS.
    Áp dụng biện pháp bảo vệ hợp lý nhưng không hệ thống nào an toàn tuyệt đối.</p>
    <h2>6. Quyền của bạn — xoá dữ liệu</h2><p>Bạn có thể XOÁ tài khoản và toàn bộ dữ liệu
    ngay trong app (Hồ sơ → Xoá tài khoản), hoặc gửi yêu cầu theo hướng dẫn ở trang
    <a href="/delete-account">Xoá tài khoản &amp; dữ liệu</a>. Chúng tôi xử lý trong
    vòng 30 ngày.</p>
    <h2>7. Trẻ em</h2><p>Ứng dụng dành cho người từ 16 tuổi trở lên và không hướng tới trẻ em.</p>'''));

  // app-ads.txt — tệp AdMob crawler đọc để xác nhận ai được phép bán quảng
  // cáo cho app này (chuẩn IAB).
  //
  // CÔNG KHAI theo thiết kế: `pub-...` là định danh nhà xuất bản, không phải
  // bí mật. Giấu nó sau lớp đăng nhập thì crawler không đọc được và tệp mất
  // tác dụng — cả điểm của app-ads.txt là ai cũng đối chiếu được.
  //
  // Ba thứ crawler xét, sai một là nó bỏ qua cả tệp: 200 không chuyển hướng,
  // Content-Type text/plain, và nội dung đúng từng ký tự. Viết thẳng ở đây
  // thay vì đọc từ tệp/DB: một dòng hằng số thì không có gì để hỏng lúc chạy.
  r.get(
      '/app-ads.txt',
      (Request req) => Response.ok(
            'google.com, pub-5170851841867165, DIRECT, f08c47fec0942fa0\n',
            headers: const {'content-type': 'text/plain; charset=utf-8'},
          ));

  r.get('/terms', (Request req) => htmlPage('Điều khoản sử dụng', '''
    <h1>Điều khoản sử dụng</h1><p>Cập nhật: 11/08/2026</p>
    <h2>1. Chấp nhận</h2><p>Sử dụng XS GO nghĩa là bạn đồng ý các điều khoản này.</p>
    <h2>2. Tài khoản</h2><p>Bạn tự bảo mật tài khoản/mật khẩu và cung cấp thông tin chính xác.
    Bạn có thể xoá tài khoản bất cứ lúc nào — xem
    <a href="/delete-account">Xoá tài khoản &amp; dữ liệu</a>.</p>
    <h2>3. Bản quyền nội dung</h2><p>Nội dung khóa học thuộc XS GO, dùng cho học cá nhân,
    không sao chép/bán lại khi chưa được phép. Video thuộc bản quyền của chủ kênh YouTube.</p>
    <h2>4. Nội dung bạn thêm &amp; quy tắc cộng đồng</h2><p>Khi thêm video, bạn xác nhận có
    quyền xem/chia sẻ; video bạn thêm <strong>có thể hiển thị công khai</strong> ở mục Khám phá
    cho học viên khác. <strong>NGHIÊM CẤM</strong> thêm nội dung: khiêu dâm hoặc gợi dục;
    bạo lực, máu me, khủng bố; thù ghét, phân biệt đối xử, quấy rối, bắt nạt; ma tuý, vũ khí,
    cờ bạc; lừa đảo, spam; nội dung vi phạm bản quyền; nội dung gây hại cho trẻ em.
    Vi phạm sẽ bị gỡ nội dung và khoá tài khoản vĩnh viễn, không hoàn tiền.
    Mọi người dùng có thể báo cáo nội dung ngay trong ứng dụng (nút cờ 🚩 ở màn xem video);
    chúng tôi xem xét và xử lý trong vòng 24–48 giờ.</p>
    <h2>5. Gói trả phí &amp; thanh toán</h2>
    <p>Thanh toán thực hiện qua <strong>Google Play</strong>. Giá áp dụng là giá hiển thị tại
    thời điểm mua, đã bao gồm thuế theo quy định của Google Play.</p>
    <ul>
      <li><strong>Video Premium theo tháng</strong> — ¥1.500/tháng, <strong>tự động gia hạn</strong>
          mỗi tháng cho tới khi bạn huỷ.</li>
      <li><strong>Video Premium theo năm</strong> — ¥9.999/năm, <strong>tự động gia hạn</strong>
          mỗi năm cho tới khi bạn huỷ.</li>
      <li><strong>Khoá BJT</strong> — ¥7.999, mua một lần, dùng trọn đời.</li>
      <li><strong>Tokutei theo ngành</strong> — ¥9.999/ngành, mua một lần, dùng trọn đời.</li>
      <li><strong>All Access</strong> — ¥19.999, mua một lần, mở toàn bộ, dùng trọn đời.</li>
    </ul>
    <p><strong>Huỷ gia hạn:</strong> mở ứng dụng Google Play → ảnh đại diện →
    Thanh toán và gói đăng ký → Gói đăng ký → chọn XS GO → Huỷ. Việc huỷ có hiệu lực từ
    chu kỳ kế tiếp; bạn vẫn dùng được tới hết chu kỳ đã trả tiền.
    <strong>Hoàn tiền</strong> theo chính sách của Google Play; bạn cũng có thể liên hệ
    <a href="mailto:$supportEmail">$supportEmail</a> để được hỗ trợ.
    Gói Free được xem tối đa 3 giờ video mỗi tháng, tự làm mới vào đầu tháng.</p>
    <h2>6. Giới hạn trách nhiệm</h2><p>XS GO là công cụ hỗ trợ học, không cam kết kết quả thi
    cụ thể; dịch vụ có thể thay đổi hoặc gián đoạn.</p>'''));

  // Trang XOÁ TÀI KHOẢN công khai — Google Play BẮT BUỘC với app cho tạo tài
  // khoản: người dùng phải yêu cầu xoá được mà KHÔNG cần cài app.
  r.get('/delete-account',
      (Request req) => htmlPage('Xoá tài khoản & dữ liệu', '''
    <h1>Xoá tài khoản &amp; dữ liệu — XS GO</h1>
    <p>Ứng dụng: <strong>XS GO</strong> (com.xsgo.xs_go). Nhà phát triển: XS GO.</p>
    <h2>Cách 1 — xoá ngay trong ứng dụng (nhanh nhất)</h2>
    <ol>
      <li>Mở XS GO → thẻ <strong>Hồ sơ</strong>.</li>
      <li>Kéo xuống mục <strong>Tài khoản</strong> → bấm <strong>Xoá tài khoản</strong>.</li>
      <li>Xác nhận. Tài khoản và dữ liệu bị xoá <strong>ngay lập tức</strong>.</li>
    </ol>
    <h2>Cách 2 — gửi yêu cầu qua email (không cần cài app)</h2>
    <p>Gửi email tới <a href="mailto:$supportEmail">$supportEmail</a> với tiêu đề
    <strong>"Xoá tài khoản XS GO"</strong>, kèm địa chỉ email bạn đã dùng để đăng ký.
    Chúng tôi xác minh và xoá trong vòng <strong>30 ngày</strong>, và báo lại khi xong.</p>
    <h2>Dữ liệu bị XOÁ VĨNH VIỄN</h2>
    <ul>
      <li>Tài khoản và email đăng nhập</li>
      <li>Tiến độ học, streak, mục tiêu</li>
      <li>Kho từ vựng đã lưu</li>
      <li>Lịch sử xem video và hạn mức đã dùng</li>
      <li>Video bạn tự thêm</li>
      <li>Phản hồi/báo cáo bạn đã gửi (email trong phản hồi được xoá)</li>
      <li>Quyền sở hữu khoá học đã mua</li>
    </ul>
    <h2>Dữ liệu được GIỮ LẠI và lý do</h2>
    <ul>
      <li><strong>Hoá đơn/giao dịch do Google Play lưu giữ</strong> — chúng tôi không
          kiểm soát; giữ theo yêu cầu kế toán và chống gian lận của Google.
          Xem <a href="https://policies.google.com/privacy">chính sách của Google</a>.</li>
      <li><strong>Nhật ký máy chủ ẩn danh</strong> (không chứa danh tính) — tối đa 30 ngày.</li>
    </ul>
    <p style="background:#FEF3C7;padding:12px;border-radius:8px">
    ⚠️ <strong>Lưu ý:</strong> xoá tài khoản sẽ mất quyền truy cập các khoá học đã mua và
    <strong>không thể khôi phục</strong>. Nếu bạn chỉ muốn ngừng gói đăng ký, hãy huỷ trong
    Google Play thay vì xoá tài khoản.</p>'''));

  // -------- auth --------
  r.post('/auth/register', (Request req) async {
    // Chống tạo tài khoản hàng loạt (nuôi report rác / dò email).
    if (_limited('reg:${_clientIp(req)}', 10, 3600 * 1000)) {
      return bad('Quá nhiều yêu cầu, thử lại sau', code: 429);
    }
    final b = await readJson(req);
    final email = (b['email'] as String?)?.trim().toLowerCase();
    final password = b['password'] as String?;
    if (email == null ||
        email.isEmpty ||
        password == null ||
        password.length < 8) {
      return bad('Email và mật khẩu (>= 8 ký tự) là bắt buộc');
    }
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return bad('Email không hợp lệ');
    }
    // ⛔ CHẶN CHIẾM QUYỀN ADMIN: email admin (được ensureRole tự nâng quyền)
    // chỉ đăng ký được khi kèm bootstrap secret (env XSGO_ADMIN_BOOTSTRAP).
    // Không đặt env → không ai đăng ký được email này (fail-closed).
    if (email == adminEmail) {
      final boot = Platform.environment['XSGO_ADMIN_BOOTSTRAP'];
      if (boot == null || boot.isEmpty || b['bootstrap'] != boot) {
        return bad('Không được phép', code: 403);
      }
    }
    if (db.userByEmail(email) != null)
      return bad('Email đã tồn tại', code: 409);
    final id = db.createUser(
      email,
      hashPassword(password),
      (b['nativeLang'] as String?) ?? 'vi',
      (b['level'] as String?) ?? 'N5',
    );
    final u = ensureRole(db.userById(id)!);
    final token = signJwt({'sub': id, 'email': email, 'ver': db.tokenVersion(id)});
    return ok({'token': token, 'user': publicUser(u)});
  });

  r.post('/auth/login', (Request req) async {
    final b = await readJson(req);
    final email = (b['email'] as String?)?.trim().toLowerCase();
    final password = b['password'] as String?;
    if (email == null || password == null) return bad('Thiếu email/mật khẩu');
    // Chống brute-force: giới hạn theo IP VÀ theo email bị nhắm tới.
    if (_limited('login:${_clientIp(req)}', 10, 60 * 1000) ||
        _limited('loginmail:$email', 20, 3600 * 1000)) {
      return bad('Thử lại sau ít phút', code: 429);
    }
    final u0 = db.userByEmail(email);
    if (u0 == null || !verifyPassword(password, u0['password'] as String)) {
      return bad('Sai email hoặc mật khẩu', code: 401);
    }
    if ((u0['disabled'] as int? ?? 0) == 1) {
      return bad('Tài khoản đã bị khoá', code: 403);
    }
    final u = ensureRole(u0);
    final uid = u['id'] as int;

    // Admin đã bật MFA thì mật khẩu chưa đủ. Chấp nhận mã TOTP HOẶC một mã
    // khôi phục — mất điện thoại không được là mất quyền admin.
    if (db.mfaEnabled(uid)) {
      final otp = ((b['otp'] as String?) ?? '').trim();
      if (otp.isEmpty) {
        return bad('Cần mã xác thực hai lớp', code: 401, extra: {'mfaRequired': true});
      }
      if (_limited('mfa:$uid', 10, 15 * 60 * 1000)) {
        return bad('Sai mã quá nhiều lần, thử lại sau', code: 429);
      }
      final qua = db.verifyMfa(uid, otp) || db.useRecoveryCode(uid, otp);
      if (!qua) {
        _auditBaoMat('mfa_failed', userId: uid);
        return bad('Mã xác thực không đúng', code: 401);
      }
    }

    // MỘT TÀI KHOẢN = MỘT THIẾT BỊ. Đăng nhập ở đây làm mọi token cũ của tài
    // khoản này chết ngay ở lần gọi API kế tiếp của máy kia.
    final ver = db.bumpTokenVersion(uid);
    // Phiên ADMIN ngắn hơn hẳn phiên học viên. Học viên 30 ngày là tiện; admin
    // 30 ngày nghĩa là một token lọt ra mở toàn quyền suốt một tháng.
    final token = signJwt({'sub': uid, 'email': email, 'ver': ver},
        ttl: u['role'] == 'admin'
            ? const Duration(hours: 12)
            : const Duration(days: 30));
    return ok({'token': token, 'user': publicUser(u)});
  });

  // Đăng nhập Google / Apple / Facebook.
  // App gửi TOKEN gốc do SDK của nhà cung cấp phát; server XÁC THỰC ngược với
  // nhà cung cấp rồi mới lấy providerId đáng tin → không thể mạo danh bằng
  // cách bịa providerId. Nền tảng nào chưa cấu hình khoá (env) thì tự tắt.
  // Đăng xuất: tăng phiên bản phiên ⇒ token trên máy này (và mọi máy khác của
  // cùng tài khoản) chết ngay. Không có route này thì "đăng xuất" chỉ là app tự
  // quên token, còn token vẫn dùng được thêm 30 ngày nếu ai đó chép được nó.
  r.post('/auth/logout', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    db.revokeSessions(uid);
    return ok({'ok': true});
  });

  r.post('/auth/social', (Request req) async {
    // Chống dò/spam: 20 lượt/phút mỗi IP.
    if (_limited('social:${_clientIp(req)}', 20, 60 * 1000)) {
      return bad('Thử lại sau ít phút', code: 429);
    }
    final b = await readJson(req);
    final provider = (b['provider'] as String?)?.trim().toLowerCase();
    final token = (b['token'] as String?)?.trim();
    if (provider == null ||
        provider.isEmpty ||
        token == null ||
        token.isEmpty) {
      return bad('Thiếu provider hoặc token');
    }
    final env = Platform.environment;
    List<String> ids(String key) => (env[key] ?? '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    VerifiedIdentity? id;
    switch (provider) {
      case 'google':
        id = await verifyGoogleIdToken(token, ids('XSGO_GOOGLE_CLIENT_IDS'));
      case 'apple':
        id = await verifyAppleIdentityToken(token, ids('XSGO_APPLE_AUDIENCES'));
      case 'facebook':
        id = await verifyFacebookToken(token, env['XSGO_FB_APP_ID'] ?? '',
            env['XSGO_FB_APP_SECRET'] ?? '');
      default:
        return bad('Nhà cung cấp không hỗ trợ: $provider');
    }
    if (id == null) {
      return bad(
          'Không xác thực được với $provider (token sai/hết hạn, hoặc máy chủ '
          'chưa cấu hình khoá cho nhà cung cấp này).',
          code: 401);
    }
    // ⛔ EMAIL ADMIN: trước 11/8 chặn thẳng mọi lượt social mang email này
    // (chống chiếm quyền) — nhưng chặn luôn cả CHÍNH CHỦ đăng nhập Apple/Google
    // bằng gmail admin. Nay nới đúng một khe (sếp duyệt 11/8, xem
    // blockAdminSocial): nhà cung cấp đã XÁC MINH quyền sở hữu hộp thư + tài
    // khoản admin ĐÃ TỒN TẠI (chỉ gắn thêm cách đăng nhập vào tài khoản sẵn có;
    // tạo mới tài khoản admin vẫn CHỈ qua /auth/register + bootstrap secret).
    // Không có nâng quyền ở đây: role đọc từ DB như mọi lần đăng nhập khác.
    final socialEmail = id.email?.trim().toLowerCase();
    if (blockAdminSocial(
        email: socialEmail,
        emailVerified: id.emailVerified,
        adminEmail: adminEmail,
        adminAccountExists: db.userByEmail(adminEmail) != null)) {
      return bad('Không được phép', code: 403);
    }
    // Email lấy TỪ NHÀ CUNG CẤP (đã xác thực); nếu họ không trả (Facebook,
    // hoặc Apple ẩn email) thì để trống — KHÔNG tin email client tự gửi.
    final u = db.upsertSocial(
      provider: provider,
      providerId: id.providerId,
      email: socialEmail,
      emailVerified: id.emailVerified,
    );
    if ((u['disabled'] as int? ?? 0) == 1) {
      return bad('Tài khoản đã bị khoá', code: 403);
    }
    // KHÔNG gọi ensureRole ở đây — quyền admin chỉ cấp qua /auth/register có
    // bootstrap secret hoặc do admin sẵn có nâng quyền trong tab Quản trị.
    final ver = db.bumpTokenVersion(u['id'] as int);
    final jwt = signJwt({'sub': u['id'], 'email': u['email'], 'ver': ver});
    return ok({'token': jwt, 'user': publicUser(u)});
  });

  // -------- TRA NGHĨA TỪ (bấm vào từ trong phụ đề) --------
  // Không cần đăng nhập (tra từ là chức năng học cơ bản), nhưng có giới hạn
  // theo IP để không ai dùng nó như cổng dịch miễn phí. Có CACHE nên từ đã
  // tra rồi trả về tức thì, không tốn thêm tiền AI.
  r.post('/dict/lookup', (Request req) async {
    if (_limited('dict:${_clientIp(req)}', 120, 60 * 1000)) {
      return bad('Bạn tra hơi nhanh, thử lại sau chút', code: 429);
    }
    final b = await readJson(req);
    final term = ((b['term'] as String?) ?? '').trim();
    final lang = ((b['lang'] as String?) ?? 'vi').trim();
    final context = ((b['context'] as String?) ?? '').trim();
    if (term.isEmpty) return bad('Thiếu từ cần tra');
    if (term.length > 40) return bad('Từ quá dài');

    final key = 'dict:$term';
    final cached = db.cachedTranslation(key, lang);
    if (cached != null) {
      final parts = cached.split(_dictSep);
      return ok({
        'term': term,
        'reading': parts.length > 1 ? parts[1] : '',
        'meaning': parts[0],
        'cached': true,
      });
    }

    final res = await ai.lookupWord(term, lang, context: context);
    if (res == null) {
      return bad('Chưa tra được nghĩa của từ này', code: 503);
    }
    db.putTranslation(
        key, lang, '${res['meaning']}' + _dictSep + '${res['reading'] ?? ''}');
    return ok({
      'term': term,
      'reading': res['reading'] ?? '',
      'meaning': res['meaning'],
      'cached': false,
    });
  });

  // -------- videos --------
  r.get('/videos', (Request req) {
    // Đăng nhập (tuỳ chọn): có token → thấy thêm video RIÊNG của mình; không có
    // → chỉ video chính thức. Video user khác thêm luôn ẩn với mình.
    final uid = authUserId(req);
    final list = db.videosFor(uid).map((v) => {
          'id': v['id'],
          'title': v['title'],
          'channel': v['channel'],
          'level': v['level'],
          'color': v['color'],
          'youtubeId': v['youtube_id'],
          'durationMs': v['duration_ms'],
          'isOfficial': (v['is_official'] as int? ?? 0) == 1,
        'pinned': (v['admin_pinned'] as int? ?? 0) == 1,
        'pinOrder': v['admin_pin_order'],
          'mine': v['owner_user_id'] != null && v['owner_user_id'] == uid,
        });
    return ok({'videos': list.toList()});
  });

  // Danh sách phát CÔNG KHAI (video chính thức) — cho mục Khám phá.
  r.get('/playlists', (Request req) {
    final pls = db.playlists().map((p) => {
          'id': p['id'],
          'title': p['title'],
          'description': p['description'],
          'level': p['level'],
          'color': p['color'],
          // 'home' = mục Danh sách phát trên Home · 'explore' = mục Khám phá.
          'section': p['section'] ?? 'home',
          'videos': (p['videos'] as List)
              .map((v) => {
                    'id': v['id'],
                    'title': v['title'],
                    'channel': v['channel'],
                    'level': v['level'],
                    'color': v['color'],
                    'youtubeId': v['youtube_id'],
                    'durationMs': v['duration_ms'],
                    'isOfficial': true,
                  })
              .toList(),
        });
    return ok({'playlists': pls.toList()});
  });

  // Khám phá CỘNG ĐỒNG: video do học viên đóng góp (đăng nhập tuỳ chọn — có
  // token thì loại video của người mình đã chặn). Video bị báo cáo nhiều tự ẩn.
  r.get('/discover', (Request req) {
    final uid = authUserId(req);
    // Ngôn ngữ người xem: tài khoản đăng nhập → native_lang trong DB;
    // khách → ?lang= (app gửi theo ngôn ngữ đang chọn). Mặc định vi.
    var lang = req.url.queryParameters['lang'] ?? 'vi';
    if (uid != null) {
      lang = (db.userById(uid)?['native_lang'] as String?) ?? lang;
    }
    // KHÔNG ép về 'vi'. Người Sri Lanka chọn සිංහල mà nhận tiếng Việt thì
    // không ai biết đó là thiếu bản dịch hay app hỏng. Locale lạ ⇒ lọc theo
    // 'ja' trung tính, không phải theo một thị trường cụ thể.
    if (!_supportedLangs.contains(lang)) lang = 'ja';
    final list = db.communityVideos(uid, lang: lang).map((v) {
      final mine = v['owner_user_id'] != null && v['owner_user_id'] == uid;
      // Người xem KHÁC chủ video → tiêu đề/kênh GỐC YouTube (nếu đã lấy được);
      // chủ video vẫn thấy tên mình tự đặt.
      final title =
          mine ? v['title'] : ((v['yt_title'] as String?) ?? v['title']);
      final channel =
          mine ? v['channel'] : ((v['yt_channel'] as String?) ?? v['channel']);
      return {
        'id': v['id'],
        'title': title,
        'channel': channel,
        'level': v['level'],
        'color': v['color'],
        'youtubeId': v['youtube_id'],
        'durationMs': v['duration_ms'],
        'isOfficial': false,
        'ownerId': v['owner_user_id'],
        'mine': mine,
      };
    });
    return ok({'videos': list.toList()});
  });

  // Báo cáo 1 video cộng đồng (cần đăng nhập). Đủ số báo cáo → tự ẩn.
  // Báo cáo video — KHÔNG bắt đăng nhập: khách chưa đăng nhập vẫn xem được
  // video cộng đồng ở Khám phá nên phải báo cáo được (chính sách UGC của
  // Google Play). Người đã đăng nhập: gắn reporter_id để mỗi người báo 1 lần.
  // Khách: chống spam theo IP (10 báo cáo/giờ/IP), không đếm vào ngưỡng tự ẩn.
  r.post('/videos/<id|[0-9]+>/report', (Request req, String id) async {
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final uid = authUserId(req);
    if (uid == null && _limited('report:${_clientIp(req)}', 10, 3600 * 1000)) {
      return bad('Quá nhiều báo cáo, thử lại sau', code: 429);
    }
    final body = await readJson(req);
    final reason = (body['reason'] as String?)?.trim() ?? '';
    // Khách gửi reporterId null → reportVideo dùng id bản ghi làm khoá đếm,
    // nhưng chỉ báo cáo của TÀI KHOẢN mới đủ tin cậy để tự ẩn (threshold).
    final hidden = db.reportVideo(vid, uid, reason, countsToward: uid != null);
    return ok({'ok': true, 'hidden': hidden});
  });

  // Chặn / bỏ chặn người đăng video (cần đăng nhập).
  r.post('/users/<id|[0-9]+>/block', (Request req, String id) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    db.blockUser(uid, int.parse(id));
    return ok({'ok': true});
  });
  r.delete('/users/<id|[0-9]+>/block', (Request req, String id) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    db.unblockUser(uid, int.parse(id));
    return ok({'ok': true});
  });

  r.get('/videos/<id|[0-9]+>', (Request req, String id) {
    final v = db.video(int.parse(id));
    if (v == null) return bad('Không tìm thấy video', code: 404);
    final requestedBy = authUserId(req);
    final isPrivateImport =
        (v['is_official'] as int? ?? 0) == 0 && v['owner_user_id'] != null;
    final isPrivateOwner = v['owner_user_id'] == requestedBy;
    if (isPrivateImport && !isPrivateOwner && adminUser(req) == null) {
      return bad('Không tìm thấy video', code: 404);
    }
    // Video đã ẨN (bị báo cáo/admin gỡ) chỉ chủ video hoặc admin xem được.
    if ((v['hidden'] as int? ?? 0) == 1) {
      final uid = authUserId(req);
      final isOwner = v['owner_user_id'] != null && v['owner_user_id'] == uid;
      if (!isOwner && adminUser(req) == null) {
        return bad('Không tìm thấy video', code: 404);
      }
    }
    // Trần 3 giờ/tháng ĐÃ BỎ — quyết định của sếp 7/9.
    //
    // Mô hình mới: Free xem không giới hạn video công khai, kiếm tiền bằng
    // quảng cáo; Premium/All Access thì KHÔNG quảng cáo. Chặn tải phụ đề
    // theo thời lượng đã xem giờ phản tác dụng — nó chặn đúng nhóm người
    // mà mô hình mới cần giữ lại để xem quảng cáo.
    //
    // `videoUsedSec` và `video_free_month_sec` GIỮ cho phân tích, nhưng
    // không còn cửa nào đọc chúng để CHẶN phát nữa.
    final lang = req.url.queryParameters['lang'] ?? 'vi';
    final sentences = db.sentences(int.parse(id)).map((s) {
      final tr = jsonDecode(s['translations_json'] as String) as Map;
      return {
        'id': s['id'],
        'ord': s['ord'],
        'startMs': s['start_ms'],
        'endMs': s['end_ms'],
        'textJp': s['text_jp'],
        'tokens': jsonDecode(s['tokens_json'] as String),
        'words': jsonDecode(s['words_json'] as String),
        // KHÔNG lùi về 'vi'. Sếp cấm 7/9 mục 15: người học tiếng Sinhala thấy
        // tiếng Việt thì tệ hơn thấy "chưa có bản dịch" — họ không đọc được, mà
        // màn hình lại trông như đã dịch xong nên không ai báo lỗi.
        //
        // Đo 7/9 trên production: 37.229 câu tiếng Sinhala đang hiện tiếng Việt
        // đúng qua đường này. Rỗng thì trình phát báo "đang chuẩn bị bản dịch".
        'translation': lang == 'vi' ? (tr['vi'] ?? '') : (tr[lang] ?? ''),
      };
    }).toList();
    // Video cộng đồng xem bởi người KHÁC chủ → tiêu đề/kênh gốc YouTube.
    final vuid = authUserId(req);
    final vMine = v['owner_user_id'] != null && v['owner_user_id'] == vuid;
    final community =
        (v['is_official'] as int? ?? 0) == 0 && v['owner_user_id'] != null;
    final showTitle = (community && !vMine)
        ? ((v['yt_title'] as String?) ?? v['title'])
        : v['title'];
    final showChannel = (community && !vMine)
        ? ((v['yt_channel'] as String?) ?? v['channel'])
        : v['channel'];
    return ok({
      'id': v['id'],
      'title': showTitle,
      'channel': showChannel,
      'level': v['level'],
      'durationMs': v['duration_ms'],
      'youtubeId': v['youtube_id'],
      'sentences': sentences,
      // Video đã có phụ đề THẬT chưa. App dựa vào CỜ NÀY (không đoán bằng cách
      // so chuỗi tiếng Nhật) để hiện trạng thái "phụ đề đang được chuẩn bị"
      // thay vì màn học rỗng, và để KHÔNG tính "đã học xong bài".
      'hasSubtitles': db.videoHasRealSubs(int.parse(id)),
      // Số câu CHƯA có bản dịch [lang] — app dựa vào đây để tự tải lại bản
      // dịch trong lúc xem (job nền trên máy chủ đang dịch dần).
      'pending': db.pendingTranslationCount(int.parse(id), lang),
    });
  });

  // Thêm video từ YouTube (cần đăng nhập). Nhận URL hoặc ID 11 ký tự.
  // Phụ đề: tạo 1 câu placeholder — ASR tự tạo phụ đề là tính năng sau (mục 5/6 PROJECT.md).
  // Trạng thái video RIÊNG của chính người hỏi — cho thẻ "Video của tôi".
  //
  // Thẻ cũ chỉ có ảnh bìa + tiêu đề + cấp độ, nên học viên thêm video xong
  // nhìn vào không biết đang lấy phụ đề, đang dịch, hay đang chờ hạn mức miễn
  // phí. Một thẻ im lặng làm mọi lần chờ đều trông giống hỏng.
  //
  // Cửa RIÊNG, không nhét vào `GET /videos`: danh sách video được gọi ở mọi
  // lần mở màn hình và phải nhẹ, còn phép dựng trạng thái phải quét câu.
  //
  // Chỉ trả video của CHÍNH người gọi. Lọc nằm trong câu truy vấn
  // (`opsVideos(chuSoHuu:)`), không lọc sau khi đã đọc ra.
  r.get('/videos/mine/status', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final ds = db.opsVideos(chuSoHuu: uid).map((v) => {
          'id': v['id'],
          'nhom': v['nhom'],
          'nguon': v['nguon'],
          'lyDoNgan': v['lyDoNgan'],
          'cauThat': v['cauThat'],
          'cauCanDich': v['cauCanDich'],
          'oDaDich': v['oDaDich'],
          'congXuatBan': v['congXuatBan'],
          'publishedAt': v['publishedAt'],
        });
    return ok({'videos': ds.toList()});
  });

  r.post('/videos', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    // Khi BÁN HÀNG bật: nhập video riêng là quyền của Video Premium
    // (Monthly/Yearly/All Access), tối đa 3 video/ngày. Enforce ở SERVER —
    // restart app hay sửa state local không lách được. Admin không giới hạn.
    if (sellingEnabled() && db.userById(uid)?['role'] != 'admin') {
      if (!hasVideoPremium(db.userEntitlements(uid))) {
        return bad(
            'Nhập video riêng là quyền của gói Video Premium. '
            'Nâng cấp để tự thêm video YouTube bạn thích.',
            code: 403);
      }
      if (db.importCount(uid, dayKey()) >= cfgInt('import_day_limit', 3)) {
        return bad(
            'Bạn đã nhập đủ ${cfgInt('import_day_limit', 3)} video hôm nay. '
            'Mai quay lại nhé!',
            code: 429);
      }
    }
    final b = await readJson(req);
    final raw = ((b['youtube'] as String?) ?? '').trim();
    final ytIdOrNull = youtubeIdFromUserInput(raw);
    if (ytIdOrNull == null) return bad('Link/ID YouTube không hợp lệ');
    final ytId = ytIdOrNull;
    final title = ((b['title'] as String?) ?? '').trim();
    if (title.isEmpty) return bad('Thiếu tiêu đề');
    final level = ((b['level'] as String?) ?? 'N5').trim();
    // Chặn video không cho phép nhúng (private / tắt embed) — nếu thêm sẽ hiện
    // "This video is private" và không phát được trong app. Đồng thời lấy luôn
    // TIÊU ĐỀ + KÊNH GỐC từ YouTube: người xem KHÁC chủ video sẽ thấy tên gốc
    // này (không thấy tên tự đặt — chống tiêu đề misleading).
    final info = await _youtubeInfo(ytId);
    if (info.ok == false) {
      return bad(
          'Video này không cho phép nhúng (private hoặc chủ kênh tắt nhúng). '
          'Hãy chọn video khác cho phép phát ngoài YouTube.',
          code: 422);
    }
    // Ngôn ngữ đích CHỐT NGAY TẠI ĐÂY, lấy từ hồ sơ người dùng ở phía máy chủ.
    //
    // Không hỏi lại hồ sơ ở từng chặng của đường ống: người dùng đổi ngôn ngữ
    // lúc 09:05 không được làm hỏng video tạo lúc 09:01 — video sẽ nửa tiếng
    // này nửa tiếng kia. Và KHÔNG lấy từ thân yêu cầu: máy khách không được tự
    // khai ngôn ngữ đích cho một tài nguyên tính phí.
    final locale = db.localeCuaNguoiDung(uid);
    if (locale == null) {
      return bad('Hãy chọn ngôn ngữ học trong Cài đặt trước khi thêm video.',
          code: 422);
    }
    // Tiếng chưa chứng nhận cho video riêng thì DỪNG, không dịch sang tiếng
    // khác. Đưa người dùng si/bn/fil một bản tiếng Việt là lừa họ.
    if (!Db.videoRiengDichDuoc(locale)) {
      return bad(
          'Ngôn ngữ của bạn chưa dịch được video riêng. '
          'Chúng tôi đang chuẩn bị và sẽ mở sớm.',
          code: 422);
    }
    final id = db.createVideo(
      title: title,
      channel: (b['channel'] as String?) ?? 'Video của tôi',
      level: level,
      youtubeId: ytId,
      ownerUserId: uid,
      requestedLocale: locale,
      ytTitle: info.title,
      ytChannel: info.author,
    );
    // Ghi sổ nhập video (đếm cả khi chưa bật bán — có sẵn dữ liệu khi bật).
    db.addImport(uid, dayKey());
    final v = db.video(id)!;
    return ok({
      'id': v['id'],
      'title': v['title'],
      'channel': v['channel'],
      'level': v['level'],
      'color': v['color'],
      'youtubeId': v['youtube_id'],
      'durationMs': v['duration_ms'],
    });
  });

  // Xoá video (cần đăng nhập). Sentences tự xoá theo (ON DELETE CASCADE).
  r.delete('/videos/<id|[0-9]+>', (Request req, String id) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final removed = db.deleteVideo(int.parse(id), uid);
    if (removed == 0) {
      return bad('Không thể xoá video này (chỉ xoá được video bạn tự thêm)',
          code: 403);
    }
    return ok({'ok': true});
  });

  // Dịch các câu của video sang ngôn ngữ người dùng (AI, cache lại DB).
  // Lô đầu dịch NGAY (mở xem liền); phần còn lại máy chủ tự dịch TRỌN VIDEO
  // ở nền. Cần đăng nhập (job nền tiêu tiền AI — không mở cho khách vãng lai).
  r.post('/videos/<id|[0-9]+>/translate', (Request req, String id) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final lang = (b['lang'] as String?) ?? 'vi';
    if (lang != 'vi' && !_supportedLangs.contains(lang)) {
      return bad('Ngôn ngữ không hỗ trợ');
    }
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    // Trần lô ép Ở MÁY CHỦ: client không gửi limit (bản cũ) cũng không thể
    // kéo cả video vào một prompt (sẽ bị cắt max_tokens → cache rác).
    final limit = ((b['limit'] as num?)?.toInt() ?? 25).clamp(1, 50);
    final key = '$vid|$lang';
    final result = <Map<String, dynamic>>[];
    var pendingCount = db.pendingTranslationCount(vid, lang);
    // Job nền đang dịch video này → không gọi AI trùng (đỡ tốn đôi tiền),
    // chỉ trả về tiến độ để app poll.
    if (pendingCount > 0 && !_bgTranslating.contains(key)) {
      final g = aiGuard(req);
      if (g != null) return g;
      final gl = aiLimitGuard(uid, cfgInt('ai_cost_translate_sec', 20));
      if (gl != null) return gl;
      final need = db.pendingSentences(vid, lang, limit);
      final translated = await ai
          .translate([for (final s in need) s['text_jp'] as String], lang);
      for (var i = 0; i < need.length && i < translated.length; i++) {
        if (!_realTranslation(translated[i])) continue; // không cache lỗi
        db.cacheTranslation(need[i]['id'] as int, lang, translated[i]);
        result.add({'id': need[i]['id'], 'translation': translated[i]});
      }
      pendingCount = db.pendingTranslationCount(vid, lang);
    }
    // Còn câu chưa dịch → máy chủ tự dịch nốt ở nền (không phụ thuộc app).
    //
    // FREE_FIRST thì BỎ nhánh này: một học viên mở video là kéo theo cả video
    // được dịch bằng AI trả tiền — đúng phần việc đã giao cho worker miễn phí.
    // Lô nhỏ ở trên vẫn chạy (học viên đang ngồi đợi, và đã có hạn mức AI riêng
    // chặn), chỉ cắt phần dịch hàng loạt.
    if (pendingCount > 0 && !_dichMienPhiTruoc()) {
      unawaited(_translateWholeVideo(db, ai, vid, lang));
    }
    return ok(
        {'lang': lang, 'translations': result, 'remaining': pendingCount});
  });

  // -------- luyện nói: ĐÃ GỠ (11/8/2026) --------
  // Tính năng hội thoại AI dùng model chính (Opus) và tốn tới ~12 USD/tháng cho
  // một học viên premium dùng hết hạn mức 1 giờ/ngày — cao hơn cả tiền gói
  // ¥1.500/tháng. Sếp chốt bỏ hẳn. Giữ 2 route trả 410 để BẢN APP CŨ đã cài trên
  // máy học viên không gọi vào khoảng trống (và không đốt tiền nữa).
  Response _speakingGone() => Response(
        410,
        body: jsonEncode({
          'error': 'Tính năng luyện nói AI đã được gỡ khỏi XS GO. '
              'Hãy cập nhật app lên bản mới nhất.'
        }),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
  r.get('/speaking/scenarios', (Request req) => _speakingGone());
  r.post('/speaking', (Request req) => _speakingGone());

  // -------- localization: dịch chuỗi giao diện/giáo trình sang ngôn ngữ user --------
  // Dùng chung cho giáo trình BJT & nội dung tĩnh khác. Cache theo hash để mỗi
  // chuỗi chỉ gọi AI 1 lần cho mỗi ngôn ngữ.
  r.post('/translate', (Request req) async {
    final b = await readJson(req);
    final lang = (b['lang'] as String?) ?? 'vi';
    final texts =
        (b['texts'] as List?)?.map((e) => e.toString()).toList() ?? [];
    if (lang == 'vi' || texts.isEmpty) {
      return ok({'translations': texts});
    }
    if (!_supportedLangs.contains(lang)) return bad('Ngôn ngữ không hỗ trợ');
    if (texts.length > 500)
      return bad('Quá nhiều chuỗi (tối đa 500)', code: 413);
    final result = List<String?>.filled(texts.length, null);
    final needIdx = <int>[];
    for (var i = 0; i < texts.length; i++) {
      final hash = sha256.convert(utf8.encode(texts[i])).toString();
      final cached = db.cachedTranslation(hash, lang);
      if (cached != null) {
        result[i] = cached;
      } else {
        needIdx.add(i);
      }
    }
    if (needIdx.isNotEmpty) {
      final g = aiGuard(req);
      if (g != null) return g;
      final gl =
          aiLimitGuard(authUserId(req), cfgInt('ai_cost_translate_sec', 20));
      if (gl != null) return gl;
      final translated =
          await ai.translateTexts([for (final i in needIdx) texts[i]], lang);
      for (var k = 0; k < needIdx.length; k++) {
        final i = needIdx[k];
        result[i] = translated[k];
        final hash = sha256.convert(utf8.encode(texts[i])).toString();
        db.putTranslation(hash, lang, translated[k]);
      }
    }
    return ok({'translations': result});
  });

  // -------- vocabulary (cần đăng nhập) --------
  r.get('/vocab', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok({'vocab': db.vocabList(uid), 'count': db.vocabCount(uid)});
  });

  r.post('/vocab', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final term = (b['term'] as String?)?.trim();
    if (term == null || term.isEmpty) return bad('Thiếu từ');
    final item = db.addVocab(
      uid,
      term,
      (b['reading'] as String?) ?? '',
      (b['meaning'] as String?) ?? '',
      (b['jlpt'] as String?) ?? '',
    );
    return ok(item);
  });

  r.delete('/vocab/<id|[0-9]+>', (Request req, String id) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    db.deleteVocab(uid, int.parse(id));
    return ok({'ok': true});
  });

  // -------- progress (cần đăng nhập) --------
  r.get('/progress', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok(publicProgress(db.progress(uid)));
  });

  r.post('/progress', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final p = db.progress(uid);

    // Ép kiểu + kẹp giá trị: dữ liệu bẩn (string/âm/khổng lồ) sẽ làm hỏng
    // progress của chính user đó vĩnh viễn (GET sau cast int nổ 500).
    if (b['goalWords'] != null) {
      final g = (b['goalWords'] as num?)?.toInt();
      if (g == null || g < 1 || g > 500) return bad('goalWords không hợp lệ');
      p['goal_words'] = g;
    }

    // Chống ghi trùng: client gắn `opId` ổn định cho mỗi lần ghi nhận. Thấy
    // opId đã xử lý thì BỎ QUA phần cộng nhưng vẫn trả tiến độ hiện tại —
    // client cần con số đúng, và cần biết "đã nhận rồi" để xoá khỏi hàng đợi.
    final opId = (b['opId'] as String?)?.trim() ?? '';
    if (opId.length > 64) return bad('opId quá dài');
    var daXuLy = false;
    if (opId.isNotEmpty) {
      daXuLy = !db.claimProgressOp(uid, opId);
    }

    // Ghi nhận phiên học: cộng từ + cập nhật streak theo ngày.
    if (b['wordsLearned'] != null && !daXuLy) {
      final now = DateTime.now();
      String dayKey(DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final today = dayKey(now);
      final yesterday = dayKey(now.subtract(const Duration(days: 1)));
      final last = p['last_study_day'] as String;
      final learned =
          ((b['wordsLearned'] as num?)?.toInt() ?? 0).clamp(0, 1000);
      if (last != today) {
        p['streak'] = (last == yesterday) ? (p['streak'] as int) + 1 : 1;
        p['today_words'] = 0;
      }
      p['today_words'] = (p['today_words'] as int) + learned;
      p['total_words'] = (p['total_words'] as int) + learned;
      p['last_study_day'] = today;
    }
    db.saveProgress(uid, p);
    return ok(publicProgress(db.progress(uid)));
  });

  // -------- Lịch sử xem ("Tiếp tục xem") đồng bộ theo tài khoản --------
  Map<String, dynamic> watchJson(Map<String, dynamic> v) => {
        'key': v['vkey'],
        'videoId': v['video_id'],
        'youtubeId': v['youtube_id'],
        'title': v['title'],
        'channel': v['channel'],
        'level': v['level'],
        'posMs': v['pos_ms'],
        'durMs': v['dur_ms'],
        'done': (v['done'] as int? ?? 0) == 1,
        'lastSeen': v['last_seen'],
      };

  r.get('/watch', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok({'items': db.watchHistory(uid).map(watchJson).toList()});
  });

  // Đẩy 1 hoặc nhiều mục lên (hợp nhất), trả về danh sách sau khi hợp nhất.
  r.post('/watch', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final items = (b['items'] as List?) ?? const [];
    for (final it in items) {
      db.watchUpsert(uid, Map<String, dynamic>.from(it as Map));
    }
    return ok({'items': db.watchHistory(uid).map(watchJson).toList()});
  });

  // -------- Gói Premium của chính mình (nguồn chân lý cho app) --------
  r.get('/me/plan', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok(planFor(uid));
  });

  // Cập nhật ngôn ngữ mẹ đẻ của tài khoản (app gọi khi user đổi ngôn ngữ) —
  // dùng để lọc video cộng đồng theo ngôn ngữ ở /discover.
  r.post('/me/lang', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final lang = ((b['lang'] as String?) ?? '').trim();
    if (!{'vi', 'my', 'id', 'ne'}.contains(lang)) {
      return bad('Ngôn ngữ không hỗ trợ');
    }
    db.setNativeLang(uid, lang);
    return ok({'ok': true, 'lang': lang});
  });

  // Dùng thử 3 ngày — mỗi tài khoản 1 lần. Client gọi sau khi user chia sẻ MXH.
  r.post('/me/trial', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final until =
        DateTime.now().add(const Duration(days: 3)).millisecondsSinceEpoch;
    if (!db.grantTrial(uid, until)) {
      return bad('Bạn đã dùng bản dùng thử rồi', code: 409);
    }
    return ok(planFor(uid));
  });

  // appAccountToken UUID ổn định theo XS GO account. Không chứa email/PII;
  // StoreKit 2 ký token này vào transaction để server kiểm ownership.
  r.get('/me/billing-context', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok({
      'appAccountToken': db.billingAccountToken(uid),
      'activeSubscription': db.hasActiveStoreSubscription(uid),
    });
  });

  // ============================================================
  //  APPLE BILLING — routes fail closed cho tới khi trust adapter configured
  // ============================================================
  r.post('/billing/apple/verify', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    if (!appleBilling.configured) {
      return bad('Apple verification chưa được cấu hình', code: 503);
    }

    // ============================================================
    //  CHÍNH SÁCH TẦN SUẤT RIÊNG CHO BILLING
    // ============================================================
    // Bản cũ dùng MỘT hạn mức 30 request/giờ/user. Restore hợp lệ 11-20 giao
    // dịch là hết ngay, và giao dịch user VỪA MUA cũng bị 429 theo — đúng sự cố
    // gặp khi test Sandbox build 14.
    //
    // Nay tách hai tầng, và **hạn mức "gọi Apple" chỉ tính cho request thật sự
    // phải gọi Apple**:
    //   * chống dồn (burst): 30 request / 10 giây / user — restore 20 giao dịch
    //     tuần tự vẫn qua thoải mái, nhưng flood thì bị chặn ngay;
    //   * hạn mức gọi Apple: 120 / giờ / user — đủ cho nhiều lần restore thật,
    //     vẫn chặn lạm dụng.
    // Mọi 429 đều kèm Retry-After.
    final requestId = _billingRequestId();
    if (_limited('applebill-burst:u$uid', 30, 10 * 1000)) {
      _logBilling(requestId, 'apple/verify', uid,
          outcome: 'rate_limited_burst', retryAfter: 10);
      return bad('Quá nhiều yêu cầu trong thời gian ngắn, thử lại sau',
          code: 429, retryAfterSec: 10);
    }

    try {
      final b = await readJson(req);
      final signed = ((b['signedTransaction'] as String?) ?? '').trim();
      if (signed.isEmpty || signed.length > 65536) {
        return bad('Thiếu hoặc sai signedTransaction');
      }

      // ---- FAST PATH: giao dịch này đã nằm trong sổ của CHÍNH user này ----
      // `transactionId` client gửi là GỢI Ý, KHÔNG được tin để cấp quyền mới:
      // ta chỉ dùng nó để TRA sổ, và chỉ chấp nhận dòng có `user_id == uid`.
      // Kẻ tấn công đoán đúng ID người khác cũng không nhận được gì, vì dòng đó
      // không thuộc họ. Kết quả trả về đúng bằng thứ `GET /me/entitlements` đã
      // trả — không hé thêm thông tin nào.
      final hint = ((b['transactionId'] as String?) ?? '').trim();
      if (hint.isNotEmpty && hint.length <= 256) {
        final known = _ledgerHit(db, uid, hint);
        if (known != null) {
          _logBilling(requestId, 'apple/verify', uid,
              productId: known['product_id'] as String?,
              transactionId: hint,
              outcome: 'ledger_hit');
          return ok({
            'status': known['status'],
            'owned': db.userEntitlements(uid),
            'source': 'ledger',
          });
        }
      }

      // ---- chỉ tới đây mới thật sự gọi Apple → mới tính hạn mức nặng ----
      if (_limited('applebill-apple:u$uid', 120, 3600 * 1000)) {
        _logBilling(requestId, 'apple/verify', uid,
            transactionId: hint.isEmpty ? null : hint,
            outcome: 'rate_limited_hourly',
            retryAfter: 60);
        return bad('Quá nhiều yêu cầu xác minh, thử lại sau ít phút',
            code: 429, retryAfterSec: 60);
      }

      // Product/entitlement client gửi kèm (nếu có) bị bỏ qua. Chỉ verified
      // Apple evidence quyết định product và quyền.
      final result = await appleBilling.verifyPurchase(uid, signed);
      _logBilling(requestId, 'apple/verify', uid,
          transactionId: hint.isEmpty ? null : hint,
          outcome: 'verified_${result.status}');
      return ok({'status': result.status, 'owned': result.owned});
    } on AppleVerificationUnavailable {
      return bad('Apple verification chưa được cấu hình', code: 503);
    } on AppleOwnershipConflict {
      return bad('Giao dịch đã gắn với XS GO account khác', code: 409);
    } on AppleEvidenceRejected catch (e) {
      print('[apple-billing] 400 Rejected: ${e.message}');
      return bad(e.message, code: 400);
    } catch (e) {
      stderr.writeln('[apple-billing] verify error: $e');
      return bad('Không xác minh được với Apple, thử lại sau', code: 502);
    }
  });

  // Server Notifications V2 — webhook từ App Store Server.
  r.post('/billing/apple/notifications/v2', (Request req) async {
    // Apple không gửi custom auth cho Notifications V2. Verified JWS là trust
    // boundary; rate limit này chỉ chống abuse và đủ rộng cho retry/burst thật.
    if (_limited('apple-notify:${_clientIp(req)}', 600, 60 * 1000)) {
      return bad('Quá nhiều notification, thử lại sau', code: 429);
    }
    try {
      final b = await _readJsonWithByteLimit(req, 384 * 1024);
      final signed = ((b['signedPayload'] as String?) ?? '').trim();
      if (signed.isEmpty || signed.length > 262144) {
        // Permanent shape failure: acknowledge so Apple does not retry forever.
        return ok({
          'ok': true,
          'processed': false,
          'discarded': true,
          'reason': 'invalid_payload_shape'
        });
      }
      if (!appleBilling.configured) {
        return bad('Apple notifications verification chưa cấu hình', code: 503);
      }
      final processed = await appleBilling.processNotification(signed);
      return ok({'ok': true, 'processed': processed});
    } on _RequestBodyTooLarge {
      return ok({
        'ok': true,
        'processed': false,
        'discarded': true,
        'reason': 'body_too_large'
      });
    } on FormatException {
      return ok({
        'ok': true,
        'processed': false,
        'discarded': true,
        'reason': 'malformed_json'
      });
    } on AppleVerificationUnavailable {
      return bad('Apple notifications verification chưa cấu hình', code: 503);
    } on AppleEvidenceRejected catch (e) {
      stderr.writeln(
          '[apple-billing] discarded unverifiable notification: ${e.message}');
      return ok({
        'ok': true,
        'processed': false,
        'discarded': true,
        'reason': 'unverifiable'
      });
    } on AppleOwnershipConflict {
      return ok({
        'ok': true,
        'processed': false,
        'discarded': true,
        'reason': 'ownership_conflict'
      });
    } catch (e) {
      // Trả non-2xx để Apple retry; event inbox giữ payload đã verify cho lần
      // xử lý kế tiếp. Không log raw JWS hoặc transaction identifiers.
      stderr.writeln('[apple-billing] notification failed (${e.runtimeType})');
      return bad('Không xử lý được Apple notification', code: 503);
    }
  });

  // ============================================================
  //  GOOGLE PLAY BILLING — routes
  // ============================================================
  // Client gửi purchaseToken sau khi mua/restore → server xác minh với Google
  // rồi mới cấp quyền. KHÔNG BAO GIỜ cấp quyền chỉ vì client nói đã mua.
  r.post('/billing/google/verify', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    if (!gplay.enabled) {
      return bad(
          'Máy chủ chưa cấu hình xác minh Google Play (XSGO_GPLAY_SA_JSON). '
          'Liên hệ hỗ trợ.',
          code: 503);
    }
    // Chống dò token bừa bãi.
    // Giữ NGUYÊN hạn mức 30/giờ của Android (đang closed testing, không đổi
    // hành vi) — chỉ thêm Retry-After để client biết chờ bao lâu.
    if (_limited('bill:u$uid', 30, 3600 * 1000)) {
      return bad('Quá nhiều yêu cầu, thử lại sau',
          code: 429, retryAfterSec: 60);
    }
    final b = await readJson(req);
    final productId = ((b['productId'] as String?) ?? '').trim();
    final token = ((b['purchaseToken'] as String?) ?? '').trim();
    if (productId.isEmpty || token.isEmpty || token.length > 4096) {
      return bad('Thiếu productId/purchaseToken');
    }
    if (catalog.entitlementOf(productId) == null) {
      return bad('Sản phẩm không hợp lệ: $productId');
    }
    // Token đã gắn tài khoản app KHÁC → từ chối (chống mua 1 lần dùng nhiều
    // tài khoản). Người thật đổi tài khoản → liên hệ hỗ trợ chuyển tay.
    final existing = db.purchaseByToken(token);
    if (existing != null && existing['user_id'] != uid) {
      return bad(
          'Giao dịch này đã gắn với tài khoản XS GO khác. '
          'Hãy đăng nhập đúng tài khoản đã mua, hoặc liên hệ hỗ trợ.',
          code: 409);
    }
    try {
      final state = await applyVerified(uid, productId, token);
      return ok({'status': state, 'owned': db.userEntitlements(uid)});
    } on PurchaseNotFound {
      return bad('Giao dịch không tồn tại trên Google Play', code: 400);
    } catch (e) {
      stderr.writeln('[billing] verify lỗi: $e');
      return bad('Không xác minh được với Google Play, thử lại sau', code: 502);
    }
  });

  // Real-time developer notifications (Pub/Sub push) — gia hạn/hết hạn/hoàn
  // tiền cập nhật NGAY không đợi user mở app. Bật bằng env XSGO_RTDN_TOKEN +
  // trỏ Pub/Sub push về .../billing/google/rtdn?token=<XSGO_RTDN_TOKEN>.
  r.post('/billing/google/rtdn', (Request req) async {
    final secret = Platform.environment['XSGO_RTDN_TOKEN'];
    if (secret == null || secret.isEmpty) return bad('RTDN tắt', code: 404);

    // Ưu tiên HEADER. Secret trong query string bị ghi lại ở access log của
    // Fly, ở mọi proxy trên đường, và ở lịch sử của bất cứ công cụ nào từng
    // gọi thử — nghĩa là nó rò rỉ liên tục mà không ai làm gì sai cả.
    //
    // Vẫn CHẤP NHẬN query string: Pub/Sub đang trỏ vào URL cũ, và tắt nó trước
    // khi Owner kịp đổi cấu hình là làm hỏng đường ghi nhận thanh toán. Khi đã
    // chuyển sang header xong thì đặt XSGO_RTDN_REQUIRE_HEADER=1 để khoá lại.
    final tuHeader = (req.headers['x-rtdn-token'] ?? '').trim();
    final tuQuery = req.url.queryParameters['token'] ?? '';
    final batBuocHeader =
        (Platform.environment['XSGO_RTDN_REQUIRE_HEADER'] ?? '') == '1';
    final hopLe = _constantTimeEquals(tuHeader, secret) ||
        (!batBuocHeader && _constantTimeEquals(tuQuery, secret));
    if (!hopLe) {
      if (tuQuery.isNotEmpty && batBuocHeader) {
        _auditBaoMat('rtdn_query_token_rejected');
      }
      return bad('Sai token', code: 403);
    }
    if (tuQuery.isNotEmpty) {
      // Nhắc mỗi lần còn dùng đường cũ, để việc chuyển đổi không bị quên.
      _auditBaoMat('rtdn_query_token_deprecated');
    }
    try {
      final b = await readJson(req);
      final data = (b['message'] as Map<String, dynamic>?)?['data'] as String?;
      if (data != null) {
        final n = jsonDecode(utf8.decode(base64.decode(data)))
            as Map<String, dynamic>;
        final voided = n['voidedPurchaseNotification'] as Map<String, dynamic>?;
        final token = ((n['subscriptionNotification']
                as Map<String, dynamic>?)?['purchaseToken'] ??
            (n['oneTimeProductNotification']
                as Map<String, dynamic>?)?['purchaseToken'] ??
            voided?['purchaseToken']) as String?;
        final p = token == null ? null : db.purchaseByToken(token);
        if (p != null) {
          final uid = p['user_id'] as int;
          final productId = p['product_id'] as String;
          final entKey = catalog.entitlementOf(productId);
          if (voided != null) {
            // Hoàn tiền/void → thu hồi quyền ngay.
            db.upsertPurchase(
                token: token!,
                userId: uid,
                productId: productId,
                kind: p['kind'] as String,
                state: 'revoked',
                expiryMs: 0);
            if (entKey != null) db.revokeEntitlement(uid, entKey);
          } else if (gplay.enabled) {
            await applyVerified(uid, productId, token!);
          }
        }
      }
    } catch (e) {
      stderr.writeln('[billing] RTDN lỗi: $e');
    }
    // LUÔN 200 — trả lỗi là Pub/Sub retry dồn dập.
    return ok({'ok': true});
  });

  // -------- entitlements của chính mình (app kéo về sau login) --------
  // Đổi tên hiển thị của CHÍNH MÌNH. Không có tham số userId — không tồn tại
  // đường để sửa hồ sơ người khác, nên cũng không có gì để quên kiểm.
  r.post('/me/display-name', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final b = await readJson(req);
    final ten = b['displayName'] as String?;
    if (!db.setDisplayName(uid, ten)) {
      return bad('Tên quá dài (tối đa ${Db.maxDisplayName} ký tự)');
    }
    return ok({'displayName': db.displayName(uid)});
  });

  // Danh sách id video đã thích — client dùng để vẽ tim và lọc.
  r.get('/me/favorites', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok({'videoIds': db.favoriteVideoIds(uid)});
  });

  // Bật/tắt tim. Gọi lại cùng một hướng vẫn ra một kết quả.
  r.post('/me/favorites/<id|[0-9]+>', (Request req, String id) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    if (_limited('fav:u$uid', 120, 60 * 1000)) {
      return bad('Quá nhiều yêu cầu', code: 429);
    }
    final b = await readJson(req);
    final thich = b['favorite'] != false;
    // `setFavorite` từ chối video riêng của NGƯỜI KHÁC — chốt nằm cạnh dữ liệu,
    // không phải ở đây.
    if (!db.setFavorite(uid, int.parse(id), thich)) {
      return bad('Không tìm thấy video', code: 404);
    }
    return ok({'favorite': db.isFavorite(uid, int.parse(id))});
  });

  r.get('/me/entitlements', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    // Subscription đã quá mốc hết hạn ghi nhận → hỏi lại Google (thường là đã
    // GIA HẠN thành công → đẩy mốc mới; không thì quyền tự rơi). Không có RTDN
    // vẫn tự lành theo cách này mỗi lần user mở app.
    if (gplay.enabled) {
      for (final p
          in db.stalePurchasesOf(uid, DateTime.now().millisecondsSinceEpoch)) {
        try {
          await applyVerified(
              uid, p['product_id'] as String, p['purchase_token'] as String);
        } catch (e) {
          stderr.writeln('[billing] re-verify lỗi: $e');
        }
      }
    }
    return ok({'owned': db.userEntitlements(uid)});
  });

  // -------- mời bạn bè (1.0.4) --------
  // Thưởng = MÃ ƯU ĐÃI CỦA STORE (Apple offer code / Google Play promo code),
  // không mở Premium trong app — đúng App Store Guideline 3.1.1.
  String nenTang(Object? v) {
    final s = '${v ?? ''}'.toLowerCase();
    return kNenTangThuong.contains(s) ? s : '';
  }

  Map<String, dynamic> referralView(int uid, String platform) {
    final u = db.userById(uid);
    final tuoi = DateTime.now().millisecondsSinceEpoch -
        ((u?['created_at'] as int?) ?? 0);
    final daNhap = db.referralClaimed(uid);
    return {
      'code': db.referralCodeOf(uid, platform: platform),
      'invited': db.referralInvitedCount(uid),
      'rewarded': db.referralRewardedCount(uid),
      'maxInvites': kSoBanMoiToiDa,
      'rewardDays': kNgayThuongMoi,
      'claimed': daNhap,
      'canClaim': !daNhap && tuoi <= kTuoiTaiKhoanMoiNgay * 86400000,
      // code rỗng = đang chờ admin nạp thêm mã vào kho.
      'rewards': db.referralRewardsOf(uid),
    };
  }

  r.get('/referral/me', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok(referralView(
        uid, nenTang(req.url.queryParameters['platform'])));
  });

  r.post('/referral/claim', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    // Chặn dò mã: 10 lần / giờ / tài khoản.
    if (_limited('refclaim:u$uid', 10, 60 * 60 * 1000)) {
      return bad('Quá nhiều yêu cầu', code: 429, extra: {'code': 'rate'});
    }
    final b = await readJson(req);
    final ma = (b['code'] ?? '').toString();
    final may = (b['deviceId'] ?? '').toString().trim();
    if (ma.trim().isEmpty || ma.length > 32) {
      return bad('Mã không hợp lệ', extra: {'code': 'invalid'});
    }
    if (may.length < 8 || may.length > 128) {
      return bad('Thiếu mã máy', extra: {'code': 'device'});
    }
    final p = nenTang(b['platform']);
    final loi = db.claimReferral(
        uid, ma, may, p, DateTime.now().millisecondsSinceEpoch);
    if (loi != null) return bad('Không dùng được mã', extra: {'code': loi});
    return ok(referralView(uid, p));
  });

  // App gọi mỗi khi học xong một bài; chỉ lần ĐẦU của người được mời mới
  // sinh thưởng (gọi lại vô hại).
  r.post('/referral/lesson-done', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    if (_limited('reflesson:u$uid', 30, 60 * 60 * 1000)) {
      return bad('Quá nhiều yêu cầu', code: 429);
    }
    final b = await readJson(req);
    final p = nenTang(b['platform']);
    final moi = db.rewardReferralOnFirstLesson(
        uid, p, DateTime.now().millisecondsSinceEpoch);
    return ok({...referralView(uid, p), 'justRewarded': moi});
  });

  // -------- quota XEM video Free (3h/tháng) --------
  Map<String, dynamic> videoQuotaFor(int uid) {
    final owned = db.userEntitlements(uid);
    final unlimited = hasVideoPremium(owned);
    final limit = cfgInt('video_free_month_sec', 10800); // 3 giờ
    final used = db.videoUsedSec(uid, videoPeriodKey());
    return {
      'unlimited': unlimited,
      'limitSec': limit,
      'usedSec': used,
      'remainingSec': unlimited ? -1 : (limit - used).clamp(0, limit),
      'enforced': sellingEnabled(),
    };
  }

  r.get('/me/video-quota', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    return ok(videoQuotaFor(uid));
  });

  // App báo số giây VỪA XEM THÊM (chỉ đếm lúc đang phát, không đếm pause).
  // Server là sổ cái: restart app/đổi máy không reset được quota.
  r.post('/me/video-usage', (Request req) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    // Flush mỗi ≥30s → 120 lần/giờ là quá đủ; chặn spam làm phình DB.
    if (_limited('vu:u$uid', 240, 3600 * 1000)) {
      return bad('Quá nhiều yêu cầu', code: 429);
    }
    final b = await readJson(req);
    // Kẹp mỗi lần báo tối đa 10 phút — client flush 30s/lần, delta lớn hơn
    // nghĩa là bịa số liệu.
    final delta = ((b['deltaSec'] as num?)?.toInt() ?? 0).clamp(0, 600);
    if (delta > 0 && !hasVideoPremium(db.userEntitlements(uid))) {
      db.addVideoUsage(uid, videoPeriodKey(), delta);
    }
    return ok(videoQuotaFor(uid));
  });

  // Người dùng TỰ XOÁ tài khoản của mình + toàn bộ dữ liệu (App Store 5.1.1v
  // bắt buộc app có đăng ký phải cho xoá tài khoản ngay trong app).
  r.delete('/me', (Request req) {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    db.deleteUser(
        uid); // ON DELETE CASCADE xoá luôn progress/vocab/entitlements
    return ok({'ok': true});
  });

  // -------- config CÔNG KHAI (app đọc, không cần đăng nhập) --------
  // Chỉ trả các key an toàn để hiển thị/áp dụng trong app; admin đặt ở /admin/config.
  const publicConfigKeys = {
    'freePreview',
    'announce',
    'announce_my', // thông báo riêng cho từng ngôn ngữ (rỗng → dùng 'announce')
    'announce_id',
    'announce_ne',
    // Bản iOS của bốn khoá trên.
    //
    // Thiếu chúng ở đây là lỗi IM LẶNG tệ nhất loại: Admin trên iOS GHI
    // `announce_ios`, app trên iOS ĐỌC `announce_ios`, cả hai đầu đều đúng —
    // nhưng `/config` lọc theo danh sách này nên giá trị nằm yên trong DB mãi
    // mãi. Sếp viết thông báo, thấy "Đã lưu ✓", không học viên nào nhận được.
    //
    // Android thoát vì nó ghi KÈM khoá không hậu tố và app có đường lùi về
    // đó; iOS chỉ đọc đúng một khoá, không có đường lùi, nên chết hẳn.
    'announce_ios',
    'announce_my_ios',
    'announce_id_ios',
    'announce_ne_ios',
    'bjtPrice',
    'tokuteiPrice', // giá khóa Tokutei hiển thị ở màn mua (rỗng → mặc định)
    'saleBadge', // nhãn khuyến mãi ở màn mua, vd "🔥 Sale 8/8 · giảm 50%"
    'premium_enabled',
    'selling_enabled', // công tắc bán hàng server (đồng bộ kSellingEnabled app)
    'selling_enabled_ios', // công tắc bán hàng StoreKit 2 cho iOS Build 9
    ...kMucBan, // công tắc riêng từng mục bán — xem `mucDangBan`
    ...khoaCauHinhCongKhai,
    ...khoaXemThuCongKhai,
  };
  r.get('/config', (Request req) {
    final all = db.allConfig();
    final pub = <String, String>{
      for (final e in all.entries)
        if (publicConfigKeys.contains(e.key)) e.key: e.value,
    };
    // `ads` là cấu hình ĐÃ DỰNG SẴN: app không phải tự ghép chín khoá rời rồi
    // tự đoán mặc định — nơi nào tự đoán là nơi ấy đoán khác chỗ khác.
    return ok({
      'config': pub,
      'ads': cauHinhQuangCao(db),
      'tokuteiPreview': cauHinhXemThu(db),
    });
  });

  // -------- phản hồi người dùng (gửi được kể cả chưa đăng nhập) --------
  r.post('/feedback', (Request req) async {
    // Chống spam đầy DB (route mở cho cả khách).
    if (_limited('fb:${_clientIp(req)}', 5, 3600 * 1000)) {
      return bad('Gửi nhiều quá, thử lại sau', code: 429);
    }
    final b = await readJson(req);
    final message = ((b['message'] as String?) ?? '').trim();
    if (message.isEmpty) return bad('Nội dung phản hồi trống');
    if (message.length > 4000) return bad('Nội dung quá dài');
    final uid = authUserId(req); // null nếu khách
    db.addFeedback(
      userId: uid,
      email: ((b['email'] as String?) ?? '').trim(),
      category: ((b['category'] as String?) ?? '').trim(),
      message: message,
    );
    return ok({'ok': true});
  });

  // ======== ADMIN (chỉ tài khoản role=admin) ========
  //
  // ⚠️ 22/08/2026 — SỰ CỐ BẢO MẬT ĐÃ VÁ: commit 58c52fa ("point flutter to
  // local backend") đã đổi hàm này thành `=> null` cho tiện chạy máy nhà, rồi
  // commit luôn lên production. Hậu quả: 32 route /admin/* (kể cả xoá video
  // hàng loạt, đổi config, cấp quyền) chạy KHÔNG CẦN ĐĂNG NHẬP suốt từ đó.
  // Khôi phục đúng bản gốc. Đừng bao giờ tắt hàm này để tiện dev —
  // dùng biến môi trường ở máy local nếu cần.
  Response? adminGuard(Request req) =>
      adminUser(req) == null ? bad('Chỉ dành cho admin', code: 403) : null;

  /// Ghi vào nhật ký thao tác, kèm AI làm.
  ///
  /// Từ lúc có hơn một admin, "video này ai xoá" là câu hỏi sẽ được hỏi — và
  /// tốt nhất là trả lời được TRƯỚC khi ai đó hỏi. Chỉ gắn vào việc KHÔNG lùi
  /// lại được hoặc đổi quyền; gắn vào mọi thao tác thì nhật ký thành tiếng ồn
  /// và không ai đọc nữa.
  void nhatKy(Request req, String hanhDong,
      {String doiTuong = '', String chiTiet = ''}) {
    final u = adminUser(req);
    db.ghiNhatKy(hanhDong,
        adminId: u?['id'] as int?,
        email: '${u?['email'] ?? ''}',
        doiTuong: doiTuong,
        chiTiet: chiTiet);
  }

  r.get('/admin/stats', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok(db.adminStats());
  });

  // Admin nạp kho mã store: {platform: ios|android, codes: "mã1\nmã2" | [..]}.
  // Chấp nhận dán thẳng nội dung CSV (cột đầu là mã, bỏ dòng tiêu đề).
  r.post('/admin/referral/codes', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req, tranByte: 2 * 1024 * 1024);
    final p = nenTang(b['platform']);
    if (p.isEmpty) return bad('platform phải là ios hoặc android');
    final raw = b['codes'];
    final dong = raw is List
        ? raw.map((e) => '$e')
        : '${raw ?? ''}'.split(RegExp(r'[\r\n]+'));
    final ma = dong
        .map((l) => l.split(',').first.trim().replaceAll('"', ''))
        .where((c) => RegExp(r'^[A-Za-z0-9]{6,40}$').hasMatch(c))
        .toList();
    final them = db.addRewardCodes(p, ma);
    nhatKy(req, 'nap_ma_thuong', doiTuong: p, chiTiet: '$them mã');
    return ok({'added': them, 'stats': db.referralAdminStats()});
  });

  r.get('/admin/referral/stats', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok(db.referralAdminStats());
  });

  // -------- Xác thực lại cho thao tác nhạy cảm --------
  //
  // "Đã đăng nhập" không đủ cho những việc không lùi lại được. Token admin
  // sống 12 tiếng; trong 12 tiếng đó máy có thể bị mượn, bị để mở, hoặc token
  // bị chép đi. Nên các việc nặng đòi chứng minh lại — nhưng đòi mật khẩu ở
  // MỖI lần publish thì người ta sẽ tìm cách đi vòng, nên dùng CỬA SỔ: xác
  // nhận một lần, giá trị trong ít phút.
  final _reauthLuc = <int, int>{};

  /// Cửa sổ 10 phút: đủ để duyệt một loạt video, ngắn hơn nhiều so với một
  /// buổi ngồi máy.
  const reauthWindowMs = 10 * 60 * 1000;

  bool _reauthConHan(int uid) {
    final t = _reauthLuc[uid];
    return t != null &&
        DateTime.now().millisecondsSinceEpoch - t < reauthWindowMs;
  }

  Response? requireReauth(Request req) {
    final u = adminUser(req);
    if (u == null) return bad('Chỉ dành cho admin', code: 403);
    if (_reauthConHan(u['id'] as int)) return null;
    return bad('Cần xác thực lại trước khi làm việc này',
        code: 403, extra: {'code': 'REAUTH_REQUIRED'});
  }

  r.post('/admin/reauth', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final me = adminUser(req)!;
    final uid = me['id'] as int;
    if (_limited('reauth:$uid', 10, 15 * 60 * 1000)) {
      return bad('Thử lại sau ít phút', code: 429);
    }
    final b = await readJson(req);
    if (!verifyPassword((b['password'] as String?) ?? '',
        me['password'] as String)) {
      _auditBaoMat('reauth_failed', userId: uid);
      return bad('Sai mật khẩu', code: 401);
    }
    // Đã bật MFA thì đòi luôn mã — xác thực lại mà yếu hơn lúc đăng nhập thì
    // nó thành cửa sau.
    if (db.mfaEnabled(uid)) {
      final otp = ((b['otp'] as String?) ?? '').trim();
      if (!(db.verifyMfa(uid, otp) || db.useRecoveryCode(uid, otp))) {
        _auditBaoMat('reauth_failed', userId: uid);
        return bad('Cần mã xác thực hai lớp', code: 401);
      }
    }
    _reauthLuc[uid] = DateTime.now().millisecondsSinceEpoch;
    _auditBaoMat('reauth_ok', userId: uid);
    return ok({'ok': true, 'validMs': reauthWindowMs});
  });

  // -------- Đặt lại mật khẩu --------
  //
  // ⚠️ CHƯA DÙNG ĐƯỢC: hệ thống KHÔNG có đường gửi email (không SMTP, không
  // nhà cung cấp nào). Cơ chế bên dưới đã xong và đã kiểm, nhưng token không
  // có cách nào tới tay người dùng. Nên route fail-closed bằng 503 thay vì trả
  // 200 "đã gửi thư" — nói dối người đang cuống vì mất mật khẩu là tệ hơn nói
  // thẳng là chưa làm được. Đặt XSGO_RESET_DELIVERY khi đã có kênh gửi.

  r.post('/auth/password/forgot', (Request req) async {
    final b = await readJson(req);
    final email = ((b['email'] as String?) ?? '').trim().toLowerCase();
    // Giới hạn theo IP VÀ theo email — chống cả quét hàng loạt lẫn nhắm một người.
    if (_limited('reset:${_clientIp(req)}', 5, 3600 * 1000) ||
        _limited('resetmail:$email', 3, 3600 * 1000)) {
      return bad('Thử lại sau ít phút', code: 429);
    }
    if ((Platform.environment['XSGO_RESET_DELIVERY'] ?? '').isEmpty) {
      return bad('Chức năng đặt lại mật khẩu chưa mở. Liên hệ hỗ trợ.',
          code: 503);
    }
    final u = db.userByEmail(email);
    if (u != null) {
      final token = db.createPasswordReset(u['id'] as int);
      _auditBaoMat('password_reset_requested', userId: u['id'] as int);
      // TODO(kênh gửi): gửi `token` qua email. TUYỆT ĐỐI không ghi log nó.
      unawaited(Future.value(token));
    }
    // Trả y hệt nhau dù email có tồn tại hay không — nếu khác nhau thì đây
    // thành công cụ dò xem ai có tài khoản.
    return ok({'ok': true});
  });

  r.post('/auth/password/reset', (Request req) async {
    if (_limited('resetdo:${_clientIp(req)}', 10, 3600 * 1000)) {
      return bad('Thử lại sau ít phút', code: 429);
    }
    final b = await readJson(req);
    final token = ((b['token'] as String?) ?? '').trim();
    final mk = (b['password'] as String?) ?? '';
    if (mk.length < 8) return bad('Mật khẩu phải từ 8 ký tự');
    final uid = db.consumePasswordReset(token, hashPassword(mk));
    if (uid == null) return bad('Liên kết đã hết hạn hoặc đã dùng', code: 400);
    _auditBaoMat('password_reset_done', userId: uid);
    // Phiên cũ đã bị thu hồi trong `consumePasswordReset` — người dùng đăng
    // nhập lại bằng mật khẩu mới.
    return ok({'ok': true});
  });

  // -------- MFA cho admin --------
  //
  // Ghi danh chia HAI BƯỚC. Bật ngay lúc cấp secret thì một cái QR quét hỏng
  // hay một đồng hồ lệch giờ sẽ khoá Owner ra khỏi chính hệ thống của mình,
  // và cách sửa duy nhất là mở DB production lúc nửa đêm.

  /// Bước 1: cấp secret + URI để dựng QR. CHƯA bật gì.
  /// Đòi nhập lại mật khẩu — chỉ "đang đăng nhập" là chưa đủ cho việc này.
  r.post('/admin/mfa/enroll', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final me = adminUser(req)!;
    final b = await readJson(req);
    if (!verifyPassword((b['password'] as String?) ?? '',
        me['password'] as String)) {
      return bad('Sai mật khẩu', code: 401);
    }
    final secret = db.beginMfaEnrollment(me['id'] as int);
    _auditBaoMat('mfa_enroll_begin', userId: me['id'] as int);
    // Secret ĐI RA ĐÂY một lần duy nhất, cho người dùng quét. Không ghi log.
    return ok({
      'secret': secret,
      'uri': totpUri(secret: secret, account: me['email'] as String),
    });
  });

  /// Bước 2: chứng minh đọc được mã. Bật MFA và trả bộ mã khôi phục.
  r.post('/admin/mfa/confirm', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final me = adminUser(req)!;
    final b = await readJson(req);
    final uid = me['id'] as int;
    if (!db.confirmMfaEnrollment(uid, ((b['otp'] as String?) ?? '').trim())) {
      return bad('Mã không đúng — chưa bật MFA', code: 400);
    }
    final codes = db.issueRecoveryCodes(uid);
    _auditBaoMat('mfa_enabled', userId: uid);
    // Mã khôi phục hiện MỘT LẦN duy nhất; DB chỉ giữ bản băm.
    return ok({'enabled': true, 'recoveryCodes': codes});
  });

  /// Tắt MFA — đòi CẢ mật khẩu LẪN một mã hợp lệ.
  r.post('/admin/mfa/disable', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final me = adminUser(req)!;
    final b = await readJson(req);
    final uid = me['id'] as int;
    if (!verifyPassword((b['password'] as String?) ?? '',
        me['password'] as String)) {
      return bad('Sai mật khẩu', code: 401);
    }
    final otp = ((b['otp'] as String?) ?? '').trim();
    if (db.mfaEnabled(uid) &&
        !(db.verifyMfa(uid, otp) || db.useRecoveryCode(uid, otp))) {
      return bad('Cần mã xác thực hợp lệ để tắt', code: 401);
    }
    db.disableMfa(uid);
    _auditBaoMat('mfa_disabled', userId: uid);
    return ok({'enabled': false});
  });

  /// Xem trạng thái MFA của chính mình.
  r.get('/admin/mfa', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    final me = adminUser(req)!;
    return ok({
      'enabled': db.mfaEnabled(me['id'] as int),
      'recoveryCodesLeft': db.recoveryCodeHashes(me['id'] as int).length,
    });
  });

  // Admin ép một tài khoản đăng xuất khỏi mọi thiết bị — dùng khi máy bị mất
  // hoặc nghi token bị lộ. Khác `disabled`: tài khoản vẫn đăng nhập lại được.
  r.post('/admin/users/<id|[0-9]+>/revoke-sessions', (Request req, String id) {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    final uid = int.parse(id);
    if (db.userById(uid) == null) return bad('Không tìm thấy', code: 404);
    final ver = db.revokeSessions(uid);
    return ok({'ok': true, 'tokenVersion': ver});
  });

  r.get('/admin/users', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    final q = req.url.queryParameters['q'];
    final users = db.adminUsers(q: q).map((u) => {
          'id': u['id'],
          'email': u['email'],
          'nativeLang': u['native_lang'],
          'level': u['level'],
          'provider': u['provider'],
          'role': u['role'],
          'disabled': (u['disabled'] as int? ?? 0) == 1,
          'createdAt': u['created_at'],
          'totalWords': u['total_words'],
          'streak': u['streak'],
          'vocabCount': u['vocab_count'],
          'courses': ((u['courses'] as String?) ?? '')
              .split(',')
              .where((s) => s.isNotEmpty)
              .toList(),
        });
    return ok({'users': users.toList()});
  });

  r.post('/admin/users/<id|[0-9]+>', (Request req, String id) async {
    final me = adminUser(req);
    if (me == null) return bad('Chỉ dành cho admin', code: 403);
    final uid = int.parse(id);
    if (db.userById(uid) == null) return bad('Không tìm thấy user', code: 404);
    final b = await readJson(req);
    if (b['level'] != null) db.setUserLevel(uid, b['level'] as String);
    if (b['role'] != null) {
      // Không cho tự hạ quyền chính mình (tránh khoá cửa admin cuối).
      if (uid == me['id'] && b['role'] != 'admin') {
        return bad('Không thể tự bỏ quyền admin của chính mình');
      }
      // Đổi quyền là việc phải truy ngược được. Ghi TRƯỚC khi đổi, để dù
      // thao tác sau đó hỏng thì vẫn còn dấu vết ai đã thử.
      nhatKy(req, 'doi_quyen',
          doiTuong: 'user/$uid', chiTiet: 'role → ${b['role']}');
      db.setRole(uid, b['role'] as String);
    }
    if (b['disabled'] != null) {
      if (uid == me['id'] && b['disabled'] == true) {
        return bad('Không thể tự khoá tài khoản của mình');
      }
      nhatKy(req, b['disabled'] == true ? 'khoa_tai_khoan' : 'mo_tai_khoan',
          doiTuong: 'user/$uid');
      db.setUserDisabled(uid, b['disabled'] as bool);
    }
    return ok({'ok': true});
  });

  r.post('/admin/users/<id|[0-9]+>/entitlement',
      (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    final uid = int.parse(id);
    if (db.userById(uid) == null) return bad('Không tìm thấy user', code: 404);
    final b = await readJson(req);
    final course = (b['course'] as String?)?.trim();
    if (course == null || course.isEmpty) return bad('Thiếu course');
    // Cấp/gỡ quyền là việc đụng tới thứ người ta TRẢ TIỀN để có. Phải truy
    // ngược được ai cấp, cho ai, khoá nào.
    final cap = b['grant'] != false;
    nhatKy(req, cap ? 'cap_quyen' : 'go_quyen',
        doiTuong: 'user/$uid', chiTiet: course);
    if (cap) {
      db.grantEntitlement(uid, course);
    } else {
      db.revokeEntitlement(uid, course);
    }
    return ok({'owned': db.userEntitlements(uid)});
  });

  // Cấp/gỡ Premium cho user (comp tay, hoặc sau này IAP verify gọi vào đây).
  // body: {plan: 'month'|'year'|'lifetime'|'revoke'}
  r.post('/admin/users/<id|[0-9]+>/premium', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    final uid = int.parse(id);
    if (db.userById(uid) == null) return bad('Không tìm thấy user', code: 404);
    final b = await readJson(req);
    final plan = (b['plan'] as String?) ?? 'month';
    final now = DateTime.now();
    int until;
    switch (plan) {
      case 'revoke':
        until = 0;
        break;
      case 'lifetime':
        until = premiumLifetime;
        break;
      case 'year':
        until = now.add(const Duration(days: 365)).millisecondsSinceEpoch;
        break;
      default: // month
        until = now.add(const Duration(days: 30)).millisecondsSinceEpoch;
    }
    db.setPremiumUntil(uid, until);
    return ok(planFor(uid));
  });

  r.delete('/admin/users/<id|[0-9]+>', (Request req, String id) {
    final me = adminUser(req);
    if (me == null) return bad('Chỉ dành cho admin', code: 403);
    final uid = int.parse(id);
    if (uid == me['id']) return bad('Không thể tự xoá tài khoản của mình');
    db.deleteUser(uid);
    return ok({'ok': true});
  });

  r.get('/admin/config', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    return ok({'config': db.allConfig()});
  });

  r.post('/admin/config', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    final b = await readJson(req);
    final cfg = b['config'];
    if (cfg is Map) {
      cfg.forEach((k, v) => db.setConfig(k.toString(), v.toString()));
    } else if (b['key'] != null) {
      db.setConfig(b['key'].toString(), (b['value'] ?? '').toString());
    }
    return ok({'config': db.allConfig()});
  });

  // -------- ADMIN: video & danh sách phát --------
  Map<String, dynamic> videoJson(Map<String, dynamic> v) => {
        'id': v['id'],
        'title': v['title'],
        'channel': v['channel'],
        'level': v['level'],
        'color': v['color'],
        'youtubeId': v['youtube_id'],
        'durationMs': v['duration_ms'],
        'isOfficial': (v['is_official'] as int? ?? 0) == 1,
        'hidden': (v['hidden'] as int? ?? 0) == 1,
        // Ba cờ mục Trang chủ. Máy chủ NHẬN chúng ở route sửa từ lâu nhưng
        // không TRẢ lại, nên Admin không có cách nào biết video đang ở mục
        // nào — một cái công tắc không đọc được trạng thái thì bấm là đoán.
        'featured': (v['is_featured'] as int? ?? 0) == 1,
        'anime': (v['is_anime'] as int? ?? 0) == 1,
        'discovery': (v['is_discovery'] as int? ?? 0) == 1,
        // Câu giữ chỗ KHÔNG tính. Trước 30/8 chỗ này là `sc > 0`, mà `sc`
        // đếm cả câu giữ chỗ — nên mọi video đều báo "đã có phụ đề" và nhánh
        // "Chưa có phụ đề" ở trang admin không bao giờ hiện ra.
        'hasSubs': (v['hasRealSubs'] as num? ?? 0) > 0,
        'sentenceCount': v['sc'],
        'status': v['status'],
        'errorReason': v['error_reason'],
        'subsSource': v['subs_source'],
        'publishedAt': v['published_at'],
        'wordTimingStatus': v['word_timing_status'],
        'furiganaStatus': v['furigana_status'],
        'transViStatus': v['trans_vi_status'],
        'transIdStatus': v['trans_id_status'],
        'transMyStatus': v['trans_my_status'],
        'transNeStatus': v['trans_ne_status'],
      };

  // Liệt kê video CHÍNH THỨC (video user là riêng tư, không cần kiểm duyệt).
  // Video CÔNG KHAI mới được duyệt. Rỗng cho tới khi admin duyệt qua hàng đợi —
  // 96 video cũ không có mốc, và thà mục này ngắn còn hơn xếp sai bằng mốc bịa.
  r.get('/videos/recent', (Request req) {
    final list = db.recentlyPublished().map(videoJson).toList();
    return ok({'videos': list});
  });

  // "Xem nhiều nhất" — gộp toàn cục theo SỐ NGƯỜI xem.
  //
  // Công khai như `/videos/recent`: không có gì riêng tư trong danh sách này
  // vì bộ lọc đã loại video có chủ ngay trong truy vấn.
  /// Mục ANIME của Trang chủ.
  ///
  /// Không có mục này thì cờ `is_anime` chỉ là một cột chết: Admin bật được
  /// mà app không bao giờ thấy. Rỗng ⇒ app TỰ ẨN cả mục, không để lại khoảng
  /// trống (mục 24 sếp đặt 7/9).
  r.get('/videos/anime', (Request req) {
    final n = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 20;
    return ok({
      'videos': db.videoAnime(gioiHan: n.clamp(1, 50)).map(videoJson).toList(),
    });
  });

  r.get('/videos/popular', (Request req) {
    final n = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 10;
    final list = db
        .videoXemNhieuNhat(gioiHan: n.clamp(1, 50))
        .map(videoJson)
        .toList();
    return ok({'videos': list});
  });

  r.get('/admin/videos', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    final q = req.url.queryParameters['q'];
    return ok({'videos': db.adminVideos(q: q).map(videoJson).toList()});
  });

  /// TOÀN CẢNH điều hành: một cửa duy nhất cho Admin > Video.
  ///
  /// Gộp thành MỘT read-model thay vì để máy khách ghép hai chục lời gọi:
  /// mỗi lời gọi là một vòng mạng, và Admin chạy trên iPhone qua 4G.
  ///
  /// CHỈ admin. Worker không cần bảng điều hành, nên không mở cho token worker.
  r.get('/admin/videos/ops', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    final p = req.url.queryParameters;
    final t0 = DateTime.now();
    // MỘT lượt quét cho cả bảng đếm lẫn danh sách. Lọc/tìm/phân trang làm sau
    // trong bộ nhớ: bảng đếm phải nói về TOÀN BỘ thư viện, không phải về trang
    // đang xem — nếu không thì bấm lọc xong con số lại đổi theo, và sếp không
    // còn biết nhà máy đang có bao nhiêu việc.
    final tatCa = db.opsVideos();
    final tomTat = db.opsTomTat(tatCa);

    final nhom = p['nhom'];
    var ds = (nhom == null || nhom.isEmpty || nhom == 'TAT_CA')
        ? tatCa
        : nhom == 'DA_GHIM'
            ? tatCa.where((v) => v['pinned'] == true).toList()
            : tatCa.where((v) => v['nhom'] == nhom).toList();

    final q = (p['q'] ?? '').trim().toLowerCase();
    if (q.isNotEmpty) {
      ds = ds.where((v) {
        final t = ((v['title'] as String?) ?? '').toLowerCase();
        final y = ((v['youtubeId'] as String?) ?? '').toLowerCase();
        return t.contains(q) || y.contains(q) || '${v['id']}' == q;
      }).toList();
    }
    final tongLoc = ds.length;
    final boQua = int.tryParse(p['offset'] ?? '')?.clamp(0, 1 << 30) ?? 0;
    final gioiHan = int.tryParse(p['limit'] ?? '')?.clamp(1, 1000);
    if (boQua > 0) ds = ds.skip(boQua).toList();
    if (gioiHan != null) ds = ds.take(gioiHan).toList();

    return ok({
      'tomTat': tomTat,
      'videos': ds,
      'tongLoc': tongLoc,
      'msTinh': DateTime.now().difference(t0).inMilliseconds,
    });
  });

  /// Ghim / bỏ ghim video trong Admin. CHỈ admin — worker không đụng vào.
  r.post('/admin/videos/<id|[0-9]+>/pin', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final ghim = b['pinned'] == true;
    if (!db.ghimVideo(int.parse(id), ghim)) {
      return bad('Không tìm thấy video', code: 404);
    }
    return ok({'videoId': int.parse(id), 'pinned': ghim});
  });

  /// Sắp lại thứ tự nhóm đã ghim (sếp kéo-thả). CHỈ admin.
  r.post('/admin/videos/pin-order', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final ds = b['ids'];
    if (ds is! List) return bad('Thiếu danh sách ids');
    final ids = <int>[];
    for (final x in ds) {
      final n = x is num ? x.toInt() : int.tryParse('$x');
      if (n == null) return bad('ids phải là số');
      ids.add(n);
    }
    final loi = db.sapXepGhim(ids);
    if (loi != null) return bad(loi);
    return ok({'ids': ids});
  });

  // Admin đăng video CHÍNH THỨC (owner null, is_official=1) → cả app thấy.
  r.post('/admin/videos', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final raw = ((b['youtube'] as String?) ?? '').trim();
    final m = RegExp(
            r'(?:youtu\.be/|watch\?v=|/embed/|/shorts/|^)([A-Za-z0-9_-]{11})(?:[?&#]|$)')
        .firstMatch(raw);
    if (m == null) return bad('Link/ID YouTube không hợp lệ');
    final ytId = m.group(1)!;
    final title = ((b['title'] as String?) ?? '').trim();
    if (title.isEmpty) return bad('Thiếu tiêu đề');
    final level = ((b['level'] as String?) ?? 'N5').trim();
    final tinYt = await ytInfo(ytId);
    final embeddable = tinYt.ok;
    if (embeddable == false) {
      return bad(
          'Video này không cho phép nhúng (private hoặc chủ kênh tắt nhúng). '
          'Hãy chọn video khác cho phép phát ngoài YouTube.',
          code: 422);
    }
    final id = db.createVideo(
      title: title,
      channel: (b['channel'] as String?)?.trim().isNotEmpty == true
          ? (b['channel'] as String).trim()
          : 'XS GO',
      level: level,
      youtubeId: ytId,
      ownerUserId: null,
      official: true,
    );
    // Cờ mục Trang chủ gửi kèm lúc đăng.
    //
    // Sếp báo 20/9: "khi a đăng thì có mục đăng vào anime nữa". Trước đây ba
    // cờ này chỉ bật được ở route SỬA, nên đăng một tập anime là hai việc —
    // đăng, rồi đi tìm lại video vừa đăng để bật cờ. Dùng đúng `datMucTrangChu`
    // của route sửa chứ không viết lối ghi thứ hai: hai lối ghi cho một cột
    // là hai chỗ để lệch nhau.
    if (b['featured'] != null || b['anime'] != null || b['discovery'] != null) {
      db.datMucTrangChu(id,
          featured: b['featured'] as bool?,
          anime: b['anime'] as bool?,
          discovery: b['discovery'] as bool?);
    }
    // Gắn vào playlist nếu có chỉ định.
    final pid = b['playlistId'];
    if (pid is int && db.playlistExists(pid)) {
      db.addVideoToPlaylist(pid, id);
    }
    // Kèm cảnh báo khoá vùng để Admin nói được NGAY, lúc sếp còn nhớ mình
    // vừa dán link nào. Biết sau ba ngày thì phải đi tìm lại video.
    final canh = canhBaoVung(tinYt.nuoc);
    return ok({
      ...videoJson(db.video(id)!),
      if (canh != null) 'canhBaoVung': canh,
    });
  });

  // THÊM NHANH hàng loạt: dán 1 đoạn text chứa nhiều link video YouTube
  // và/hoặc link playlist — server tự nhận diện, tự lấy TIÊU ĐỀ + KÊNH qua
  // oEmbed, kiểm tra nhúng được, bỏ trùng, rồi thêm tất cả (official).
  // body: {text, level?, playlistId?} → {added:[{id,youtubeId,title}...],
  //        skipped:[{youtubeId?,item?,reason}...]}
  r.post('/admin/videos/bulk', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final text = ((b['text'] as String?) ?? '').trim();
    if (text.isEmpty) return bad('Dán ít nhất 1 link YouTube');
    if (text.length > 20000) return bad('Nội dung dán quá dài');
    final level = ((b['level'] as String?) ?? 'N5').trim();
    final coCo =
        b['featured'] != null || b['anime'] != null || b['discovery'] != null;
    final pid = b['playlistId'];

    final videoRe = RegExp(
        r'(?:youtu\.be/|watch\?v=|/embed/|/shorts/|/live/)([A-Za-z0-9_-]{11})');
    final bareIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');
    final playlistRe = RegExp(r'[?&]list=([A-Za-z0-9_-]{10,})');

    final ids = <String>[]; // giữ thứ tự dán
    final skipped = <Map<String, dynamic>>[];
    void addId(String id) {
      if (!ids.contains(id)) ids.add(id);
    }

    // Tách theo dòng/khoảng trắng/phẩy — mỗi token 1 link hoặc 1 ID.
    for (final tokRaw in text.split(RegExp(r'[\s,]+'))) {
      final tok = tokRaw.trim();
      if (tok.isEmpty) continue;
      final vm = videoRe.firstMatch(tok);
      if (vm != null) {
        addId(vm.group(1)!);
        continue; // link watch?v=..&list=.. → ưu tiên video, không kéo cả list
      }
      final pm = playlistRe.firstMatch(tok);
      if (pm != null) {
        // Link playlist thuần → kéo toàn bộ video trong đó (cần API key).
        try {
          final listIds = await _playlistVideoIds(pm.group(1)!);
          if (listIds == null) {
            skipped.add({
              'item': tok,
              'reason':
                  'Nhập playlist cần đặt YOUTUBE_API_KEY trên server (Google Cloud → YouTube Data API v3)'
            });
          } else if (listIds.isEmpty) {
            skipped.add(
                {'item': tok, 'reason': 'Playlist rỗng hoặc không đọc được'});
          } else {
            listIds.forEach(addId);
          }
        } catch (e) {
          skipped.add({'item': tok, 'reason': '$e'});
        }
        continue;
      }
      if (bareIdRe.hasMatch(tok)) {
        addId(tok);
        continue;
      }
      skipped.add({'item': tok, 'reason': 'Không nhận diện được link/ID'});
    }
    if (ids.length > 200) {
      skipped.add({
        'item': '...',
        'reason': 'Chỉ nhận tối đa 200 video/lần — phần dư bị bỏ'
      });
      ids.removeRange(200, ids.length);
    }

    // Lấy metadata + thêm — chạy song song từng nhóm 6 cho nhanh.
    final added = <Map<String, dynamic>>[];
    for (var i = 0; i < ids.length; i += 6) {
      final chunk = ids.sublist(i, i + 6 > ids.length ? ids.length : i + 6);
      await Future.wait(chunk.map((ytId) async {
        if (db.officialVideoExists(ytId)) {
          skipped.add({'youtubeId': ytId, 'reason': 'Đã có trong thư viện'});
          return;
        }
        final info = await ytInfo(ytId);
        if (info.ok == false) {
          skipped.add({
            'youtubeId': ytId,
            'reason': 'Không nhúng được (private/tắt embed)'
          });
          return;
        }
        final title = (info.title?.isNotEmpty == true) ? info.title! : ytId;
        final id = db.createVideo(
          title: title,
          channel: (info.author?.isNotEmpty == true) ? info.author! : 'XS GO',
          level: level,
          youtubeId: ytId,
          ownerUserId: null,
          official: true,
        );
        // Cờ mục Trang chủ áp cho CẢ LÔ.
        //
        // Một bộ anime là một loạt tập, và đăng loạt là đường tự nhiên để
        // thêm chúng. Không có cờ ở đây thì đăng 24 tập là 24 lượt đi tìm
        // lại video vừa đăng để bật cờ từng cái.
        if (coCo) {
          db.datMucTrangChu(id,
              featured: b['featured'] as bool?,
              anime: b['anime'] as bool?,
              discovery: b['discovery'] as bool?);
        }
        if (pid is int && db.playlistExists(pid)) {
          db.addVideoToPlaylist(pid, id);
        }
        final canh = canhBaoVung(info.nuoc);
        added.add({
          'id': id,
          'youtubeId': ytId,
          'title': title,
          if (canh != null) 'canhBaoVung': canh,
        });
      }));
    }
    return ok({'added': added, 'skipped': skipped});
  });

  // Sửa video (tiêu đề/level/official/ẩn) — áp cho MỌI video.
  r.post('/admin/videos/<id|[0-9]+>', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    db.adminUpdateVideo(vid,
        title: b['title'] as String?,
        channel: b['channel'] as String?,
        level: b['level'] as String?,
        description: b['description'] as String?,
        category: b['category'] as String?,
        topic: b['topic'] as String?,
        tags: b['tags'] as String?,
        official: b['official'] as bool?,
        hidden: b['hidden'] as bool?);
    // Cờ mục Trang chủ đi qua hàm RIÊNG vì nó có luật riêng: video của học
    // viên không bao giờ nhận cờ nào, dù Admin bấm nhầm.
    if (b['featured'] != null || b['anime'] != null || b['discovery'] != null) {
      db.datMucTrangChu(vid,
          featured: b['featured'] as bool?,
          anime: b['anime'] as bool?,
          discovery: b['discovery'] as bool?);
    }
    if (b['published'] is bool) {
      db.datXuatBan(vid, b['published'] as bool);
    }
    return ok(videoJson(db.video(vid)!));
  });

  // Xoá BẤT KỲ video nào.
  r.delete('/admin/videos/<id|[0-9]+>', (Request req, String id) {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    final v = db.video(int.parse(id));
    nhatKy(req, 'xoa_video',
        doiTuong: 'video/$id', chiTiet: '${v?['title'] ?? ''}');
    db.adminDeleteVideo(int.parse(id));
    return ok({'ok': true});
  });

  // Video cộng đồng bị BÁO CÁO — admin duyệt rồi ẩn/gỡ qua route ở trên.
  r.get('/admin/reports', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    final list = db.reportedVideos().map((v) => {
          'id': v['id'],
          'title': v['title'],
          'channel': v['channel'],
          'level': v['level'],
          'hidden': (v['hidden'] as int? ?? 0) == 1,
          'ownerId': v['owner_user_id'],
          'reports': v['reports'],
          'lastReport': v['last_report'],
        });
    return ok({'reports': list.toList()});
  });

  // CHI PHÍ AI: tổng phút AI theo kỳ + top người dùng kỳ này (soát chi phí).
  r.get('/admin/ai-usage', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    String two(int n) => n.toString().padLeft(2, '0');
    final now = DateTime.now();
    return ok(db.aiUsageSummary('${now.year}-${two(now.month)}'));
  });

  // P1 — GỘP DỮ LIỆU TỪ DB CŨ (`/data/incoming.db`) VÀO DB ĐANG CHẠY.
  // Mặc định CHẠY THỬ (trả kế hoạch, không ghi). Ghi thật: {"apply": true}.
  // Chỉ INSERT phần còn thiếu; chạy nhiều lần vẫn an toàn (lần sau ra số 0).
  r.post('/admin/db/merge-incoming', (Request req) async {
    // Cho phép HOẶC token admin, HOẶC secret dùng-một-lần đặt qua Fly secret
    // `XSGO_MERGE_TOKEN` (dùng cho lần khôi phục 22/8, xong thì gỡ secret đi).
    // Fail-closed: secret rỗng thì cửa này coi như không tồn tại.
    final mergeSecret = Platform.environment['XSGO_MERGE_TOKEN'] ?? '';
    final given = req.headers['x-merge-token'] ?? '';
    final bySecret = mergeSecret.isNotEmpty &&
        given.length == mergeSecret.length &&
        _constantTimeEquals(given, mergeSecret);
    if (!bySecret) {
      final g = adminGuard(req);
      if (g != null) return g;
      // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
      final ra = requireReauth(req);
      if (ra != null) return ra;
    }
    final b = await readJson(req);
    final path = (b['path'] as String?) ?? '/data/incoming.db';
    final apply = b['apply'] == true;
    try {
      return ok(db.mergeFromIncoming(path, apply: apply));
    } catch (e) {
      // Chi tiết (tên bảng/cột, đường dẫn) CHỈ vào log — không trả ra client.
      stderr.writeln('[MERGE] lỗi: $e');
      return bad('Gộp dữ liệu thất bại. Xem log máy chủ để biết chi tiết.',
          code: 500);
    }
  });

  // THỐNG KÊ HỌC TẬP: user hoạt động 7/30 ngày + video xem nhiều nhất.
  // -------- Bảng điều hành: SỐ THEO THỜI GIAN --------
  //
  // `/admin/stats` trả con số ĐẾM. Những cửa dưới đây trả con số THEO THỜI
  // GIAN — thứ trả lời "đang tốt lên hay xấu đi" thay vì "hiện có bao nhiêu".
  r.get('/admin/hoat-dong', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({
      ...db.hoatDong(),
      'giuChan': db.giuChan(
          soNhom: int.tryParse(req.url.queryParameters['nhom'] ?? '') ?? 14),
    });
  });

  r.get('/admin/doanh-thu', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok(db.doanhThu(
        soNgay: int.tryParse(req.url.queryParameters['ngay'] ?? '') ?? 30));
  });

  r.get('/admin/nhat-ky', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({'muc': db.nhatKy()});
  });

  r.get('/admin/loi-app', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({'loi': db.loiApp()});
  });

  /// App báo lỗi về. KHÔNG đòi admin — chính học viên gặp lỗi mới gửi được.
  ///
  /// Trước cửa này, không có đường nào để biết app sập ở đâu trên máy học
  /// viên. Tài liệu vận hành app đều lấy "tỷ lệ phiên sập dưới 1%" làm mốc —
  /// mà mình không đo được con số đó.
  ///
  /// Không đòi đăng nhập: lỗi hay xảy ra ĐÚNG LÚC chưa đăng nhập được, và đó
  /// lại là loại lỗi nặng nhất. `userId` có thì ghi, không có thì thôi.
  r.post('/client-errors', (Request req) async {
    final b = await readJson(req);
    final loi = (b['loi'] as String?)?.trim() ?? '';
    if (loi.isEmpty) return bad('Thiếu "loi"');
    db.ghiLoiApp(
      userId: b['userId'] as int?,
      nenTang: (b['nenTang'] as String?) ?? '',
      phienBan: (b['phienBan'] as String?) ?? '',
      man: (b['man'] as String?) ?? '',
      loi: loi,
      dauVet: (b['dauVet'] as String?) ?? '',
    );
    return ok({'ok': true});
  });

  r.get('/admin/learn-stats', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok(db.learnStats());
  });

  /// P4 — HÀNG RÀO CHỐNG GHI ĐÈ PHỤ ĐỀ TỐT BẰNG DỮ LIỆU HỎNG/CỤT.
  ///
  /// Sự cố 22/8: nguồn phụ đề (YouTube/Groq) bị chặn IP nên có lúc trả về vài
  /// câu cụt. Nếu cứ thế ghi đè, một video đang có 119 câu tốt sẽ mất sạch.
  /// Cho phép ghi đè phụ đề hay không. null = cho ghi, chuỗi = lý do từ chối.
  ///
  /// Luật nằm ở `Db.tuChoiThayPhuDe` — cùng chỗ với `replaceVideoSentences`,
  /// để hàm xoá-rồi-chèn và lưới chặn nó không bao giờ trôi xa nhau. Cả hai
  /// đường ghi phụ đề (dán tay và tải tự động) đều đi qua đây.
  String? _rejectSuspiciousSubs(int vid, List<Map<String, dynamic>> incoming) =>
      db.tuChoiThayPhuDe(vid, incoming);

  /// Xác thực WORKER xử lý video (Mac ở nhà, sau này có thể là máy khác).
  ///
  /// Tách khỏi tài khoản admin CÓ CHỦ Ý: worker là máy, không phải người —
  /// không nên cầm token đăng nhập của sếp. Đặt bằng
  /// `fly secrets set XSGO_WORKER_TOKEN=...`; chưa đặt thì cửa này KHÔNG tồn
  /// tại (fail-closed) và chỉ admin mới gọi được.
  bool _isWorker(Request req) {
    final want = Platform.environment['XSGO_WORKER_TOKEN'] ?? '';
    final got = req.headers['x-worker-token'] ?? '';
    return want.isNotEmpty &&
        got.length == want.length &&
        _constantTimeEquals(got, want);
  }

  /// Cho phép admin HOẶC worker. Dùng cho các route nạp kết quả xử lý video.
  Response? adminOrWorker(Request req) =>
      _isWorker(req) ? null : adminGuard(req);

  // HÀNG ĐỢI VIDEO (Checkpoint 2). Hai cửa TÁCH HẲN: worker chỉ có claim/
  // heartbeat/complete/fail; publish nằm ở cửa admin và worker không có đường
  // nào tới đó. Định nghĩa ở `job_queue.dart` — file riêng, vì ranh giới quyền
  // phải nhìn thấy được bằng mắt.
  r.mount(
      '/worker/',
      buildWorkerJobRouter(db,
          // §12: đọc cờ lúc GỌI, không phải lúc dựng router — ngắt bằng biến
          // môi trường, khỏi phải sửa code rồi deploy lại.
          translationIntakeEnabled: _dichMienPhiTruoc,
          // Cờ RIÊNG, mặc định TẮT: phát ô đã trượt bộ kiểm ra để dịch lại là
          // thay đổi hành vi của đường ống đang chạy liên tục, nên nó phải là
          // một quyết định riêng chứ không đi kèm cờ dịch miễn phí.
          qaRequeueEnabled: qaRequeueOverride ?? _dichLaiOTruot,
          guard: (req) => _isWorker(req)
              ? null
              : Response.forbidden(jsonEncode(
                  {'error': 'Chỉ worker có token mới gọi được'}),
                  headers: {
                      'content-type': 'application/json; charset=utf-8'
                    })).call);
  r.mount('/admin/',
      buildAdminJobRouter(db, guard: adminGuard, reauthGuard: requireReauth)
          .call);

  // KHÔI PHỤC: vá lại những câu bị mất, KHÔNG đụng câu đang có.
  //
  // Cửa riêng, không gộp vào route /subtitles ở dưới, vì hai việc trái ngược
  // nhau: route kia THAY toàn bộ, route này chỉ THÊM chỗ trống. Gộp lại thì
  // một lượt gọi sai tham số là mất dữ liệu — đúng thứ vừa xảy ra với v329.
  //
  // Chỉ admin. Worker KHÔNG có cửa này: đây là thao tác khôi phục do người
  // quyết định, không phải một bước của dây chuyền.
  r.post('/admin/videos/<id|[0-9]+>/sentences/va', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final raw = b['sentences'];
    if (raw is! List || raw.isEmpty) {
      return bad('Cần {"sentences": [...]} — mỗi phần tử có ord, startMs, '
          'endMs, textJp và (tuỳ chọn) translations.');
    }
    final sents = <Map<String, dynamic>>[];
    for (final e in raw) {
      if (e is! Map) return bad('Phần tử phụ đề không hợp lệ.');
      final m = Map<String, dynamic>.from(e);
      if (((m['textJp'] as String?) ?? '').trim().isEmpty) continue;
      sents.add(m);
    }
    if (sents.isEmpty) return bad('Không có câu nào dùng được.');
    final truoc = db.sentences(vid).length;
    final them = db.vaCauThieu(vid, sents);
    stderr.writeln(jsonEncode({
      'hanh_dong': 'va_cau_thieu',
      'videoId': vid,
      'truoc': truoc,
      'them': them,
      'sau': truoc + them,
      'luc': DateTime.now().toUtc().toIso8601String(),
    }));
    return ok({'truoc': truoc, 'them': them, 'sau': truoc + them});
  });

  // Đặt/ghi đè phụ đề cho 1 video (admin dán, hoặc lớp AI sinh ra ghi vào đây).
  // Nhận {lines: "mm:ss <câu JP [漢字|かな]> [ | dịch VI]"} — mỗi dòng 1 câu.
  r.post('/admin/videos/<id|[0-9]+>/subtitles', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final raw = (b['lines'] as String?) ?? '';
    final sents = parseSubtitles(raw);
    if (sents.isEmpty) {
      return bad('Không đọc được dòng phụ đề nào. Định dạng mỗi dòng: '
          '"mm:ss câu tiếng Nhật". Ví dụ: 00:03 [初|はじ]めまして。');
    }
    final reject = _rejectSuspiciousSubs(vid, sents);
    if (reject != null) {
      stderr.writeln('[SUB] Rejected suspicious subtitle replacement; '
          'existing data preserved. video=$vid: $reject');
      return bad(
          'Nguồn phụ đề trả về dữ liệu không đạt ($reject). '
          'Phụ đề hiện có của video được giữ nguyên.',
          code: 409);
    }
    db.replaceVideoSentences(vid, sents);
    return ok({'count': sents.length});
  });

  // HELPER: chạy pipeline tạo phụ đề cho 1 video: yt-dlp lấy audio → Groq
  // Whisper bóc tiếng + mốc thời gian → Claude thêm furigana → lưu. Nghĩa dịch
  // để luồng /translate lo (lazy) khi học viên mở. Cần GROQ + ANTHROPIC + yt-dlp/ffmpeg.
  /// Chặng 3 của pipeline phụ đề, tách riêng để dùng lại: câu + mốc thời gian
  /// (từ caption YouTube, Whisper, HOẶC caption json3 do máy khác đẩy lên) →
  /// furigana + dịch lô đầu → lưu → dịch trọn video ở nền.
  /// Chốt `status` sau khi ĐÃ lưu phụ đề xong, dùng chung cho MỌI đường lấy
  /// nguồn (Fly tự tải, và máy nhà đẩy lên khi YouTube chặn IP Fly).
  ///
  /// CHỈ 'completed' khi trong DB thật sự có câu KHÁC câu giữ chỗ: bản đầu ghi
  /// 'completed' vô điều kiện nên 4 video chỉ có "字幕はまだありません" vẫn báo
  /// xong — admin tưởng đã có phụ đề.
  ///
  /// Trước 31/8 khối này chỉ nằm ở đường Fly, nên video đi đường máy nhà nằm
  /// mãi ở `waiting_local_source` dù đã đủ câu: cổng xuất bản chặn ở
  /// TRANG_THAI_VIDEO và `error_reason` vẫn giữ câu SOURCE_UNAVAILABLE cũ. Đo
  /// được trên video 332.
  void chotTrangThaiNguon(int vid, String source) {
    final coCauThat = db.sentences(vid).any(
        (r) => !((r['text_jp'] as String?) ?? '').contains('字幕はまだありません'));
    if (coCauThat) {
      db.updateVideoStatus(vid,
          status: 'completed', errorReason: '', subsSource: source);
    } else {
      db.updateVideoStatus(vid,
          status: 'failed',
          errorReason: 'Lưu xong nhưng không có câu phụ đề thật nào.');
    }
  }

  Future<Response> saveSubsFromSegs(
      int vid, List<Map<String, dynamic>> segs, String source,
      {@Deprecated('RC-1: đường furigana trả tiền đã gỡ; tham số này không còn '
          'tác dụng, chỉ giữ để cửa caption-push không phải đổi hợp đồng')
      bool aiFurigana = true,
      bool serverTranslate = true}) async {
    // 3) Furigana + DỊCH tiếng Việt lô đầu (để mở xem ngay) + lưu.
    final jp = [for (final s in segs) s['text'] as String];
    // `aiFurigana: false` → bỏ hẳn lượt gọi model chính (Opus, đắt): máy ở nhà
    // gắn furigana bằng SudachiPy miễn phí rồi đẩy lên qua route
    // `/admin/videos/<id>/furigana` (scripts/furigana_offline.py).
    // Furigana bằng model chính là lượt gọi TRẢ TIỀN. `PAID_ALLOWED=false`
    // nghĩa là nó cũng phải tắt, không riêng phần dịch — trước đây chỉ
    // phần dịch bị chặn, nên mỗi lần tạo phụ đề vẫn gọi Claude một lượt.
    //
    // Tắt thì câu để trơn (không ruby); máy nhà gắn furigana offline bằng
    // SudachiPy rồi đẩy lên qua `/admin/videos/<id>/furigana`.
    // RC-1 (kiểm toán 1/9): ĐƯỜNG NÀY ĐÃ BỊ GỠ.
    //
    // `Ai.furigana()` nhét TOÀN BỘ câu của video vào một prompt rồi giới hạn
    // đầu ra ở 2.048 token. Model đánh số được ~30 câu thì hết chỗ; vòng gộp
    // giữ nguyên câu trơn cho mọi dòng không trả về — không đếm, không báo
    // lỗi — rồi video vẫn được đánh FURIGANA_READY. Đó là nguồn gốc của 72
    // video PARTIAL và 23.197 câu thiếu.
    //
    // Nó cũng là lượt gọi TRẢ TIỀN, trái `PAID_ALLOWED=false`.
    //
    // Furigana nay CHỈ đến từ SudachiPy offline ở máy nhà, qua
    // `POST /admin/videos/<id>/furigana` — tất định, ¥0, và có kiểm độ phủ.
    // Cố ý không để lại công tắc bật lại: một cờ "chỉ dùng khi được phép" là
    // cờ sớm muộn có người gạt nhầm.
    final withFuri = jp;
    // Dịch NHANH phần ĐẦU (mở xem ngay); phần còn lại dịch TRỌN VIDEO ở nền
    // ngay trên máy chủ (không phụ thuộc app còn mở hay không).
    // `serverTranslate: false` → worker (máy nhà) đã dịch bằng Ollama và sẽ đẩy
    // bản dịch lên qua `/admin/videos/<id>/furigana`. Gọi cloud AI ở đây là TRẢ
    // TIỀN HAI LẦN cho cùng một việc, vì bản Ollama đè lên ngay sau đó.
    const kFirstChunk = 20;
    List<String> vi = const [];
    if (serverTranslate && !_dichMienPhiTruoc()) {
      try {
        vi = await ai.translate(jp.take(kFirstChunk).toList(), 'vi');
      } catch (_) {/* lỗi dịch → để trống, nền sẽ dịch lại */}
    }
    final sents = <Map<String, dynamic>>[];
    var alignedCount = 0; // số câu token được gán mốc từng từ THẬT SỰ
    for (var i = 0; i < segs.length; i++) {
      var (tokens, words, plain) = _parseJp(withFuri[i]);
      // Gán mốc TỪNG TỪ cho token (karaoke chính xác) nếu caption có mốc từ.
      final wordTimings = (segs[i]['words'] as List?)
          ?.map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      if (wordTimings != null && wordTimings.isNotEmpty) {
        if (!withFuri[i].contains('[')) {
          // Nếu chưa có markup furigana, dùng mốc từ của YouTube/Whisper để chia token
          // thay vì để _parseJp gom thành 1 cục khổng lồ.
          tokens = wordTimings
              .map((w) =>
                  {'surface': w['text'], 'tappable': false, 'tMs': w['tMs']})
              .toList();
          words = [];
          plain = wordTimings.map((w) => w['text'] as String).join();
        } else {
          alignTokenTimings(tokens, plain, wordTimings);
        }
        if (tokens.any((t) => t['tMs'] != null)) alignedCount++;
      }
      sents.add({
        'startMs': segs[i]['startMs'],
        'endMs': segs[i]['endMs'],
        'textJp': plain,
        'tokens': tokens,
        'words': words,
        // Không lưu placeholder lỗi "[VI] …" — để trống cho job nền dịch lại.
        'vi': i < vi.length && _realTranslation(vi[i]) ? vi[i] : '',
      });
    }
    final reject = _rejectSuspiciousSubs(vid, sents);
    if (reject != null) {
      stderr.writeln('[SUB] Rejected suspicious subtitle replacement; '
          'existing data preserved. video=$vid: $reject');
      db.updateVideoStatus(vid,
          status: 'failed',
          errorReason: 'Từ chối ghi đè phụ đề: $reject. '
              'Phụ đề hiện có được giữ nguyên.');
      return bad(
          'Nguồn phụ đề trả về dữ liệu không đạt ($reject). '
          'Phụ đề hiện có của video được giữ nguyên.',
          code: 409);
    }
    db.replaceVideoSentences(vid, sents);

    // Đánh dấu status furigana và word timing
    db.updateVideoStatus(vid,
        // Ghi theo cái ĐÃ LÀM, không theo cái được yêu cầu. Bản trước ghi
        // 'completed' khi `aiFurigana` bật, nhưng cờ FREE_FIRST đã chặn lượt
        // gọi trả tiền — nên chip Furigana xanh trong khi không có ruby nào.
        // Trạng thái nói dối còn tệ hơn trạng thái xấu: sếp nhìn màn hình để
        // quyết định.
        furiganaStatus:
            // Câu vừa lưu chưa có ruby nào ⇒ PENDING. Worker máy nhà nhặt
            // lên ngay ở vòng sau; nhãn READY từ đây trở đi chỉ do máy chủ
            // TÍNH sau khi ruby thật sự nằm trong DB.
            'FURIGANA_PENDING',
        wordTimingStatus: alignedCount > 0
            ? 'verified'
            : (segs.isNotEmpty ? 'estimated' : 'missing'));

    // DỊCH TRỌN VIDEO ở nền (server) — chạy tiếp sau khi đã trả lời client.
    // Bỏ hẳn khi worker đã mang bản dịch theo: không đặt `processing` (tránh
    // treo trạng thái ma) và không đốt tiền cloud AI.
    final v = db.video(vid);
    final isOfficial = v != null && v['is_official'] == 1;
    if (_dichMienPhiTruoc()) {
      // §10: nạp phụ đề xong thì XẾP HÀNG, không dịch. Worker nhận việc, dịch
      // miễn phí, đẩy kết quả về; video dừng ở CHỜ DUYỆT cho tới khi sếp bấm
      // publish. Không xếp hàng ở đây thì server không dịch (đúng ý) mà worker
      // cũng không biết có việc — video nằm im mãi.
      // §16: video CHÍNH THỨC lên trước. Hàng đợi đã xếp theo
      // `priority DESC, id ASC`, nên chỉ cần đặt đúng số — video sếp tự thêm
      // vào thư viện riêng không nên chen trước nội dung sắp phát hành.
      db.enqueueVideoJob(vid, priority: isOfficial ? 10 : 0);
    } else if (!serverTranslate) {
      // không làm gì — bản dịch của worker về ở vòng /furigana
    } else if (isOfficial) {
      db.updateVideoStatus(vid,
          transViStatus: 'processing',
          transIdStatus: 'processing',
          transMyStatus: 'processing',
          transNeStatus: 'processing');
      unawaited(_translateWholeVideo(db, ai, vid, 'vi'));
      unawaited(_translateWholeVideo(db, ai, vid, 'id'));
      unawaited(_translateWholeVideo(db, ai, vid, 'my'));
      unawaited(_translateWholeVideo(db, ai, vid, 'ne'));
    } else {
      db.updateVideoStatus(vid, transViStatus: 'processing');
      unawaited(_translateWholeVideo(db, ai, vid, 'vi'));
    }

    return ok({
      'count': sents.length,
      'furigana': ai.enabled,
      'source': source, // 'caption' (rẻ) hoặc 'whisper'
      // true = có câu được căn mốc từng từ thật (không phải chỉ "caption có mốc").
      'wordTiming': alignedCount > 0,
      'sample': sents.isEmpty ? '' : sents.first['textJp'],
    });
  }

  Future<Response> genSubtitles(int vid) async {
    final v = db.video(vid);
    if (v == null) return bad('Không tìm thấy video', code: 404);
    db.updateVideoStatus(vid, status: 'processing', errorReason: '');
    final ytId = (v['youtube_id'] as String?) ?? '';
    if (ytId.isEmpty) {
      db.updateVideoStatus(vid,
          status: 'failed',
          errorReason: 'Video này không có link YouTube để tạo phụ đề');
      return bad('Video này không có link YouTube để tạo phụ đề', code: 422);
    }

    // 1) ƯU TIÊN: phụ đề tiếng Nhật CÓ SẴN của YouTube (nhẹ, né 403, khỏi Whisper).
    var segs = await _fetchYoutubeCaptions(ytId);
    var source = 'caption';

    // 2) Không có caption → fallback Whisper (tải audio + bóc tiếng).
    if (segs.isEmpty) {
      if (!asr.enabled) {
        // GỠ 29/8/2026 (§11): chỗ này từng gọi một venv Python theo đường dẫn
        // tuyệt đối trên MỘT máy cá nhân. Trên production đường dẫn đó không
        // tồn tại nên nhánh này chưa từng chạy được — nó chỉ là một lệnh shell
        // dựng từ chuỗi, trỏ ra ngoài repo, nằm sẵn trong đường xử lý video.
        // KHÔNG thay bằng đường dẫn khác: bóc tiếng cục bộ không phải việc của
        // máy chủ production. Thiếu bóc tiếng thì trả 503 như bên dưới.
        db.updateVideoStatus(vid,
            status: 'failed',
            errorReason: 'Chưa bật bóc tiếng (thiếu GROQ_API_KEY). '
                'Thử video có phụ đề CC.');
        // 503: máy chủ CHƯA thể phục vụ (thiếu cấu hình) — không phải lỗi
        // dữ liệu người dùng gửi lên, nên tuyệt đối không dùng 422.
        return bad(
            'Máy chủ chưa thể tạo phụ đề cho video này (chưa bật bóc tiếng). '
            'Dữ liệu hiện có vẫn được giữ nguyên. Vui lòng thử lại sau.',
            code: 503);
      }
      File? audio;
      try {
        audio = await _downloadYoutubeAudio(ytId);
      } catch (e) {
        final err = e.toString();
        final is403 = err.contains('403') || err.contains('Forbidden');
        final errReason =
            is403 ? "YouTube 403 Forbidden (chặn IP máy chủ)" : err;
        stderr.writeln('[SUB] tải audio lỗi (video $vid): $err');
        db.updateVideoStatus(vid, status: 'failed', errorReason: errReason);
        return bad(
            is403
                ? 'YouTube đang chặn máy chủ tải video này. Dữ liệu hiện có '
                    'vẫn được giữ nguyên — hãy đẩy phụ đề từ máy cá nhân.'
                : 'Máy chủ chưa tải được audio của video này. Dữ liệu hiện '
                    'có vẫn được giữ nguyên. Vui lòng thử lại sau.',
            code: 502);
      }
      if (audio == null) {
        // yt-dlp thoát 0 nhưng KHÔNG sinh tệp nào — hay gặp khi YouTube trả
        // trang "video unavailable"/consent cho IP trung tâm dữ liệu, hoặc
        // video không có định dạng chỉ-âm-thanh.
        //
        // Trước đây chỗ dưới là `asr.transcribe(audio!, …)`: dấu `!` ném
        // `Null check operator used on a null value`, không catch nào bắt, nên
        // middleware trả 500 "Lỗi máy chủ". 500 sai ở hai mặt — máy chủ vẫn
        // chạy tốt, và sếp không biết phải làm gì. Đây là sự cố sếp báo 30/8.
        // Trên production, "yt-dlp chạy xong mà không ra tệp" CHÍNH LÀ chữ ký
        // của việc bị chặn IP — đo được cả ngày 30/8. Chuyển thẳng cho máy nhà
        // thay vì ghi `failed` rồi chờ thêm một vòng chuyển việc.
        //
        // Video 332 (video sếp thêm để chứng nhận zero-touch) mắc kẹt đúng ở
        // đây: `failed` không nằm trong hàng chờ máy nhà, mà mỗi lần deploy lại
        // đặt lại đồng hồ 11 phút của bộ chuyển việc.
        db.datChoNguonLocal(vid,
            'yt-dlp chạy xong nhưng không có tệp âm thanh nào (YouTube chặn '
            'IP máy chủ, hoặc video không còn khả dụng)');
        return bad(
            'YouTube đang chặn máy chủ. Đã chuyển việc cho máy ở nhà — '
            'không cần làm gì thêm.',
            code: 202);
      }
      try {
        segs = await asr.transcribe(audio, lang: 'ja');
        source = 'whisper';
      } finally {
        try {
          audio.parent.deleteSync(recursive: true);
        } catch (_) {}
      }
    }

    if (segs.isEmpty) {
      // Tới đây nghĩa là CẢ HAI nguồn ngoài đều không cho dữ liệu (YouTube
      // chặn IP trung tâm dữ liệu, Groq trả 403...). Đây là lỗi HẠ NGUỒN —
      // phải là 502, không phải 422 (422 nghĩa là client gửi sai, gây hiểu lầm
      // và làm admin tưởng mình nhập sai).
      // Fly bị YouTube chặn KHÔNG phải kết luận cuối: cùng video đó máy ở
      // nhà lấy được (đã chứng minh 30/8). Chuyển việc sang máy nhà thay vì
      // đánh `failed` rồi bắt sếp bấm lại từng cái — đúng thứ zero-touch
      // phải bỏ.
      if (Db.laChanNguon(_loiNguonGanNhat)) {
        db.datChoNguonLocal(vid, _loiNguonGanNhat);
        return bad(
            'YouTube đang chặn máy chủ. Đã chuyển việc cho máy ở nhà — '
            'không cần làm gì thêm.',
            code: 202);
      }
      db.updateVideoStatus(vid,
          status: 'failed',
          errorReason: 'Không nguồn nào trả phụ đề (YouTube/bóc tiếng đều bị '
              'từ chối). Dữ liệu cũ giữ nguyên.');
      return bad(
          'Máy chủ chưa lấy được phụ đề cho video này từ YouTube. '
          'Dữ liệu hiện có vẫn được giữ nguyên. Vui lòng thử lại sau, hoặc '
          'đẩy phụ đề từ máy cá nhân bằng scripts/push_captions_local.py.',
          code: 502);
    }
    final resp = await saveSubsFromSegs(vid, segs, source);
    if (resp.statusCode == 200) {
      chotTrangThaiNguon(vid, source);
    } else {
      db.updateVideoStatus(vid,
          status: 'failed',
          errorReason: 'Lỗi lưu phụ đề: HTTP ${resp.statusCode}');
    }
    return resp;
  }

  void startBatchWorker() {
    if (_bulkSubsRunning) return;
    _bulkSubsRunning = true;
    unawaited(() async {
      try {
        while (_batchQueue.isNotEmpty) {
          final vid = _batchQueue.removeAt(0);
          operations.claim(videoId: vid, stage: 'FETCH');
          try {
            final res = await genSubtitles(vid);
            if (res.statusCode != 200) {
              operations.fail(videoId: vid, errorCode: 'PIPELINE_HTTP_ERROR');
              stderr.writeln(
                  '[BATCH-WORKER] video $vid bỏ qua (${res.statusCode}): '
                  '${await res.readAsString()}');
            }
            if (res.statusCode == 200) operations.succeed(videoId: vid);
          } catch (e) {
            operations.fail(videoId: vid, errorCode: 'PIPELINE_EXCEPTION');
            stderr.writeln('[BATCH-WORKER] video $vid: $e');
          }
          await Future.delayed(const Duration(seconds: 3));
        }
      } finally {
        _bulkSubsRunning = false;
      }
    }());
  }

  // PHỤ ĐỀ HÀNG LOẠT: quét video chưa có phụ đề thật → tạo TUẦN TỰ ở nền
  // (caption-first, không phụ thuộc admin còn mở app). Trả về số video xếp hàng.
  r.post('/admin/videos/generate-subtitles-missing', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    if (_bulkSubsRunning) {
      return bad('Đang có một lượt tạo phụ đề hàng loạt chạy — chờ xong đã.');
    }
    final missing = db.videosMissingSubs(limit: 30);
    if (missing.isEmpty) return ok({'queued': 0});
    _bulkSubsRunning = true;
    unawaited(() async {
      try {
        for (final v in missing) {
          final vid = v['id'] as int;
          // Ghi mốc ĐÃ THỬ (kể cả thất bại) — video hỏng vĩnh viễn không
          // chiếm đầu hàng của lượt quét sau (nghỉ 24h mới thử lại).
          db.markSubsAttempt(vid);
          try {
            final res = await genSubtitles(vid);
            if (res.statusCode != 200) {
              stderr
                  .writeln('[BULK-SUBS] video $vid bỏ qua (${res.statusCode}): '
                      '${await res.readAsString()}');
            }
          } catch (e) {
            stderr.writeln('[BULK-SUBS] video $vid: $e');
          }
          // Nghỉ giữa các video: tránh YouTube rate-limit + nhường event loop.
          await Future.delayed(const Duration(seconds: 8));
        }
      } finally {
        _bulkSubsRunning = false;
      }
    }());
    return ok({'queued': missing.length});
  });

  r.post('/admin/videos/batch-process', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final ids = (b['ids'] as List?)?.cast<int>();
    if (ids == null || ids.isEmpty || ids.length > 50) {
      return bad('Danh sách ids không hợp lệ (trống hoặc > 50)');
    }
    for (final id in ids) {
      db.updateVideoStatus(id, status: 'pending');
      if (!_batchQueue.contains(id)) {
        _batchQueue.add(id);
        operations.enqueue(videoId: id);
      }
    }
    startBatchWorker();
    return ok({'queued': ids.length});
  });

  r.post('/admin/videos/batch-cancel', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final ids = (b['ids'] as List?)?.cast<int>();
    if (ids == null || ids.isEmpty) return bad('Danh sách ids không hợp lệ');
    var count = 0;
    for (final id in ids) {
      if (_batchQueue.contains(id)) {
        _batchQueue.remove(id);
        db.updateVideoStatus(id, status: 'cancelled');
        operations.cancel(videoId: id);
        count++;
      }
    }
    return ok({'cancelled': count});
  });

  r.get('/admin/videos/batch-status', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({'running': _bulkSubsRunning, 'queue': _batchQueue.toList()});
  });

  // NHẬN CAPTION TỪ MÁY KHÁC: YouTube chặn IP trung tâm dữ liệu nên
  // `yt-dlp` chạy TRÊN SERVER thường về tay không (403). Máy ở nhà/máy dev thì
  // tải được → chạy `scripts/push_captions_local.py` để đẩy nguyên file
  // caption **json3** lên đây; server vẫn dùng CHUNG pipeline (ngắt câu theo
  // nhịp đọc → furigana → dịch nền) nên phụ đề giống hệt đường tự động.
  r.post('/admin/videos/<id|[0-9]+>/captions-json3',
      (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req, tranByte: 24 << 20);
    final raw = b['json3'];
    final data = raw is Map<String, dynamic>
        ? raw
        : (raw is String
            ? (jsonDecode(raw) as Map<String, dynamic>)
            : <String, dynamic>{});
    if (data.isEmpty) {
      return bad('Thiếu nội dung caption json3 (field "json3").');
    }
    final segs = parseJson3Captions(data);
    if (segs.isEmpty) {
      return bad('Caption json3 không có câu tiếng Nhật nào đọc được.',
          code: 422);
    }
    // furigana: 'ai' (mặc định, gọi model chính) | 'local' (bỏ qua — máy gửi sẽ
    // gắn offline rồi POST /admin/videos/<id>/furigana).
    // `furigana: 'ai'` (mặc định cũ) KHÔNG còn gọi model nào — đường trả tiền
    // đã gỡ ở RC-1. Cờ này giờ chỉ quyết định HÌNH DẠNG phản hồi: máy nhà xin
    // `local` để nhận lại danh sách câu đã ngắt rồi gắn ruby offline.
    final wantAi = ((b['furigana'] as String?) ?? 'ai') != 'local';
    // translate: 'server' (mặc định, giữ nếp cũ) | 'none' (worker đã dịch sẵn
    // bằng Ollama ở máy nhà → server đừng gọi cloud AI nữa, xem §33).
    final wantServerTranslate =
        ((b['translate'] as String?) ?? 'server') != 'none';
    final res = await saveSubsFromSegs(vid, segs, 'caption-push',
        aiFurigana: wantAi, serverTranslate: wantServerTranslate);
    if (res.statusCode == 200) {
      chotTrangThaiNguon(vid, 'caption-push');
      db.xongViecNguon(vid);       // SOURCE ONCE: xong rồi thì rời mọi hàng chờ
    }
    if (wantAi || res.statusCode != 200) return res;
    // Trả lại câu ĐÃ NGẮT (server ngắt theo nhịp đọc) để máy local gắn ruby vào
    // đúng những câu này — không tự ngắt lại ở phía client.
    return ok({
      'count': db.sentences(vid).length,
      'source': 'caption-push',
      'furigana': 'pending-local',
      'sentences': [
        for (var i = 0; i < segs.length; i++)
          {
            'ord': i,
            'jp': segs[i]['text'],
            // Mốc từng từ của caption: gửi kèm để vòng 2 căn karaoke cho token
            // MỚI (chưa có furigana thì cả câu là 1 token, không suy lại được).
            'words': segs[i]['words'] ?? const [],
          }
      ],
    });
  });

  // NHẬN FURIGANA LÀM SẴN Ở MÁY KHÁC: `scripts/furigana_offline.py` (SudachiPy)
  // gắn `[漢字|かな]` miễn phí, ở đây chỉ tách token lại và GIỮ mốc karaoke
  // (mốc từng từ được chuyển sang token mới theo vị trí ký tự).
  /// Đảm bảo MỘT video có việc dịch — dùng khi cần chứng nhận một video cụ thể
  /// mà bộ xếp lịch gần-xong-trước chưa tới lượt.
  ///
  /// Áp ĐÚNG luật của cửa admin, không lỏng hơn một ly: nếu không, đây thành
  /// đường vòng để đẩy video chưa đủ điều kiện vào hàng đợi.
  ///
  /// KHÔNG đổi thứ tự ưu tiên của bộ xếp lịch — chỉ thêm đúng một việc.
  r.post('/worker/jobs/ensure', (Request req) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final b = await readJson(req);
    final vid = (b['videoId'] as num?)?.toInt();
    if (vid == null) return bad('Thiếu videoId');
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    if (!db.videoHasRealSubs(vid)) {
      return bad('Video chưa có phụ đề thật', extra: {'code': 'NO_SUBTITLES'});
    }
    final dangCo = db.videoJobDangSong(vid);
    if (dangCo != null) {
      return ok({'videoId': vid, 'jobId': dangCo['id'], 'created': false});
    }
    // "Đủ tiếng" KHÔNG có nghĩa là xong: ô đang cách ly vẫn CÓ chữ, chỉ là
    // chữ hỏng. Đo được 3/9: bật cờ dịch lại xong thì 11/60 video bị chặn ở
    // đây — và 11 video đó chính là toàn bộ nhóm cần sửa nhất.
    final choDichLai = qaRequeueOverride ?? _dichLaiOTruot;
    if (db.thieuBanDich(vid, locales: Db.kTiengDangBat).isEmpty &&
        !(choDichLai() && db.coOCachLy(vid))) {
      return bad('Video đã đủ các tiếng đang bật',
          extra: {'code': 'ALREADY_TRANSLATED'});
    }
    final id = db.enqueueVideoJob(vid, priority: 10);
    return ok({'videoId': vid, 'jobId': id, 'created': true});
  });

  // ---- NGUỒN PHỤ ĐỀ CHẠY Ở MÁY NHÀ ----
  //
  // Fly bị YouTube chặn (`Sign in to confirm you're not a bot`, đo được 30/8
  // trên MỌI video). Cùng những video đó lấy được đầy đủ từ máy cá nhân. Nên
  // bước lấy nguồn phải chạy ở nơi YouTube cho vào — giống hệt furigana và
  // dịch. Sếp vẫn không phải bấm gì.

  /// Video đang chờ máy nhà đi lấy nguồn.
  r.get('/worker/source/pending', (Request req) {
    final g = adminOrWorker(req);
    if (g != null) return g;
    // Kiểm nhãn bằng DỮ LIỆU trước khi trả hàng chờ, giống cửa furigana: video
    // đã có câu thật thì không còn "đang chờ nguồn", dù nhãn còn nói thế.
    final sua = db.suaTrangThaiNguonSai();
    if (sua > 0) {
      stdout.writeln('SOURCE_REPAIR {"chotLai":$sua,'
          '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
    }
    final gioiHan =
        int.tryParse(req.url.queryParameters['limit'] ?? '')?.clamp(1, 20) ?? 5;
    return ok({
      'videos': [
        for (final v in db.videoCanLayNguonLocal(gioiHan: gioiHan))
          {
            'videoId': v['id'],
            'title': v['title'],
            'youtubeId': v['youtube_id'],
            'lyDo': v['error_reason'],
          }
      ]
    });
  });

  /// Worker máy nhà NHẬN một việc chặng nguồn (CAPTION nhanh / ASR chậm).
  ///
  /// 204 = hàng chờ rỗng ⇒ worker ngủ một nhịp rồi hỏi lại. Không phải lỗi.
  r.post('/worker/source/claim', (Request req) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final b = await readJson(req);
    final w = ((b['workerId'] as String?) ?? '').trim();
    if (w.isEmpty) return bad('Thiếu workerId');
    final loai = ((b['loai'] as String?) ?? 'CAPTION').trim().toUpperCase();
    if (loai != 'CAPTION' && loai != 'ASR') {
      return bad('loai phải là CAPTION hoặc ASR');
    }
    final giay =
        ((b['leaseSeconds'] as num?)?.toInt() ?? 900).clamp(30, 7200);
    final v = db.nhanViecNguon(worker: w, loai: loai, giay: giay);
    if (v == null) return Response(204);
    return ok({
      'videoId': v['id'],
      'title': v['title'],
      'youtubeId': v['youtube_id'],
      'loai': loai,
      'lyDo': v['error_reason'],
      'leaseSeconds': giay,
    });
  });

  /// Gia hạn thuê — việc dài (bóc tiếng) không bị máy khác cướp giữa chừng.
  r.post('/worker/source/<id|[0-9]+>/heartbeat', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final b = await readJson(req);
    final w = ((b['workerId'] as String?) ?? '').trim();
    if (w.isEmpty) return bad('Thiếu workerId');
    final giay = ((b['leaseSeconds'] as num?)?.toInt() ?? 900).clamp(30, 7200);
    final oke = db.nhipTimNguon(int.parse(id), worker: w, giay: giay);
    return oke ? ok({'ok': true}) : bad('Không phải chủ thuê', code: 409);
  });

  /// Trả việc sớm (worker dừng có trật tự, ví dụ sếp tắt máy).
  r.post('/worker/source/<id|[0-9]+>/release', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final b = await readJson(req);
    final w = ((b['workerId'] as String?) ?? '').trim();
    if (w.isEmpty) return bad('Thiếu workerId');
    db.traViecNguon(int.parse(id), worker: w);
    return ok({'ok': true});
  });

  /// Nhịp tim của CẢ MÁY (không gắn với một việc nào).
  r.post('/worker/home/heartbeat', (Request req) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final b = await readJson(req);
    final w = ((b['workerId'] as String?) ?? '').trim();
    if (w.isEmpty) return bad('Thiếu workerId');
    db.ghiNhipMayNha(w, ((b['trangThai'] as String?) ?? 'IDLE').trim(),
        ghiChu: (b['ghiChu'] as String?)?.trim());
    return ok({'ok': true});
  });

  /// Sếp nhìn một chỗ là biết máy nhà có đang chạy không và còn bao nhiêu việc.
  r.get('/admin/home-worker', (Request req) {
    final g = adminOrWorker(req);
    if (g != null) return g;
    return ok(db.trangThaiMayNha());
  });

  /// Máy nhà chốt PHÂN LOẠI KẾT THÚC cho chặng lấy nguồn.
  ///
  /// Luật sếp đặt 31/8, sau khi hai video quay vòng vô hạn trong hàng chờ:
  ///   phụ đề `ja` THẬT           → dùng caption (không qua cửa này)
  ///   không có ja + audio Nhật   → NEEDS_ASR, máy nhà bóc tiếng, ¥0
  ///   audio không phải tiếng Nhật → SOURCE_PERMANENT
  ///   caption dạng `ja-en`       → KHÔNG BAO GIỜ là nguồn tiếng Nhật
  ///
  /// Vì sao phải có cửa này: `THU_LAI_SAU` đúng ở nhịp trước mắt (không mất
  /// video) nhưng SAI ở kết cục — thử lại thêm một nghìn lần cũng không làm
  /// track `ja` xuất hiện. Điều kiện vĩnh viễn phải có kết luận hữu hạn.
  ///
  /// Máy nhà quyết định vì chỉ nó gọi được YouTube; máy chủ chỉ GHI kết luận
  /// kèm bằng chứng, để ba tháng sau còn trả lời được "vì sao video này bị
  /// loại".
  r.post('/worker/source/<id|[0-9]+>/phan-loai', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final kl = ((b['ketLuan'] as String?) ?? '').trim();
    final ly = ((b['lyDo'] as String?) ?? '').trim();
    if (ly.isEmpty) {
      return bad('Thiếu lyDo — kết luận không có bằng chứng thì không ghi.');
    }
    switch (kl) {
      case 'NEEDS_ASR':
        db.datCanAsr(vid, ly);
      case 'SOURCE_PERMANENT':
        db.datNguonHongVinhVien(vid, ly);
      default:
        return bad('ketLuan phải là NEEDS_ASR hoặc SOURCE_PERMANENT '
            '(nhận được: "$kl")');
    }
    stdout.writeln('SOURCE_PHAN_LOAI {"videoId":$vid,"ketLuan":"$kl",'
        '"lyDo":${jsonEncode(ly)},'
        '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
    return ok({'videoId': vid, 'ketLuan': kl});
  });

  /// Video đang chờ BÓC TIẾNG ở máy nhà (¥0, không dịch vụ trả tiền).
  r.get('/worker/asr/pending', (Request req) {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final gioiHan =
        int.tryParse(req.url.queryParameters['limit'] ?? '')?.clamp(1, 20) ?? 5;
    return ok({
      'videos': [
        for (final v in db.videoCanAsr(gioiHan: gioiHan))
          {
            'videoId': v['id'],
            'title': v['title'],
            'youtubeId': v['youtube_id'],
            'lyDo': v['error_reason'],
          }
      ]
    });
  });

  /// Máy nhà báo KHÔNG lấy được, và hỏng vĩnh viễn (video bị xoá, riêng tư…).
  ///
  /// Tách khỏi "bị chặn": bị chặn thì để nguyên hàng chờ, hôm sau thử lại. Hỏng
  /// vĩnh viễn thì đưa sang cần-kiểm-tra, đừng quay vòng mãi.
  r.post('/worker/source/<id|[0-9]+>/failed', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final ly = ((b['reason'] as String?) ?? '').trim();
    final vinhVien = b['permanent'] == true;
    if (vinhVien) {
      db.datNguonHongVinhVien(vid, ly.isEmpty ? 'máy nhà không lấy được' : ly);
    } else {
      // Tạm thời ⇒ giữ nguyên hàng chờ, chỉ cập nhật lý do.
      db.datChoNguonLocal(vid, ly.isEmpty ? 'máy nhà thử lại sau' : ly);
    }
    return ok({'videoId': vid, 'permanent': vinhVien});
  });

  // ---- FURIGANA OFFLINE (SudachiPy ở máy nhà) ----
  //
  // Sếp chốt 30/8: furigana KHÔNG được gọi AI trả tiền, nhưng cũng KHÔNG được
  // bỏ. Đường offline đã có sẵn (`scripts/furigana_offline.py` + route
  // `/admin/videos/<id>/furigana`); ở đây chỉ thêm cửa cho worker TỰ TÌM việc,
  // thay vì phải có người chạy tay từng video.

  /// Soi RUBY THẬT của một video — chỉ đọc, để kiểm chứng không qua nhãn.
  ///
  /// Có cửa này vì cả phiên 30/8 cho thấy: nhãn trạng thái nói dối được, con số
  /// worker tự đếm cũng nói dối được. Thứ duy nhất không nói dối là dữ liệu.
  r.get('/worker/videos/<id|[0-9]+>/ruby-sample', (Request req, String id) {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final n =
        int.tryParse(req.url.queryParameters['n'] ?? '')?.clamp(1, 20) ?? 5;
    final cau = db
        .sentences(vid)
        .where((s) => (s['text_jp'] as String) != Db.kSubPlaceholder)
        .toList();
    var coRuby = 0;
    final mau = <Map<String, dynamic>>[];
    for (final s in cau) {
      final t = jsonDecode((s['tokens_json'] as String?) ?? '[]') as List;
      final ruby = [
        for (final x in t)
          if (x is Map && ((x['reading'] as String?) ?? '').trim().isNotEmpty)
            '[${x['surface']}|${x['reading']}]'
      ];
      if (ruby.isEmpty) continue;
      coRuby++;
      if (mau.length < n) {
        mau.add({'ord': s['ord'], 'jp': s['text_jp'], 'ruby': ruby});
      }
    }
    final v = db.video(vid)!;
    // Kèm trạng thái + lý do lỗi: theo dõi một video đi qua đường ống mà không
    // đọc được hai thứ này thì chỉ còn cách đoán. Cửa chỉ ĐỌC, không sửa gì.
    return ok({
      'videoId': vid,
      'status': v['status'],
      'errorReason': v['error_reason'],
      'publishedAt': v['published_at'],
      'furiganaStatus': v['furigana_status'],
      'sourceRevision': db.sourceRevision(vid),
      'thieuTiengBatBuoc': db.missingRequiredLocales(vid),
      // `thieuTiengBatBuoc` là được-ăn-cả-ngã-về-không: một tiếng chỉ rời danh
      // sách khi ĐỦ cả video. Trong lúc worker dịch hàng nghìn câu, bên ngoài
      // nhìn vào thấy y hệt lúc worker chết cứng — đúng khoảng mù đã nuốt 40
      // vòng chạy ngày 31/8. Hai số dưới cho thấy tiến độ BÊN TRONG từng tiếng.
      'cauCanDich': db.soCauCanDich(vid),
      'oDaDich': db.demODaDich(vid),
      'congXuatBan': db.congXuatBan(vid).thieu,
      'tongCau': cau.length,
      'cauCoRuby': coRuby,
      'mau': mau,
    });
  });

  /// Video đang chờ gắn furigana — worker ở nhà đọc cửa này rồi tự làm.
  r.get('/worker/furigana/pending', (Request req) {
    final g = adminOrWorker(req);
    if (g != null) return g;
    // Kiểm lại nhãn bằng DỮ LIỆU trước khi trả danh sách: lượt backlog 30/8
    // đánh READY cho 87 video trong khi 0 dòng ruby được ghi. Nhãn nói xong,
    // dữ liệu nói chưa — dữ liệu thắng.
    final sua = db.suaTrangThaiFuriganaSai();
    if (sua > 0) {
      stdout.writeln('FURIGANA_REPAIR {"traVeHangCho":$sua,'
          '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
    }
    final gioiHan =
        int.tryParse(req.url.queryParameters['limit'] ?? '')?.clamp(1, 50) ?? 10;
    // Trần câu mỗi video mỗi lượt: video 329 có 7.788 câu thiếu, nhét cả vào
    // một phản hồi là gói vài MB và một lượt ghi khổng lồ. Worker quay lại lấy
    // tiếp — hàng chờ tự rỗng dần vì cửa này hỏi DỮ LIỆU, không hỏi nhãn.
    final tranCau =
        int.tryParse(req.url.queryParameters['maxSentences'] ?? '')
                ?.clamp(1, 4000) ??
            1500;
    final ra = <Map<String, dynamic>>[];
    for (final v in db.videoCanGanFurigana(gioiHan: gioiHan)) {
      final vid = v['id'] as int;
      final p = db.doPhuFurigana(vid);
      ra.add({
        'videoId': vid,
        'title': v['title'],
        // Vân tay nguồn: phụ đề đổi giữa chừng thì furigana của bản cũ không
        // được dán vào bản mới — cùng nguyên tắc với đường dịch.
        'sourceRevision': db.sourceRevision(vid),
        // Độ phủ để worker tự kiểm sau khi ghi: nộp xong mà `thieu` không giảm
        // là HỎNG, dù máy chủ có trả 200.
        'coverage': {
          'loai': p.loai,
          'can': p.can,
          'duPhu': p.duPhu,
          'thieu': p.thieu,
          'tokenThieu': p.tokenThieu,
        },
        // CHỈ những câu còn thiếu reading. Video 247 thiếu 1.439/1.916 câu —
        // gửi lại cả video là làm lại 477 câu đã đúng, và mở thêm một cửa cho
        // lỗi ghi đè mà không đổi lấy điều gì.
        'sentences': db.cauCanFurigana(vid, gioiHan: tranCau),
      });
    }
    return ok({'videos': ra});
  });

  /// Worker báo KHÔNG gắn được. Ghi thật, không giả thành công (§5).
  r.post('/worker/furigana/<id|[0-9]+>/failed', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final ly = ((b['reason'] as String?) ?? '').trim();
    // Hỏng TẠM (ruby chưa khớp, máy nhà bận) thì trả về hàng chờ, không phải
    // bản án: FURIGANA_FAILED bị loại khỏi danh sách chờ, nên đánh nhầm nó là
    // khoá video lại vĩnh viễn. Chỉ `permanent: true` mới là kết luận cuối.
    // Lý do ghi vào cột RIÊNG của furigana, KHÔNG vào `error_reason` chung.
    // `error_reason` làm cổng xuất bản chặn video; nhét lỗi furigana vào đó là
    // để một trục trặc furigana chặn xuất bản vì một lý do khác hẳn, và sếp
    // đọc màn hình thấy một câu không liên quan gì tới thứ đang thật sự vướng.
    final luot = db.ghiLoiFurigana(
        vid, ly.isEmpty ? 'Gắn furigana offline thất bại' : ly);

    // RC-4: nhãn FAILED KHÔNG còn là khoá, và cũng không còn được GÁN — nhãn
    // furigana do máy chủ TÍNH từ dữ liệu (RC-3). Thứ duy nhất chặn video khỏi
    // hàng chờ là SỐ LƯỢT hỏng, và nó có trần rõ ràng, về 0 ngay khi ghi được.
    // Hai video 328/329 (14.788 câu, 32% backlog) từng bị nhãn FAILED khoá
    // vĩnh viễn sau đúng một lần hỏng.
    final p = db.capNhatDoPhuFurigana(vid);
    return ok({
      'videoId': vid,
      'furiganaStatus': p.nhan,
      'attempts': luot,
      'coverage': {'loai': p.loai, 'can': p.can, 'thieu': p.thieu},
    });
  });

  r.post('/admin/videos/<id|[0-9]+>/furigana', (Request req, String id) async {
    final g = adminOrWorker(req);
    if (g != null) return g;
    final vid = int.parse(id);
    if (db.video(vid) == null) return bad('Không tìm thấy video', code: 404);
    final b = await readJson(req);
    final lines = (b['lines'] as List?) ?? const [];
    if (lines.isEmpty) return bad('Thiếu danh sách câu (field "lines").');
    // Vân tay nguồn (tuỳ chọn, nhưng worker LUÔN gửi): phụ đề có thể bị xử lý
    // lại trong lúc máy nhà đang chạy SudachiPy. Không so thì ruby của văn bản
    // CŨ lặng lẽ dán vào văn bản MỚI — cùng cái bẫy đường dịch đã phải giăng
    // lưới. Bỏ trống thì bỏ qua, để cửa admin dán tay không phải đổi.
    final revKhai = ((b['sourceRevision'] as String?) ?? '').trim();
    if (revKhai.isNotEmpty && revKhai != db.sourceRevision(vid)) {
      return bad('Bản nguồn đã đổi kể từ lúc worker nhận việc', code: 409,
          extra: {'code': 'STALE_SOURCE', 'expected': db.sourceRevision(vid)});
    }
    final byOrd = <int, String>{};
    // Ranh giới TỪ do worker (SudachiPy) cắt — dùng làm đơn vị HIỂN THỊ karaoke.
    // Không gửi thì rơi về cách cũ: đơn vị = cụm ruby (xem `parseJpUnits`).
    final unitsByOrd = <int, List<String>>{};
    final wordsByOrd = <int, List<Map<String, dynamic>>>{};
    // Bản dịch do worker gửi kèm (Ollama chạy ở máy nhà — miễn phí). Không gửi
    // thì giữ nguyên bản dịch đang có trong DB, KHÔNG xoá.
    final trByOrd = <int, Map<String, String>>{};
    for (final l in lines) {
      final m = Map<String, dynamic>.from(l as Map);
      final ord = (m['ord'] as num?)?.toInt();
      final jp = (m['jp'] as String?) ?? '';
      if (ord == null || jp.trim().isEmpty) continue;
      byOrd[ord] = jp;
      final us = m['units'];
      if (us is List && us.isNotEmpty) {
        unitsByOrd[ord] = [for (final u in us) '$u'];
      }
      final tr = m['tr'];
      if (tr is Map) {
        final acc = <String, String>{};
        tr.forEach((k, v) {
          final key = '$k';
          final val = '${v ?? ''}'.trim();
          if (val.isNotEmpty && const {'vi', 'my', 'ne', 'id'}.contains(key)) {
            acc[key] = val;
          }
        });
        if (acc.isNotEmpty) trByOrd[ord] = acc;
      }
      final w = (m['words'] as List?) ?? const [];
      if (w.isNotEmpty) {
        wordsByOrd[ord] = [
          for (final e in w)
            {
              'text': '${(e as Map)['text'] ?? ''}',
              'tMs': ((e)['tMs'] as num?)?.toInt() ?? 0,
            }
        ];
      }
    }
    final rows = db.sentences(vid);
    if (rows.isEmpty)
      return bad('Video chưa có phụ đề để gắn furigana', code: 422);
    var changed = 0;
    final sua = <int, Map<String, dynamic>>{};
    for (final row in rows) {
      final ord = (row['ord'] as num).toInt();
      final oldTokens =
          (jsonDecode(row['tokens_json'] as String? ?? '[]') as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
      final ruby = byOrd[ord];
      var tokens = oldTokens;
      var words = (jsonDecode(row['words_json'] as String? ?? '[]') as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      var plain = row['text_jp'] as String;
      if (ruby != null) {
        final us = unitsByOrd[ord];
        final parsed = us != null ? parseJpUnits(us) : _parseJp(ruby);
        // Chỉ nhận khi bóc markup ra ĐÚNG câu gốc — chặn lệch câu/lệch thứ tự.
        if (parsed.$3 == plain) {
          tokens = parsed.$1;
          words = parsed.$2;
          // Karaoke: ưu tiên mốc TỪNG TỪ gốc của caption (client gửi lại từ
          // vòng 1). Không có thì suy từ token cũ — chỉ giữ được mốc theo câu.
          final timed = wordsByOrd[ord] ??
              () {
                final out = <Map<String, dynamic>>[];
                var last = (row['start_ms'] as num).toInt();
                for (final t in oldTokens) {
                  final ms = (t['tMs'] as num?)?.toInt();
                  if (ms != null) last = ms;
                  out.add(
                      {'text': (t['surface'] as String?) ?? '', 'tMs': last});
                }
                return out;
              }();
          if (timed.isNotEmpty) alignTokenTimings(tokens, plain, timed);
          // Chỉ ghi lại câu THẬT SỰ vừa đổi token. Xem `capNhatTokenCau`:
          // không xoá dòng nào thì `translations_json` và `validated_json`
          // không bị đụng tới theo CẤU TRÚC, chứ không nhờ nhớ chép lại — đúng
          // chỗ đã làm mất dấu vết QA của video 301 (§91).
          sua[ord] = {'tokens': tokens, 'words': words};
          changed++;
        }
      }
    }
    // Độ phủ TRƯỚC khi ghi: để trả lời được "lượt này có tiến thêm không".
    // HTTP 200 không phải bằng chứng — §84 và §88 đều bắt đầu từ chỗ tin mã.
    final truoc = db.doPhuFurigana(vid);
    db.capNhatTokenCau(vid, sua);
    // Bản dịch worker gửi kèm: đè theo TỪNG ngôn ngữ, ngôn ngữ nào không gửi
    // thì giữ nguyên.
    db.gopBanDichTheoOrd(vid, trByOrd);
    final sau = db.doPhuFurigana(vid);

    // RC-3 (kiểm toán 1/9): bản cũ gán FURIGANA_READY ngay tại đây, TRƯỚC khi
    // nhìn `changed` và không bao giờ nhìn dữ liệu. Worker gửi 30 câu cho video
    // 500 câu ⇒ vẫn READY. Worker gửi sai tên trường ⇒ `updated: 0` ⇒ vẫn
    // READY. Đó là cách 72 video có nhãn xanh giả.
    //
    // Nay nhãn được TÍNH từ dữ liệu vừa ghi. Không client nào gán được nó.
    final nhan = db.dongBoNhanFurigana(vid);

    // Ghi mà độ phủ KHÔNG nhúc nhích trong khi vẫn còn thiếu ⇒ HỎNG THẬT, và
    // phải nói ra bằng mã lỗi. Trả 200 ở đây đúng bằng việc báo cáo sai.
    if (changed == 0 && sau.thieu > 0) {
      stderr.writeln('FURIGANA_NO_ROWS {"videoId":$vid,"nhan":${rows.length},'
          '"thieu":${sau.thieu}}');
      return bad(
          'Không áp được dòng nào: ruby gửi lên không khớp câu gốc nào của '
          'video. Còn thiếu ${sau.thieu} câu.',
          code: 422,
          extra: {
            'code': 'NO_ROWS_MATCHED',
            'updated': 0,
            'missingBefore': truoc.thieu,
            'missingAfter': sau.thieu,
          });
    }
    // Mở lại trần thử lại khi ĐỘ PHỦ THẬT SỰ TIẾN, không phải khi có dòng bị
    // ghi đè.
    //
    // Bản trước dùng `changed > 0` và nó tạo ra một vòng lặp vô hạn có thật,
    // đo được trên production: câu chứa chữ Hán SudachiPy không đọc nổi vẫn
    // được GHI (một dòng đổi), nên bộ đếm về 0; worker báo hỏng, bộ đếm lên 1;
    // vòng sau lặp lại. Trần 3 lượt không bao giờ chạm tới, và 5 video ngốn hết
    // hàng chờ trong khi 78 video còn lại không ai đụng tới.
    //
    // "Có ghi" không phải là "có tiến". Đây là lần thứ tư cùng một loại lỗi
    // trong dự án này — đếm nhầm thứ để gọi là thành công.
    if (sau.thieu < truoc.thieu) db.xoaLuotFuriganaHong(vid);
    return ok({
      'updated': changed,
      'total': rows.length,
      // Bằng chứng để worker tự kiểm, thay vì tin mã HTTP.
      'coverageBefore': {'can': truoc.can, 'thieu': truoc.thieu, 'loai': truoc.loai},
      'coverageAfter': {'can': sau.can, 'thieu': sau.thieu, 'loai': sau.loai},
      'furiganaStatus': nhan,
    });
  });

  // Admin tạo phụ đề cho bất kỳ video nào.
  r.post('/admin/videos/<id|[0-9]+>/generate-subtitles',
      (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    return genSubtitles(int.parse(id));
  });

  // CHỦ VIDEO tự tạo phụ đề AI cho video mình thêm (hoặc admin). Cần đăng nhập.
  r.post('/videos/<id|[0-9]+>/generate-subtitles',
      (Request req, String id) async {
    final uid = authUserId(req);
    if (uid == null) return bad('Cần đăng nhập', code: 401);
    final vid = int.parse(id);
    final v = db.video(vid);
    if (v == null) return bad('Không tìm thấy video', code: 404);
    final isOwner = v['owner_user_id'] != null && v['owner_user_id'] == uid;
    if (!isOwner && adminGuard(req) != null) {
      return bad('Chỉ chủ video mới tạo được phụ đề cho video này', code: 403);
    }
    return genSubtitles(vid);
  });

  // Danh sách phát — quản trị (dùng chung dữ liệu với /playlists công khai).
  r.get('/admin/playlists', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({'playlists': db.playlists()});
  });

  // Tạo / sửa playlist. Có 'id' → sửa; không có → tạo mới.
  r.post('/admin/playlists', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final b = await readJson(req);
    final title = ((b['title'] as String?) ?? '').trim();
    final idRaw = b['id'];
    // Khu hiển thị phải là một trong ba khu CÓ THẬT.
    //
    // Trước 20/9 cột này nhận mọi chuỗi. Gõ sai một chữ — 'aminе' thay vì
    // 'anime' — thì không khu nào nhận danh sách phát đó, mà máy chủ vẫn trả
    // 200. Danh sách biến mất khỏi app và không có gì để lần ra vì sao. Một
    // thông báo 400 rẻ hơn nhiều so với một mục im lặng không hiện.
    final khu = b['section'] as String?;
    if (khu != null && !kKhuDanhSach.contains(khu)) {
      return bad(
          'Khu hiển thị không hợp lệ: "$khu". '
          'Chỉ nhận: ${kKhuDanhSach.join(", ")}.');
    }
    if (idRaw is int) {
      if (!db.playlistExists(idRaw))
        return bad('Không tìm thấy playlist', code: 404);
      db.updatePlaylist(idRaw,
          title: title.isEmpty ? null : title,
          description: b['description'] as String?,
          level: b['level'] as String?,
          position: b['position'] as int?,
          section: b['section'] as String?);
      return ok({'id': idRaw});
    }
    if (title.isEmpty) return bad('Thiếu tên danh sách phát');
    final newId = db.createPlaylist(
      title: title,
      description: (b['description'] as String?) ?? '',
      level: (b['level'] as String?) ?? '',
      position: (b['position'] as int?) ?? 0,
      section: (b['section'] as String?) ?? 'home',
    );
    return ok({'id': newId});
  });

  // Xoá NHANH nhiều video một lần (admin dọn kho — kể cả video seed/demo).
  r.post('/admin/videos/delete-bulk', (Request req) async {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    // Hàng rào thứ hai sau xác thực: nếu token admin lọt ra ngoài thì kẻ lấy
    // được cũng không quét sạch kho trong vài giây. 5 lượt/phút là thừa cho
    // thao tác tay của admin.
    if (_limited('admdel:${_clientIp(req)}', 5, 60 * 1000)) {
      return bad('Thao tác xoá quá nhanh, thử lại sau một phút', code: 429);
    }
    final b = await readJson(req);
    final ids = ((b['ids'] as List?) ?? const [])
        .whereType<num>()
        .map((e) => e.toInt())
        .toList();
    if (ids.isEmpty) return bad('Thiếu danh sách id video');
    // Trần số lượng: server đơn luồng (sqlite đồng bộ) — payload khổng lồ sẽ
    // block mọi request khác. 1000/lượt là quá đủ cho thao tác dọn kho thật.
    if (ids.length > 1000) {
      return bad('Tối đa 1000 video mỗi lượt (đang gửi ${ids.length})');
    }
    final n = db.adminDeleteVideos(ids);
    return ok({'deleted': n});
  });

  r.delete('/admin/playlists/<id|[0-9]+>', (Request req, String id) {
    final g = adminGuard(req);
    if (g != null) return g;
    // Việc KHÔNG lùi lại được — đòi chứng minh lại gần thời điểm bấm.
    final ra = requireReauth(req);
    if (ra != null) return ra;
    db.deletePlaylist(int.parse(id));
    return ok({'ok': true});
  });

  // Phản hồi người dùng — cho admin xem & xoá.
  r.get('/admin/feedback', (Request req) {
    final g = adminGuard(req);
    if (g != null) return g;
    return ok({'feedback': db.feedbackList()});
  });

  r.delete('/admin/feedback/<id|[0-9]+>', (Request req, String id) {
    final g = adminGuard(req);
    if (g != null) return g;
    db.deleteFeedback(int.parse(id));
    return ok({'ok': true});
  });

  // Thêm/bỏ 1 video khỏi playlist. {videoId, add:true|false, position}.
  r.post('/admin/playlists/<id|[0-9]+>/videos', (Request req, String id) async {
    final g = adminGuard(req);
    if (g != null) return g;
    final pid = int.parse(id);
    if (!db.playlistExists(pid))
      return bad('Không tìm thấy playlist', code: 404);
    final b = await readJson(req);
    final vid = b['videoId'];
    if (vid is! int || db.video(vid) == null)
      return bad('videoId không hợp lệ');
    if (b['add'] == false) {
      db.removeVideoFromPlaylist(pid, vid);
    } else {
      db.addVideoToPlaylist(pid, vid, position: (b['position'] as int?) ?? 0);
    }
    return ok({'ok': true});
  });

  // TỰ TẠO PHỤ ĐỀ (§12 zero-touch, mắt xích đầu).
  //
  // Sếp chỉ thêm URL; video chưa có phụ đề THẬT thì máy chủ tự đi lấy — caption
  // YouTube trước, bóc tiếng sau. `markSubsAttempt` ghi mốc đã thử nên video
  // hỏng vĩnh viễn không chiếm đầu hàng của lượt sau.
  //
  // Đặt ở đây (không phải server.dart) vì `genSubtitles` là closure của
  // `buildRouter`. Chạy THƯA hơn bộ xếp lịch dịch: mỗi lượt gọi ra ngoài
  // YouTube, dồn dập là mời rate-limit.
  if (_dichMienPhiTruoc()) {
    Timer.periodic(const Duration(minutes: 11), (_) async {
      try {
        // §9: video cũ đang `failed` vì bị chặn thì tự chuyển sang đường máy
        // nhà — sếp không phải bấm lại từng cái.
        final chuyen = db.chuyenViecBiChanSangLocal();
        if (chuyen > 0) {
          stdout.writeln('AUTO_SUBS_MIGRATE {"chuyen":$chuyen,'
              '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
        }
        for (final v in db.videosMissingSubs(limit: 2)) {
          final vid = v['id'] as int;
          db.markSubsAttempt(vid);
          final res = await genSubtitles(vid);
          stdout.writeln('AUTO_SUBS {"videoId":$vid,"http":${res.statusCode},'
              '"luc":"${DateTime.now().toUtc().toIso8601String()}"}');
          await Future.delayed(const Duration(seconds: 8));
        }
      } catch (e) {
        stderr.writeln('[AUTO_SUBS] lỗi: $e');
      }
    });
    stdout.writeln('Zero-touch: tự tạo phụ đề BẬT (11 phút/vòng, 2 video/lượt)');
  }


  return r;
}
/// Lấy ID YouTube (11 ký tự) từ thứ người dùng dán vào ô "nhập video".
///
/// Chỉ nhận: ID trơn, hoặc link http(s) mà HOST là YouTube thật
/// (youtube.com và subdomain, youtu.be, youtube-nocookie.com). Link của host
/// khác có `watch?v=...` (vd. `https://evil.example.com/watch?v=...`) bị từ
/// chối. Server vốn chỉ gọi youtube.com với ID, nhưng nhận link lạ là để lọt
/// link lừa đảo vào thư viện và làm đỏ test bảo mật SSRF.
String? youtubeIdFromUserInput(String raw) {
  final input = raw.trim();
  final idRe = RegExp(r'^[A-Za-z0-9_-]{11}$');
  if (idRe.hasMatch(input)) return input;
  final uri = Uri.tryParse(input.contains('://') ? input : 'https://$input');
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  final host = uri.host.toLowerCase();
  bool under(String domain) => host == domain || host.endsWith('.$domain');
  String? candidate;
  if (under('youtu.be')) {
    candidate = uri.pathSegments.isEmpty ? null : uri.pathSegments.first;
  } else if (under('youtube.com') || under('youtube-nocookie.com')) {
    final segs = uri.pathSegments;
    if (segs.length == 1 && segs.first == 'watch') {
      candidate = uri.queryParameters['v'];
    } else if (segs.length >= 2 &&
        const {'embed', 'shorts', 'live', 'v'}.contains(segs.first)) {
      candidate = segs[1];
    }
  }
  if (candidate == null || !idRe.hasMatch(candidate)) return null;
  return candidate;
}
