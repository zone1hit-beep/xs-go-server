import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';
import 'package:xs_go_server/social_chua_live.dart';
import 'package:xs_go_server/social_premium.dart';

void main() {
  group('ChuaHub', () {
    var now = 1000000;
    late ChuaHub hub;
    final inbox = <int, List<Map<String, dynamic>>>{};
    final abbots = <int>{};

    void Function(String) sink(int uid) {
      inbox[uid] = [];
      return (s) => inbox[uid]!.add(jsonDecode(s) as Map<String, dynamic>);
    }

    List<Map<String, dynamic>> got(int uid, String t) =>
        inbox[uid]!.where((m) => m['t'] == t).toList();

    setUp(() {
      now = 1000000;
      inbox.clear();
      abbots.clear();
      hub = ChuaHub(
        profileOf: (uid) => {'name': 'U$uid'},
        canUseSticker: (uid, id) => uid == 1 && id == 'st_ok',
        isAbbot: abbots.contains,
        clockMs: () => now,
      );
    });

    test('mỗi sân tối đa 100 người, người thứ 101 sang sân 2', () {
      for (var i = 1; i <= 101; i++) {
        hub.join(i, sink(i));
      }
      expect(hub.sans[1]!.players.length, 100);
      expect(hub.sans[2]!.players.length, 1);
      expect(got(101, 'hi').single['san'], 2);
    });

    test('chọn sân theo ý nếu còn chỗ', () {
      hub.join(1, sink(1), san: 3);
      expect(got(1, 'hi').single['san'], 3);
    });

    test('chỉ nhận vị trí 40 người gần nhất', () {
      for (var i = 1; i <= 60; i++) {
        hub.join(i, sink(i));
      }
      hub.tick();
      final snap = got(1, 's').last['p'] as List;
      expect(snap.length, 40);
      expect(got(1, 'u').length, 40); // hồ sơ gửi một lần cho người mới thấy
      hub.tick();
      expect(got(1, 'u').length, 40); // không gửi lại
    });

    test('đi quá nhanh bị kéo lại, ra ngoài bản đồ bị chặn', () {
      final p = hub.join(1, sink(1))!;
      final x0 = p.x;
      now += 200;
      hub.onMessage(p, jsonEncode({'t': 'mv', 'x': x0 - 900, 'y': p.y, 'd': 1}));
      expect(x0 - p.x, lessThan(100));
      now += 2000;
      hub.onMessage(p, jsonEncode({'t': 'mv', 'x': -50, 'y': -50}));
      expect(p.x, greaterThanOrEqualTo(0));
      expect(p.y, greaterThanOrEqualTo(0));
    });

    test('nói câu soạn sẵn tới người gần, 3 giây một lần, sticker phải sở hữu', () {
      final a = hub.join(1, sink(1))!;
      hub.join(2, sink(2));
      hub.onMessage(a, jsonEncode({'t': 'say', 'p': 'ohayo'}));
      expect(got(2, 'say').single['p'], 'ohayo');
      hub.onMessage(a, jsonEncode({'t': 'say', 'p': 'konnichiwa'}));
      expect(got(2, 'say').length, 1);
      expect(got(1, 'err').single['e'], 'slow');
      now += 3000;
      hub.onMessage(a, jsonEncode({'t': 'say', 'p': 'chu tu do'}));
      expect(got(2, 'say').length, 1);
      hub.onMessage(a, jsonEncode({'t': 'say', 'p': 'st:st_ok'}));
      expect(got(2, 'say').last['p'], 'st:st_ok');
    });

    test('treo máy 10 phút bị mời ra', () {
      hub.join(1, sink(1));
      now += 10 * 60 * 1000 + 1;
      hub.tick();
      expect(got(1, 'bye').single['why'], 'idle');
      expect(hub.online, 0);
    });

    test('vào bằng máy khác thì máy cũ ra', () {
      final first = <String>[];
      hub.join(1, first.add);
      hub.join(1, sink(1));
      expect(first.any((m) => m.contains('"why":"replaced"')), true);
      expect(hub.online, 1);
    });

    test('trụ trì thông báo, cấm nói, mời ra, chuyển sân', () {
      abbots.add(9);
      final abbot = hub.join(9, sink(9))!;
      expect(got(9, 'hi').single['abbot'], true);
      final b = hub.join(2, sink(2))!;
      hub.join(3, sink(3), san: 2);

      hub.onMessage(abbot, jsonEncode({'t': 'ann', 'text': 'Tối nay có lễ hội đèn lồng'}));
      expect(got(3, 'ann').single['text'], 'Tối nay có lễ hội đèn lồng');

      hub.onMessage(abbot, jsonEncode({'t': 'mute', 'id': 2, 'min': 5}));
      hub.onMessage(b, jsonEncode({'t': 'say', 'p': 'ohayo'}));
      expect(got(9, 'say'), isEmpty);
      expect(got(2, 'err').last['e'], 'muted');

      hub.onMessage(abbot, jsonEncode({'t': 'move', 'id': 2, 'san': 2}));
      expect(got(2, 'hi').last['san'], 2);
      expect(hub.sans[2]!.players.containsKey(2), true);

      hub.onMessage(abbot, jsonEncode({'t': 'kick', 'id': 3}));
      expect(got(3, 'bye').single['why'], 'kicked');
      expect(hub.join(3, sink(3)), isNull); // 10 phút sau mới vào lại
      now += 10 * 60 * 1000 + 1;
      expect(hub.join(3, sink(3)), isNotNull);
    });

    test('người thường không dùng được quyền trụ trì', () {
      final a = hub.join(1, sink(1))!;
      hub.join(2, sink(2));
      hub.onMessage(a, jsonEncode({'t': 'kick', 'id': 2}));
      hub.onMessage(a, jsonEncode({'t': 'ann', 'text': 'x'}));
      expect(got(2, 'bye'), isEmpty);
      expect(got(2, 'ann'), isEmpty);
    });

    test('gói hỏng bị bỏ qua', () {
      final a = hub.join(1, sink(1))!;
      hub.onMessage(a, 'not json');
      hub.onMessage(a, '[1,2]');
      hub.onMessage(a, jsonEncode({'t': 'mv', 'x': 'a'}));
      expect(hub.online, 1);
    });
  });

  test('WebSocket thật: cần đăng nhập, hai người thấy nhau', () async {
    final db = sqlite3.openInMemory();
    db.execute('''
      CREATE TABLE users (id INTEGER PRIMARY KEY, display_name TEXT, created_at INTEGER);
      CREATE TABLE progress (user_id INTEGER PRIMARY KEY, today_words INTEGER,
        total_words INTEGER, streak INTEGER, last_study_day TEXT);
    ''');
    for (final id in [1, 2]) {
      db.execute('INSERT INTO users VALUES (?,?,?)', [id, 'U$id', 0]);
    }
    final sp = SocialPremium(db, isPremium: (_) => false, random: Random(1))..migrate();
    final live = ChuaLive(sp);
    int? auth(Request r) => switch (r.headers['authorization']) {
          'Bearer a' => 1,
          'Bearer b' => 2,
          _ => null,
        };
    final server = await io.serve(live.handler(auth), InternetAddress.loopbackIPv4, 0);
    final url = Uri.parse('ws://127.0.0.1:${server.port}/');
    addTearDown(() async {
      await server.close(force: true);
      db.dispose();
    });

    // Không có token → bị từ chối.
    final noAuth = await HttpClient().getUrl(Uri.parse('http://127.0.0.1:${server.port}/'));
    final res = await noAuth.close();
    expect(res.statusCode, 401);

    final a = IOWebSocketChannel.connect(url, headers: {'authorization': 'Bearer a'});
    final b = IOWebSocketChannel.connect(url, headers: {'authorization': 'Bearer b'});
    final aMsgs = StreamController<Map<String, dynamic>>.broadcast();
    a.stream.listen((m) => aMsgs.add(jsonDecode(m as String) as Map<String, dynamic>));
    b.stream.listen((_) {});

    final sawB = aMsgs.stream
        .firstWhere((m) => m['t'] == 's' && (m['p'] as List).any((e) => e[0] == 2))
        .timeout(const Duration(seconds: 5));
    expect(await sawB, isNotNull);

    final hello = aMsgs.stream
        .firstWhere((m) => m['t'] == 'say' && m['id'] == 2)
        .timeout(const Duration(seconds: 5));
    b.sink.add(jsonEncode({'t': 'say', 'p': 'konnichiwa'}));
    expect((await hello)['p'], 'konnichiwa');

    await a.sink.close();
    await b.sink.close();
  });
}
