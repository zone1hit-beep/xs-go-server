// Video có ô ĐANG CÁCH LY vẫn phải xếp hàng dịch được.
//
// Sự cố 3/9: sếp duyệt dịch lại 1.948 ô hỏng (chữ Tamil lọt vào tiếng Miến,
// "Hiroshima" thành "Rosie", số bịa). Bật cờ `TRANSLATION_QA_REQUEUE_ENABLED`
// xong thì 11/60 video bị cửa `ensure` từ chối với ALREADY_TRANSLATED — và 11
// video đó chính là toàn bộ nhóm "cần xử lý" cần sửa nhất.
//
// Lý do: `thieuBanDich` chỉ đếm ô RỖNG. Ô cách ly thì CÓ chữ — chữ hỏng. Nên
// cửa nhìn thấy "đủ tiếng rồi" và chặn đúng thứ cần chạy.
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
  late String jwt;
  bool choDichLai = true;

  setUp(() {
    db = Db.open(':memory:');
    final u = db.createUser('a@x.app', hashPassword('x'), 'vi', 'N5');
    db.setRole(u, 'admin');
    jwt = signJwt({'sub': u, 'email': 'a@x.app'});
    api = buildRouter(db, Ai(), Asr(),
        qaRequeueOverride: () => choDichLai).call;
  });
  tearDown(() => db.dispose());

  int videoDayDu() {
    final v = db.createVideo(
        title: 't', channel: 'c', level: 'N5', youtubeId: 'y', official: true);
    db.replaceVideoSentences(v, [
      {'ord': 0, 'startMs': 0, 'endMs': 1, 'textJp': '元気ですか?'},
    ]);
    for (final s in db.sentences(v)) {
      for (final l in Db.kTiengDangBat) {
        db.cacheTranslation(s['id'] as int, l, 'bản dịch $l');
      }
    }
    return v;
  }

  Future<Response> ensure(int vid) => Future.sync(() => api(Request(
      'POST', Uri.parse('http://x/worker/jobs/ensure'),
      headers: {
        'authorization': 'Bearer $jwt',
        'content-type': 'application/json',
      },
      body: jsonEncode({'videoId': vid}))));

  test('video đủ tiếng và KHÔNG có ô cách ly ⇒ vẫn từ chối', () async {
    final r = await ensure(videoDayDu());
    expect(r.statusCode, 400);
    expect(await r.readAsString(), contains('ALREADY_TRANSLATED'));
  });

  test('video đủ tiếng NHƯNG có ô cách ly ⇒ PHẢI xếp hàng được', () async {
    final v = videoDayDu();
    final sid = db.sentences(v).first['id'] as int;
    db.batOCachLy(
        videoId: v,
        sentenceId: sid,
        locale: 'my',
        textSha: Db.bamBanDich('bản dịch my'),
        reasons: ['nhiễm chữ Tamil'],
        validatorVersion: 'v1');
    final r = await ensure(v);
    expect(r.statusCode, 200,
        reason: 'ô cách ly là ô CÓ CHỮ nhưng chữ hỏng — cửa phải cho chạy lại. '
            'Thân: ${await r.readAsString()}');
    expect(db.videoJobDangSong(v), isNotNull);
  });

  test('cờ dịch lại TẮT ⇒ ô cách ly cũng không mở cửa', () async {
    choDichLai = false;
    final v = videoDayDu();
    final sid = db.sentences(v).first['id'] as int;
    db.batOCachLy(
        videoId: v, sentenceId: sid, locale: 'my',
        textSha: Db.bamBanDich('bản dịch my'),
        reasons: ['x'], validatorVersion: 'v1');
    final r = await ensure(v);
    expect(r.statusCode, 400,
        reason: 'tắt cờ thì hành vi cũ phải giữ nguyên');
  });

  test('ô cách ly đã gỡ ⇒ quay lại từ chối', () async {
    final v = videoDayDu();
    final sid = db.sentences(v).first['id'] as int;
    db.batOCachLy(
        videoId: v, sentenceId: sid, locale: 'my',
        textSha: Db.bamBanDich('bản dịch my'),
        reasons: ['x'], validatorVersion: 'v1');
    db.goOCachLy(sid, 'my');
    final r = await ensure(v);
    expect(r.statusCode, 400);
  });
}
