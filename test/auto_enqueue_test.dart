// Máy chủ TỰ xếp hàng dịch — sếp chỉ thêm video, không bấm gì thêm (§12).
//
// Trước đây mỗi video phải có người bấm "Dịch". Với backlog 87 video và mục
// tiêu zero-touch, việc đó phải tự chạy. Nhưng "tự chạy" là chỗ dễ đẻ việc rác
// nhất, nên các luật bỏ qua phải y hệt cửa admin.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  /// `Db.open` gieo sẵn vài video mẫu (id 1–3) — đó là hành vi thật của
  /// production, không phải nhiễu của test. Nên mọi phép kiểm dưới đây chỉ xét
  /// những video CHÍNH TEST NÀY tạo ra.
  List<int> chon(Iterable<int> cua_toi) => db
      .videoCanDich(gioiHan: 100)
      .map((r) => r['id'] as int)
      .where(cua_toi.contains)
      .toList();

  int video(String yt, {int cau = 0, List<String> dich = const []}) {
    final v = db.createVideo(
        title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);
    if (cau > 0) {
      db.replaceVideoSentences(v, [
        for (var i = 0; i < cau; i++)
          {
            'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
            'textJp': '文$i。', 'tokens': const <Map<String, dynamic>>[],
            'words': const <Map<String, dynamic>>[],
            'translations': {for (final l in dich) l: '$l$i'},
          }
      ]);
    }
    return v;
  }

  test('chỉ chọn video có phụ đề THẬT', () {
    final trong = video('trong');          // chỉ câu giữ chỗ
    final co = video('co', cau: 3);
    expect(chon([trong, co]), [co]);
  });

  test('bỏ qua video đã đủ 4 tiếng đang bật', () {
    final v = video('xong', cau: 3, dich: ['vi', 'my', 'ne', 'id']);
    expect(chon([v]), isEmpty);
  });

  test('si/bn/fil KHÔNG tính vào điều kiện — chúng đã tắt', () {
    // Video đủ 4 tiếng chính nhưng thiếu si/bn/fil vẫn phải bị bỏ qua, nếu
    // không thì bộ xếp lịch sẽ dựng việc mãi mãi cho thứ không ai dịch.
    final v = video('du4', cau: 3, dich: ['vi', 'my', 'ne', 'id']);
    expect(chon([v]), isEmpty);
  });

  test('thiếu một tiếng chính là đủ để xếp', () {
    final v = video('thieu', cau: 3, dich: ['vi', 'my', 'ne']);
    expect(chon([v]), [v]);
  });

  test('bỏ qua video đang có việc SỐNG', () {
    final v = video('dangcho', cau: 3);
    db.enqueueVideoJob(v);
    expect(chon([v]), isEmpty);
  });

  test('video GẦN XONG NHẤT đứng trước (§3)', () {
    final xa = video('xa', cau: 10);                       // thiếu 40 ô
    final gan = video('gan', cau: 10, dich: ['vi', 'my', 'ne']); // thiếu 10 ô
    expect(chon([xa, gan]), [gan, xa], reason: 'gần xong đứng trước');
  });

  test('trần số lượng để không dựng cả nghìn việc một lúc', () {
    for (var i = 0; i < 8; i++) {
      video('v$i', cau: 3);
    }
    expect(db.videoCanDich(gioiHan: 3), hasLength(3));
  });

  test('xếp lịch tự động tạo việc và KHÔNG tạo trùng', () {
    video('a', cau: 3);
    video('b', cau: 3);
    final truoc = db.listVideoJobs().length;
    final n = db.tuXepHangDich(gioiHan: 50);
    expect(n, greaterThanOrEqualTo(2));
    expect(db.listVideoJobs(), hasLength(truoc + n));
    expect(db.tuXepHangDich(gioiHan: 50), 0, reason: 'lần hai không đẻ thêm');
  });

  test('tự xếp hàng KHÔNG publish gì cả', () {
    final v = video('a', cau: 3);
    db.tuXepHangDich(gioiHan: 50);
    expect(db.video(v)!['published_at'], isNull);
  });
}
