// ĐỘ PHỦ FURIGANA — nguồn sự thật duy nhất, và năm nguyên nhân gốc đã vá.
//
// Kiểm toán production 1/9/2026 đo được: 197 video mang nhãn FURIGANA_READY,
// nhưng 72 trong số đó thiếu tổng cộng 23.197 câu. Mọi phép kiểm khi ấy đều
// hỏi *có ruby nào không* thay vì *có đủ ruby không* — nên một câu có ruby là
// đủ để cả video được coi là xong.
//
// Năm nguyên nhân, và test canh từng cái:
//   RC-1  Ai.furigana() cắt cụt ở 2.048 token, cắt cụt đọc thành thành công
//   RC-2  suaTrangThaiFuriganaSai() dùng any()
//   RC-3  route ghi gán READY trước khi nhìn dữ liệu
//   RC-4  cửa pending lọc theo nhãn READY/FAILED
//   RC-5  không có worker nào chạy  (canh ở scripts/test_furigana_worker.py)
//
// Nguyên tắc của bộ test này: mọi khẳng định nói về DỮ LIỆU, không về nhãn.
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

/// Câu tiếng Nhật có kanji, kèm ruby hay không.
Map<String, dynamic> _cau(int i, {required bool ruby}) => {
      'ord': i,
      'startMs': i * 1000,
      'endMs': i * 1000 + 900,
      'textJp': '日本語$i。',
      'tokens': ruby
          ? [
              {'surface': '日本語', 'reading': 'にほんご', 'tappable': true},
              {'surface': '$i。', 'tappable': false}
            ]
          : [
              {'surface': '日本語', 'tappable': true},
              {'surface': '$i。', 'tappable': false}
            ],
      'words': const <Map<String, dynamic>>[],
      'translations': const <String, String>{},
    };

/// Câu THUẦN KANA — không có gì để chú, không bao giờ tính là thiếu.
Map<String, dynamic> _kana(int i) => {
      'ord': i,
      'startMs': i * 1000,
      'endMs': i * 1000 + 900,
      'textJp': 'こんにちは。',
      'tokens': const <Map<String, dynamic>>[],
      'words': const <Map<String, dynamic>>[],
      'translations': const <String, String>{},
    };

