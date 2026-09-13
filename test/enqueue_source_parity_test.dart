// BỘ XẾP LỊCH và CỬA /source phải đếm CÙNG MỘT THỨ.
//
// Sự cố production 2/9: `videoCanDich` (SQL) đếm mọi câu thiếu bản dịch, còn
// `/source` (Dart) chỉ phát câu CÓ CHỮ NHẬT (`coChuDeDich`). Chênh nhau là
// những câu như `Ok！`, `Thankyousomuchforwatching` — không có gì để dịch.
//
// Hậu quả: video ĐÃ DỊCH XONG bị xếp hàng lại mỗi 5 phút, và vì bộ xếp lịch sắp
// GẦN-XONG-TRƯỚC với trần 20 việc/vòng, chúng chặn chỗ của video thật sự cần
// dịch. Đo được: 160 video đứng im trong khi worker quay vòng vô ích.
//
// Cùng loại lỗi với vụ furigana (5 chỗ tự trả lời "đã có ruby chưa"), nên test
// này canh đúng một bất biến: HAI BÊN PHẢI RA CÙNG CON SỐ.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

void main() {
  late Db db;
  late Handler worker;

  setUp(() {
    db = Db.open(':memory:');
    worker = buildWorkerJobRouter(db,
        guard: (_) => null, translationIntakeEnabled: () => true).call;
  });
  tearDown(() => db.dispose());

  var n = 0;
  int videoVoi(List<String> cauJp, {required bool dichHet}) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5',
        youtubeId: 'yt${n++}', official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < cauJp.length; i++)
        {
          'ord': i, 'startMs': i * 1000, 'endMs': i * 1000 + 900,
          'textJp': cauJp[i],
          'tokens': const <Map<String, dynamic>>[],
          'words': const <Map<String, dynamic>>[],
          'translations': const <String, String>{},
        }
    ]);
    if (dichHet) {
      for (final s in db.sentences(v)) {
        // Dịch ĐÚNG những câu có chữ Nhật — y như worker ngoài đời làm.
        if (!Db.coChuDeDich(s['text_jp'] as String)) continue;
        // Đủ CẢ BẢY: cửa `/source` phát theo `kNgonNguChoPhep` (7), còn bộ xếp
        // lịch đếm theo `kTiengDangBat` (4). Xem test "bảy tiếng vs bốn tiếng"
        // ở cuối tệp — đó là chỗ lệch THỨ HAI, ghi lại chứ không giấu.
        for (final l in const ['vi', 'my', 'ne', 'id', 'si', 'bn', 'fil']) {
          db.cacheTranslation(s['id'] as int, l, mauDich(l));
        }
      }
    }
    return v;
  }

  /// Số câu cửa /source THẬT SỰ phát ra cho video này.
  Future<int> soCauSourcePhat(int vid) async {
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    final r = await Future.sync(() => worker(Request(
        'GET', Uri.parse('http://x/video-jobs/$jid/source?workerId=w1'))));
    expect(r.statusCode, 200);
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return (b['sentences'] as List).length;
  }

  test('video đã dịch hết câu tiếng Nhật KHÔNG được xếp hàng lại', () {
    final v = videoVoi(
        ['日本語です。', 'Ok！', 'Thankyousomuchforwatching', 'こんにちは。'],
        dichHet: true);
    // `Ok！` và `Thankyousomuchforwatching` KHÔNG có bản dịch — và không cần.
    expect(db.videoCanDich(gioiHan: 100).map((r) => r['id']), isNot(contains(v)),
        reason: 'bộ xếp lịch không được coi câu không-có-chữ-Nhật là việc');
  });

  test('bộ xếp lịch và /source ra CÙNG kết luận: hết việc', () async {
    final v = videoVoi(['日本語です。', 'Ok！', 'HowHaveYouBeenjaan'],
        dichHet: true);
    expect(await soCauSourcePhat(v), 0, reason: '/source: hết việc');
    expect(db.videoCanDich(gioiHan: 100).map((r) => r['id']), isNot(contains(v)),
        reason: 'bộ xếp lịch phải nói y hệt');
  });

  test('video CÒN THIẾU thật thì CẢ HAI bên đều thấy', () async {
    final v = videoVoi(['日本語です。', '会議に出席します。', 'Ok！'],
        dichHet: false);
    expect(db.videoCanDich(gioiHan: 100).map((r) => r['id']), contains(v));
    expect(await soCauSourcePhat(v), 2,
        reason: 'đúng 2 câu có chữ Nhật; `Ok！` không tính');
  });

  test('video CHỈ có câu không-phải-tiếng-Nhật thì không phải việc của ai',
      () async {
    final v = videoVoi(['Ok！', 'Thankyou'], dichHet: false);
    expect(db.videoCanDich(gioiHan: 100).map((r) => r['id']), isNot(contains(v)));
    expect(await soCauSourcePhat(v), 0);
  });

  test('BẢY tiếng được đem đi dịch, nhưng cổng chỉ đòi BỐN', () async {
    // Sếp bật si/bn/fil ngày 4/9. Bẫy: `kTiengDangBat` từng gánh CẢ HAI vai —
    // "đem đi dịch" và "cổng xuất bản đòi". Thêm ba tiếng vào đó là đóng băng
    // toàn bộ việc xuất bản cho tới khi dịch xong cả kho.
    expect(Db.kTiengDich, hasLength(7));
    expect(Db.kTiengDangBat, hasLength(4),
        reason: 'cổng vẫn chỉ đòi bốn — bật thêm tiếng KHÔNG được chặn publish');

    // Video đủ bốn tiếng cổng đòi ⇒ cổng KHÔNG chặn vì lý do dịch...
    final v = videoVoi(['日本語です。'], dichHet: false);
    for (final s in db.sentences(v)) {
      for (final l in Db.kTiengDangBat) {
        db.cacheTranslation(s['id'] as int, l, mauDich(l));
        db.ghiDauQa(s['id'] as int, l, 'v1');
      }
    }
    final chan = db.congXuatBan(v).thieu;
    expect(chan.where((l) => l.startsWith('DICH_THIEU')), isEmpty,
        reason: 'si/bn/fil trống KHÔNG được chặn xuất bản');

    // ...nhưng si/bn/fil VẪN là việc. Hỏi bộ xếp lịch TRƯỚC: `soCauSourcePhat`
    // tạo một job, mà `videoCanDich` loại video đang có việc sống.
    expect(db.videoCanDich(gioiHan: 100).map((r) => r['id']), contains(v),
        reason: 'còn si/bn/fil ⇒ vẫn là việc, vẫn vào hàng');
    expect(await soCauSourcePhat(v), 1, reason: '/source vẫn giao câu đó');
  });

  test('cửa /source giao ĐÚNG bảy tiếng đang dịch', () async {
    // Bất biến giữ nguyên qua mọi lần đổi danh sách: cửa giao ĐÚNG những tiếng
    // đang được đem đi dịch, không hơn không kém. Trước 4/9 đó là bốn; nay bảy.
    final v = videoVoi(['日本語です。'], dichHet: false);
    final jid = db.enqueueVideoJob(v);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    final r = await Future.sync(() => worker(Request(
        'GET', Uri.parse('http://x/video-jobs/$jid/source?workerId=w1'))));
    final b = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect((b['locales'] as List).cast<String>()..sort(),
        [...Db.kTiengDich]..sort());
    expect((b['sentences'] as List).first['missing'], [...Db.kTiengDich]..sort());
  });

  test('cửa GHI vẫn nhận si/bn/fil — bản dịch cũ không bị từ chối', () {
    // Danh sách ĐƯỢC PHÉP GHI giữ nguyên bảy một cách có chủ ý: thu hẹp nó là
    // biến dữ liệu đã có thành dữ liệu không ghi lại được.
    expect(kNgonNguChoPhep, containsAll(['si', 'bn', 'fil']));
  });

  test('sắp GẦN-XONG-TRƯỚC không được để video rác chặn chỗ video thật', () {
    // Video A: đã dịch xong, chỉ còn 2 câu rác ⇒ TRƯỚC bản vá nó đứng đầu hàng.
    videoVoi(['日本語です。', 'Ok！', 'Bye'], dichHet: true);
    // Video B: thiếu thật, rất nhiều.
    final b = videoVoi([for (var i = 0; i < 30; i++) '会議$iに出席します。'],
        dichHet: false);
    final hang = db.videoCanDich(gioiHan: 5).map((r) => r['id']).toList();
    expect(hang, contains(b), reason: 'video cần dịch thật phải vào được hàng');
  });
}

/// Bản dịch mẫu HỢP LỆ theo hệ chữ của từng tiếng.
///
/// Trước 7/9 test ghi `'$l-dịch'` cho mọi tiếng. Sau khi hàng đợi biết kiểm
/// hệ chữ (`Db.dungHeChuDich`), chuỗi Latin không còn được tính là bản dịch
/// tiếng Sinhala/Bengali/Myanmar/Nepal — đúng thiết kế. Dữ liệu mẫu phải
/// thật, chứ không nới bộ kiểm cho vừa dữ liệu giả.
String mauDich(String loc) => const {
      'vi': 'Xong rồi.',
      'id': 'Sudah selesai.',
      'fil': 'Tapos na.',
      'my': 'ပြီးပါပြီ။',
      'ne': 'सकियो।',
      'si': 'අවසන්.',
      'bn': 'শেষ।',
    }[loc] ??
    'Xong rồi.';
