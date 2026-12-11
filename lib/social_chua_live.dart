// Khu đền chùa 2D, nhiều người đi lại cùng nhau (thời gian thực).
//
// Một "sân" (phòng) chứa tối đa 100 người. Ai vào trước được xếp vào sân còn
// chỗ; đầy thì mở sân mới. Mỗi người chỉ nhận vị trí của 40 người GẦN NHẤT,
// 5 lần một giây, để tiết kiệm băng thông (khoảng 3 KB/giây mỗi người).
//
// Không có chat chữ tự do: chỉ câu chào tiếng Nhật soạn sẵn (kSpChuaCau) hoặc
// sticker người đó sở hữu, nên không cần thêm kiểm duyệt.
//
// Giao thức (JSON, một gói mỗi khung):
//   Khách gửi:
//     {"t":"mv","x":800,"y":1100,"d":2}     vị trí mới, d = hướng 0..3
//     {"t":"say","p":"ohayo"} / {"t":"say","p":"st:<stickerId>"}
//     {"t":"act","a":"bow|incense|bell|mokugyo|meditate|stop"}
//     {"t":"ping"}
//   Chỉ trụ trì (admin) được gửi thêm:
//     {"t":"ann","text":"..."}              thông báo cho mọi sân (tối đa 140 ký tự)
//     {"t":"ev","e":"lantern|bell|incense"} mở sự kiện chung (hiệu ứng cho cả sân)
//     {"t":"mute","id":uid,"min":10}        cấm nói (câu soạn sẵn) trong N phút
//     {"t":"kick","id":uid}                 mời ra, 10 phút sau mới vào lại được
//     {"t":"move","id":uid,"san":2}         chuyển người sang sân khác
//   Máy chủ gửi:
//     {"t":"hi","me":uid,"san":1,"sans":[..],"x":..,"y":..,"w":..,"h":..}
//     {"t":"s","p":[[uid,x,y,d,a],...]}    40 người gần nhất (trừ mình)
//     {"t":"u","u":{hồ sơ}}                  hồ sơ người mới lọt vào tầm nhìn
//     {"t":"say","id":uid,"p":"ohayo"}
//     {"t":"act","id":uid,"a":"bell"}
//     {"t":"ann","id":uid,"text":"..."} / {"t":"ev","id":uid,"e":"lantern"}
//     {"t":"pong"} / {"t":"bye","why":"idle|replaced|full|kicked"}
//     {"t":"err","e":"slow|muted|kicked"}
//
// Phần thưởng công đức KHÔNG đi qua kênh này: hành động có công đức vẫn gọi
// POST /sp/temple/act (có hạn mức). Kênh này chỉ để mọi người thấy nhau.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'social_premium.dart';
import 'social_seed.dart';

/// Kích thước bản đồ (đơn vị logic; app tự co theo màn hình).
const double kChuaW = 1600;
const double kChuaH = 1200;

/// Điểm xuất hiện: ngay sau cổng torii, giữa mép dưới.
const double kChuaSpawnX = 800;
const double kChuaSpawnY = 1110;

/// Tốc độ đi tối đa (đơn vị/giây) — chặn dịch chuyển tức thời.
const double kChuaSpeed = 260;

const _acts = {'bow', 'incense', 'bell', 'mokugyo', 'meditate', 'stop'};
const _actCode = {
  'stop': 0,
  'bow': 1,
  'incense': 2,
  'bell': 3,
  'mokugyo': 4,
  'meditate': 5,
};

class ChuaPlayer {
  ChuaPlayer(this.uid, this.profile, this.send, this.x, this.y, this.lastInputMs);

  final int uid;
  final Map<String, dynamic> profile;
  final void Function(String json) send;
  double x, y;
  int d = 0;
  int act = 0;
  int lastInputMs;
  int lastMoveMs = 0;
  int lastSayMs = -1 << 40;
  int lastActMs = -1 << 40;
  int moveCountWindowStart = 0;
  int moveCountInWindow = 0;
  int mutedUntilMs = 0;
  bool abbot = false;
  ChuaSan? san;
  final Set<int> known = {};
  void Function()? close;
}

class ChuaSan {
  ChuaSan(this.no);
  final int no;
  final Map<int, ChuaPlayer> players = {};
}

/// Phần lõi, không phụ thuộc mạng — dễ kiểm thử.
class ChuaHub {
  ChuaHub({
    required this.profileOf,
    required this.canUseSticker,
    this.isAbbot,
    this.cap = 100,
    this.aoi = 40,
    this.maxSans = 50,
    this.idleMs = 10 * 60 * 1000,
    int Function()? clockMs,
  }) : _now = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Map<String, dynamic> Function(int uid) profileOf;
  final bool Function(int uid, String stickerId) canUseSticker;

