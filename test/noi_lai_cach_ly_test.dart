// Nối lại dòng cách ly MỒ CÔI — không xoá.
//
// Ngày 30/8 trong đúng ba phút, một lượt thay câu hàng loạt (xoá rồi chèn lại,
// cấp id mới) làm 856 dòng `translation_qa_quarantine` trỏ vào `sentence_id`
// không còn tồn tại. Chúng không bao giờ được xử lý lại, và làm phồng số đếm
// cách ly lên 40%.
//
// Soi ra: 814/856 nối lại được CHẮC CHẮN qua `text_sha` (băm bản dịch) trong
// cùng video, 42 khớp nhiều câu nên mơ hồ, và KHÔNG dòng nào vô nghĩa. Tức là
// mỗi dòng mồ côi vẫn mô tả một bản dịch CÓ THẬT — xoá đi là mất thông tin QA
// thật, không phải dọn rác.
//
// Hàm này CHƯA nối vào cửa nào. Nó tồn tại để lượt sửa sau này có sẵn một
// công cụ đã được kiểm, thay vì ai đó viết vội một câu UPDATE lúc nửa đêm.

import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late int v;
  setUp(() {
    db = Db.open(':memory:');
    v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5', youtubeId: 'yq', official: true);
  });
  tearDown(() => db.dispose());

  void datCau(List<String> dich) => db.replaceVideoSentences(v, [
        for (var i = 0; i < dich.length; i++)
          {
            'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
            'textJp': '文$i。',
            'translations': {'vi': dich[i]},
          }
      ]);

  test('nối đúng dòng mồ côi về câu mang CÙNG bản dịch', () {
    datCau(['một', 'hai']);
    final cu = db.sentences(v).map((r) => r['id'] as int).toList();
    db.batOCachLy(
        sentenceId: cu[1], locale: 'vi', videoId: v,
        textSha: Db.bamBanDich('hai'), reasons: ['THU'],
        validatorVersion: 'v1');
    // Thay câu ⇒ id mới ⇒ dòng cách ly thành mồ côi.
    datCau(['một', 'hai']);
    expect(db.soCachLyMoCoi(), 1);
    expect(db.noiLaiCachLyMoCoi(), 1);
    expect(db.soCachLyMoCoi(), 0);
    final moi = db.sentences(v).map((r) => r['id'] as int).toList();
    expect(db.oCachLyCua(moi[1], 'vi'), isNotNull);
  });

  test('KHÔNG nối khi nhiều câu cùng bản dịch — thà để mồ côi', () {
    datCau(['giống', 'giống']);
    final cu = db.sentences(v).map((r) => r['id'] as int).toList();
    db.batOCachLy(
        sentenceId: cu[0], locale: 'vi', videoId: v,
        textSha: Db.bamBanDich('giống'), reasons: ['THU'],
        validatorVersion: 'v1');
    datCau(['giống', 'giống']);
    expect(db.noiLaiCachLyMoCoi(), 0,
        reason: 'đoán bừa còn tệ hơn để nguyên — gắn nhầm câu là nói dối');
    expect(db.soCachLyMoCoi(), 1, reason: 'vẫn còn đó, không bị xoá');
  });

  test('KHÔNG xoá gì cả, kể cả dòng không nối được', () {
    datCau(['x']);
    final cu = db.sentences(v).first['id'] as int;
    db.batOCachLy(
        sentenceId: cu, locale: 'vi', videoId: v,
        textSha: 'khong-khop-gi', reasons: ['THU'], validatorVersion: 'v1');
    datCau(['x']);
    final truoc = db.tongCachLy();
    db.noiLaiCachLyMoCoi();
    expect(db.tongCachLy(), truoc, reason: 'nối lại KHÔNG được phép xoá');
  });

  test('chạy lại là vô hại', () {
    datCau(['a', 'b']);
    final cu = db.sentences(v).map((r) => r['id'] as int).toList();
    db.batOCachLy(
        sentenceId: cu[0], locale: 'vi', videoId: v,
        textSha: Db.bamBanDich('a'), reasons: ['THU'], validatorVersion: 'v1');
    datCau(['a', 'b']);
    expect(db.noiLaiCachLyMoCoi(), 1);
    expect(db.noiLaiCachLyMoCoi(), 0);
    expect(db.noiLaiCachLyMoCoi(), 0);
  });

  test('AN TOÀN KHI CHẠY TỰ ĐỘNG: không đụng dòng đã có cha đúng', () {
    // Sắp nối vào vòng tự chữa chạy mỗi 7 phút, nên phải chắc nó không lang
    // thang sửa những dòng đang lành.
    datCau(['a', 'b']);
    final id = db.sentences(v).map((r) => r['id'] as int).toList();
    db.batOCachLy(
        sentenceId: id[0], locale: 'vi', videoId: v,
        textSha: Db.bamBanDich('a'), reasons: ['THU'], validatorVersion: 'v1');
    final truoc = db.oCachLyCua(id[0], 'vi');
    expect(db.noiLaiCachLyMoCoi(), 0);
    final sau = db.oCachLyCua(id[0], 'vi');
    expect(sau!['sentence_id'], truoc!['sentence_id']);
    expect(sau['text_sha'], truoc['text_sha']);
    expect(sau['reasons'], truoc['reasons']);
  });

  test('KHÔNG đổi nội dung bản dịch, chỉ đổi con trỏ', () {
    datCau(['xin chào']);
    final cu = db.sentences(v).first['id'] as int;
    db.batOCachLy(
        sentenceId: cu, locale: 'vi', videoId: v,
        textSha: Db.bamBanDich('xin chào'), reasons: ['THU'],
        validatorVersion: 'v1');
    datCau(['xin chào']);
    db.noiLaiCachLyMoCoi();
    expect(db.sentences(v).first['translations_json'], contains('xin chào'),
        reason: 'phép vá không được chạm vào chữ của học viên');
  });

  test('không có mồ côi thì không làm gì', () {
    datCau(['a']);
    expect(db.soCachLyMoCoi(), 0);
    expect(db.noiLaiCachLyMoCoi(), 0);
  });
}