void main() {
  late Db db;
  late Handler api;
  late String jwt;

  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    jwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  var n = 0;
  int videoVoi(List<Map<String, dynamic>> cau) {
    final v = db.createVideo(
        title: 'v', channel: 'c', level: 'N5',
        youtubeId: 'yt${n++}', official: true);
    db.replaceVideoSentences(v, cau);
    return v;
  }

  Future<Response> goi(String method, String path, [Object? body]) =>
      Future.sync(() => api(Request(method, Uri.parse('http://x$path'),
          headers: {
            'authorization': 'Bearer $jwt',
            if (body != null) 'content-type': 'application/json',
          },
          body: body == null ? null : jsonEncode(body))));

  Future<Map<String, dynamic>> js(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  // ------------------------------------------------- ĐO ĐỘ PHỦ (định nghĩa) --

  test('1/500 câu có ruby ⇒ PARTIAL, KHÔNG được READY', () {
    final v = videoVoi([
      _cau(0, ruby: true),
      for (var i = 1; i < 500; i++) _cau(i, ruby: false),
    ]);
    final p = db.doPhuFurigana(v);
    expect(p.loai, 'FURIGANA_PARTIAL');
    expect(p.can, 500);
    expect(p.duPhu, 1);
    expect(p.thieu, 499);
    expect(Db.phuDat(p.loai), isFalse);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_PENDING',
        reason: 'đây chính là 72 video nhãn xanh giả trên production');
  });

  test('ord 0–30 có ruby, 31–499 thiếu ⇒ PARTIAL — đúng dấu vân tay RC-1', () {
    final v = videoVoi([
      for (var i = 0; i < 500; i++) _cau(i, ruby: i <= 30),
    ]);
    final p = db.doPhuFurigana(v);
    expect(p.loai, 'FURIGANA_PARTIAL');
    expect(p.duPhu, 31);
    expect(p.thieu, 469);
  });

  test('câu thuần kana KHÔNG tính là thiếu furigana', () {
    final v = videoVoi([_cau(0, ruby: true), _kana(1), _kana(2)]);
    final p = db.doPhuFurigana(v);
    expect(p.cauNguon, 3);
    expect(p.can, 1, reason: 'chỉ 1 câu có kanji');
    expect(p.thieu, 0);
    expect(p.loai, 'FURIGANA_COMPLETE');
  });

  test('video KHÔNG có kanji nào ⇒ NOT_APPLICABLE và được coi là ĐẠT', () {
    final v = videoVoi([_kana(0), _kana(1)]);
    final p = db.doPhuFurigana(v);
    expect(p.loai, 'FURIGANA_NOT_APPLICABLE');
    expect(Db.phuDat(p.loai), isTrue);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_READY');
  });

  test('câu CHƯA TỪNG tách token vẫn tính là THIẾU, không phải "không thiếu"', () {
    // `[].any(...)` là false, nên câu trắng trơn trông y hệt câu hoàn hảo nếu
    // không coi cả câu là một token chưa tách.
    final v = videoVoi([
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語です。',
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    expect(db.doPhuFurigana(v).thieu, 1);
    expect(db.doPhuFurigana(v).loai, 'FURIGANA_MISSING');
  });

  test('đủ ruby mọi câu cần ⇒ COMPLETE + READY', () {
    final v = videoVoi([for (var i = 0; i < 40; i++) _cau(i, ruby: true)]);
    expect(db.doPhuFurigana(v).loai, 'FURIGANA_COMPLETE');
    expect(db.video(v)!['furigana_status'], 'FURIGANA_READY');
  });

  // Hai ca dưới đây được GHIM ở CẢ HAI đầu: `scripts/test_furigana_audit.py`
  // canh đúng cùng con số bằng Python. Lệch một chỗ là công cụ kiểm toán và
  // máy chủ báo hai kết quả khác nhau, và không ai biết bên nào đúng.
  test('một PHẦN token của câu thiếu ⇒ CẢ CÂU tính là thiếu', () {
    final v = videoVoi([
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語の会議です。',
        'tokens': [
          {'surface': '日本語', 'reading': 'にほんご'},
          {'surface': 'の'},
          {'surface': '会議'},
          {'surface': 'です。'},
        ],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    final p = db.doPhuFurigana(v);
    expect(p.thieu, 1);
    expect(p.tokenCan, 2);
    expect(p.tokenThieu, 1);
    expect(p.loai, 'FURIGANA_PARTIAL');
  });

  test('reading toàn khoảng trắng KHÔNG tính là có reading', () {
    final v = videoVoi([
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': '日本語です。',
        'tokens': [
          {'surface': '日本語', 'reading': '  '},
          {'surface': 'です。'},
        ],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    expect(db.doPhuFurigana(v).thieu, 1);
  });

  test('câu giữ chỗ KHÔNG phải câu nguồn', () {
    final v = videoVoi([
      {
        'ord': 0, 'startMs': 0, 'endMs': 900, 'textJp': Db.kSubPlaceholder,
        'tokens': const <Map<String, dynamic>>[],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      },
      _cau(1, ruby: true),
    ]);
    final p = db.doPhuFurigana(v);
    expect(p.cauNguon, 1);
    expect(p.loai, 'FURIGANA_COMPLETE');
  });

  // ------------------------------------------------------ RC-4: HÀNG CHỜ --

  test('RC-4 · nhãn READY + dữ liệu PARTIAL ⇒ VẪN vào hàng chờ', () {
    final v = videoVoi([_cau(0, ruby: true), _cau(1, ruby: false)]);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY'); // nhãn nói dối
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        contains(v));
  });

  test('RC-4 · nhãn FAILED + dữ liệu còn sửa được ⇒ VẪN vào hàng chờ', () {
    final v = videoVoi([_cau(0, ruby: false)]);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_FAILED');
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        contains(v),
        reason: 'video 328/329 (14.788 câu) từng bị nhãn này khoá vĩnh viễn');
  });

  test('RC-4 · hỏng quá trần lượt thì mới thôi phát — không quay vòng vô hạn', () {
    final v = videoVoi([_cau(0, ruby: false)]);
    for (var i = 0; i < 3; i++) {
      db.demLuotFuriganaHong(v);
    }
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        isNot(contains(v)));
    // Một lượt ghi thành công mở lại trần.
    db.xoaLuotFuriganaHong(v);
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        contains(v));
  });

  test('video đã ĐỦ furigana KHÔNG nằm trong hàng chờ', () {
    final v = videoVoi([_cau(0, ruby: true)]);
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        isNot(contains(v)));
  });

  test('cửa pending chỉ trả về câu CÒN THIẾU, không trả cả video', () async {
    final v = videoVoi([
      _cau(0, ruby: true), _kana(1), _cau(2, ruby: false), _cau(3, ruby: false),
    ]);
    final b = await js(await goi('GET', '/worker/furigana/pending?limit=50'));
    final ta = (b['videos'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((x) => x['videoId'] == v);
    final ords = (ta['sentences'] as List).map((e) => e['ord']).toList();
    expect(ords, [2, 3], reason: 'câu 0 đã đủ, câu 1 thuần kana');
    expect((ta['coverage'] as Map)['thieu'], 2);
  });

  test('trần lượt thử KHÔNG được mở lại chỉ vì có dòng bị ghi đè', () async {
    // Vòng lặp vô hạn có thật trên production 1/9: câu chứa chữ Hán SudachiPy
    // không đọc nổi vẫn được GHI (một dòng đổi) nhưng độ phủ không nhúc nhích.
    // Nếu "có ghi" mở lại trần thì bộ đếm không bao giờ chạm 3, và 5 video ngốn
    // hết hàng chờ trong khi 78 video còn lại không ai đụng tới.
    final v = videoVoi([
      _cau(0, ruby: true),
      {
        'ord': 1, 'startMs': 1000, 'endMs': 1900, 'textJp': '味噌汁です。',
        'tokens': [
          {'surface': '味', 'reading': 'あじ'},
          {'surface': '噌汁です。'},
        ],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
    ]);
    expect(db.doPhuFurigana(v).thieu, 1);
    for (var i = 0; i < 3; i++) {
      // Ghi lại ĐÚNG thứ đang có: một dòng bị ghi đè, độ phủ y nguyên.
      final r = await goi('POST', '/admin/videos/$v/furigana', {
        'lines': [
          {'ord': 1, 'jp': '[味|あじ]噌汁です。'}
        ]
      });
      expect(r.statusCode, 200);
      expect((await js(r))['updated'], 1, reason: 'có dòng bị ghi đè');
      expect(db.doPhuFurigana(v).thieu, 1, reason: 'nhưng độ phủ KHÔNG tiến');
      db.demLuotFuriganaHong(v); // worker báo hỏng sau mỗi lượt
    }
    expect(db.videoCanGanFurigana(gioiHan: 100).map((r) => r['id']),
        isNot(contains(v)),
        reason: 'ba lượt không tiến ⇒ nhường chỗ cho video khác');
  });

  // ------------------------------------------------- RC-2: KHÔNG DÙNG any --

  test('RC-2 · một câu có ruby KHÔNG biến cả video thành READY', () {
    final v = videoVoi([
      _cau(0, ruby: true),
      for (var i = 1; i < 100; i++) _cau(i, ruby: false),
    ]);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
    db.suaTrangThaiFuriganaSai();
    expect(db.video(v)!['furigana_status'], 'FURIGANA_PENDING');
  });

  // ------------------------------------- RC-3: READY DO MÁY CHỦ TÍNH --------

  test('RC-3 · nộp ĐỦ ⇒ READY; nộp THIẾU ⇒ vẫn PENDING', () async {
    final v = videoVoi([_cau(0, ruby: false), _cau(1, ruby: false)]);

    // Nộp đúng MỘT câu trong hai → PARTIAL → không được READY.
    var r = await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]0。'}
      ]
    });
    expect(r.statusCode, 200);
    var b = await js(r);
    expect(b['updated'], 1);
    expect(b['furiganaStatus'], 'FURIGANA_PENDING',
        reason: 'nộp 1/2 câu KHÔNG được ra nhãn xanh');
    expect((b['coverageAfter'] as Map)['thieu'], 1);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_PENDING');

    // Nộp nốt câu còn lại → COMPLETE → READY.
    r = await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        {'ord': 1, 'jp': '[日本語|にほんご]1。'}
      ]
    });
    b = await js(r);
    expect(b['furiganaStatus'], 'FURIGANA_READY');
    expect((b['coverageAfter'] as Map)['thieu'], 0);
    expect(db.doPhuFurigana(v).loai, 'FURIGANA_COMPLETE');
  });

  test('RC-3 · updated = 0 mà vẫn còn thiếu ⇒ 422, KHÔNG phải 200', () async {
    final v = videoVoi([_cau(0, ruby: false)]);
    // ruby không khớp câu gốc nào ⇒ không dòng nào được áp.
    final r = await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        {'ord': 0, 'jp': '[全然|ぜんぜん]khác。'}
      ]
    });
    expect(r.statusCode, 422);
    final b = await js(r);
    expect(b['code'], 'NO_ROWS_MATCHED');
    expect(b['updated'], 0);
    expect(b['missingAfter'], 1);
    expect(db.video(v)!['furigana_status'], 'FURIGANA_PENDING',
        reason: 'không được đánh READY sau một lượt ghi 0 dòng');
  });

  test('RC-3 · không route nào GÁN READY — mã nguồn phải sạch', () {
    final src = File('lib/api.dart').readAsStringSync();
    expect(src.contains("furiganaStatus: 'FURIGANA_READY'"), isFalse);
  });

  test('vân tay nguồn cũ ⇒ 409, không ghi ruby của văn bản khác', () async {
    final v = videoVoi([_cau(0, ruby: false)]);
    final r = await goi('POST', '/admin/videos/$v/furigana', {
      'sourceRevision': 'deadbeefdeadbeef',
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]0。'}
      ]
    });
    expect(r.statusCode, 409);
    expect((await js(r))['code'], 'STALE_SOURCE');
    expect(db.doPhuFurigana(v).thieu, 1, reason: 'không được ghi gì');
  });

  test('vân tay nguồn ĐÚNG ⇒ ghi bình thường', () async {
    final v = videoVoi([_cau(0, ruby: false)]);
    final r = await goi('POST', '/admin/videos/$v/furigana', {
      'sourceRevision': db.sourceRevision(v),
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]0。'}
      ]
    });
    expect(r.statusCode, 200);
    expect(db.doPhuFurigana(v).loai, 'FURIGANA_COMPLETE');
  });

  // ---------------------------------------------- GIỮ NGUYÊN DỮ LIỆU KHÁC --

  test('gắn furigana KHÔNG làm mất validated_json (sự cố video 301)', () async {
    final v = videoVoi([_cau(0, ruby: false), _cau(1, ruby: false)]);
    for (final s in db.sentences(v)) {
      for (final l in Db.kTiengDangBat) {
        db.cacheTranslation(s['id'] as int, l, '$l-bản dịch');
        db.ghiDauQa(s['id'] as int, l, 'v1');
      }
    }
    await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        {'ord': 0, 'jp': '[日本語|にほんご]0。'},
        {'ord': 1, 'jp': '[日本語|にほんご]1。'}
      ]
    });
    for (final s in db.sentences(v)) {
      final qa = jsonDecode(s['validated_json'] as String) as Map;
      final tr = jsonDecode(s['translations_json'] as String) as Map;
      for (final l in Db.kTiengDangBat) {
        expect(qa[l], 'v1', reason: 'dấu vết QA phải sống qua lượt gắn ruby');
        expect(tr[l], '$l-bản dịch', reason: 'bản dịch phải nguyên vẹn');
      }
    }
    expect(db.congXuatBan(v).thieu, isNot(contains('QA_THIEU:vi')));
  });

  test('gắn furigana giữ nguyên ord và mốc thời gian', () async {
    final v = videoVoi([for (var i = 0; i < 5; i++) _cau(i, ruby: false)]);
    final truoc = [
      for (final s in db.sentences(v))
        [s['ord'], s['start_ms'], s['end_ms'], s['text_jp']]
    ];
    await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        for (var i = 0; i < 5; i++) {'ord': i, 'jp': '[日本語|にほんご]$i。'}
      ]
    });
    final sau = [
      for (final s in db.sentences(v))
        [s['ord'], s['start_ms'], s['end_ms'], s['text_jp']]
    ];
    expect(sau, truoc);
    // stable_id suy từ (videoId, ord, textJp) ⇒ ánh xạ nguồn không đổi.
    expect(db.sourceRevision(v), isNotNull);
    expect(db.doPhuFurigana(v).loai, 'FURIGANA_COMPLETE');
  });

  test('chạy lại y hệt: idempotent, không đẻ câu, không đổi kết quả', () async {
    final v = videoVoi([for (var i = 0; i < 3; i++) _cau(i, ruby: false)]);
    final than = {
      'lines': [
        for (var i = 0; i < 3; i++) {'ord': i, 'jp': '[日本語|にほんご]$i。'}
      ]
    };
    await goi('POST', '/admin/videos/$v/furigana', than);
    final lan1 = db.sentences(v).map((s) => s['tokens_json']).toList();
    final r2 = await goi('POST', '/admin/videos/$v/furigana', than);
    expect(r2.statusCode, 200);
    expect(db.sentences(v), hasLength(3));
    expect(db.sentences(v).map((s) => s['tokens_json']).toList(), lan1);
    expect((await js(r2))['furiganaStatus'], 'FURIGANA_READY');
  });

  test('vá furigana KHÔNG ghi lại câu không liên quan', () async {
    // Đường cũ XOÁ rồi CHÈN LẠI toàn bộ câu của video ở mỗi lượt vá — đúng chỗ
    // đã làm mất dấu vết QA của video 301 (§91), và với video 329 (8.967 câu,
    // thiếu 7.788) là ~278.000 lượt chèn cho một việc chỉ cần sửa 7.788.
    final v = videoVoi([for (var i = 0; i < 5; i++) _cau(i, ruby: false)]);
    final idTruoc = db.sentences(v).map((s) => s['id']).toList();
    final tokTruoc = db.sentences(v).map((s) => s['tokens_json']).toList();

    final r = await goi('POST', '/admin/videos/$v/furigana', {
      'lines': [
        {'ord': 2, 'jp': '[日本語|にほんご]2。'}
      ]
    });
    expect(r.statusCode, 200);
    expect((await js(r))['updated'], 1);

    final sau = db.sentences(v);
    // Không dòng nào bị xoá và chèn lại ⇒ id giữ nguyên. Đây là bằng chứng
    // mạnh hơn "dữ liệu vẫn còn": nó chứng minh dòng KHÔNG bị đụng tới.
    expect(sau.map((s) => s['id']).toList(), idTruoc,
        reason: 'id đổi nghĩa là dòng đã bị xoá rồi chèn lại');
    for (var i = 0; i < 5; i++) {
      if (i == 2) {
        expect(sau[i]['tokens_json'], isNot(tokTruoc[i]));
      } else {
        expect(sau[i]['tokens_json'], tokTruoc[i],
            reason: 'câu $i không gửi lên thì không được đụng tới');
      }
    }
    expect(db.doPhuFurigana(v).thieu, 4);
  });

  // ------------------------------------------------------ CỔNG XUẤT BẢN ----

  test('cổng mặc định: chưa siết thì PARTIAL vẫn qua chốt furigana', () {
    final v = videoVoi([
      _cau(0, ruby: true),
      for (var i = 1; i < 20; i++) _cau(i, ruby: false),
    ]);
    // Cố ý: siết cổng TRƯỚC khi drain xong sẽ đẩy hàng loạt video sang
    // needs_attention. Chốt chặt nằm sau cờ FURIGANA_STRICT_GATE.
    expect(db.congXuatBan(v).thieu, isNot(contains('FURIGANA_RONG')));
  });

  test('cổng mặc định vẫn chặn video KHÔNG có ruby nào', () {
    final v = videoVoi([for (var i = 0; i < 5; i++) _cau(i, ruby: false)]);
    expect(db.congXuatBan(v).thieu, contains('FURIGANA_RONG'));
  });

  // ------------------------------------------------------ KHÔNG AI TRẢ TIỀN --

  test('không còn đường furigana trả tiền nào trong toàn bộ lib/', () {
    for (final f in Directory('lib').listSync().whereType<File>()) {
      final src = f.readAsStringSync();
      expect(src.contains('ai.furigana('), isFalse, reason: f.path);
      expect(src.contains('Future<List<String>> furigana('), isFalse,
          reason: f.path);
    }
  });
}
