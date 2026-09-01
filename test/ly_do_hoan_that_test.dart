// Lý do HOÃN phải nói ĐÚNG chuyện gì xảy ra.
//
// Sự cố production 1/9: `hoanVideoJob` ghi cứng `WAIT_FOR_FREE_QUOTA` cho MỌI
// nguyên nhân hoãn — hết hạn mức thật, nhà trả 503, model trả JSON hỏng,
// complete bị từ chối vì thiếu tiếng. Admin đọc mã đó nên hiện "CHỜ QUOTA"
// cho 64 video, trong khi 7/8 nhà đang rảnh và bộ định tuyến báo chờ 0 giây.
//
// Nhãn sai còn tệ hơn không có nhãn: sếp nhìn "chờ quota" thì kết luận hệ đang
// đợi hạn mức và không làm gì — trong khi thứ cần làm là đổi nhà.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int videoCoCau(String yt) {
    final v = db.createVideo(
        title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    return v;
  }

  ({int v, int j}) moiViec(String yt) {
    final v = videoCoCau(yt);
    final j = db.enqueueVideoJob(v, priority: 10);
    db.claimVideoJob(worker: 'w');
    return (v: v, j: j);
  }

  Map<String, dynamic> ops(int v) =>
      db.opsVideos().firstWhere((r) => r['id'] == v);

  test('hết hạn mức thật ⇒ WAIT_FOR_FREE_QUOTA + nhóm CHỜ QUOTA', () {
    final x = moiViec('a');
    db.hoanVideoJob(x.j,
        worker: 'w', maLoi: 'WAIT_FOR_FREE_QUOTA', ly_do: 'het han muc');
    expect(db.videoJob(x.j)!['error_code'], 'WAIT_FOR_FREE_QUOTA');
    expect(ops(x.v)['nhom'], 'CHO_QUOTA');
  });

  test('nhà trả 503 ⇒ KHÔNG được gọi là hết hạn mức', () {
    final x = moiViec('b');
    db.hoanVideoJob(x.j,
        worker: 'w',
        maLoi: 'PROVIDER_TEMPORARY_ERROR',
        ly_do: 'mistral: HTTP 503');
    expect(db.videoJob(x.j)!['error_code'], 'PROVIDER_TEMPORARY_ERROR');
    expect(ops(x.v)['nhom'], isNot('CHO_QUOTA'),
        reason: '503 không phải hết hạn mức — nhãn sai làm sếp kết luận sai');
    expect(ops(x.v)['nhom'], 'NHA_LOI_TAM');
  });

  test('JSON hỏng ⇒ nhóm nhà lỗi tạm', () {
    final x = moiViec('c');
    db.hoanVideoJob(x.j,
        worker: 'w', maLoi: 'PROVIDER_BAD_RESPONSE', ly_do: 'JSON khong doc duoc');
    expect(ops(x.v)['nhom'], 'NHA_LOI_TAM');
  });

  test('complete bị từ chối thiếu tiếng ⇒ KHÔNG phải hết hạn mức', () {
    final x = moiViec('d');
    db.hoanVideoJob(x.j,
        worker: 'w', maLoi: 'TRANSLATION_INCOMPLETE', ly_do: 'thieu my');
    expect(ops(x.v)['nhom'], isNot('CHO_QUOTA'));
  });

  test('không truyền mã ⇒ mặc định vẫn là chờ hạn mức (giữ nếp cũ)', () {
    final x = moiViec('e');
    db.hoanVideoJob(x.j, worker: 'w', ly_do: 'x');
    expect(db.videoJob(x.j)!['error_code'], 'WAIT_FOR_FREE_QUOTA');
  });

  test('mã lạ bị từ chối, không âm thầm nhận', () {
    final x = moiViec('f');
    expect(
        () => db.hoanVideoJob(x.j, worker: 'w', maLoi: 'GI_DO', ly_do: 'x'),
        throwsA(isA<ArgumentError>()));
  });

  test('hoãn vẫn TRỪ lại lượt thử, dù vì lý do gì', () {
    final x = moiViec('g');
    final truoc = db.videoJob(x.j)!['attempt'] as int;
    db.hoanVideoJob(x.j,
        worker: 'w', maLoi: 'PROVIDER_TEMPORARY_ERROR', ly_do: 'x');
    expect(db.videoJob(x.j)!['attempt'], truoc - 1,
        reason: 'đổi nhà không được ăn mất lượt thử của video');
  });
}
