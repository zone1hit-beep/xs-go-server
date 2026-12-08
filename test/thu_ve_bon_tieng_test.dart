// Sếp chốt 27/9/2026: thu sản phẩm về BỐN tiếng đầu — "7 ngôn ngữ lâu quá".
//
// Đo trên bản sao KNOWN_GOOD 26/9 (91.570 câu) TRƯỚC khi sửa:
//   còn thiếu 4 tiếng:  5.191 ô
//   còn thiếu 7 tiếng: 38.035 ô  ⇒ si/bn/fil = 86% khối lượng còn lại
//   139 video còn treo; 47 trong số đó XONG NGAY khi thôi đòi ba tiếng ấy
//
// Chỗ phải sửa là `kTiengDich` (E) — tiếng ĐƯỢC ĐEM ĐI DỊCH. `_kTiengPhatViec`
// đi theo nó, nên đây là một điểm duy nhất quyết định hàng đợi phát ra gì.
//
// Ba danh sách KHÁC cố ý KHÔNG thu, và mỗi cái có lý do riêng — test này canh
// cả việc chúng KHÔNG bị thu theo, vì gộp lại là cách nhanh nhất để mất khả
// năng mở lại.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

void main() {
  test('kTiengDich về BỐN — đây là cái cắt 86% khối lượng', () {
    expect(Db.kTiengDich, ['vi', 'my', 'ne', 'id']);
    for (final l in ['si', 'bn', 'fil']) {
      expect(Db.kTiengDich, isNot(contains(l)), reason: l);
    }
  });

  test('video RIÊNG cũng về BỐN — không hứa thứ chặng dịch đã dừng', () {
    expect(Db.kLocaleVideoRieng, ['vi', 'my', 'ne', 'id']);
    for (final l in ['si', 'bn', 'fil']) {
      expect(Db.videoRiengDichDuoc(l), isFalse,
          reason: 'chặng dịch không còn nhận $l, nên nhận video $l vào là hứa '
              'một bản dịch không bao giờ tới');
    }
  });

  test('locale SẢN PHẨM giữ BẢY — người đã chọn si không bị ép về tiếng Việt',
      () {
    // Đây là chỗ dễ thu theo nhất và cũng là chỗ SAI nhất nếu thu. Danh sách
    // này là cửa NHẬN mã ngôn ngữ hồ sơ; thu nó xuống bốn thì `locHopLe('si')`
    // trả null và người đã chọn සිංහල bị coi là mã lạ — đúng lỗi đã đo 2/9.
    expect(Db.kLocaleSanPham.length, 7);
    for (final l in ['si', 'bn', 'fil']) {
      expect(Db.locHopLe(l), l);
    }
  });

  test('cửa GHI giữ BẢY — 80.665 ô si đã dịch không bị từ chối', () {
    for (final l in ['si', 'bn', 'fil']) {
      expect(kNgonNguChoPhep, contains(l),
          reason: 'thu cửa ghi xuống bốn là tự chặn chính dữ liệu mình đã có');
    }
  });

  test('cổng XUẤT BẢN vẫn BỐN như trước — thu hồi không đụng tới nó', () {
    expect(Db.kTiengDangBat, ['vi', 'my', 'ne', 'id']);
  });

  test('bốn khái niệm vẫn là bốn HẰNG SỐ riêng, dù ba cái nay trùng nội dung',
      () {
    // KHÔNG dùng `identical` được, và điều đó đáng ghi lại: Dart gộp chung một
    // thực thể cho mọi `const` danh sách có nội dung giống nhau, nên sau khi
    // `kTiengDich` về bốn thì `identical(kTiengDich, kTiengDangBat)` là TRUE
    // dù chúng là hai khai báo khác nhau ở hai chỗ khác nhau.
    //
    // Nghĩa là mọi cổng canh "hai danh sách chưa bị gộp" viết bằng `identical`
    // chỉ ĐÚNG khi nội dung còn khác nhau — tức là nó im lặng đúng lúc cần
    // canh nhất. Nên ở đây canh bằng thứ kiểm được: từng hằng số vẫn tồn tại
    // với đúng giá trị của nó, và ai xoá một cái để dùng chung cái kia thì
    // dòng tương ứng vỡ.
    expect(Db.kLocaleSanPham.length, 7);
    expect(Db.kTiengDich, ['vi', 'my', 'ne', 'id']);
    expect(Db.kTiengDangBat, ['vi', 'my', 'ne', 'id']);
    expect(Db.kLocaleVideoRieng, ['vi', 'my', 'ne', 'id']);
    // Ba cái sau TRÙNG nội dung — đúng lúc dễ bị "dọn cho gọn" nhất. Gộp thì
    // lần sau bật một tiếng để DỊCH sẽ lập tức chặn XUẤT BẢN cả thư viện cho
    // tới khi tiếng đó dịch xong, đúng cái §83 đã đo.
  });

  group('hàng đợi thôi phát việc cho tiếng đã thu', () {
    late Db db;
    setUp(() => db = Db.open(':memory:'));
    tearDown(() => db.dispose());

    Map<String, dynamic> cau(String jp, Map<String, String> dich) => {
          'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': jp,
          'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': dich,
        };

    test('video đủ BỐN tiếng thì HẾT việc, không treo vì si/bn/fil', () {
      final v = db.createVideo(
          title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt-thu4',
          official: true);
      // Đủ bốn tiếng chính, si/bn/fil để TRỐNG — đúng trạng thái của 47 video
      // đang treo trước lần thu này.
      db.replaceVideoSentences(v, [
        cau('今日は寒い。',
            {'vi': 'Hôm nay lạnh.', 'my': 'ခဲ', 'ne': 'जाडो', 'id': 'Dingin'}),
      ]);
      expect(db.thieuBanDich(v), isEmpty,
          reason: 'đây chính là 47 video về đích nhờ lần thu này');
    });

    test('vẫn bắt được video thiếu tiếng CHÍNH', () {
      final v = db.createVideo(
          title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt-thieu',
          official: true);
      db.replaceVideoSentences(v, [cau('今日は寒い。', {'vi': 'Hôm nay lạnh.'})]);
      expect(db.thieuBanDich(v), ['my', 'ne', 'id']);
    });
  });
}