  /// Admin = trụ trì.
  final bool Function(int uid)? isAbbot;
  int cap;
  int aoi;
  int maxSans;
  final int idleMs;
  final int Function() _now;

  final Map<int, ChuaSan> sans = {};
  final Map<int, ChuaPlayer> byUid = {};

  /// Người bị mời ra → thời điểm được vào lại.
  final Map<int, int> kickedUntil = {};

  /// Thời hạn cấm nói còn lại theo uid (giữ cả khi người đó vào lại).
  final Map<int, int> mutedUntil = {};

  int get online => byUid.length;

  List<Map<String, int>> sanList() => [
        for (final s in (sans.values.toList()..sort((a, b) => a.no - b.no)))
          {'san': s.no, 'n': s.players.length, 'cap': cap}
      ];

  /// Chọn sân: sân được xin nếu còn chỗ, không thì sân số nhỏ nhất còn chỗ,
  /// không thì mở sân mới. Trả null khi đã đủ số sân tối đa và đều đầy.
  ChuaSan? _pickSan(int? want) {
    if (want != null) {
      final s = sans[want];
      if (s != null && s.players.length < cap) return s;
      if (s == null && want >= 1 && want <= maxSans) {
        return sans[want] = ChuaSan(want);
      }
    }
    final ordered = sans.values.toList()..sort((a, b) => a.no - b.no);
    for (final s in ordered) {
      if (s.players.length < cap) return s;
    }
    for (var no = 1; no <= maxSans; no++) {
      if (!sans.containsKey(no)) return sans[no] = ChuaSan(no);
    }
    return null;
  }

  /// Người vào. Nếu người này đang ở trong (máy khác) thì máy cũ bị mời ra.
  ChuaPlayer? join(int uid, void Function(String) send, {int? san}) {
    final ban = kickedUntil[uid];
    if (ban != null && ban > _now()) {
      send(jsonEncode({'t': 'bye', 'why': 'kicked'}));
      return null;
    }
    final old = byUid[uid];
    if (old != null) {
      old.send(jsonEncode({'t': 'bye', 'why': 'replaced'}));
      leave(old);
      old.close?.call();
    }
    final s = _pickSan(san);
    if (s == null) {
      send(jsonEncode({'t': 'bye', 'why': 'full'}));
      return null;
    }
    final rnd = Random();
    final p = ChuaPlayer(
      uid,
      profileOf(uid),
      send,
      kChuaSpawnX + rnd.nextDouble() * 80 - 40,
      kChuaSpawnY + rnd.nextDouble() * 30 - 15,
      _now(),
    );
    p.abbot = isAbbot?.call(uid) ?? false;
    p.lastMoveMs = _now();
    p.mutedUntilMs = mutedUntil[uid] ?? 0;
    p.san = s;
    s.players[uid] = p;
    byUid[uid] = p;
    send(jsonEncode({
      ..._hi(p),
      if (p.abbot) 'abbot': true,
    }));
    return p;
  }

  Map<String, dynamic> _hi(ChuaPlayer p) => {
        't': 'hi',
        'me': p.uid,
        'san': p.san!.no,
        'sans': sanList(),
        'x': p.x.round(),
        'y': p.y.round(),
        'w': kChuaW.round(),
        'h': kChuaH.round(),
        'cap': cap,
      };

  void leave(ChuaPlayer p) {
    final s = p.san;
    if (s == null) return;
    s.players.remove(p.uid);
    if (identical(byUid[p.uid], p)) byUid.remove(p.uid);
    p.san = null;
    // Giữ sân 1 luôn mở; sân khác trống thì dẹp.
    if (s.players.isEmpty && s.no != 1) sans.remove(s.no);
  }

  /// Một gói từ khách. Gói sai định dạng bị bỏ qua.
  void onMessage(ChuaPlayer p, String raw) {
    if (p.san == null) return;
    Map<String, dynamic> m;
    try {
      final v = jsonDecode(raw);
      if (v is! Map<String, dynamic>) return;
      m = v;
    } catch (_) {
      return;
    }
    final now = _now();
    switch (m['t']) {
      case 'ping':
        p.send('{"t":"pong"}');
      case 'mv':
        _move(p, m, now);
      case 'say':
        _say(p, '${m['p'] ?? ''}', now);
      case 'act':
        _act(p, '${m['a'] ?? ''}', now);
      case 'ann' || 'ev' || 'mute' || 'kick' || 'move':
        if (p.abbot) _abbot(p, m, now);
    }
  }

