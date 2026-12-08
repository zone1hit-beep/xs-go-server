// CỔNG XUẤT BẢN CỨNG — luật của sếp: UNKNOWN = FAIL = KHÔNG PUBLISH.
//
// Đây là thay đổi lớn nhất về QUYỀN trong hệ thống: từ trước tới nay chỉ NGƯỜI
// mới publish. Nên cổng này phải từ chối cả những thứ nó KHÔNG ĐO ĐƯỢC, không
// riêng những thứ nó đo được là sai.
//
// Hôm nay đã có ba lần công cụ đo của chính tôi biến lỗi thành "không thiếu
// gì". Nếu logic đó nằm trong đường publish thì nó đẩy bài hỏng ra cho học
// viên. Vì vậy mọi phép kiểm ở đây mặc định TRƯỢT khi thiếu bằng chứng.
import 'dart:convert';

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int vid;

  /// Video "sạch hoàn toàn" — mọi test bên dưới bẻ ĐÚNG MỘT thứ từ đây.
  int videoSach({int n = 3}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yt${DateTime.now().microsecondsSinceEpoch}',
        official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < n; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。',
          'tokens': [
            {'surface': '文$i', 'reading': 'ぶん', 'tappable': true},
            {'surface': '。', 'tappable': false}
          ],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    for (final s in db.sentences(v)) {
      for (final l in Db.kTiengDangBat) {
        db.cacheTranslation(s['id'] as int, l, '$l-bản dịch');
        db.ghiDauQa(s['id'] as int, l, 'v1');
      }
    }
    db.updateVideoStatus(v,
        status: 'completed', errorReason: '', furiganaStatus: 'FURIGANA_READY');
    return v;
  }

  setUp(() {
    db = Db.open(':memory:');
    vid = videoSach();
  });
  tearDown(() => db.dispose());

  _duongGhiThatCoDauVet();
  _thayCauGiuDauVetQa();

  test('video sạch hoàn toàn thì ĐẠT', () {
    final r = db.congXuatBan(vid);
    expect(r.ok, isTrue, reason: r.thieu.join(' · '));
  });

  test('chỉ có câu giữ chỗ → TRƯỢT', () {
    final v = db.createVideo(
        title: 'x', channel: 'c', level: 'N5', youtubeId: 'ytz', official: true);
    expect(db.congXuatBan(v).ok, isFalse);
    expect(db.congXuatBan(v).thieu, contains('PHU_DE'));
  });

  test('thiếu MỘT tiếng đang bật → TRƯỢT', () {
    final s = db.sentences(vid).first;
    db.xoaBanDichChoTest(s['id'] as int, 'my');
    final r = db.congXuatBan(vid);
    expect(r.ok, isFalse);
    expect(r.thieu.join(), contains('my'));
  });

  test('có bản dịch nhưng KHÔNG có dấu vết QA → TRƯỢT (UNKNOWN = FAIL)', () {
    // Đây là ca quan trọng nhất. Ô do đường AI trả tiền cũ ghi vào KHÔNG đi qua
    // bộ kiểm tất định nào — không đo được nghĩa là không được publish.
    final s = db.sentences(vid).first;
    db.xoaDauQaChoTest(s['id'] as int, 'vi');
    final r = db.congXuatBan(vid);
    expect(r.ok, isFalse);
    expect(r.thieu.join(), contains('QA'));
  });

  test('cổng KHÔNG đọc nhãn furigana — chỉ đọc dữ liệu', () {
    // Từ 1/9 cổng bỏ hẳn lý do 'FURIGANA' (suy từ nhãn). Nhãn là bản sao, và
    // bản sao thì có lúc cũ; 197 video từng mang nhãn READY trong khi 72 trong
    // số đó còn thiếu. Video này CÓ ruby thật, nên dù nhãn nói PENDING nó vẫn
    // qua chốt furigana — đúng ý: cổng đo dữ liệu, không đo lời khai.
    db.updateVideoStatus(vid, furiganaStatus: 'FURIGANA_PENDING');
    final t = db.congXuatBan(vid).thieu;
    expect(t, isNot(contains('FURIGANA')));
    expect(t, isNot(contains('FURIGANA_RONG')));
  });

  test('furigana báo READY nhưng KHÔNG có ruby thật → TRƯỢT', () {
    // Trạng thái nói dối đã xảy ra thật hôm nay. Cổng không được tin trạng
    // thái — phải nhìn dữ liệu.
    final v = videoSach();
    db.xoaRubyChoTest(v);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
    expect(db.congXuatBan(v).thieu, contains('FURIGANA_RONG'));
  });

  test('mốc thời gian sai → TRƯỢT', () {
    final v = videoSach();
    db.datMocThoiGianChoTest(v, 0, 5000, 1000); // kết thúc TRƯỚC lúc bắt đầu
    expect(db.congXuatBan(v).thieu, contains('MOC_THOI_GIAN'));
  });

  test('video đang có việc HỎNG → TRƯỢT', () {
    final j = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w', leaseSeconds: 60);
    db.failVideoJob(j, worker: 'w', errorCode: 'X', retryable: false);
    expect(db.congXuatBan(vid).thieu, contains('VIEC_HONG'));
  });

  // Sự cố production 8/12: worker mất liên lạc để lại dòng FAILED vĩnh viễn
  // dù việc làm lại SAU đó đã xong — 16 video đủ mọi thứ bị chặn mãi.
  int viecHong() {
    final j = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w', leaseSeconds: 60);
    db.failVideoJob(j, worker: 'w', errorCode: 'LEASE_EXPIRED', retryable: false);
    return j;
  }

  int viecXong() {
    final j = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w', leaseSeconds: 600);
    db.completeVideoJob(j, worker: 'w');
    expect(db.videoJob(j)!['status'], 'READY_FOR_REVIEW');
    return j;
  }

  Map<String, dynamic> ops(int v) =>
      db.opsVideos().firstWhere((r) => r['id'] == v);

  test('việc hỏng CŨ đã có lần làm lại XONG sau nó → KHÔNG chặn', () {
    viecHong();
    viecHong();
    viecXong();
    final r = db.congXuatBan(vid);
    expect(r.thieu, isNot(contains('VIEC_HONG')));
    expect(r.ok, isTrue, reason: r.thieu.join(' · '));
    // Admin phải nói ĐÚNG điều cổng thật nói.
    expect(ops(vid)['congXuatBan'], isNot(contains('VIEC_HONG')));
    expect(ops(vid)['nhom'], 'HOAN_THIEN');
  });

  test('việc hỏng cũ, việc sau mới CHỜ CHẠY (chưa xong) → vẫn TRƯỢT', () {
    viecHong();
    db.enqueueVideoJob(vid); // PENDING chưa chứng minh gì
    expect(db.congXuatBan(vid).thieu, contains('VIEC_HONG'));
    expect(ops(vid)['congXuatBan'], contains('VIEC_HONG'));
    expect(ops(vid)['nhom'], isNot('HOAN_THIEN'));
  });

  test('việc HỎNG MỚI NHẤT (sau một lần đã xong) → vẫn TRƯỢT', () {
    final j1 = viecXong();
    db.rejectVideoJob(j1, reason: 'admin chê');
    viecHong();
    expect(db.congXuatBan(vid).thieu, contains('VIEC_HONG'));
    expect(ops(vid)['congXuatBan'], contains('VIEC_HONG'));
  });

  test('Admin thấy việc hỏng cũ dù có việc sống khác → giống cổng thật', () {
    // Bản trước chỉ đọc MỘT việc/ video trong bảng ops nên ghi "Hoàn thiện"
    // cho video cổng thật đang chặn.
    viecHong();
    db.enqueueVideoJob(vid);
    final o = ops(vid);
    expect(o['congXuatBan'], db.congXuatBan(vid).thieu);
  });

  test('video trạng thái failed → TRƯỢT', () {
    db.updateVideoStatus(vid, status: 'failed', errorReason: 'gì đó');
    expect(db.congXuatBan(vid).thieu, contains('TRANG_THAI_VIDEO'));
  });

  test('bản dịch chép nguyên câu Nhật → TRƯỢT', () {
    final s = db.sentences(vid).first;
    db.cacheTranslation(s['id'] as int, 'vi', s['text_jp'] as String);
    expect(db.congXuatBan(vid).thieu, contains('CHEP_NGUYEN'));
  });

  test('bản dịch rỗng/khoảng trắng → TRƯỢT', () {
    final s = db.sentences(vid).first;
    db.cacheTranslation(s['id'] as int, 'ne', '   ');
    expect(db.congXuatBan(vid).ok, isFalse);
  });

  test('ord bị trùng → TRƯỢT', () {
    final v = videoSach();
    db.datOrdChoTest(v, 2, 0); // câu cuối lấy ord 0 → trùng
    expect(db.congXuatBan(v).thieu, contains('ORD_TRUNG'));
  });

  test('cổng liệt kê ĐỦ mọi lý do trượt, không dừng ở lý do đầu', () {
    final v = db.createVideo(
        title: 'x', channel: 'c', level: 'N5', youtubeId: 'yty', official: true);
    db.updateVideoStatus(v, status: 'failed');
    final r = db.congXuatBan(v);
    expect(r.thieu.length, greaterThan(1),
        reason: 'sếp cần thấy hết vấn đề trong một lần, không sửa từng cái');
  });
}

