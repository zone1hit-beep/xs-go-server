// Trạng thái FURIGANA_READY phải được kiểm lại bằng DỮ LIỆU.
//
// Lượt backlog 30/8 đánh READY cho 87 video trong khi 0 dòng ruby được ghi
// (worker gửi sai tên trường). Nhãn nói xong, dữ liệu nói chưa. Dữ liệu thắng.
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  setUp(() => db = Db.open(':memory:'));
  tearDown(() => db.dispose());

  int video(String yt, {required bool coRuby}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語です。',
        'tokens': coRuby
            ? [
                {'surface': '日本語', 'reading': 'にほんご', 'tappable': true}
              ]
            : const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
    return v;
  }

  test('READY mà KHÔNG có ruby thật → trả về hàng chờ', () {
    final v = video('yt1', coRuby: false);
    expect(db.suaTrangThaiFuriganaSai(), 1);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_PENDING');
  });

  test('READY và CÓ ruby thật → giữ nguyên', () {
    final v = video('yt2', coRuby: true);
    expect(db.suaTrangThaiFuriganaSai(), 0);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_READY');
  });

  test('chạy hai lần không đếm trùng', () {
    video('yt3', coRuby: false);
    expect(db.suaTrangThaiFuriganaSai(), 1);
    expect(db.suaTrangThaiFuriganaSai(), 0);
  });

  test('video chưa có phụ đề thật thì không đụng tới', () {
    final v = db.createVideo(
        title: 'trống', channel: 'c', level: 'N5', youtubeId: 'yt4',
        official: true);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
    expect(db.suaTrangThaiFuriganaSai(), 0);
  });

  test('sau khi sửa thì video quay lại danh sách chờ', () {
    final v = video('yt5', coRuby: false);
    db.suaTrangThaiFuriganaSai();
    expect(db.videoCanGanFurigana(gioiHan: 10).map((r) => r['id']), contains(v));
  });
}
