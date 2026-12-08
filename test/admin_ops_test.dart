// Read-model ĐIỀU HÀNH cho Admin > Video.
//
// LUẬT CỨNG (§0): DỮ LIỆU > TRẠNG THÁI. Đã có quá nhiều lần nhãn nói dối —
// FURIGANA_READY mà 0 dòng ruby, waiting_local_source dù nguồn đã có,
// completed mà chỉ có câu giữ chỗ, QA xanh mà validated_json trống. Nên mọi
// thứ sếp NHÌN THẤY phải suy ra từ dữ liệu sống, và không chắc thì để
// CẦN XỬ LÝ chứ KHÔNG tô xanh giả.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  late Db db;
  late Handler api;
  late String adminJwt;
  late String hocVienJwt;
  setUp(() {
    db = Db.open(':memory:');
    final uid = db.createUser('boss@xsgo.app', 'x', 'vi', 'N5');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
    final hv = db.createUser('hv@xsgo.app', 'x', 'vi', 'N5');
    hocVienJwt = signJwt({'sub': hv, 'email': 'hv@xsgo.app'});
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<Response> lay(String duong, {String? jwt, String? workerToken}) =>
      Future.sync(() => api(Request('GET', Uri.parse('http://x$duong'),
          headers: {
            if (jwt != null) 'authorization': 'Bearer $jwt',
            if (workerToken != null) 'x-worker-token': workerToken,
          })));
  Future<Map<String, dynamic>> than(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  int videoCoCau(String yt, int soCau, {bool giuCho = false}) {
    final id = db.createVideo(
        title: yt, channel: 'c', level: 'N5', youtubeId: yt, official: true);
    db.replaceVideoSentences(id, [
      for (var i = 0; i < soCau; i++)
        {
          'ord': i,
          'startMs': i * 1000,
          'endMs': i * 1000 + 900,
          'textJp': giuCho ? '字幕はまだありません' : '元気ですか?',
        }
    ]);
    return id;
  }

  void dichHet(int v, List<String> tiengs, {bool danhDauQa = true}) {
    for (final s in db.sentences(v)) {
      final sid = s['id'] as int;
      for (final l in tiengs) {
        db.cacheTranslation(sid, l, 'bản dịch $l');
        if (danhDauQa) db.ghiDauQa(sid, l, 'v1');
      }
    }
  }

  Map<String, dynamic> ops(int v) =>
      db.opsVideos().firstWhere((r) => r['id'] == v);

  // --- A ---
  test('A · nhãn FURIGANA_READY mà KHÔNG có ruby ⇒ không được xanh', () {
    final v = videoCoCau('a', 3);
    db.updateVideoStatus(v, furiganaStatus: 'FURIGANA_READY');
    final o = ops(v);
    expect(o['furiganaCo'], 0, reason: 'đếm ruby THẬT, không đọc nhãn');
    expect(o['furiganaXong'], isFalse);
  });

  // --- B ---
  test('B · status=completed mà chỉ có câu giữ chỗ ⇒ KHÔNG hoàn thiện', () {
    final v = videoCoCau('b', 2, giuCho: true);
    db.updateVideoStatus(v, status: 'completed');
    final o = ops(v);
    expect(o['cauThat'], 0);
    expect(o['nhom'], isNot('HOAN_THIEN'));
  });

  // --- C ---
  test('C · đủ 4 tiếng nhưng THIẾU validated_json ⇒ QA chưa xong', () {
    final v = videoCoCau('c', 4);
    dichHet(v, Db.kTiengDangBat, danhDauQa: false);
    final o = ops(v);
    expect(o['oDaDich']['vi'], 4);
    expect(o['qaDat'], 0);
    expect(o['qaCan'], 16, reason: '4 câu × 4 tiếng');
    expect(o['nhom'], isNot('HOAN_THIEN'));
  });

  // --- D ---
  test('D · việc dịch đang có người thuê ⇒ ĐANG DỊCH', () {
    final v = videoCoCau('d', 3);
    db.enqueueVideoJob(v, priority: 10);
    db.claimVideoJob(worker: 'w1');
    expect(ops(v)['nhom'], 'DANG_DICH');
  });

  // --- E ---
  test('E · việc bị hoãn vì hết hạn mức ⇒ CHỜ QUOTA', () {
    final v = videoCoCau('e', 3);
    final j = db.enqueueVideoJob(v, priority: 10);
    db.claimVideoJob(worker: 'w1');
    db.hoanVideoJob(j, worker: 'w1', ly_do: 'cho han muc mien phi');
    expect(ops(v)['nhom'], 'CHO_QUOTA');
  });

  // --- F ---
  test('F · chờ máy nhà ⇒ CHỜ NGUỒN', () {
    final v = db.createVideo(
        title: 'f', channel: 'c', level: 'N5', youtubeId: 'f', official: true);
    db.datChoNguonLocal(v, 'SOURCE_UNAVAILABLE: YouTube chặn Fly');
    final o = ops(v);
    expect(o['nhom'], 'CHO_NGUON');
    expect(o['nguon'], 'WAITING_LOCAL_WORKER');
  });

  // --- G ---
  test('G · NEEDS_ASR ⇒ CHỜ ASR', () {
    final v = db.createVideo(
        title: 'g', channel: 'c', level: 'N5', youtubeId: 'g', official: true);
    db.datCanAsr(v, 'không có track ja; language=ja');
    final o = ops(v);
    expect(o['nhom'], 'CHO_ASR');
    expect(o['nguon'], 'NEEDS_ASR');
  });

  test('G2 · SOURCE_PERMANENT ⇒ CẦN XỬ LÝ, có lý do ngắn', () {
    final v = db.createVideo(
        title: 'g2', channel: 'c', level: 'N5', youtubeId: 'g2', official: true);
    db.datNguonHongVinhVien(v, 'NON_JAPANESE_SOURCE: ASR nghe ra en');
    final o = ops(v);
    expect(o['nhom'], 'CAN_XU_LY');
    expect(o['nguon'], 'SOURCE_PERMANENT');
    expect(o['lyDoNgan'], contains('NON_JAPANESE_SOURCE'));
  });

  // --- H / I ---
  test('H · cổng cứng PASS mà chưa publish ⇒ HOÀN THIỆN, KHÁC đã publish', () {
    final v = videoCoCau('h', 3);
    db.updateVideoStatus(v, status: 'completed');
    dichHet(v, Db.kTiengDangBat);
    for (final s in db.sentences(v)) {
      db.setSentenceTokens(s['id'] as int, [
        {'surface': '元気', 'reading': 'げんき', 'tappable': true},
        {'surface': 'ですか?', 'reading': '', 'tappable': false},
      ]);
    }
    db.updateVideoStatus(v,
        furiganaStatus: 'FURIGANA_READY', wordTimingStatus: 'verified');
    final o = ops(v);
    expect(o['congXuatBan'], isEmpty, reason: 'cổng cứng phải trống mới xong');
    expect(o['nhom'], 'HOAN_THIEN');
    expect(o['publishedAt'], isNull);
  });

  test('I · đã publish ⇒ ĐÃ PUBLISH', () {
    final v = videoCoCau('i', 2);
    db.updateVideoStatus(v, status: 'completed');
    dichHet(v, Db.kTiengDangBat);
    db.danhDauDaXuatBan(v);
    expect(ops(v)['nhom'], 'DA_PUBLISH');
    expect(ops(v)['publishedAt'], isNotNull);
  });

  // --- tiến độ dịch ---
  test('tiến độ theo TỪNG tiếng, tính từ dữ liệu', () {
    final v = videoCoCau('p', 10);
    dichHet(v, ['vi', 'ne', 'id']);
    for (final s in db.sentences(v).take(4)) {
      db.cacheTranslation(s['id'] as int, 'my', 'ပြီးပါပြီ။');
    }
    final o = ops(v);
    expect(o['cauCanDich'], 10);
    // ĐỦ BẢY tiếng, kể cả tiếng chưa dịch ô nào.
    //
    // Sếp hỏi 19/9: "giờ mới hiện 4 ngôn ngữ ở kết quả dịch". Bảng lấy nhầm
    // `kTiengDangBat` thay vì `kTiengDich`, nên si/bn/fil vô hình dù worker
    // vẫn đang dịch chúng. Luật rút ra khi ấy vẫn đúng và vẫn là điều test này
    // canh: bảng phải phủ đúng những tiếng ĐANG ĐƯỢC DỊCH.
    //
    // 27/9 sếp thu về bốn, nên `kTiengDich` = bốn, và bảng theo đó về bốn —
    // KHÔNG phải vì bảng lại lấy nhầm danh sách, mà vì danh sách đúng đã đổi.
    expect(o['oDaDich'], {'vi': 10, 'my': 4, 'ne': 10, 'id': 10});
    expect(o['oThieu'], 6,
        reason: 'ô THIẾU vẫn đếm theo cổng xuất bản (bốn tiếng) — đổi nó '
            'sang bảy là đóng băng xuất bản cả 231 video');
  });

  test('bảng tiến độ dùng kTiengDich, cổng xuất bản vẫn kTiengDangBat', () {
    // Hai danh sách này tách nhau có chủ ý. Gộp lại thì "bật thêm một tiếng
    // để dịch" đồng nghĩa "chặn xuất bản tới khi tiếng đó xong cả kho".
    // Nay hai danh sách TRÙNG nội dung (cùng bốn), nên chỗ này không còn phân
    // biệt được chúng bằng độ dài. Vẫn canh từng cái một: ai đổi `kTiengDich`
    // mà quên `kTiengDangBat` (hay ngược lại) thì vỡ đúng dòng của nó.
    expect(Db.kTiengDich, ['vi', 'my', 'ne', 'id']);
    expect(Db.kTiengDangBat, ['vi', 'my', 'ne', 'id']);
    final v = videoCoCau('r', 3);
    expect((ops(v)['oDaDich'] as Map).keys.toSet(),
        Db.kTiengDich.toSet(),
        reason: 'bảng tiến độ phải phủ đúng tiếng ĐANG ĐƯỢC DỊCH');
  });

  test('câu chỉ có dấu câu KHÔNG tính vào mẫu số', () {
    final v = db.createVideo(
        title: 'q', channel: 'c', level: 'N5', youtubeId: 'q', official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
      {'ord': 1, 'startMs': 1, 'endMs': 2, 'textJp': '。'},
    ]);
    expect(ops(v)['cauCanDich'], 1,
        reason: 'tính cả câu không có gì để dịch thì tiến độ không bao giờ đủ');
  });

  test('cổng SUY RA phải khớp cổng THẬT — nếu lệch thì UI nói dối', () {
    // Danh sách dùng truy vấn gộp để không N+1; cổng thật `congXuatBan` chạy
    // từng video. Hai bên PHẢI cho cùng kết luận, nếu không thì con số sếp
    // nhìn thấy khác con số quyết định xuất bản — đúng kiểu lỗi tệ nhất.
    final ca = <int>[];
    ca.add(videoCoCau('x1', 3));                                   // chưa gì
    final x2 = videoCoCau('x2', 3);
    db.updateVideoStatus(x2, status: 'completed');
    dichHet(x2, Db.kTiengDangBat);                                 // thiếu ruby
    ca.add(x2);
    final x3 = videoCoCau('x3', 3);
    db.updateVideoStatus(x3, status: 'completed');
    dichHet(x3, ['vi', 'ne']);                                     // thiếu 2 tiếng
    ca.add(x3);
    final x4 = videoCoCau('x4', 3);
    db.updateVideoStatus(x4, status: 'completed');
    dichHet(x4, Db.kTiengDangBat, danhDauQa: false);               // thiếu QA
    ca.add(x4);
    final x5 = videoCoCau('x5', 3);
    db.updateVideoStatus(x5, status: 'completed');
    dichHet(x5, Db.kTiengDangBat);
    for (final s in db.sentences(x5)) {
      db.setSentenceTokens(s['id'] as int, [
        {'surface': '元気', 'reading': 'げんき', 'tappable': true},
      ]);
    }
    db.updateVideoStatus(x5, furiganaStatus: 'FURIGANA_READY');    // đủ
    ca.add(x5);
    ca.add(videoCoCau('x6', 2, giuCho: true));                     // giữ chỗ

    for (final v in ca) {
      final that = db.congXuatBan(v).thieu.toSet();
      final suy = (ops(v)['congXuatBan'] as List).cast<String>().toSet();
      expect(suy, that, reason: 'video $v: cổng suy ra lệch cổng thật');
    }
  });

  // --- K: bảo vệ cửa ---
  test('K · học viên KHÔNG mở được bảng điều hành', () async {
    expect((await lay('/admin/videos/ops', jwt: hocVienJwt)).statusCode,
        anyOf(401, 403));
  });

  test('K · token worker KHÔNG mở được bảng điều hành', () async {
    expect((await lay('/admin/videos/ops', workerToken: 'gia-vo')).statusCode,
        anyOf(401, 403));
  });

  test('lọc theo nhóm, nhưng BẢNG ĐẾM vẫn nói về toàn bộ thư viện', () async {
    videoCoCau('a', 2);
    final asr = db.createVideo(
        title: 'b', channel: 'c', level: 'N5', youtubeId: 'b', official: true);
    db.datCanAsr(asr, 'x');
    final b = await than(await lay('/admin/videos/ops?nhom=CHO_ASR',
        jwt: adminJwt));
    expect((b['videos'] as List).length, 1);
    expect((b['tomTat'] as Map)['tong'], greaterThan(1),
        reason: 'bấm lọc mà con số tổng đổi theo thì sếp mất toàn cảnh');
  });

  test('tìm theo tiêu đề, YouTube ID và ID video', () async {
    final v = videoCoCau('podcast-nhat', 2);
    for (final t in ['podcast', 'podcast-nhat', '$v']) {
      final b = await than(await lay('/admin/videos/ops?q=$t', jwt: adminJwt));
      expect((b['videos'] as List).map((x) => (x as Map)['id']), contains(v),
          reason: 'tìm "$t" phải ra video $v');
    }
  });

  test('phân trang không làm sai bảng đếm', () async {
    for (var i = 0; i < 5; i++) {
      videoCoCau('v$i', 1);
    }
    final b = await than(await lay('/admin/videos/ops?limit=2', jwt: adminJwt));
    expect((b['videos'] as List).length, 2);
    expect((b['tomTat'] as Map)['tong'], greaterThanOrEqualTo(5));
  });

  // --- tóm tắt ---
  test('bảng tóm tắt đếm đúng và cộng lại bằng tổng', () {
    videoCoCau('t1', 2);
    final asr = db.createVideo(
        title: 't2', channel: 'c', level: 'N5', youtubeId: 't2', official: true);
    db.datCanAsr(asr, 'x');
    final t = db.opsTomTat();
    final tong = t['tong'] as int;
    final cong = ['dangXuLy', 'dangDich', 'choQuota', 'choNguon', 'choAsr',
                  'canXuLy', 'hoanThien', 'daPublish']
        .fold<int>(0, (a, k) => a + (t[k] as int));
    expect(cong, tong, reason: 'mỗi video thuộc ĐÚNG một nhóm');
    expect(t['choAsr'], 1);
  });
}