/// Đường ghi THẬT phải để lại dấu vết QA — không chỉ hàm test.
void _duongGhiThatCoDauVet() {
  test('ghiBanDich để lại dấu vết QA cho mọi ô nó viết', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytq', official: true);
    db.replaceVideoSentences(v, [
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '文0。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    final sid = db.sentences(v).first['id'] as int;
    db.ghiBanDich(
      idemKey: 'k1', jobId: 1, videoId: v, sourceRevision: 'r1',
      theoCauId: {sid: {'vi': 'xin chào', 'my': 'မင်္ဂလာပါ'}},
      validatorVersion: 'v1',
    );
    final s = db.sentences(v).first;
    final qa = jsonDecode(s['validated_json'] as String) as Map;
    expect(qa['vi'], 'v1');
    expect(qa['my'], 'v1');
    expect(qa['ne'], isNull, reason: 'chỉ đánh dấu ô THẬT SỰ được ghi');
    db.dispose();
  });
}

/// Thay câu (gắn ruby) KHÔNG được xoá dấu vết QA.
void _thayCauGiuDauVetQa() {
  test('replaceVideoSentences giữ dấu vết QA theo ord', () {
    final db = Db.open(':memory:');
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'ytqa', official: true);
    Map<String, dynamic> cau(int i, List<Map<String, dynamic>> tokens) => {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': '文$i。', 'tokens': tokens,
          'words': const <Map<String, dynamic>>[],
          'translations': {for (final l in Db.kTiengDangBat) l: '$l-ok'},
        };
    db.replaceVideoSentences(v, [cau(0, const [])]);
    for (final l in Db.kTiengDangBat) {
      db.ghiDauQa(db.sentences(v).first['id'] as int, l, 'v1');
    }
    // Route furigana gắn ruby bằng cách THAY toàn bộ câu.
    db.replaceVideoSentences(v, [
      cau(0, [
        {'surface': '文0', 'reading': 'ぶん', 'tappable': true}
      ])
    ]);
    final qa = jsonDecode(db.sentences(v).first['validated_json'] as String)
        as Map<String, dynamic>;
    expect(qa.keys.toSet(), Db.kTiengDangBat.toSet(),
        reason: 'mất dấu vết QA thì video đã dịch xong bỗng thành "không đo được"');
    db.dispose();
  });
}