  /// Quyền của trụ trì (admin).
  void _abbot(ChuaPlayer p, Map<String, dynamic> m, int now) {
    p.lastInputMs = now;
    final target = byUid[_n(m['id'])?.toInt() ?? -1];
    switch (m['t']) {
      case 'ann':
        var text = '${m['text'] ?? ''}'.trim();
        if (text.isEmpty) return;
        if (text.length > 140) text = text.substring(0, 140);
        final msg = jsonEncode({'t': 'ann', 'id': p.uid, 'text': text});
        for (final o in byUid.values) {
          o.send(msg);
        }
      case 'ev':
        final e = '${m['e'] ?? ''}';
        if (!const {'lantern', 'bell', 'incense'}.contains(e)) return;
        final msg = jsonEncode({'t': 'ev', 'id': p.uid, 'e': e});
        for (final o in byUid.values) {
          o.send(msg);
        }
      case 'mute':
        if (target == null || target.abbot) return;
        final mins = (_n(m['min'])?.toInt() ?? 10).clamp(1, 24 * 60);
        target.mutedUntilMs = now + mins * 60000;
        mutedUntil[target.uid] = target.mutedUntilMs;
        target.send(jsonEncode({'t': 'err', 'e': 'muted', 'min': mins}));
      case 'kick':
        if (target == null || target.abbot) return;
        kickedUntil[target.uid] = now + 10 * 60000;
        target.send('{"t":"bye","why":"kicked"}');
        leave(target);
        target.close?.call();
      case 'move':
        if (target == null) return;
        final no = _n(m['san'])?.toInt();
        if (no == null || no < 1 || no > maxSans) return;
        final dest = sans[no] ?? (sans[no] = ChuaSan(no));
        if (dest.players.length >= cap || identical(dest, target.san)) return;
        final from = target.san!;
        from.players.remove(target.uid);
        if (from.players.isEmpty && from.no != 1) sans.remove(from.no);
        target.san = dest;
        dest.players[target.uid] = target;
        target.known.clear();
        target.x = kChuaSpawnX;
        target.y = kChuaSpawnY;
        target.send(jsonEncode(_hi(target)));
    }
  }

  static double? _n(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

  void _move(ChuaPlayer p, Map<String, dynamic> m, int now) {
    // Tối đa ~6 gói/giây; vượt thì bỏ.
    if (now - p.moveCountWindowStart >= 1000) {
      p.moveCountWindowStart = now;
      p.moveCountInWindow = 0;
    }
    if (++p.moveCountInWindow > 6) return;
    final x = _n(m['x']);
    final y = _n(m['y']);
    if (x == null || y == null || x.isNaN || y.isNaN) return;
    var nx = x.clamp(0, kChuaW).toDouble();
    var ny = y.clamp(0, kChuaH).toDouble();
    // Chặn đi quá nhanh: kéo về quãng đường tối đa cho phép.
    final dt = p.lastMoveMs == 0 ? 0.5 : min(2.0, (now - p.lastMoveMs) / 1000);
    final maxStep = kChuaSpeed * dt * 1.3 + 12;
    final dx = nx - p.x, dy = ny - p.y;
    final dist = sqrt(dx * dx + dy * dy);
    if (dist > maxStep) {
      nx = p.x + dx / dist * maxStep;
      ny = p.y + dy / dist * maxStep;
    }
    p.x = nx;
    p.y = ny;
    final d = _n(m['d'])?.toInt() ?? p.d;
    p.d = d.clamp(0, 3);
    p.lastMoveMs = now;
    p.lastInputMs = now;
    if (dist > 1) p.act = 0; // đi thì thôi cúi, thắp hương, ngồi thiền
  }

  void _say(ChuaPlayer p, String phrase, int now) {
    if (p.mutedUntilMs > now) {
      p.send('{"t":"err","e":"muted"}');
      return;
    }
    if (now - p.lastSayMs < 3000) {
      p.send('{"t":"err","e":"slow"}');
      return;
    }
    if (phrase.startsWith('st:')) {
      final id = phrase.substring(3);
      if (!canUseSticker(p.uid, id)) return;
    } else if (!kSpChuaCauIds.contains(phrase)) {
      return;
    }
    p.lastSayMs = now;
    p.lastInputMs = now;
    final msg = jsonEncode({'t': 'say', 'id': p.uid, 'p': phrase});
    for (final o in _near(p, includeSelf: true)) {
      o.send(msg);
    }
  }

  void _act(ChuaPlayer p, String a, int now) {
    if (!_acts.contains(a)) return;
    if (a != 'stop' && now - p.lastActMs < 2000) return;
    p.lastActMs = now;
    p.lastInputMs = now;
    p.act = _actCode[a]!;
    if (a == 'stop') return;
    final msg = jsonEncode({'t': 'act', 'id': p.uid, 'a': a});
    for (final o in _near(p, includeSelf: false)) {
      o.send(msg);
    }
  }

  /// Những người ở trong tầm nhìn của p (aoi người gần nhất).
  List<ChuaPlayer> _nearest(ChuaPlayer p) {
    final s = p.san;
    if (s == null) return const [];
    final others = <(double, ChuaPlayer)>[];
    for (final o in s.players.values) {
      if (o.uid == p.uid) continue;
      final dx = o.x - p.x, dy = o.y - p.y;
      others.add((dx * dx + dy * dy, o));
    }
    if (others.length > aoi) {
      others.sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final e in others.take(aoi)) e.$2];
    }
    return [for (final e in others) e.$2];
  }

  /// Người nghe được p: những ai có p trong tầm nhìn của họ (gần đúng: trong
  /// vòng 700 đơn vị, vì 40 người gần nhất hầu như luôn nằm trong vòng đó).
  Iterable<ChuaPlayer> _near(ChuaPlayer p, {required bool includeSelf}) sync* {
    final s = p.san;
    if (s == null) return;
    for (final o in s.players.values) {
      if (o.uid == p.uid) {
        if (includeSelf) yield o;
        continue;
      }
      final dx = o.x - p.x, dy = o.y - p.y;
      if (dx * dx + dy * dy <= 700 * 700) yield o;
    }
  }

  /// Gọi 5 lần/giây: gửi vị trí người gần, hồ sơ người mới, mời người treo máy ra.
  void tick() {
    final now = _now();
    for (final s in sans.values.toList()) {
      for (final p in s.players.values.toList()) {
        if (now - p.lastInputMs > idleMs) {
          p.send('{"t":"bye","why":"idle"}');
          leave(p);
          p.close?.call();
          continue;
        }
        final near = _nearest(p);
        for (final o in near) {
          if (p.known.add(o.uid)) {
            p.send(jsonEncode({'t': 'u', 'u': {...o.profile, 'id': o.uid}}));
          }
        }
        // Quên bớt hồ sơ khi danh sách quá dài, để lần sau gửi lại.
        if (p.known.length > aoi * 4) {
          final keep = {for (final o in near) o.uid};
          p.known.retainWhere(keep.contains);
        }
        p.send(jsonEncode({
          't': 's',
          'p': [
            for (final o in near) [o.uid, o.x.round(), o.y.round(), o.d, o.act]
          ],
        }));
      }
    }
  }
}

