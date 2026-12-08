// Thẻ "Video của tôi" phải nói THẬT học viên đang chờ gì.
//
// Trước bản này thẻ chỉ có ảnh bìa + tiêu đề + cấp độ. Học viên thêm video
// xong nhìn vào không biết đang lấy phụ đề, đang dịch, hay đang chờ hạn mức
// miễn phí — và một thẻ im lặng thì mọi lần chờ đều trông giống hỏng.
//
// Trạng thái phải suy từ DỮ LIỆU (đã có bao nhiêu câu, đã dịch bao nhiêu ô),
// không từ nhãn `videos.status` — chính nhãn ấy từng nói dối 119 video.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int a, b;

  setUp(() {
    db = Db.open(':memory:');
    a = db.createUser('a@x.vn', 'h', 'vi', 'N5');
    b = db.createUser('b@x.vn', 'h', 'vi', 'N5');
  });
  tearDown(() => db.dispose());

  int themVideo(int chu, {String yt = 'yt1'}) => db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: yt,
      official: false, ownerUserId: chu, requestedLocale: 'vi');

  test('chỉ trả video CỦA CHÍNH người hỏi', () {
    final va = themVideo(a, yt: 'yt-a');
    themVideo(b, yt: 'yt-b');
    final ds = db.opsVideos(chuSoHuu: a);
    expect(ds.map((v) => v['id']), [va]);
  });

  test('không truyền chủ sở hữu thì vẫn là danh sách CHÍNH THỨC như cũ', () {
    themVideo(a, yt: 'yt-a');
    final ds = db.opsVideos();
    expect(ds.every((v) => v['id'] != null), isTrue);
    expect(ds.map((v) => v['id']), isNot(contains(-1)));
    // Video riêng không được lọt vào danh sách vận hành công khai.
    for (final v in ds) {
      expect(v['title'], isNot('v'));
    }
  });

  test('video vừa thêm, chưa có câu thật → CHỜ NGUỒN', () {
    final v = themVideo(a);
    final d = db.opsVideos(chuSoHuu: a).firstWhere((x) => x['id'] == v);
    expect(d['nhom'], 'CHO_NGUON',
        reason: 'chưa có câu nào thì đang đi lấy phụ đề');
  });

  test('có câu nhưng chưa dịch → nhóm nói rõ còn thiếu tiếng nào', () {
    final v = themVideo(a);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '会議です。'}
    ]);
    final d = db.opsVideos(chuSoHuu: a).firstWhere((x) => x['id'] == v);
    expect((d['congXuatBan'] as List).join(','), contains('DICH_THIEU'));
  });

  test('người khác KHÔNG lấy được trạng thái video của mình', () {
    final va = themVideo(a, yt: 'yt-a');
    expect(db.opsVideos(chuSoHuu: b).map((v) => v['id']),
        isNot(contains(va)));
  });
}
