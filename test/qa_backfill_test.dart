// BACKFILL DẤU VẾT QA — đóng dấu cho bản dịch DI SẢN mà không gọi AI trả tiền.
//
// Bối cảnh: hàng nghìn ô (câu × tiếng) được đường AI TRẢ TIỀN cũ ghi vào trước
// 30/8 không mang dấu vết bộ kiểm nào, cộng thêm những ô mất dấu vì lỗi lịch sử
// ở `replaceVideoSentences`. Cổng xuất bản cứng coi ô không dấu vết là KHÔNG ĐO
// ĐƯỢC, và không đo được = KHÔNG PUBLISH — nên những video đó kẹt vĩnh viễn.
//
// Luật mà bộ test này canh:
//   • máy chủ KHÔNG tin worker: sai băm / sai video / tiếng đã tắt ⇒ TỪ CHỐI
//   • ô TRƯỢT bộ kiểm KHÔNG bao giờ được đóng dấu, chỉ bị xếp vào diện dịch lại
//   • bản dịch hỏng KHÔNG bị xoá — học viên đang đọc nó
//   • diện dịch lại mặc định TẮT; bật lên mới đè, và chỉ đè đúng ô đã bị loại
//   • cửa worker vẫn KHÔNG có đường nào tới publish
//
// Test viết theo MÃ API thật (đọc `lib/job_queue.dart`), không theo trí nhớ —
// bài học §91: test viết theo trí nhớ chỉ chứng minh hai chỗ sai giống nhau.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/job_queue.dart';

