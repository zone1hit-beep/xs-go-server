// Thuê việc cho worker MÁY NHÀ — chặng nguồn và chặng bóc tiếng.
//
// Sếp đặt yêu cầu vận hành 31/8: Mac tắt thì job GIỮ NGUYÊN, Mac bật lại thì
// tự tiếp tục. Không `failed`, không mất job, không bắt sếp bấm retry.
//
// Nên cơ chế phải là THUÊ CÓ HẠN, không phải "đánh dấu đang xử lý": tiến trình
// chết giữa chừng không để lại vết nào tự gỡ được, còn hạn thuê thì tự hết.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int v(String yt) => db.createVideo(
      title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);

  test('nhận việc CAPTION: một video chỉ về tay MỘT worker', () {
    final a = v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION');
    expect(x!['id'], a);
    expect(db.nhanViecNguon(worker: 'mac-2', loai: 'CAPTION'), isNull,
        reason: 'hai máy cùng tải một video là đốt băng thông và ghi đè nhau');
  });

  test('hết hạn thuê thì việc tự quay lại hàng đợi — Mac tắt giữa chừng', () {
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION', giay: 1)!;
    expect(db.nhanViecNguon(worker: 'mac-2', loai: 'CAPTION'), isNull);
    db.epHetHanThueNguon(x['id'] as int);          // giả lập Mac tắt
    final y = db.nhanViecNguon(worker: 'mac-2', loai: 'CAPTION');
    expect(y?['id'], x['id'], reason: 'không mất việc, không cần ai bấm lại');
    expect(db.video(x['id'] as int)!['status'], isNot('failed'),
        reason: 'Mac tắt KHÔNG phải là video hỏng');
  });

  test('nhịp tim gia hạn — việc dài không bị cướp giữa chừng', () {
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION', giay: 2)!;
    expect(db.nhipTimNguon(x['id'] as int, worker: 'mac-1', giay: 900), isTrue);
    expect(db.nhanViecNguon(worker: 'mac-2', loai: 'CAPTION'), isNull);
  });

  test('chỉ CHỦ THUÊ mới gia hạn được', () {
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION')!;
    expect(db.nhipTimNguon(x['id'] as int, worker: 'ke-la', giay: 900), isFalse);
  });

  test('SOURCE ONCE: có câu thật rồi thì không nhận lại nữa', () {
    final a = v('a');
    db.replaceVideoSentences(a, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    expect(db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION'), isNull,
        reason: 'tải lại YouTube cho video đã có nguồn là việc thừa');
  });

  test('hàng CAPTION và hàng ASR tách nhau — ASR chậm không chặn caption', () {
    final nhanh = v('nhanh');
    final cham = v('cham');
    db.datCanAsr(cham, 'không có track ja; language=ja');
    expect(db.nhanViecNguon(worker: 'm', loai: 'CAPTION')!['id'], nhanh);
    expect(db.nhanViecNguon(worker: 'm', loai: 'ASR')!['id'], cham);
  });

  test('trả việc thì máy khác nhận được ngay', () {
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION')!;
    db.traViecNguon(x['id'] as int, worker: 'mac-1');
    expect(db.nhanViecNguon(worker: 'mac-2', loai: 'CAPTION')?['id'], x['id']);
  });

  test('thử quá nhiều lần thì dừng, không quay vòng vô hạn', () {
    final a = v('a');
    for (var i = 0; i < Db.kNguonThuToiDa; i++) {
      final x = db.nhanViecNguon(worker: 'm', loai: 'CAPTION');
      expect(x, isNotNull, reason: 'lần thử ${i + 1} phải còn nhận được');
      db.epHetHanThueNguon(x!['id'] as int);
    }
    expect(db.nhanViecNguon(worker: 'm', loai: 'CAPTION'), isNull);
    expect((db.video(a)!['error_reason'] as String?) ?? '', isNotEmpty,
        reason: 'dừng thì phải nói vì sao');
  });

  test('video ĐANG bị thuê không hiện trong hàng chờ chung', () {
    // Vòng ống cũ (`source_worker.py`) đọc thẳng hàng chờ mà không thuê. Nếu
    // hàng chờ vẫn trả video đang có máy khác giữ thì hai tiến trình cùng tải
    // một video: tốn băng thông, và hai lượt ghi đè nhau.
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION')!;
    expect(db.videoCanLayNguonLocal(gioiHan: 50).map((r) => r['id']),
        isNot(contains(x['id'])));
  });

  test('hết hạn thuê thì hiện lại trong hàng chờ chung', () {
    v('a');
    final x = db.nhanViecNguon(worker: 'mac-1', loai: 'CAPTION')!;
    db.epHetHanThueNguon(x['id'] as int);
    expect(db.videoCanLayNguonLocal(gioiHan: 50).map((r) => r['id']),
        contains(x['id']));
  });

  test('hàng ASR cũng ẩn việc đang bị thuê', () {
    final a = v('a');
    db.datCanAsr(a, 'x');
    db.nhanViecNguon(worker: 'mac-1', loai: 'ASR');
    expect(db.videoCanAsr(gioiHan: 50), isEmpty);
  });
}
