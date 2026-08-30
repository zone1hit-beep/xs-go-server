// Fly bị YouTube chặn thì CHUYỂN việc cho máy nhà, không chết vĩnh viễn.
//
// Bằng chứng production 30/8: mọi lượt AUTO_SUBS trên Fly đều 502 với
// `Sign in to confirm you're not a bot` — cả đường caption lẫn đường tải audio.
// Cùng những video đó lấy được đầy đủ từ máy ở nhà.
//
// Nên "không lấy được từ Fly" KHÔNG phải kết luận cuối. Nó chỉ có nghĩa là
// việc này phải chạy ở nơi YouTube cho vào.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int video(String yt) => db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);

  _tuChuyenViecCu();
  _nhanCuaChinhMinh();

  test('nhận diện được lỗi CHẶN NGUỒN, khác lỗi thường', () {
    expect(Db.laChanNguon("Sign in to confirm you're not a bot"), isTrue);
    expect(Db.laChanNguon('HTTP Error 403: Forbidden'), isTrue);
    expect(Db.laChanNguon('Video unavailable'), isFalse,
        reason: 'video bị xoá là hỏng THẬT, máy nhà cũng không cứu được');
    expect(Db.laChanNguon('Private video'), isFalse);
  });

  test('đánh dấu chờ máy nhà → KHÔNG còn là failed', () {
    final v = video('yt1');
    db.datChoNguonLocal(v, 'yt-dlp: Sign in to confirm...');
    expect(db.video(v)!['status'], 'waiting_local_source');
    expect(db.video(v)!['published_at'], isNull);
  });

  test('video chờ máy nhà KHÔNG bị Fly thử lại nữa', () {
    // Không thì mỗi 11 phút lại gọi YouTube một lần cho cùng một video, và
    // biết chắc sẽ bị chặn — vừa vô ích vừa làm IP bị chặn nặng hơn.
    final v = video('yt2');
    db.datChoNguonLocal(v, 'bot check');
    expect(db.videosMissingSubs(limit: 50).map((r) => r['id']),
        isNot(contains(v)));
  });

  test('cửa máy nhà liệt kê đúng video đang chờ, kèm youtube id', () {
    final v = video('abc123');
    db.datChoNguonLocal(v, 'bot check');
    final ds = db.videoCanLayNguonLocal(gioiHan: 10);
    expect(ds.map((r) => r['id']), contains(v));
    expect(ds.firstWhere((r) => r['id'] == v)['youtube_id'], 'abc123');
  });

  test('máy nhà đẩy phụ đề lên → rời hàng chờ', () {
    final v = video('yt3');
    db.datChoNguonLocal(v, 'bot check');
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '本当の字幕。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    db.updateVideoStatus(v, status: 'completed', errorReason: '');
    expect(db.videoCanLayNguonLocal(gioiHan: 10).map((r) => r['id']),
        isNot(contains(v)));
  });

  test('máy nhà offline thì việc NẰM CHỜ, không FAILED, không publish', () {
    final v = video('yt4');
    db.datChoNguonLocal(v, 'bot check');
    // Không ai xử lý — trạng thái phải giữ nguyên, không tự trôi sang failed.
    expect(db.video(v)!['status'], 'waiting_local_source');
    expect(db.videoCanLayNguonLocal(gioiHan: 10).map((r) => r['id']),
        contains(v));
    expect(db.video(v)!['published_at'], isNull);
  });

  test('máy nhà báo hỏng VĨNH VIỄN → cần kiểm tra, không quay lại hàng chờ', () {
    final v = video('yt5');
    db.datChoNguonLocal(v, 'bot check');
    db.datNguonHongVinhVien(v, 'video đã bị xoá');
    expect(db.video(v)!['status'], 'needs_attention');
    expect(db.videoCanLayNguonLocal(gioiHan: 10).map((r) => r['id']),
        isNot(contains(v)));
  });

  test('gọi hai lần không tạo trạng thái trùng hay mất lý do', () {
    final v = video('yt6');
    db.datChoNguonLocal(v, 'lần 1');
    db.datChoNguonLocal(v, 'lần 2');
    expect(db.video(v)!['status'], 'waiting_local_source');
    expect(db.video(v)!['error_reason'], contains('lần 2'));
  });

  test('video ĐÃ có phụ đề thật thì không vào hàng chờ nguồn', () {
    final v = video('yt7');
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': 'có rồi。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    db.datChoNguonLocal(v, 'nhầm');
    expect(db.videoCanLayNguonLocal(gioiHan: 10).map((r) => r['id']),
        isNot(contains(v)));
  });
}

/// §9: video đang `failed` vì bị chặn nguồn phải TỰ chuyển sang đường máy nhà.
void _tuChuyenViecCu() {
  test('video failed vì bị chặn → tự chuyển sang chờ máy nhà', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytA', official: true);
    db.updateVideoStatus(v,
        status: 'failed',
        errorReason: "SOURCE_UNAVAILABLE: Sign in to confirm you're not a bot");
    expect(db.chuyenViecBiChanSangLocal(), 1);
    expect(db.video(v)!['status'], 'waiting_local_source');
    db.dispose();
  });

  test('video failed vì lý do KHÁC thì không đụng tới', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytB', official: true);
    db.updateVideoStatus(v, status: 'failed', errorReason: 'Video unavailable');
    expect(db.chuyenViecBiChanSangLocal(), 0);
    expect(db.video(v)!['status'], 'failed',
        reason: 'video bị xoá thì máy nhà cũng chịu — chuyển sang là quay vòng vô ích');
    db.dispose();
  });

  test('chạy hai lần không đếm trùng', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytC', official: true);
    db.updateVideoStatus(v, status: 'failed', errorReason: 'HTTP 403 Forbidden');
    expect(db.chuyenViecBiChanSangLocal(), 1);
    expect(db.chuyenViecBiChanSangLocal(), 0);
    db.dispose();
  });

  test('video ĐÃ có phụ đề thật thì không chuyển', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytD', official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': 'có rồi。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    db.updateVideoStatus(v, status: 'failed', errorReason: 'not a bot');
    expect(db.chuyenViecBiChanSangLocal(), 0);
    db.dispose();
  });
}

/// Nhãn do CHÍNH máy chủ ghi cũng phải được nhận diện.
void _nhanCuaChinhMinh() {
  test('SOURCE_UNAVAILABLE (nhãn của ta) → coi là chặn nguồn', () {
    // Lỗi thật 30/8: bản vá F ghi lý do bằng câu tiếng Việt, không chứa chuỗi
    // yt-dlp gốc, nên bộ chuyển việc tìm thấy 0 video. Mã tự chặn chính mình.
    expect(
        Db.laChanNguon(
            'SOURCE_UNAVAILABLE: yt-dlp chạy xong nhưng không có tệp âm thanh'),
        isTrue);
  });

  test('lý do hỏng thật vẫn KHÔNG bị coi là chặn', () {
    expect(Db.laChanNguon('Video unavailable'), isFalse);
    expect(Db.laChanNguon('Private video'), isFalse);
  });
}
