// Mời bạn bè (1.0.4): bạn mới nhập mã, học xong bài đầu → mỗi người một mã
// ưu đãi của store (Apple offer code / Google promo code) từ kho admin nạp.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

const _pw = 'placeholder-test-pw-1';

void main() {
  late Db db;
  late Handler api;
  late String adminJwt;

  Future<(int, Map<String, dynamic>)> call(String m, String p,
      {String? token, Map<String, dynamic>? body}) async {
    final r = await api(Request(m, Uri.parse('http://x$p'),
        headers: {
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
        body: body == null ? null : jsonEncode(body)));
    final raw = await r.readAsString();
    return (r.statusCode,
        raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>);
  }

  (int, String) user(String email) {
    final id = db.createUser(email, hashPassword(_pw), 'vi', 'N5');
    return (id, signJwt({'sub': id, 'email': email, 'ver': 0}));
  }

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
    final (uid, _) = user('boss@xsgo.app');
    db.setRole(uid, 'admin');
    adminJwt = signJwt({'sub': uid, 'email': 'boss@xsgo.app'});
  });
  tearDown(() => db.dispose());

  test('chưa đăng nhập thì không có mã', () async {
    expect((await call('GET', '/referral/me')).$1, 401);
    expect((await call('POST', '/referral/claim', body: {'code': 'X'})).$1, 401);
  });

  test('mã ổn định, 8 ký tự, không chữ dễ nhầm', () async {
    final (_, tok) = user('a@x.vn');
    final (_, b1) = await call('GET', '/referral/me?platform=ios', token: tok);
    final (_, b2) = await call('GET', '/referral/me', token: tok);
    expect(b1['code'], b2['code']);
    expect(b1['code'], matches(RegExp(r'^[A-HJKMNP-Z2-9]{8}$')));
    expect(b1['maxInvites'], 5);
  });

  test('nhập mã → học xong bài đầu → mỗi người 1 mã store đúng nền tảng',
      () async {
    final (_, tokA) = user('a@x.vn');
    final (_, tokB) = user('b@x.vn');
    final code = (await call('GET', '/referral/me?platform=ios', token: tokA))
        .$2['code'] as String;
    await call('POST', '/admin/referral/codes',
        token: adminJwt,
        body: {'platform': 'ios', 'codes': 'Code\nIOSCODE111\nIOSCODE222'});
    await call('POST', '/admin/referral/codes',
        token: adminJwt, body: {'platform': 'android', 'codes': ['GPCODE0001']});

    final (st, b) = await call('POST', '/referral/claim', token: tokB, body: {
      'code': code.toLowerCase(),
      'deviceId': 'device-b-123',
      'platform': 'android'
    });
    expect(st, 200);
    expect(b['claimed'], isTrue);
    // Chưa học bài nào → chưa có thưởng.
    expect(b['rewards'], isEmpty);

    final (_, l) = await call('POST', '/referral/lesson-done',
        token: tokB, body: {'platform': 'android'});
    expect(l['justRewarded'], isTrue);
    expect(l['rewards'].single['code'], 'GPCODE0001');
    final a = (await call('GET', '/referral/me', token: tokA)).$2;
    expect(a['rewarded'], 1);
    expect(a['rewards'].single['platform'], 'ios');
    expect(a['rewards'].single['code'], 'IOSCODE111');

    // Gọi lại không thưởng lần hai.
    final (_, l2) = await call('POST', '/referral/lesson-done',
        token: tokB, body: {'platform': 'android'});
    expect(l2['justRewarded'], isFalse);
    expect(l2['rewards'], hasLength(1));
  });

  test('kho hết mã → đang chờ, nạp mã thì tự phát', () async {
    final (a, _) = user('a@x.vn');
    final (b, _) = user('b@x.vn');
    final now = DateTime.now().millisecondsSinceEpoch;
    final code = db.referralCodeOf(a, platform: 'ios');
    expect(db.claimReferral(b, code, 'device-b-123', 'ios', now), isNull);
    expect(db.rewardReferralOnFirstLesson(b, 'ios', now), isTrue);
    expect(db.referralRewardsOf(a).single['code'], '');
    final (st, r) = await call('POST', '/admin/referral/codes',
        token: adminJwt, body: {'platform': 'ios', 'codes': 'AAA111\nBBB222'});
    expect(st, 200);
    expect(r['added'], 2);
    expect(db.referralRewardsOf(a).single['code'], isNotEmpty);
    expect(db.referralRewardsOf(b).single['code'], isNotEmpty);
    expect(db.referralAdminStats()['ios']['waiting'], 0);
  });

  test('chống lạm dụng: tự mời, mã sai, cùng máy, tài khoản cũ, quá 5 bạn',
      () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final (a, _) = user('a@x.vn');
    final code = db.referralCodeOf(a);
    expect(db.claimReferral(a, code, 'device-a-123', 'ios', now), 'self');
    final (b, _) = user('b@x.vn');
    expect(db.claimReferral(b, 'ZZZZZZZZ', 'device-b-123', 'ios', now),
        'invalid');
    expect(db.claimReferral(b, code, 'device-b-123', 'ios', now + 8 * 86400000),
        'too_old');
    expect(db.claimReferral(b, code, 'device-b-123', 'ios', now), isNull);
    expect(db.claimReferral(b, code, 'device-b-999', 'ios', now), 'already');
    final (c, _) = user('c@x.vn');
    expect(db.claimReferral(c, code, 'device-b-123', 'ios', now), 'device');
    for (var i = 0; i < 4; i++) {
      final (u, _) = user('u$i@x.vn');
      expect(db.claimReferral(u, code, 'device-u-$i-000', 'ios', now), isNull);
    }
    final (d, _) = user('d@x.vn');
    expect(db.claimReferral(d, code, 'device-d-123', 'ios', now),
        'inviter_full');
  });

  test('chỉ admin nạp được kho mã', () async {
    final (_, tok) = user('a@x.vn');
    expect((await call('POST', '/admin/referral/codes',
            token: tok, body: {'platform': 'ios', 'codes': 'AAA111'}))
        .$1, 403);
  });
}
