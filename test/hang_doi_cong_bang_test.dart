// Một video kẹt KHÔNG được giữ đầu hàng đợi mãi mãi.
//
// Sự cố đo được 31/8 ngay sau khi bật bể nhà miễn phí: video 225 còn đúng MỘT
// ô (`v225-s117/id`) mà ô đó không bao giờ qua bộ kiểm — bản dịch giữ nguyên
// chữ Hán 爆笑. Bộ xếp lịch xếp "gần xong đứng trước", còn cửa nhận việc xếp
// theo id tăng dần, nên video 225 thắng MỌI lượt nhận việc. Video 332 (thiếu
// 1.220 ô) đứng cuối và không bao giờ tới lượt.
//
// Sếp đặt yêu cầu vận hành: dịch chậm KHÔNG được chặn việc thêm video mới, và
// hàng đợi phải chạy dần qua TOÀN BỘ tồn đọng. Một việc thử mãi không xong thì
// phải nhường lượt, chứ không phải biến mất — bản dịch vẫn còn thiếu, cổng
// xuất bản vẫn phải chặn.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int videoCoCau(String ten) {
    final v = db.createVideo(
        title: ten, channel: 'c', level: 'N5', youtubeId: ten, official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    return v;
  }

  test('việc hoãn mãi không tiến phải nhường lượt cho việc mới', () {
    final ket = videoCoCau('ket');      // việc cũ, kẹt ở một ô không qua bộ kiểm
    final moi = videoCoCau('moi');      // video sếp vừa thêm
    db.enqueueVideoJob(ket, priority: 10);
    final jMoi = db.enqueueVideoJob(moi, priority: 10);

    // Việc kẹt đã chạy vài vòng mà không thêm được ô nào. Đây là đường THẬT:
    // worker gọi /defer, và /defer cố ý TRỪ `attempt` — nên không thể dựa vào
    // `attempt` để nhận ra nó đang kẹt.
    for (var i = 0; i < 3; i++) {
      final c = db.claimVideoJob(worker: 'w')!;
      db.hoanVideoJob(c['id'] as int, worker: 'w', ly_do: 'kẹt một ô');
    }

    final c = db.claimVideoJob(worker: 'w');
    expect(c!['id'], jMoi,
        reason: 'video mới PHẢI tới lượt, không đứng sau video kẹt mãi mãi');
  });

  test('có tiến thì được xoá dấu, không bị tụt hạng oan', () {
    final v = videoCoCau('dai');
    final j = db.enqueueVideoJob(v, priority: 10);
    final c = db.claimVideoJob(worker: 'w')!;
    db.hoanVideoJob(c['id'] as int, worker: 'w', ly_do: 'hết hạn mức');
    expect(db.videoJob(j)!['luot_khong_tien'], 1);

    final c2 = db.claimVideoJob(worker: 'w')!;
    db.ghiBanDich(
        idemKey: 'k1',
        jobId: j,
        videoId: v,
        sourceRevision: db.sourceRevision(v),
        theoCauId: {
          (db.sentences(v).first['id'] as int): {'vi': 'Khoẻ không?'}
        });
    expect(db.videoJob(j)!['luot_khong_tien'], 0,
        reason: 'video đông câu cần nhiều vòng mới xong — có tiến là phải xoá dấu');
    expect(c2['id'], j);
  });

  test('ưu tiên cao vẫn thắng lượt thử', () {
    final thap = videoCoCau('thap');
    final cao = videoCoCau('cao');
    db.enqueueVideoJob(thap, priority: 0);
    final jCao = db.enqueueVideoJob(cao, priority: 10);
    final c = db.claimVideoJob(worker: 'w');
    expect(c!['id'], jCao,
        reason: 'ưu tiên là trục chính, lượt thử chỉ phá hoà bên trong');
  });
}
