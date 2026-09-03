// Phụ đề mới NGẮN HƠN bản đang có = nghi tải cụt, phải chặn.
//
// Sự cố đo được 3/9 trên production: video 329 (anime 24 tập) tụt
// 8.967 → 7.786 câu. Mất đúng 1.181 câu LIỀN MẠCH ở CUỐI (ord 7786..8966),
// phần đầu nguyên vẹn — chữ ký kinh điển của một lượt tải caption bị cụt.
//
// Lưới cũ chỉ chặn khi bản mới DƯỚI 50% bản cũ. 86,8% thì lọt, và 1.181 câu
// bị xoá không ai biết. Cổng nghiệm thu backup mới phát hiện ra, một ngày sau.
//
// Ngưỡng 50% sinh ra để chặn ca "trả về 2 câu". Nó không bảo vệ được video dài:
// mất 13% của 9.000 câu vẫn là mất hơn một nghìn câu.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int videoCoCau(int n) {
    final v = db.createVideo(
        title: 't', channel: 'c', level: 'N5', youtubeId: 'y', official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < n; i++)
        {'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
         'textJp': '元気ですか?'}
    ]);
    return v;
  }

  List<Map<String, dynamic>> lo(int n) => [
        for (var i = 0; i < n; i++)
          {'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
           'textJp': '元気ですか?'}
      ];

  test('CA THẬT: 8.967 → 7.786 phải bị CHẶN', () {
    final v = videoCoCau(8967);
    expect(db.tuChoiThayPhuDe(v, lo(7786)), isNotNull,
        reason: 'mất 1.181 câu liền mạch ở cuối là tải cụt, không phải bản '
            'dựng lại hợp lệ');
  });

  test('tụt mạnh vẫn bị chặn như cũ', () {
    final v = videoCoCau(100);
    expect(db.tuChoiThayPhuDe(v, lo(2)), isNotNull);
    expect(db.tuChoiThayPhuDe(v, lo(40)), isNotNull);
  });

  test('dài BẰNG hoặc HƠN thì cho ghi', () {
    final v = videoCoCau(100);
    expect(db.tuChoiThayPhuDe(v, lo(100)), isNull);
    expect(db.tuChoiThayPhuDe(v, lo(140)), isNull);
  });

  test('lệch NHỎ do cắt câu khác đi thì vẫn cho ghi', () {
    // Tải lại cùng nguồn có thể ngắt câu khác vài đơn vị — đó là chuyện thường,
    // không phải mất dữ liệu.
    final v = videoCoCau(100);
    expect(db.tuChoiThayPhuDe(v, lo(98)), isNull,
        reason: 'lệch 2% là dao động bình thường của bộ ngắt câu');
  });

  test('video dài: mất vài chục câu cũng phải chặn', () {
    final v = videoCoCau(9000);
    expect(db.tuChoiThayPhuDe(v, lo(8900)), isNotNull,
        reason: 'mất 100 câu là mất 100 câu, dù tỷ lệ nhỏ');
  });

  test('A · 9.000 đang có, nguồn trả 7.819 → CHẶN', () {
    final v = videoCoCau(9000);
    expect(db.tuChoiThayPhuDe(v, lo(7819)), isNotNull);
  });

  test('B · 1.000 → 990 cho ghi vì thoả CẢ HAI điều kiện', () {
    // mất 10 câu: ≤10 câu ĐÚNG, và 10 ≤ 2% của 1.000 (=20) ĐÚNG.
    final v = videoCoCau(1000);
    expect(db.tuChoiThayPhuDe(v, lo(990)), isNull);
  });

  test('B · chỉ thoả MỘT điều kiện thì vẫn chặn', () {
    // 1.000 → 989: mất 11 câu. Tỷ lệ vẫn dưới 2%, nhưng số câu vượt 10.
    // Hai điều kiện là VÀ, không phải HOẶC — video càng dài thì tỷ lệ càng
    // không nói lên điều gì, nên cái chặn thật là số câu tuyệt đối.
    expect(db.tuChoiThayPhuDe(videoCoCau(1000), lo(989)), isNotNull);
    // 300 → 294: mất 6 câu (≤10 ĐÚNG) nhưng 6 > 2% của 300 (=6)? 6 > 6 sai
    // ⇒ thoả cả hai ⇒ cho ghi. Ranh giới đúng bằng ngưỡng thì KHÔNG chặn.
    expect(db.tuChoiThayPhuDe(videoCoCau(300), lo(294)), isNull);
    // 200 → 194: mất 6 câu, mà 2% của 200 = 4 ⇒ 6 > 4 ⇒ CHẶN.
    expect(db.tuChoiThayPhuDe(videoCoCau(200), lo(194)), isNotNull);
  });

  test('video CHƯA có gì thì cho ghi', () {
    final v = db.createVideo(
        title: 't', channel: 'c', level: 'N5', youtubeId: 'y2', official: true);
    expect(db.tuChoiThayPhuDe(v, lo(50)), isNull);
  });

  test('nguồn KHÔNG trả câu nào thì chặn', () {
    final v = videoCoCau(10);
    expect(db.tuChoiThayPhuDe(v, const []), isNotNull);
  });

  test('lý do từ chối nói RÕ số câu, để người đọc quyết được', () {
    final v = videoCoCau(8967);
    final ly = db.tuChoiThayPhuDe(v, lo(7786))!;
    expect(ly, contains('8967'));
    expect(ly, contains('7786'));
  });
}