void main() {
  late Db db;
  late int vid;
  late Handler worker;
  var workerOk = true;
  var intakeOn = true;
  var requeueOn = false;

  /// Video giống hệt thứ đường AI trả tiền cũ để lại: có phụ đề thật, có ruby,
  /// có bản dịch đủ bốn tiếng — và KHÔNG có dấu vết QA nào.
  int videoDiSan({int n = 3}) {
    final v = db.createVideo(
        title: 'v',
        channel: 'c',
        level: 'N5',
        youtubeId: 'yt${DateTime.now().microsecondsSinceEpoch}',
        official: true);
    db.replaceVideoSentences(v, [
      for (var i = 0; i < n; i++)
        {
          'ord': i,
          'startMs': i * 1000,
          'endMs': i * 1000 + 900,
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
        db.cacheTranslation(s['id'] as int, l, '$l-bản dịch cũ');
      }
    }
    db.updateVideoStatus(v,
        status: 'completed', errorReason: '', furiganaStatus: 'FURIGANA_READY');
    return v;
  }

  setUp(() {
    db = Db.open(':memory:');
    workerOk = true;
    intakeOn = true;
    requeueOn = false;
    vid = videoDiSan();
    worker = buildWorkerJobRouter(db,
        guard: (_) => workerOk ? null : Response.forbidden('không phải worker'),
        translationIntakeEnabled: () => intakeOn,
        qaRequeueEnabled: () => requeueOn).call;
  });
  tearDown(() => db.dispose());

  Future<Response> call(String method, String path, [Object? body]) =>
      Future.sync(() => worker(Request(method, Uri.parse('http://x$path'),
          headers: body == null ? null : {'content-type': 'application/json'},
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> j(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  /// Mọi ô của video, dạng worker nhìn thấy.
  Future<List<Map<String, dynamic>>> doc(int v) async {
    final r = await call('GET', '/qa-backfill/$v?limit=300');
    expect(r.statusCode, 200);
    return ((await j(r))['sentences'] as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Payload ĐẠT cho toàn bộ ô đang thiếu dấu — các test hỏng bẻ MỘT chi tiết.
  Future<Map<String, dynamic>> nopDat(int v,
      {String bo = 'v1', String? rev}) async {
    final pass = <Map<String, dynamic>>[];
    for (final s in await doc(v)) {
      for (final e in (s['cells'] as Map).entries) {
        pass.add({
          'stableId': s['stableId'],
          'locale': e.key,
          'textSha': Db.bamBanDich(e.value as String),
        });
      }
    }
    return {
      'workerId': 'w-qa',
      'validatorVersion': bo,
      'sourceRevision': rev ?? db.sourceRevision(v),
      'pass': pass,
    };
  }

  test('băm bản dịch: hằng số ghim CHUNG với worker Python', () {
    // Hai đầu phải băm y hệt nhau, nếu không máy chủ từ chối SẠCH mọi ô. Ghim
    // vào cùng ba giá trị chứ không vào cùng một câu mô tả — `bam()` bên
    // scripts/translation/test_qa_backfill.py canh đúng ba số này.
    expect(Db.bamBanDich('vi-bản dịch cũ'), '97ab5d09d3be1285');
    expect(Db.bamBanDich('文0。'), 'e8591a6e9a52e439');
    expect(Db.bamBanDich(''), 'e3b0c44298fc1c14');
  });

  // ------------------------------------------------------------------ ĐỌC ---

  test('cửa chỉ trả ô CÓ bản dịch mà THIẾU dấu vết', () async {
    final ds = await doc(vid);
    expect(ds.length, 3);
    for (final s in ds) {
      expect((s['cells'] as Map).keys.toSet(), Db.kTiengDangBat.toSet());
    }
  });

  test('ô đã có dấu vết thì KHÔNG xuất hiện nữa', () async {
    final s0 = db.sentences(vid).first['id'] as int;
    db.ghiDauQa(s0, 'vi', 'v1');
    final ds = await doc(vid);
    final o = ds.firstWhere((e) => e['ord'] == 0);
    expect((o['cells'] as Map).containsKey('vi'), isFalse);
    expect((o['cells'] as Map).containsKey('my'), isTrue);
  });

  test('ô THIẾU HẲN bản dịch không phải việc của cửa này', () async {
    final s0 = db.sentences(vid).first['id'] as int;
    db.xoaBanDichChoTest(s0, 'vi');
    final o = (await doc(vid)).firstWhere((e) => e['ord'] == 0);
    expect((o['cells'] as Map).containsKey('vi'), isFalse,
        reason: 'ô rỗng là việc của /source, không phải của backfill');
  });

  test('si/bn/fil KHÔNG bao giờ lọt vào cửa này', () async {
    for (final s in db.sentences(vid)) {
      for (final l in ['si', 'bn', 'fil']) {
        db.cacheTranslation(s['id'] as int, l, '$l-cũ');
      }
    }
    for (final s in await doc(vid)) {
      expect((s['cells'] as Map).keys.toSet(), Db.kTiengDangBat.toSet());
    }
  });

  test('cửa ĐỌC vẫn sống khi cờ nhận bản dịch TẮT — đo được phải luôn đo được',
      () async {
    intakeOn = false;
    expect((await call('GET', '/qa-backfill/$vid')).statusCode, 200);
    expect((await call('GET', '/qa-backfill/videos')).statusCode, 200);
    // Nhưng cửa GHI thì đóng hẳn.
    expect((await call('POST', '/qa-backfill/$vid', await nopDat(vid)))
        .statusCode, 404);
  });

  test('không có token worker ⇒ mọi cửa mới đều 403', () async {
    workerOk = false;
    for (final p in [
      '/qa-backfill/videos',
      '/qa-backfill/$vid',
      '/qa-quarantine',
      '/publish-gate',
      '/publish-gate/$vid',
    ]) {
      expect((await call('GET', p)).statusCode, 403, reason: p);
    }
    expect((await call('POST', '/qa-backfill/$vid', {})).statusCode, 403);
  });

  // ------------------------------------------------------------------ GHI ---

  test('ô ĐẠT được đóng dấu, và cổng xuất bản hết QA_THIEU', () async {
    expect(db.congXuatBan(vid).thieu, contains('QA_THIEU:vi'));
    final r = await call('POST', '/qa-backfill/$vid', await nopDat(vid));
    expect(r.statusCode, 200);
    final b = await j(r);
    expect(b['stamped'], 12, reason: '3 câu × 4 tiếng');
    expect(b['rejected'], 0, reason: (b['rejectReasons'] as List).join(' · '));
    final g = db.congXuatBan(vid);
    expect(g.ok, isTrue, reason: g.thieu.join(' · '));
  });

  test('nộp lại lượt cũ: đã có dấu thì báo daCo, KHÔNG cộng khống', () async {
    // Cùng MỘT payload gửi hai lần — worker mất mạng giữa chừng là chuyện
    // thường. Lượt hai phải nói thật "đã có dấu rồi", không cộng khống.
    final p = await nopDat(vid);
    expect((await j(await call('POST', '/qa-backfill/$vid', p)))['stamped'], 12);
    final b = await j(await call(
        'POST', '/qa-backfill/$vid', {...p, 'validatorVersion': 'v2'}));
    expect(b['stamped'], 0);
    expect(b['alreadyStamped'], 12);
    // Và dấu cũ KHÔNG bị 'v2' đè lên.
    final s0 = db.sentences(vid).first;
    expect(
        (jsonDecode(s0['validated_json'] as String) as Map)['vi'], 'v1');
  });

  test('SAI BĂM ⇒ từ chối, không đóng dấu', () async {
    final p = await nopDat(vid);
    (p['pass'] as List)[0]['textSha'] = Db.bamBanDich('chuỗi khác hẳn');
    final b = await j(await call('POST', '/qa-backfill/$vid', p));
    expect(b['stamped'], 11);
    expect(b['rejected'], 1);
    expect((b['rejectReasons'] as List).first, contains('đã đổi'));
  });

  test('bản dịch bị SỬA giữa lúc worker kiểm và lúc nộp ⇒ từ chối', () async {
    final p = await nopDat(vid);
    db.cacheTranslation(db.sentences(vid).first['id'] as int, 'vi', 'bản mới');
    final b = await j(await call('POST', '/qa-backfill/$vid', p));
    expect(b['rejected'], 1);
    final s0 = db.sentences(vid).first;
    expect((jsonDecode(s0['validated_json'] as String) as Map)['vi'], isNull);
  });

  test('tiếng ĐÃ TẮT không đóng dấu được, dù worker có khai ĐẠT', () async {
    final s0 = db.sentences(vid).first;
    db.cacheTranslation(s0['id'] as int, 'si', 'si-cũ');
    final p = await nopDat(vid);
    (p['pass'] as List).add({
      'stableId':
          Db.stableIdCua(vid, s0['ord'] as int, s0['text_jp'] as String),
      'locale': 'si',
      'textSha': Db.bamBanDich('si-cũ'),
    });
    final b = await j(await call('POST', '/qa-backfill/$vid', p));
    expect(b['stamped'], 12);
    expect(b['rejected'], 1);
    expect((b['rejectReasons'] as List).first, contains('đang bật'));
  });

  test('chép nguyên câu nguồn: lưới cuối của máy chủ vẫn bắt', () async {
    final s0 = db.sentences(vid).first;
    db.cacheTranslation(s0['id'] as int, 'vi', s0['text_jp'] as String);
    final b = await j(await call('POST', '/qa-backfill/$vid', await nopDat(vid)));
    expect(b['rejected'], 1);
    expect((b['rejectReasons'] as List).first, contains('chép nguyên'));
    expect(db.congXuatBan(vid).thieu, contains('QA_THIEU:vi'));
  });

  test('stableId của video KHÁC bị từ chối', () async {
    final v2 = videoDiSan();
    final p = await nopDat(vid);
    (p['pass'] as List)[0]['stableId'] =
        Db.stableIdCua(v2, 0, db.sentences(v2).first['text_jp'] as String);
    final b = await j(await call('POST', '/qa-backfill/$vid', p));
    expect(b['rejected'], 1);
    expect((b['rejectReasons'] as List).first, contains('không thuộc video'));
  });

  test('vân tay nguồn cũ ⇒ 409, không ghi gì', () async {
    final r = await call(
        'POST', '/qa-backfill/$vid', await nopDat(vid, rev: 'deadbeef'));
    expect(r.statusCode, 409);
    expect((await j(r))['code'], 'STALE_SOURCE');
    expect(db.congXuatBan(vid).thieu, contains('QA_THIEU:vi'));
  });

  test('thiếu validatorVersion ⇒ từ chối: dấu vết phải nói được AI đã duyệt',
      () async {
    final p = await nopDat(vid)..remove('validatorVersion');
    final r = await call('POST', '/qa-backfill/$vid', p);
    expect(r.statusCode, 400);
    expect((await j(r))['code'], 'NO_VALIDATOR');
  });

  // -------------------------------------------------------- DIỆN DỊCH LẠI ---

  test('ô TRƯỢT: không đóng dấu, không xoá bản dịch, vào diện dịch lại',
      () async {
    final s = (await doc(vid)).first;
    final text = (s['cells'] as Map)['vi'] as String;
    final b = await j(await call('POST', '/qa-backfill/$vid', {
      'workerId': 'w-qa',
      'validatorVersion': 'v1',
      'sourceRevision': db.sourceRevision(vid),
      'fail': [
        {
          'stableId': s['stableId'],
          'locale': 'vi',
          'textSha': Db.bamBanDich(text),
          'reasons': ['sai hệ chữ: có chữ Hán'],
        }
      ],
    }));
    expect(b['stamped'], 0);
    expect(b['quarantined'], 1);
    final s0 = db.sentences(vid).first;
    expect((jsonDecode(s0['validated_json'] as String) as Map)['vi'], isNull);
    // Bản dịch hỏng vẫn còn nguyên: video đã publish thì học viên đang đọc nó.
    expect((jsonDecode(s0['translations_json'] as String) as Map)['vi'], text);
    expect(db.congXuatBan(vid).thieu, contains('QA_THIEU:vi'));
    final q = await j(await call('GET', '/qa-quarantine'));
    expect(q['tongO'], 1);
    expect(q['requeueEnabled'], isFalse);
  });

  /// Xếp ô (ord 0, vi) vào diện dịch lại. Trả về bản dịch hỏng.
  Future<String> cachLyO0() async {
    final s = (await doc(vid)).first;
    final text = (s['cells'] as Map)['vi'] as String;
    await call('POST', '/qa-backfill/$vid', {
      'workerId': 'w-qa',
      'validatorVersion': 'v1',
      'sourceRevision': db.sourceRevision(vid),
      'fail': [
        {
          'stableId': s['stableId'],
          'locale': 'vi',
          'textSha': Db.bamBanDich(text),
          'reasons': ['sai hệ chữ'],
        }
      ],
    });
    return text;
  }

  Future<List<String>> thieuCuaOrd0(int jobId) async {
    final r =
        await call('GET', '/video-jobs/$jobId/source?workerId=w1');
    expect(r.statusCode, 200);
    final ds = (await j(r))['sentences'] as List;
    final o = ds.cast<Map>().firstWhere((e) => e['ord'] == 0,
        orElse: () => <String, dynamic>{});
    return ((o['missing'] as List?) ?? const []).cast<String>();
  }

  test('cờ dịch lại TẮT ⇒ /source KHÔNG phát ô cách ly', () async {
    await cachLyO0();
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(await thieuCuaOrd0(jid), isNot(contains('vi')));
  });

  test('cờ dịch lại BẬT ⇒ /source phát lại ô cách ly', () async {
    await cachLyO0();
    requeueOn = true;
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(await thieuCuaOrd0(jid), contains('vi'));
  });

  test('trần lượt thử: phát tối đa 3 lần rồi thôi, không đốt hạn mức mãi',
      () async {
    await cachLyO0();
    requeueOn = true;
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    for (var i = 0; i < 3; i++) {
      expect(await thieuCuaOrd0(jid), contains('vi'), reason: 'lượt $i');
    }
    expect(await thieuCuaOrd0(jid), isNot(contains('vi')),
        reason: 'quá trần thì ngừng phát');
  });

  test('bản dịch đổi sau khi bị cách ly ⇒ hồ sơ cũ hết hiệu lực', () async {
    await cachLyO0();
    requeueOn = true;
    db.cacheTranslation(
        db.sentences(vid).first['id'] as int, 'vi', 'ai đó đã sửa tay');
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    expect(await thieuCuaOrd0(jid), isNot(contains('vi')));
  });

  test('dịch lại ô cách ly: ĐÈ được, kèm dấu vết, và rời diện dịch lại',
      () async {
    final hong = await cachLyO0();
    requeueOn = true;
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    final s0 = db.sentences(vid).first;
    final r = await call('POST', '/video-jobs/$jid/translations', {
      'workerId': 'w1',
      'videoId': vid,
      'sourceRevision': db.sourceRevision(vid),
      'validatorVersion': 'v1',
      'batchPolicyVersion': '20x7',
      'opId': 'op-dich-lai',
      'translations': [
        {
          'stableId':
              Db.stableIdCua(vid, s0['ord'] as int, s0['text_jp'] as String),
          'vi': 'bản dịch mới đã qua bộ kiểm',
        }
      ],
    });
    expect(r.statusCode, 200);
    expect((await j(r))['written'], 1);
    final sau = db.sentences(vid).first;
    final tr = jsonDecode(sau['translations_json'] as String) as Map;
    expect(tr['vi'], 'bản dịch mới đã qua bộ kiểm');
    expect(tr['vi'], isNot(hong));
    expect((jsonDecode(sau['validated_json'] as String) as Map)['vi'], 'v1');
    expect((await j(await call('GET', '/qa-quarantine')))['tongO'], 0);
  });

  test('ô KHÔNG bị cách ly vẫn không bị đè, dù cờ dịch lại BẬT', () async {
    await cachLyO0();
    requeueOn = true;
    final jid = db.enqueueVideoJob(vid);
    db.claimVideoJob(worker: 'w1', leaseSeconds: 900);
    final s0 = db.sentences(vid).first;
    final r = await call('POST', '/video-jobs/$jid/translations', {
      'workerId': 'w1',
      'videoId': vid,
      'sourceRevision': db.sourceRevision(vid),
      'opId': 'op-my',
      'translations': [
        {
          'stableId':
              Db.stableIdCua(vid, s0['ord'] as int, s0['text_jp'] as String),
          'my': 'không được đè',
        }
      ],
    });
    expect(r.statusCode, 200);
    final b = await j(r);
    expect(b['written'], 0);
    expect(b['skippedExisting'], 1);
    expect((jsonDecode(db.sentences(vid).first['translations_json'] as String)
        as Map)['my'], 'my-bản dịch cũ');
  });

  // ------------------------------------------------------------ CỬA ĐO ------

  test('cửa cổng xuất bản chỉ ĐỌC — worker vẫn không có đường nào tới publish',
      () async {
    final b = await j(await call('GET', '/publish-gate/$vid'));
    expect(b['ok'], isFalse);
    expect((b['thieu'] as List), contains('QA_THIEU:vi'));
    expect(db.video(vid)!['published_at'], isNull);
    // POST vào cửa đo không tồn tại.
    expect((await call('POST', '/publish-gate/$vid', {})).statusCode, 404);
  });

  test('đóng dấu KHÔNG tự publish gì cả', () async {
    await call('POST', '/qa-backfill/$vid', await nopDat(vid));
    expect(db.video(vid)!['published_at'], isNull,
        reason: 'backfill chỉ ghi dấu vết; publish là quyết định khác');
  });

  test('cửa đếm video: đếm ĐÚNG số ô thiếu dấu', () async {
    final b = await j(await call('GET', '/qa-backfill/videos?limit=200'));
    final ds = (b['videos'] as List).cast<Map>();
    final t = ds.firstWhere((e) => e['videoId'] == vid);
    expect(t['cells'], 12);
    expect(t['sentences'], 3);
  });
}