/// Gắn hub vào máy chủ: handler cho GET /sp/chua/ws và bộ đếm 5 Hz.
class ChuaLive {
  ChuaLive(this.sp) {
    hub = ChuaHub(
      profileOf: (uid) {
        final p = sp.effectiveProfile(uid);
        return {
          'name': p['name'],
          'avatar': p['avatar'],
          'frame': p['frame'],
          'nameFx': p['nameFx'],
          'title': p['title'],
          'vip': p['vip'],
          if (p['abbot'] == true) 'abbot': true,
        };
      },
      isAbbot: sp.isAbbot,
      canUseSticker: (uid, id) =>
          kSpCatalogById[id]?.kind == 'sticker' && sp.canUse(uid, id),
      cap: sp.num_('sp_chua_room_cap', 100),
      aoi: sp.num_('sp_chua_aoi', 40),
    );
  }

  final SocialPremium sp;
  late final ChuaHub hub;
  Timer? _timer;

  void _ensureTimer() {
    _timer ??= Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (hub.online == 0) {
        _timer?.cancel();
        _timer = null;
        return;
      }
      hub.tick();
    });
  }

  /// [auth] đọc header Authorization như mọi route khác.
  Handler handler(int? Function(Request) auth) => (Request req) {
        if (!sp.on('sp_temple_enabled') || !sp.on('sp_chua_live_enabled')) {
          return Response(503,
              body: '{"error":"off"}',
              headers: {'content-type': 'application/json'});
        }
        final uid = auth(req);
        if (uid == null) {
          return Response(401,
              body: '{"error":"unauthorized"}',
              headers: {'content-type': 'application/json'});
        }
        final want = int.tryParse(req.url.queryParameters['san'] ?? '');
        hub.cap = sp.num_('sp_chua_room_cap', 100);
        hub.aoi = sp.num_('sp_chua_aoi', 40);
        return webSocketHandler(
          (WebSocketChannel ch, String? _) {
            final p = hub.join(uid, (s) {
              try {
                ch.sink.add(s);
              } catch (_) {}
            }, san: want);
            if (p == null) {
              ch.sink.close();
              return;
            }
            p.close = () => ch.sink.close();
            _ensureTimer();
            ch.stream.listen(
              (data) {
                if (data is String && data.length < 512) hub.onMessage(p, data);
              },
              onDone: () => hub.leave(p),
              onError: (_) => hub.leave(p),
              cancelOnError: true,
            );
          },
          pingInterval: const Duration(seconds: 25),
        )(req);
      };

  Map<String, dynamic> status() => {
        'online': hub.online,
        'sans': hub.sanList(),
        'cap': hub.cap,
        'aoi': hub.aoi,
      };
}
