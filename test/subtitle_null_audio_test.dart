// Tải audio về TAY TRẮNG không được làm sập máy chủ.
//
// Sự cố sếp gặp: Admin → "Tạo phụ đề tự động" → popup "Chưa tạo được phụ đề"
// kèm HTTP 500 / DioException.
//
// Gốc rễ: `_downloadYoutubeAudio` khai báo `Future<File?>` và CÓ đường trả về
// null — yt-dlp thoát 0 nhưng không sinh file nào (YouTube trả trang "video
// unavailable"/consent cho IP trung tâm dữ liệu, hoặc không có định dạng chỉ-
// âm-thanh). Ngay sau đó `asr.transcribe(audio!, …)` ép null, ném
// `Null check operator used on a null value`, không có catch nào, nên
// middleware trả 500 chung chung.
//
// 500 sai ở hai mặt: nó nói "máy chủ hỏng" trong khi máy chủ chạy tốt, và nó
// không cho sếp biết phải làm gì.
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late Handler api;
  late String adminJwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> post(String path) => Future.sync(() => api(Request(
      'POST', Uri.parse('http://x$path'),
      headers: {'authorization': 'Bearer $adminJwt'})));

  test('video không có link YouTube → 422, KHÔNG phải 500', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: '', official: true);
    final r = await post('/admin/videos/$v/generate-subtitles');
    expect(r.statusCode, 422);
    expect(db.video(v)!['status'], 'failed');
  });

  test('không lấy được phụ đề và CHƯA bật bóc tiếng → 503, có lý do rõ', () async {
    // Asr() rỗng ⇒ asr.enabled = false. Đây là đường đi khi máy chủ thiếu cấu
    // hình — phải nói "máy chủ chưa phục vụ được", không phải "máy chủ hỏng".
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'khong-co-that',
        official: true);
    final r = await post('/admin/videos/$v/generate-subtitles');
    expect(r.statusCode, isNot(500), reason: 'thiếu cấu hình KHÔNG phải lỗi máy chủ');
    expect(r.statusCode, anyOf(502, 503));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect(b['error'], isNot('Lỗi máy chủ'),
        reason: 'sếp phải đọc được phải làm gì, không phải câu chung chung');
    expect(db.video(v)!['status'], 'failed');
    expect((db.video(v)!['error_reason'] as String?) ?? '', isNotEmpty);
  });

  test('thất bại KHÔNG được xếp hàng dịch', () async {
    // §11: phụ đề hỏng thì không có gì để dịch. Xếp việc lúc này là đốt hạn mức
    // miễn phí cho một video không có chữ nào.
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'khong-co-that',
        official: true);
    await post('/admin/videos/$v/generate-subtitles');
    expect(db.videoJobDangSong(v), isNull);
  });

  test('thất bại KHÔNG publish và KHÔNG coi là hoàn thành', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'khong-co-that',
        official: true);
    await post('/admin/videos/$v/generate-subtitles');
    expect(db.video(v)!['published_at'], isNull);
    expect(db.video(v)!['status'], isNot('completed'));
  });

  test('câu giữ chỗ KHÔNG tính là phụ đề thật', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'khong-co-that',
        official: true);
    await post('/admin/videos/$v/generate-subtitles');
    expect(db.videoHasRealSubs(v), isFalse);
  });

  _khongEpNull();
  _tranKichThuoc();

  test('bấm lại nhiều lần KHÔNG đẻ câu trùng', () async {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'khong-co-that',
        official: true);
    for (var i = 0; i < 3; i++) {
      await post('/admin/videos/$v/generate-subtitles');
    }
    final ords = db.sentences(v).map((r) => r['ord']).toList();
    expect(ords.toSet().length, ords.length, reason: 'không có ord trùng');
  });
}

/// Chốt chặn ở mức MÃ NGUỒN cho đúng lỗi đã gây 500.
///
/// Không unit-test được đường này bằng cách thường: nó chỉ chạy khi ASR bật VÀ
/// yt-dlp thoát 0 mà không sinh tệp — hai điều kiện phụ thuộc mạng ngoài. Nên
/// canh bằng mã: `audio` phải được kiểm null TRƯỚC khi dùng, và không còn dấu
/// ép null nào trong đường tạo phụ đề.
void _khongEpNull() {
  test('đường tạo phụ đề không còn ép null trên tệp âm thanh', () {
    final src = File('lib/api.dart').readAsStringSync();
    final than = src
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    expect(than.contains('transcribe(audio!'), isFalse,
        reason: 'ép null ở đây ném Null check operator → 500 chung chung');
    expect(than.contains('if (audio == null)'), isTrue,
        reason: 'phải kiểm null TRƯỚC khi dùng');
    // Canh BẤT BIẾN, không canh chuỗi: nhánh null phải xử lý tường minh — nay
    // là chuyển việc cho máy nhà (`datChoNguonLocal`) thay vì ghi `failed`.
    // Bản trước canh chữ 'SOURCE_UNAVAILABLE' nên đỏ oan khi đổi cách xử lý mà
    // bất biến vẫn nguyên.
    final nhanh = than.split('if (audio == null)')[1].split('}')[0];
    expect(nhanh.contains('datChoNguonLocal') || nhanh.contains('updateVideoStatus'),
        isTrue,
        reason: 'null phải được xử lý tường minh, không rơi xuống dùng tiếp');
  });

  test('furigana trả tiền bị chặn khi FREE_FIRST bật', () {
    final src = File('lib/api.dart').readAsStringSync();
    expect(src.contains('aiFurigana && !_dichMienPhiTruoc()'), isTrue,
        reason: 'PAID_ALLOWED=false phải áp cho CẢ furigana, không riêng dịch');
  });

  test('trạng thái furigana ghi theo việc ĐÃ LÀM, không theo yêu cầu', () {
    // Đo được trên Simulator 30/8: chip Furigana xanh trong khi không câu nào
    // có ruby — vì trạng thái ghi theo  (được yêu cầu) chứ không
    // theo  (thực sự gọi). Trạng thái nói dối tệ hơn trạng thái xấu.
    // So theo Ý, không theo cách xuống dòng: bản trước khớp đúng một chuỗi
    // một dòng, nên chỉ cần format lại code là test đỏ oan.
    final src = File('lib/api.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');
    expect(src.contains('furiganaStatus: duocGoiAi ?'), isTrue,
        reason: 'trạng thái phải theo việc THỰC SỰ gọi');
    expect(src.contains('furiganaStatus: aiFurigana ?'), isFalse);
  });
}

/// Trần kích thước thân yêu cầu: mặc định chặt, cửa caption mới được nới.
void _tranKichThuoc() {
  test('trần mặc định vẫn 1 MB, chỉ cửa caption được nới', () {
    final src = File('lib/api.dart').readAsStringSync();
    expect(src.contains('int? tranByte'), isTrue);
    expect(src.contains('tranByte ?? (1 << 20)'), isTrue,
        reason: 'mặc định phải giữ chặt cho mọi cửa công khai');
    final khoi = src.split("captions-json3")[1].split('});')[0];
    expect(khoi.contains('tranByte:'), isTrue,
        reason: 'caption json3 của video dài vượt 1 MB — đo được ở video 328');
  });
}
