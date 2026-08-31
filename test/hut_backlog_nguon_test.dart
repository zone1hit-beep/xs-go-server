// Máy nhà phải hút được MỌI video chưa có phụ đề thật — không chỉ video mang
// đúng nhãn `waiting_local_source`.
//
// Đo được 31/8: 119 video mang nhãn `completed` nhưng trong DB chỉ có câu giữ
// chỗ `字幕はまだありません`. Chúng vô hình với CẢ HAI hàng chờ:
//   • `videoCanLayNguonLocal` đòi status = 'waiting_local_source'  ⇒ trượt
//   • đường Fly thì 24h mới thử lại một lần, và Fly đang bị YouTube chặn 100%
// Nên sếp thêm link xong, nguyên liệu nằm im vô thời hạn.
//
// Sếp đặt yêu cầu vận hành: "Mac online thì hút sạch nguyên liệu". Nhãn không
// được phép quyết định điều đó — DỮ LIỆU quyết định: chưa có câu thật thì còn
// phải đi lấy nguồn.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int v(String yt, {String? status, bool official = true}) {
    final id = db.createVideo(
        title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: official);
    if (status != null) db.updateVideoStatus(id, status: status);
    return id;
  }

  List<int> hangCho() =>
      db.videoCanLayNguonLocal(gioiHan: 50).map((r) => r['id'] as int).toList();

  test('video nhãn completed nhưng KHÔNG có câu thật vẫn phải vào hàng chờ', () {
    final id = v('a', status: 'completed');
    expect(hangCho(), contains(id),
        reason: 'nhãn nói xong, dữ liệu nói chưa có câu nào — dữ liệu thắng');
  });

  test('video chỉ có câu GIỮ CHỖ cũng vào hàng chờ', () {
    final id = v('b', status: 'completed');
    db.replaceVideoSentences(id, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '字幕はまだありません'},
    ]);
    expect(hangCho(), contains(id));
  });

  test('video ĐÃ có câu thật thì KHÔNG vào hàng chờ nữa', () {
    final id = v('c', status: 'waiting_local_source');
    db.replaceVideoSentences(id, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    expect(hangCho(), isNot(contains(id)));
  });

  test('video đã chốt HỎNG VĨNH VIỄN thì không chiếm chỗ mãi', () {
    final id = v('d');
    db.datNguonHongVinhVien(id, 'video bị gỡ khỏi YouTube');
    expect(hangCho(), isNot(contains(id)),
        reason: 'thử lại vô hạn một video đã chết là đốt lượt của video sống');
  });

  test('video không có link YouTube thì không thể đi lấy nguồn', () {
    final id = db.createVideo(
        title: 'x', channel: 'c', level: 'N5', youtubeId: '', official: true);
    expect(hangCho(), isNot(contains(id)));
  });

  test('video RIÊNG của học viên không bị máy nhà đụng vào', () {
    final id = v('e', status: 'completed', official: false);
    expect(hangCho(), isNot(contains(id)),
        reason: 'chỉ video chính thức mới thuộc đường ống này');
  });
}
