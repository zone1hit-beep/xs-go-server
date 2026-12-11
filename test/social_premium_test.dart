import 'dart:convert';
import 'dart:math';

import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/social_premium.dart';
import 'package:xs_go_server/social_seed.dart';

void main() {
  late Database db;
  late SocialPremium sp;
  final premium = <int>{};
  var now = DateTime.utc(2026, 12, 11, 3); // 12:00 JST thứ Sáu
  SpStoreReceipt? Function(int, String, String, String)? store;

  setUp(() {
    premium.clear();
    now = DateTime.utc(2026, 12, 11, 3);
    store = null;
    db = sqlite3.openInMemory();
    db.execute('''
      CREATE TABLE users (id INTEGER PRIMARY KEY, display_name TEXT, created_at INTEGER);
      CREATE TABLE progress (user_id INTEGER PRIMARY KEY, today_words INTEGER,
        total_words INTEGER, streak INTEGER, last_study_day TEXT);
    ''');
    for (final id in [1, 2, 3]) {
      db.execute('INSERT INTO users VALUES (?,?,?)', [id, 'U$id', 0]);
    }
    sp = SocialPremium(
      db,
      isPremium: premium.contains,
      clock: () => now,
      random: Random(1),
      verifyPurchase: (uid, p, id, ev) async => store?.call(uid, p, id, ev),
    )..migrate();
  });
  tearDown(() => db.dispose());

  group('hồ sơ chat', () {
    test('đồ miễn phí chọn được, đồ Premium bị khoá khi chưa mua', () {
      sp.saveProfile(1, {'avatar': 'av_fox'});
      expect(sp.effectiveProfile(1)['avatar'], 'av_fox');
      expect(() => sp.saveProfile(1, {'frame': 'fr_sakura'}),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 403)));
    });

    test('sai loại đồ bị từ chối', () {
      expect(() => sp.saveProfile(1, {'avatar': 'fr_basic'}),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 422)));
    });

    test('hết Premium thì khung về mặc định, có lại thì hiện lại', () {
      premium.add(1);
      sp.saveProfile(1, {'frame': 'fr_sakura', 'name_effect': 'ne_gold'});
      expect(sp.effectiveProfile(1)['frame'], 'fr_sakura');
      expect(sp.effectiveProfile(1)['vip'], true);
      premium.remove(1);
      expect(sp.effectiveProfile(1)['frame'], 'fr_basic');
      expect(sp.effectiveProfile(1)['vip'], false);
      premium.add(1);
      expect(sp.effectiveProfile(1)['frame'], 'fr_sakura');
    });

    test('dùng thử khung 1 ngày, 30 ngày mới thử lại được', () {
      sp.trial(1, 'fr_sakura');
      expect(sp.effectiveProfile(1)['frame'], 'fr_sakura');
      now = now.add(const Duration(hours: 25));
      expect(sp.effectiveProfile(1)['frame'], 'fr_basic');
      expect(() => sp.trial(1, 'fr_gold'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 429)));
      now = now.add(const Duration(days: 30));
      sp.trial(1, 'fr_gold');
      expect(sp.effectiveProfile(1)['frame'], 'fr_gold');
    });

    test('huy hiệu chuỗi ngày theo bảng progress, chỉ chọn huy hiệu đã đạt', () {
      db.execute("INSERT INTO progress VALUES (1, 0, 50, 8, '')");
      expect(sp.earnedBadges(1), contains('streak_7'));
      sp.saveProfile(1, {'badges': ['streak_7']});
      expect(sp.effectiveProfile(1)['badges'], ['streak_7']);
      expect(() => sp.saveProfile(1, {'badges': ['streak_30']}),
          throwsA(isA<SpError>()));
    });

    test('danh hiệu theo tổng từ đã học', () {
      db.execute("INSERT INTO progress VALUES (1, 0, 600, 0, '')");
      expect(sp.titleOf(1), 'senpai');
      expect(sp.titleOf(2), 'shinjin');
    });
  });

  group('hạn mức', () {
    test('free 5 lượt dịch/ngày, Premium không giới hạn, qua ngày reset', () {
      for (var i = 0; i < 5; i++) {
        sp.take(1, 'explain');
      }
      expect(() => sp.take(1, 'explain'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 429)));
      premium.add(2);
      for (var i = 0; i < 50; i++) {
        sp.take(2, 'explain');
      }
      now = now.add(const Duration(days: 1));
      sp.take(1, 'explain');
    });

    test('admin chỉnh hạn mức qua bảng config', () {
      db.execute("INSERT INTO config VALUES ('sp_quota_explain_free', '1')");
      sp.take(1, 'explain');
      expect(() => sp.take(1, 'explain'), throwsA(isA<SpError>()));
    });

    test('quảng cáo có thưởng cộng lượt, tối đa 5 lần/ngày', () {
      sp.take(1, 'omikuji');
      expect(() => sp.take(1, 'omikuji'), throwsA(isA<SpError>()));
      sp.adReward(1, 'omikuji');
      sp.take(1, 'omikuji');
      for (var i = 0; i < 4; i++) {
        sp.adReward(1, 'coins');
      }
      expect(sp.coins(1), 20);
      expect(() => sp.adReward(1, 'coins'), throwsA(isA<SpError>()));
    });
  });

  group('xu', () {
    test('mua đồ bằng xu, không đủ xu thì báo 402', () {
      expect(() => sp.buy(1, 'fr_kimono'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 402)));
      sp.addCoins(1, 500, 'admin');
      sp.buy(1, 'fr_kimono');
      expect(sp.coins(1), 200);
      expect(sp.canUse(1, 'fr_kimono'), true);
      expect(() => sp.buy(1, 'fr_kimono'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 409)));
    });

    test('không bán được đồ Premium hay đồ miễn phí', () {
      sp.addCoins(1, 5000, 'admin');
      expect(() => sp.buy(1, 'fr_sakura'), throwsA(isA<SpError>()));
      expect(() => sp.buy(1, 'av_cat'), throwsA(isA<SpError>()));
    });

    test('Premium được 100 xu mỗi tháng, chỉ 1 lần', () {
      premium.add(1);
      expect(sp.coins(1), 100);
      expect(sp.coins(1), 100);
      now = DateTime.utc(2027, 1, 2);
      expect(sp.coins(1), 200);
    });

    test('mua xu: cửa hàng xác nhận mới cộng, không cộng trùng', () async {
      expect(() => sp.claimStorePurchase(1, 'android', 'xsgo_coins_550', 't'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 402)));
      store = (uid, p, id, ev) => SpStoreReceipt('GPA.1', id, paid: true);
      final a = await sp.claimStorePurchase(1, 'android', 'xsgo_coins_550', 't');
      expect(a['credited'], true);
      final b = await sp.claimStorePurchase(1, 'android', 'xsgo_coins_550', 't');
      expect(b['credited'], false);
      expect(sp.coins(1), 550);
      sp.refund('android', 'GPA.1');
      expect(sp.coins(1), 0);
    });

    test('gói mùa cho đồ + xu', () async {
      store = (uid, p, id, ev) => SpStoreReceipt('tx9', id, paid: true);
      await sp.claimStorePurchase(1, 'ios', 'xsgo_season_tet', 'jws');
      expect(sp.canUse(1, 'fr_tet'), true);
      expect(sp.coins(1), 100);
    });

    test('mã sản phẩm iOS đổi qua lại', () {
      expect(spToAppleProduct('xsgo_coins_100'), 'com.xsgo.xsGo.coins.100');
      expect(spFromAppleProduct('com.xsgo.xsGo.season.obon'), 'xsgo_season_obon');
    });

    test('không có món nào bán công đức', () {
      expect(kSpCatalog.where((i) => i.id.contains('merit')), isEmpty);
    });
  });

  group('phòng chat', () {
    test('biểu cảm: bấm lại là bỏ, cảm ơn cho công đức người viết', () {
      sp.react(1, 100, 2, 'arigatou');
      expect(sp.reactions(1, [100])['100']['counts'], {'arigatou': 1});
      expect(sp.merit(2), 1);
      sp.react(1, 100, 2, 'arigatou');
      expect(sp.reactions(1, [100]), isEmpty);
    });

    test('biểu cảm Premium bị khoá với người free', () {
      final locked = kSpCatalog
          .firstWhere((i) => i.kind == 'reaction' && i.tier == 'premium')
          .id
          .substring(3);
      expect(() => sp.react(1, 1, 2, locked), throwsA(isA<SpError>()));
    });

    test('từ của ngày: dùng trong câu được điểm, 1 lần/ngày', () {
      final w = sp.wotd();
      expect(sp.wotdHit(1, 'xxx')['hit'], false);
      expect(sp.wotdHit(1, 'きょうは${w.$1}')['points'], 5);
      expect(sp.wotdHit(1, w.$1)['points'], 0);
    });

    test('đố kanji: người đúng đầu tiên thắng', () {
      final q = sp.quiz(1, 7)!;
      final ans = kSpKanjiQuiz.firstWhere((k) => k.$1 == q['kanji']).$2;
      final wrong = (q['choices'] as List).firstWhere((c) => c != ans);
      expect(sp.quizAnswer(2, 7, q['id'] as int, wrong as String)['correct'], false);
      expect(sp.quizAnswer(1, 7, q['id'] as int, ans)['won'], true);
      expect(sp.quizAnswer(3, 7, q['id'] as int, ans)['won'], false);
      expect(sp.board('chat', 'week').first['userId'], 1);
    });

    test('phòng Premium chỉ người Premium vào được', () {
      db.execute('INSERT INTO sp_room_meta (room_id, kind, premium_only) VALUES (5, ?, 1)',
          ['exam']);
      expect(sp.canJoinRoom(1, 5), false);
      premium.add(1);
      expect(sp.canJoinRoom(1, 5), true);
      expect(sp.canJoinRoom(2, 6), true);
    });

    test('tặng khung: chỉ Premium, 3 lần/tuần, người nhận dùng 3 ngày', () {
      expect(() => sp.gift(1, 2, 'fr_sakura'), throwsA(isA<SpError>()));
      premium.add(1);
      sp.gift(1, 2, 'fr_sakura');
      expect(sp.canUse(2, 'fr_sakura'), true);
      now = now.add(const Duration(days: 4));
      expect(sp.canUse(2, 'fr_sakura'), false);
    });

    test('thử thách nhóm: đủ điểm thì nhận 1 lần', () {
      db.execute("INSERT INTO config VALUES ('sp_challenge_target', '5')");
      expect(() => sp.claimChallenge(1), throwsA(isA<SpError>()));
      sp.wotdHit(1, sp.wotd().$1);
      sp.claimChallenge(1);
      expect(sp.coins(1), 20);
      expect(() => sp.claimChallenge(1), throwsA(isA<SpError>()));
    });

    test('ghép đôi luyện nói mặc định tắt', () {
      expect(() => sp.match(1, 'N4', 'vi', 'ABC'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 503)));
    });

    test('ghép đôi khi bật: người sau vào phòng người trước', () {
      db.execute("INSERT INTO config VALUES ('sp_match_enabled', '1')");
      expect(sp.match(1, 'N4', 'vi', 'ROOM1')['status'], 'waiting');
      expect(sp.match(2, 'N4', 'vi', null),
          {'status': 'matched', 'roomCode': 'ROOM1', 'host': false});
      expect(sp.match(1, 'N4', 'vi', null)['status'], 'matched');
    });
  });

  group('phát âm', () {
    test('chấm điểm theo độ giống', () {
      expect(SocialPremium.pronScore('ありがとうございます', 'ありがとうございます。'), 100);
      expect(SocialPremium.pronScore('ありがとうございます', 'ありがとございます'), greaterThan(80));
      expect(SocialPremium.pronScore('ありがとう', 'さようなら'), lessThan(30));
    });
  });

  group('đền chùa + công đức', () {
    test('công đức từ học, Premium nhân đôi, có trần mỗi ngày', () {
      db.execute("INSERT INTO progress VALUES (1, 20, 20, 1, '2026-12-11')");
      sp.claimStudyMerit(1);
      expect(sp.merit(1), 20);
      expect(() => sp.claimStudyMerit(1), throwsA(isA<SpError>()));
      expect(() => sp.claimStudyMerit(2), throwsA(isA<SpError>()));
      premium.add(3);
      sp.addMerit(3, 'test', 200);
      expect(sp.merit(3), 300);
    });

    test('thắp hương, chuông, mõ, thiền, rút quẻ', () {
      expect(sp.templeAct(1, 'incense')['blessing'], isNotNull);
      expect(() => sp.templeAct(1, 'incense'), throwsA(isA<SpError>()));
      sp.templeAct(1, 'bell');
      for (var i = 0; i < 10; i++) {
        sp.templeAct(1, 'mokugyo');
      }
      expect(() => sp.templeAct(1, 'meditate', minutes: 7), throwsA(isA<SpError>()));
      sp.templeAct(1, 'meditate', minutes: 10);
      expect(sp.templeAct(1, 'omikuji')['fortune']['rank'], isNotEmpty);
      expect(sp.merit(1), 3 + 1 + 1 + 15 + 1);
    });

    test('lên cấp mở thêm khu', () {
      sp.addMerit(1, 'test', 150, double_: false);
      final t = sp.temple(1);
      expect(t['unlocked'], ['sando', 'bell_tower']);
      expect(t['next'], 300);
    });

    test('ema: lọc link, 3 báo cáo thì ẩn', () async {
      await expectLater(sp.postEma(1, 'xem https://x.co', 'vi'), throwsA(isA<SpError>()));
      final e = await sp.postEma(1, '合格しますように', 'vi');
      expect(sp.emaWall().length, 1);
      for (final u in [1, 1, 2, 3]) {
        sp.reportEma(u, e['id'] as int);
      }
      expect(sp.emaWall(), isEmpty);
    });

    test('AI chưa bật thì báo 503, không trừ lượt', () async {
      db.execute("INSERT INTO config VALUES ('sp_monk_enabled', '1')");
      await expectLater(sp.monk(1, [], 'vi'),
          throwsA(isA<SpError>().having((e) => e.code, 'code', 503)));
      expect(sp.quota(1, 'monk').used, 0);
    });
  });

  group('HTTP', () {
    late Handler h;
    setUp(() {
      h = sp
          .router(
              auth: (r) => int.tryParse(r.headers['x-uid'] ?? ''),
              isAdmin: (uid) => uid == 3)
          .call;
    });

    Future<(int, dynamic)> call(String method, String path,
        {int? uid, Object? body}) async {
      final res = await h(Request(method, Uri.parse('http://x/$path'),
          headers: {if (uid != null) 'x-uid': '$uid'},
          body: body == null ? null : jsonEncode(body)));
      return (res.statusCode, jsonDecode(await res.readAsString()));
    }

    test('cần đăng nhập', () async {
      expect((await call('GET', 'me')).$1, 401);
    });

    test('danh mục công khai, hồ sơ, cửa hàng', () async {
      final c = await call('GET', 'catalog');
      expect((c.$2['items'] as List).length, kSpCatalog.length);
      expect((await call('POST', 'me', uid: 1, body: {'avatar': 'av_fox'})).$1, 200);
      final p = await call('GET', 'profiles?ids=1,2', uid: 2);
      expect(p.$2['1']['avatar'], 'av_fox');
      expect((await call('POST', 'shop/buy', uid: 1, body: {'itemId': 'fr_kimono'})).$1, 402);
    });

    test('admin mới đổi được giá và phòng', () async {
      expect((await call('POST', 'admin/catalog', uid: 1, body: {'itemId': 'fr_kimono', 'price': 1})).$1,
          403);
      expect((await call('POST', 'admin/catalog', uid: 3, body: {'itemId': 'fr_kimono', 'price': 1})).$1,
          200);
      sp.addCoins(1, 1, 'admin');
      expect((await call('POST', 'shop/buy', uid: 1, body: {'itemId': 'fr_kimono'})).$1, 200);
    });
  });
}
