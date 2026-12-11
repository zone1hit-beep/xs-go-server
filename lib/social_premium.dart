/// ============================================================
///  PHÒNG CHAT PREMIUM + KHU ĐỀN CHÙA + XU (bản 1.0.7 → 1.1.x)
/// ============================================================
///
/// Module ĐỘC LẬP, mount ở `/sp/`. Không đụng bảng kaiwa của 1.0.6 (bảng đó
/// nằm ở máy chủ trên Mac): mọi thứ mới có bảng riêng tiền tố `sp_`, khoá theo
/// user_id / message_id / room_id. Ba điểm nối với kaiwa (máy chủ Mac):
///  1. Ai vào được phòng Premium/ôn thi → gọi [SocialPremium.canJoinRoom].
///  2. Sticker / quà gửi qua ĐÚNG endpoint nhắn chữ của kaiwa dưới dạng mã
///     `⟦st:<id>⟧`, `⟦gift:<id>⟧` — app tự vẽ; bộ lọc chữ không chặn mã này.
///  3. Hồ sơ chat của người gửi lấy qua `/sp/profiles?ids=` (không sửa API tin).
///
/// Máy chủ là sổ cái: Premium hay không, còn lượt hay không, xu còn bao nhiêu
/// — app chỉ hiện. Tính năng tốn AI mặc định TẮT (config `sp_*_enabled`).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import 'ai.dart';
import 'asr.dart';
import 'social_seed.dart';

/// Kết quả xác minh một lượt mua xu / gói mùa với cửa hàng.
class SpStoreReceipt {
  /// Mã giao dịch DUY NHẤT (orderId Google / transactionId Apple).
  final String ref;
  final String productId;

  /// true = đã thanh toán xong (không pending/hoàn tiền).
  final bool paid;
  const SpStoreReceipt(this.ref, this.productId, {required this.paid});
}

/// Cầu nối xác minh mua hàng (máy chủ chính cắm Google/Apple vào đây).
/// [productId] là mã chuẩn (xsgo_coins_100…); cầu nối tự đổi sang mã iOS.
typedef SpVerify = Future<SpStoreReceipt?> Function(
    int uid, String platform, String productId, String evidence);

class SpError implements Exception {
  final int code;
  final String message;
  const SpError(this.code, this.message);
}

class SocialPremium {
  SocialPremium(
    this.db, {
    required this.isPremium,
    this.ai,
    this.asr,
    this.verifyPurchase,
    DateTime Function()? clock,
    Random? random,
  })  : _clock = clock ?? DateTime.now,
        _rnd = random ?? Random();

  final Database db;

  /// Người này có Premium (video_monthly/yearly/all_access) không.
  final bool Function(int uid) isPremium;
  final Ai? ai;
  final Asr? asr;
  final SpVerify? verifyPurchase;
  final DateTime Function() _clock;
  final Random _rnd;

  // ------------------------------------------------------------
  //  Thời gian (giờ Tokyo — ngày/tuần reset 0h JST)
  // ------------------------------------------------------------
  int get nowMs => _clock().millisecondsSinceEpoch;
  DateTime get _jst => _clock().toUtc().add(const Duration(hours: 9));
  String get today {
    final d = _jst;
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  int get _dayIndex =>
      DateTime.utc(_jst.year, _jst.month, _jst.day).millisecondsSinceEpoch ~/
      86400000;

  /// Tuần bắt đầu thứ Hai: `W` + số ngày của thứ Hai.
  String get week {
    final d = DateTime.utc(_jst.year, _jst.month, _jst.day);
    final monday = d.subtract(Duration(days: d.weekday - 1));
    return 'W${monday.millisecondsSinceEpoch ~/ 86400000}';
  }

  String get month =>
      '${_jst.year}-${_jst.month.toString().padLeft(2, '0')}';

  // ------------------------------------------------------------
  //  Bảng
  // ------------------------------------------------------------
  void migrate() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS config (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS sp_catalog_override (
        item_id TEXT PRIMARY KEY, active INTEGER NOT NULL DEFAULT 1, price INTEGER);
      CREATE TABLE IF NOT EXISTS sp_profile (
        user_id INTEGER PRIMARY KEY, data TEXT NOT NULL, updated_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS sp_user_items (
        user_id INTEGER NOT NULL, item_id TEXT NOT NULL, source TEXT NOT NULL,
        expires_at INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, item_id, source));
      CREATE TABLE IF NOT EXISTS sp_quota (
        user_id INTEGER NOT NULL, period TEXT NOT NULL, kind TEXT NOT NULL,
        used INTEGER NOT NULL DEFAULT 0, bonus INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (user_id, period, kind));
      CREATE TABLE IF NOT EXISTS sp_reactions (
        message_id INTEGER NOT NULL, user_id INTEGER NOT NULL,
        author_id INTEGER, reaction TEXT NOT NULL, created_at INTEGER NOT NULL,
        PRIMARY KEY (message_id, user_id));
      CREATE INDEX IF NOT EXISTS idx_sp_react_author ON sp_reactions(author_id, reaction);
      CREATE TABLE IF NOT EXISTS sp_points (
        week TEXT NOT NULL, user_id INTEGER NOT NULL, source TEXT NOT NULL,
        points INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (week, user_id, source));
      CREATE TABLE IF NOT EXISTS sp_wotd (day TEXT PRIMARY KEY, word TEXT NOT NULL, reading TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS sp_explain_cache (
        text TEXT NOT NULL, lang TEXT NOT NULL, furigana TEXT, translation TEXT,
        PRIMARY KEY (text, lang));
      CREATE TABLE IF NOT EXISTS sp_coin_ledger (
        id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
        delta INTEGER NOT NULL, reason TEXT NOT NULL, ref TEXT, created_at INTEGER NOT NULL);
      CREATE UNIQUE INDEX IF NOT EXISTS idx_sp_coin_ref ON sp_coin_ledger(reason, ref) WHERE ref IS NOT NULL;
      CREATE INDEX IF NOT EXISTS idx_sp_coin_user ON sp_coin_ledger(user_id);
      CREATE TABLE IF NOT EXISTS sp_room_meta (
        room_id INTEGER PRIMARY KEY, kind TEXT NOT NULL DEFAULT 'public', level TEXT,
        exam_kind TEXT, exam_date TEXT, premium_only INTEGER NOT NULL DEFAULT 0,
        background TEXT);
      CREATE TABLE IF NOT EXISTS sp_quiz (
        id INTEGER PRIMARY KEY AUTOINCREMENT, room_id INTEGER NOT NULL, q INTEGER NOT NULL,
        choices TEXT NOT NULL, answer TEXT NOT NULL, starts_at INTEGER NOT NULL,
        ends_at INTEGER NOT NULL, winner_id INTEGER);
      CREATE INDEX IF NOT EXISTS idx_sp_quiz_room ON sp_quiz(room_id, id);
      CREATE TABLE IF NOT EXISTS sp_gifts (
        id INTEGER PRIMARY KEY AUTOINCREMENT, from_id INTEGER NOT NULL, to_id INTEGER NOT NULL,
        item_id TEXT NOT NULL, created_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS sp_match (
        user_id INTEGER PRIMARY KEY, level TEXT NOT NULL, lang TEXT NOT NULL,
        room_code TEXT NOT NULL, created_at INTEGER NOT NULL, matched_with INTEGER);
      CREATE TABLE IF NOT EXISTS sp_merit (
        id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL, source TEXT NOT NULL,
        points INTEGER NOT NULL, day TEXT NOT NULL, month TEXT NOT NULL, created_at INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS idx_sp_merit_user ON sp_merit(user_id);
      CREATE INDEX IF NOT EXISTS idx_sp_merit_month ON sp_merit(month);
      CREATE TABLE IF NOT EXISTS sp_ema (
        id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL, text TEXT NOT NULL,
        fixed TEXT, kind TEXT NOT NULL DEFAULT 'ema', reports INTEGER NOT NULL DEFAULT 0,
        hidden INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS sp_ema_reports (
        ema_id INTEGER NOT NULL, user_id INTEGER NOT NULL, PRIMARY KEY (ema_id, user_id));
    ''');
  }

  // ------------------------------------------------------------
  //  Config (bảng `config` dùng chung với admin hiện có)
  // ------------------------------------------------------------
  String? cfg(String key) {
    final r = db.select('SELECT value FROM config WHERE key = ?', [key]);
    return r.isEmpty ? null : r.first['value'] as String;
  }

  bool flag(String key, {required bool fallback}) {
    final v = cfg(key);
    if (v == null) return fallback;
    return v == '1' || v == 'true';
  }

  int num_(String key, int fallback) => int.tryParse(cfg(key) ?? '') ?? fallback;

  /// Công tắc tính năng + mặc định. Tốn AI → mặc định TẮT.
  static const Map<String, bool> kFlags = {
    'sp_chat_premium_enabled': true,
    'sp_explain_enabled': true,
    'sp_quiz_enabled': true,
    'sp_gift_enabled': true,
    'sp_shop_enabled': true,
    'sp_temple_enabled': true,
    'sp_pron_enabled': false,
    'sp_ai_fix_enabled': false,
    'sp_ai_hint_enabled': false,
    'sp_match_enabled': false,
    'sp_monk_enabled': false,
    'sp_lantern_enabled': false,
  };

  bool on(String key) => flag(key, fallback: kFlags[key] ?? false);

  /// Hạn mức: kind → (chu kỳ 'day'|'week', free, premium). -1 = không giới hạn.
  static const Map<String, (String, int, int)> kQuota = {
    'explain': ('day', 5, -1),
    'save': ('week', 10, -1),
    'pron': ('day', 3, -1),
    'fix': ('day', 2, 30),
    'hint': ('day', 0, 10),
    'match': ('day', 1, 5),
    'gift': ('week', 0, 3),
    'omikuji': ('day', 1, 3),
    'incense': ('day', 1, 3),
    'mokugyo': ('day', 30, -1),
    'bell': ('day', 10, -1),
    'meditate': ('day', 1, 3),
    'ema': ('week', 1, 7),
    'lantern': ('day', 1, 3),
    'monk': ('day', 2, 20),
    'ad': ('day', 5, 5),
  };

  /// Phần thưởng khi xem 1 quảng cáo có thưởng: kind → số lượt cộng thêm.
  static const Map<String, int> kAdBonus = {
    'omikuji': 1,
    'mokugyo': 30,
    'explain': 3,
    'coins': 5,
  };

  int limitOf(int uid, String kind) {
    final q = kQuota[kind]!;
    final base = num_('sp_quota_${kind}_${isPremium(uid) ? 'premium' : 'free'}',
        isPremium(uid) ? q.$3 : q.$2);
    return base;
  }

  String _period(String kind) => kQuota[kind]!.$1 == 'week' ? week : today;

  ({int used, int limit, int bonus}) quota(int uid, String kind) {
    final r = db.select(
        'SELECT used, bonus FROM sp_quota WHERE user_id=? AND period=? AND kind=?',
        [uid, _period(kind), kind]);
    final used = r.isEmpty ? 0 : r.first['used'] as int;
    final bonus = r.isEmpty ? 0 : r.first['bonus'] as int;
    return (used: used, limit: limitOf(uid, kind), bonus: bonus);
  }

  Map<String, dynamic> quotaJson(int uid, String kind) {
    final q = quota(uid, kind);
    return {
      'used': q.used,
      'limit': q.limit < 0 ? -1 : q.limit + q.bonus,
    };
  }

  /// Trừ 1 lượt (hoặc [n]). Ném 429 nếu hết.
  void take(int uid, String kind, {int n = 1}) {
    final q = quota(uid, kind);
    if (q.limit >= 0 && q.used + n > q.limit + q.bonus) {
      throw const SpError(429, 'quota');
    }
    db.execute(
        'INSERT INTO sp_quota (user_id, period, kind, used) VALUES (?,?,?,?) '
        'ON CONFLICT(user_id, period, kind) DO UPDATE SET used = used + excluded.used',
        [uid, _period(kind), kind, n]);
  }

  void _addBonus(int uid, String kind, int n) {
    db.execute(
        'INSERT INTO sp_quota (user_id, period, kind, bonus) VALUES (?,?,?,?) '
        'ON CONFLICT(user_id, period, kind) DO UPDATE SET bonus = bonus + excluded.bonus',
        [uid, _period(kind), kind, n]);
  }

  // ------------------------------------------------------------
  //  Danh mục + quyền dùng đồ
  // ------------------------------------------------------------
  Map<String, (bool, int?)> _overrides() {
    final r = db.select('SELECT item_id, active, price FROM sp_catalog_override');
    return {
      for (final x in r)
        x['item_id'] as String: ((x['active'] as int) == 1, x['price'] as int?)
    };
  }

  List<Map<String, dynamic>> catalog() {
    final ov = _overrides();
    return [
      for (final i in kSpCatalog)
        if (ov[i.id]?.$1 ?? true)
          {
            ...i.toJson(),
            if (i.tier == 'shop') 'price': ov[i.id]?.$2 ?? i.price,
          }
    ];
  }

  int priceOf(SpItem i) => _overrides()[i.id]?.$2 ?? i.price;

  bool _ownsActive(int uid, String itemId) => db.select(
          'SELECT 1 FROM sp_user_items WHERE user_id=? AND item_id=? '
          'AND (expires_at = 0 OR expires_at > ?) LIMIT 1',
          [uid, itemId, nowMs]).isNotEmpty;

  /// Người này dùng được món này không.
  bool canUse(int uid, String itemId) {
    final i = kSpCatalogById[itemId];
    if (i == null) return false;
    return switch (i.tier) {
      'free' => true,
      'premium' => (isPremium(uid) && on('sp_chat_premium_enabled')) ||
          _ownsActive(uid, itemId),
      _ => _ownsActive(uid, itemId),
    };
  }

  static const Map<String, String> kProfileDefaults = {
    'avatar': 'av_cat',
    'frame': 'fr_basic',
    'name_effect': 'ne_plain',
    'name_color': 'nc_1',
    'bubble': 'bb_1',
    'entrance': '',
    'background': 'bg_default',
  };

  static const Map<String, String> kProfileKinds = {
    'avatar': 'avatar',
    'frame': 'frame',
    'name_effect': 'name_effect',
    'name_color': 'name_color',
    'bubble': 'bubble',
    'entrance': 'entrance',
    'background': 'background',
  };

  Map<String, dynamic> _storedProfile(int uid) {
    final r = db.select('SELECT data FROM sp_profile WHERE user_id=?', [uid]);
    if (r.isEmpty) return {};
    return Map<String, dynamic>.from(jsonDecode(r.first['data'] as String) as Map);
  }

  /// Hồ sơ ĐANG HIỆU LỰC: món hết quyền (hết Premium, hết hạn thử) tự về
  /// mặc định, nhưng lựa chọn cũ vẫn lưu để đăng ký lại là có lại.
  Map<String, dynamic> effectiveProfile(int uid) {
    final s = _storedProfile(uid);
    final out = <String, dynamic>{};
    kProfileDefaults.forEach((k, def) {
      final v = s[k] as String?;
      out[k] = (v != null && v.isNotEmpty && canUse(uid, v)) ? v : def;
    });
    final badges = (s['badges'] as List?)?.whereType<String>().toList() ?? [];
    final earned = earnedBadges(uid);
    out['badges'] = [for (final b in badges) if (earned.contains(b)) b]
        .take(isPremium(uid) ? 3 : 1)
        .toList();
    out['title'] = titleOf(uid);
    out['vip'] = isPremium(uid) && on('sp_chat_premium_enabled');
    out['name'] = displayName(uid);
    return out;
  }

  void saveProfile(int uid, Map<String, dynamic> body) {
    final s = _storedProfile(uid);
    for (final k in kProfileKinds.keys) {
      if (!body.containsKey(k)) continue;
      final v = '${body[k] ?? ''}';
      if (v.isEmpty) {
        s.remove(k);
        continue;
      }
      final item = kSpCatalogById[v];
      if (item == null || item.kind != kProfileKinds[k]) {
        throw const SpError(422, 'bad_item');
      }
      if (!canUse(uid, v)) throw const SpError(403, 'locked');
      s[k] = v;
    }
    if (body['badges'] is List) {
      final earned = earnedBadges(uid);
      final want = (body['badges'] as List).whereType<String>().toList();
      if (want.any((b) => !earned.contains(b))) {
        throw const SpError(403, 'badge_not_earned');
      }
      s['badges'] = want.take(3).toList();
    }
    db.execute(
        'INSERT INTO sp_profile (user_id, data, updated_at) VALUES (?,?,?) '
        'ON CONFLICT(user_id) DO UPDATE SET data=excluded.data, updated_at=excluded.updated_at',
        [uid, jsonEncode(s), nowMs]);
  }

  bool _hasColumn(String table, String col) => db
      .select('PRAGMA table_info($table)')
      .any((r) => r['name'] == col);

  late final bool _usersHasName =
      _tableExists('users') && _hasColumn('users', 'display_name');

  bool _tableExists(String t) => db.select(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", [t]).isNotEmpty;

  String displayName(int uid) {
    if (_usersHasName) {
      final r = db.select('SELECT display_name FROM users WHERE id=?', [uid]);
      final n = r.isEmpty ? null : r.first['display_name'] as String?;
      if (n != null && n.trim().isNotEmpty) return n.trim();
    }
    return 'XS#$uid';
  }

  /// Tổng điểm học (bảng progress của máy chủ chính, nếu có).
  ({int total, int streak, int today}) _progress(int uid) {
    if (!_tableExists('progress')) return (total: 0, streak: 0, today: 0);
    final r = db.select(
        'SELECT total_words, streak, today_words, last_study_day FROM progress WHERE user_id=?',
        [uid]);
    if (r.isEmpty) return (total: 0, streak: 0, today: 0);
    final x = r.first;
    return (
      total: x['total_words'] as int? ?? 0,
      streak: x['streak'] as int? ?? 0,
      today: (x['last_study_day'] == today) ? (x['today_words'] as int? ?? 0) : 0,
    );
  }

  String titleOf(int uid) {
    final t = _progress(uid).total;
    var id = kSpTitles.first.$2;
    for (final x in kSpTitles) {
      if (t >= x.$1) id = x.$2;
    }
    return id;
  }

  Set<String> earnedBadges(int uid) {
    final p = _progress(uid);
    final out = <String>{};
    for (final n in const [7, 30, 100, 365]) {
      if (p.streak >= n) out.add('streak_$n');
    }
    final thanks = db.select(
        "SELECT COUNT(*) c FROM sp_reactions WHERE author_id=? AND reaction='arigatou'",
        [uid]).first['c'] as int;
    if (thanks >= 20) out.add('helper');
    final top = db.select(
        'SELECT user_id FROM sp_points WHERE week=? GROUP BY user_id '
        'ORDER BY SUM(points) DESC LIMIT 3',
        [_prevWeek]).map((r) => r['user_id']).toList();
    if (top.contains(uid)) out.add('top_week');
    return out;
  }

  String get _prevWeek {
    final n = int.parse(week.substring(1));
    return 'W${n - 7}';
  }

  // ------------------------------------------------------------
  //  Xu
  // ------------------------------------------------------------
  int coins(int uid) {
    _monthlyPremiumCoins(uid);
    return db.select('SELECT COALESCE(SUM(delta),0) s FROM sp_coin_ledger WHERE user_id=?',
        [uid]).first['s'] as int;
  }

  void _monthlyPremiumCoins(int uid) {
    if (!isPremium(uid)) return;
    try {
      db.execute(
          'INSERT INTO sp_coin_ledger (user_id, delta, reason, ref, created_at) VALUES (?,?,?,?,?)',
          [uid, num_('sp_premium_monthly_coins', 100), 'premium_monthly', '$uid:$month', nowMs]);
    } on SqliteException {
      // đã cộng tháng này (ref trùng) — bình thường.
    }
  }

  /// Ghi sổ xu. [ref] khác null thì CHỐNG TRÙNG theo (reason, ref).
  bool addCoins(int uid, int delta, String reason, {String? ref}) {
    try {
      db.execute(
          'INSERT INTO sp_coin_ledger (user_id, delta, reason, ref, created_at) VALUES (?,?,?,?,?)',
          [uid, delta, reason, ref, nowMs]);
      return true;
    } on SqliteException {
      return false;
    }
  }

  void grantItem(int uid, String itemId, String source, {int expiresAt = 0}) {
    db.execute(
        'INSERT INTO sp_user_items (user_id, item_id, source, expires_at, created_at) '
        'VALUES (?,?,?,?,?) ON CONFLICT(user_id, item_id, source) DO UPDATE SET '
        'expires_at = CASE WHEN sp_user_items.expires_at = 0 OR excluded.expires_at = 0 THEN 0 '
        'ELSE MAX(sp_user_items.expires_at, excluded.expires_at) END',
        [uid, itemId, source, expiresAt, nowMs]);
  }

  Map<String, dynamic> buy(int uid, String itemId) {
    if (!on('sp_shop_enabled')) throw const SpError(503, 'off');
    final i = kSpCatalogById[itemId];
    final ov = _overrides()[itemId];
    if (i == null || i.tier != 'shop' || ov?.$1 == false) {
      throw const SpError(404, 'no_item');
    }
    if (_ownsActive(uid, itemId)) throw const SpError(409, 'owned');
    final price = priceOf(i);
    db.execute('BEGIN IMMEDIATE');
    try {
      final bal = coins(uid);
      if (bal < price) throw const SpError(402, 'not_enough_coins');
      addCoins(uid, -price, 'spend', ref: '$uid:$itemId');
      grantItem(uid, itemId, 'purchase');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return {'coins': coins(uid), 'itemId': itemId};
  }

  Future<Map<String, dynamic>> claimStorePurchase(
      int uid, String platform, String productId, String evidence) async {
    final isCoin = kSpCoinProducts.containsKey(productId);
    final season = kSpSeasonPacks[productId];
    if (!isCoin && season == null) throw const SpError(422, 'bad_product');
    final v = verifyPurchase;
    if (v == null) throw const SpError(503, 'store_unconfigured');
    final r = await v(uid, platform, productId, evidence);
    if (r == null || !r.paid || r.productId != productId) {
      throw const SpError(402, 'not_paid');
    }
    if (isCoin) {
      final fresh = addCoins(uid, kSpCoinProducts[productId]!, 'purchase',
          ref: '$platform:${r.ref}');
      return {'coins': coins(uid), 'credited': fresh};
    }
    final fresh = addCoins(uid, season!.$2, 'season', ref: '$platform:${r.ref}');
    for (final it in season.$1) {
      grantItem(uid, it, 'season');
    }
    return {'coins': coins(uid), 'credited': fresh, 'items': season.$1};
  }

  /// Cửa hàng báo hoàn tiền → trừ lại số xu đã cộng (có thể âm).
  void refund(String platform, String ref) {
    final r = db.select(
        "SELECT user_id, delta FROM sp_coin_ledger WHERE reason IN ('purchase','season') AND ref=?",
        ['$platform:$ref']);
    if (r.isEmpty) return;
    addCoins(r.first['user_id'] as int, -(r.first['delta'] as int), 'refund',
        ref: '$platform:$ref');
  }

  Map<String, dynamic> adReward(int uid, String kind) {
    final bonus = kAdBonus[kind];
    if (bonus == null) throw const SpError(422, 'bad_kind');
    take(uid, 'ad');
    if (kind == 'coins') {
      addCoins(uid, bonus, 'ad_reward');
    } else {
      _addBonus(uid, kind, bonus);
    }
    return {'kind': kind, 'bonus': bonus, 'coins': coins(uid)};
  }

  Map<String, dynamic> trial(int uid, String itemId) {
    final i = kSpCatalogById[itemId];
    if (i == null || i.kind != 'frame' || i.tier != 'premium') {
      throw const SpError(422, 'bad_item');
    }
    if (isPremium(uid)) throw const SpError(409, 'premium');
    final last = db.select(
        "SELECT MAX(created_at) m FROM sp_user_items WHERE user_id=? AND source='trial'",
        [uid]).first['m'] as int?;
    if (last != null && nowMs - last < 30 * 86400000) {
      throw const SpError(429, 'trial_used');
    }
    db.execute("DELETE FROM sp_user_items WHERE user_id=? AND source='trial'", [uid]);
    grantItem(uid, itemId, 'trial', expiresAt: nowMs + 86400000);
    saveProfile(uid, {'frame': itemId});
    return {'itemId': itemId, 'expiresAt': nowMs + 86400000};
  }

  // ------------------------------------------------------------
  //  Biểu cảm
  // ------------------------------------------------------------
  void react(int uid, int messageId, int? authorId, String reaction) {
    final id = 're_$reaction';
    if (!kSpCatalogById.containsKey(id)) throw const SpError(422, 'bad_reaction');
    if (!canUse(uid, id)) throw const SpError(403, 'locked');
    final cur = db.select('SELECT reaction FROM sp_reactions WHERE message_id=? AND user_id=?',
        [messageId, uid]);
    if (cur.isNotEmpty && cur.first['reaction'] == reaction) {
      db.execute('DELETE FROM sp_reactions WHERE message_id=? AND user_id=?', [messageId, uid]);
      return;
    }
    db.execute(
        'INSERT INTO sp_reactions (message_id, user_id, author_id, reaction, created_at) '
        'VALUES (?,?,?,?,?) ON CONFLICT(message_id, user_id) DO UPDATE SET reaction=excluded.reaction',
        [messageId, uid, authorId, reaction, nowMs]);
    // Được cảm ơn = giúp người khác → công đức cho người viết (trần 10/ngày).
    if (reaction == 'arigatou' && authorId != null && authorId != uid) {
      final got = db.select(
          "SELECT COALESCE(SUM(points),0) s FROM sp_merit WHERE user_id=? AND day=? AND source='thanks'",
          [authorId, today]).first['s'] as int;
      if (got < 10) addMerit(authorId, 'thanks', 1, double_: false);
    }
  }

  Map<String, dynamic> reactions(int uid, List<int> ids) {
    if (ids.isEmpty) return {};
    final ph = List.filled(ids.length, '?').join(',');
    final rows = db.select(
        'SELECT message_id, user_id, reaction FROM sp_reactions WHERE message_id IN ($ph)', ids);
    final out = <String, Map<String, dynamic>>{};
    for (final r in rows) {
      final m = out.putIfAbsent('${r['message_id']}',
          () => {'counts': <String, int>{}, 'mine': null});
      final c = m['counts'] as Map<String, int>;
      c[r['reaction'] as String] = (c[r['reaction']] ?? 0) + 1;
      if (r['user_id'] == uid) m['mine'] = r['reaction'];
    }
    return out;
  }

  // ------------------------------------------------------------
  //  Furigana + dịch
  // ------------------------------------------------------------
  Future<Map<String, dynamic>> explain(int uid, String text, String lang) async {
    if (!on('sp_explain_enabled')) throw const SpError(503, 'off');
    final t = text.trim();
    if (t.isEmpty || t.length > 500) throw const SpError(422, 'bad_text');
    final cached = db.select(
        'SELECT 1 FROM sp_explain_cache WHERE text=? AND lang=?', [t, lang]).isNotEmpty;
    if (!cached) _needAi();
    take(uid, 'explain');
    final c = db.select(
        'SELECT furigana, translation FROM sp_explain_cache WHERE text=? AND lang=?', [t, lang]);
    if (c.isNotEmpty && c.first['translation'] != null) {
      return {'text': t, 'furigana': c.first['furigana'], 'translation': c.first['translation'],
        'quota': quotaJson(uid, 'explain')};
    }
    String? furi;
    String? tr;
    final a = ai;
    if (a != null && a.enabled) {
      final f = await a.furigana([t]);
      furi = f.isEmpty ? null : f.first;
      final x = await a.translateTexts([t], lang);
      tr = x.isEmpty ? null : x.first;
      if (tr != null && RegExp(r'^\[[A-Z]{2,3}\]\s').hasMatch(tr)) tr = null;
      if (tr != null) {
        db.execute(
            'INSERT OR REPLACE INTO sp_explain_cache (text, lang, furigana, translation) VALUES (?,?,?,?)',
            [t, lang, furi, tr]);
      }
    }
    return {'text': t, 'furigana': furi, 'translation': tr, 'quota': quotaJson(uid, 'explain')};
  }

  // ------------------------------------------------------------
  //  Từ của ngày + điểm tuần + thử thách nhóm
  // ------------------------------------------------------------
  (String, String) wotd() {
    final r = db.select('SELECT word, reading FROM sp_wotd WHERE day=?', [today]);
    if (r.isNotEmpty) return (r.first['word'] as String, r.first['reading'] as String);
    return kSpWords[_dayIndex % kSpWords.length];
  }

  void addPoints(int uid, String source, int n) => db.execute(
      'INSERT INTO sp_points (week, user_id, source, points) VALUES (?,?,?,?) '
      'ON CONFLICT(week, user_id, source) DO UPDATE SET points = points + excluded.points',
      [week, uid, source, n]);

  Map<String, dynamic> wotdHit(int uid, String text) {
    final w = wotd();
    if (!text.contains(w.$1) && !text.contains(w.$2)) return {'hit': false};
    final done = db.select(
        "SELECT 1 FROM sp_merit WHERE user_id=? AND day=? AND source='wotd'", [uid, today]);
    if (done.isNotEmpty) return {'hit': true, 'points': 0};
    final pts = isPremium(uid) ? 10 : 5;
    addPoints(uid, 'wotd', pts);
    addMerit(uid, 'wotd', 2);
    return {'hit': true, 'points': pts};
  }

  Map<String, dynamic> challenge(int uid) {
    final target = num_('sp_challenge_target', 300);
    final progress = db.select(
        "SELECT COALESCE(SUM(points),0) s FROM sp_points WHERE week=? AND source IN ('wotd','quiz')",
        [week]).first['s'] as int;
    final mine = db.select(
        'SELECT COALESCE(SUM(points),0) s FROM sp_points WHERE week=? AND user_id=?',
        [week, uid]).first['s'] as int;
    final claimed = db.select(
        "SELECT 1 FROM sp_coin_ledger WHERE user_id=? AND reason='challenge' AND ref=?",
        [uid, '$uid:$week']).isNotEmpty;
    return {
      'week': week,
      'progress': progress,
      'target': target,
      'done': progress >= target,
      'mine': mine,
      'claimed': claimed,
      'reward': {'item': 'fr_challenge', 'days': isPremium(uid) ? 14 : 7,
        'coins': isPremium(uid) ? 40 : 20},
    };
  }

  Map<String, dynamic> claimChallenge(int uid) {
    final c = challenge(uid);
    if (c['done'] != true || (c['mine'] as int) <= 0) throw const SpError(409, 'not_done');
    final rw = c['reward'] as Map;
    if (!addCoins(uid, rw['coins'] as int, 'challenge', ref: '$uid:$week')) {
      throw const SpError(409, 'claimed');
    }
    grantItem(uid, 'fr_challenge', 'reward', expiresAt: nowMs + (rw['days'] as int) * 86400000);
    return {'coins': coins(uid)};
  }

  List<Map<String, dynamic>> board(String kind, String period) {
    if (kind == 'merit') {
      final col = period == 'month' ? 'month' : 'day';
      final key = period == 'month' ? month : null;
      final rows = key != null
          ? db.select(
              'SELECT user_id, SUM(points) p FROM sp_merit WHERE $col=? GROUP BY user_id ORDER BY p DESC LIMIT 20',
              [key])
          : db.select(
              'SELECT user_id, SUM(points) p FROM sp_merit WHERE created_at > ? GROUP BY user_id ORDER BY p DESC LIMIT 20',
              [nowMs - 7 * 86400000]);
      return [
        for (final r in rows)
          {'userId': r['user_id'], 'name': displayName(r['user_id'] as int), 'points': r['p'],
            'vip': isPremium(r['user_id'] as int)}
      ];
    }
    final rows = db.select(
        'SELECT user_id, SUM(points) p FROM sp_points WHERE week=? GROUP BY user_id ORDER BY p DESC LIMIT 20',
        [week]);
    return [
      for (final r in rows)
        {'userId': r['user_id'], 'name': displayName(r['user_id'] as int), 'points': r['p'],
          'vip': isPremium(r['user_id'] as int)}
    ];
  }

  // ------------------------------------------------------------
  //  Phòng: meta (cấp độ / ôn thi / Premium) + minigame kanji
  // ------------------------------------------------------------
  Map<String, dynamic>? roomMeta(int roomId) {
    final r = db.select('SELECT * FROM sp_room_meta WHERE room_id=?', [roomId]);
    if (r.isEmpty) return null;
    final x = r.first;
    return {
      'roomId': roomId,
      'kind': x['kind'],
      'level': x['level'],
      'examKind': x['exam_kind'],
      'examDate': x['exam_date'],
      'premiumOnly': x['premium_only'] == 1,
      'background': x['background'],
    };
  }

  /// MÁY CHỦ KAIWA (Mac) GỌI HÀM NÀY trong /kaiwa/rooms/:id/join.
  bool canJoinRoom(int uid, int roomId) {
    final m = roomMeta(roomId);
    if (m == null || m['premiumOnly'] != true) return true;
    return isPremium(uid);
  }

  Map<String, dynamic> _quizJson(Row r, int uid, {bool reveal = false}) => {
        'id': r['id'],
        'kanji': kSpKanjiQuiz[r['q'] as int].$1,
        'choices': jsonDecode(r['choices'] as String),
        'endsAt': r['ends_at'],
        'winner': r['winner_id'] == null
            ? null
            : {'userId': r['winner_id'], 'name': displayName(r['winner_id'] as int)},
        if (reveal || r['winner_id'] != null || (r['ends_at'] as int) < nowMs)
          'answer': r['answer'],
      };

  Map<String, dynamic>? quiz(int uid, int roomId) {
    if (!on('sp_quiz_enabled')) throw const SpError(503, 'off');
    final last = db.select(
        'SELECT * FROM sp_quiz WHERE room_id=? ORDER BY id DESC LIMIT 1', [roomId]);
    final now = nowMs;
    if (last.isNotEmpty) {
      final r = last.first;
      final over = r['winner_id'] != null || (r['ends_at'] as int) < now;
      final cooldown = num_('sp_quiz_cooldown_sec', 120) * 1000;
      if (!over || now - (r['ends_at'] as int) < cooldown) return _quizJson(r, uid);
    }
    final q = _rnd.nextInt(kSpKanjiQuiz.length);
    final item = kSpKanjiQuiz[q];
    final choices = [item.$2, ...item.$3]..shuffle(_rnd);
    db.execute(
        'INSERT INTO sp_quiz (room_id, q, choices, answer, starts_at, ends_at) VALUES (?,?,?,?,?,?)',
        [roomId, q, jsonEncode(choices), item.$2, now, now + 20000]);
    final r = db.select('SELECT * FROM sp_quiz WHERE id=last_insert_rowid()').first;
    return _quizJson(r, uid);
  }

  Map<String, dynamic> quizAnswer(int uid, int roomId, int quizId, String choice) {
    final r = db.select('SELECT * FROM sp_quiz WHERE id=? AND room_id=?', [quizId, roomId]);
    if (r.isEmpty) throw const SpError(404, 'no_quiz');
    final x = r.first;
    if ((x['ends_at'] as int) < nowMs || x['winner_id'] != null) {
      return {'correct': choice == x['answer'], 'won': false, 'late': true};
    }
    if (choice != x['answer']) return {'correct': false, 'won': false};
    db.execute('UPDATE sp_quiz SET winner_id=? WHERE id=? AND winner_id IS NULL', [uid, quizId]);
    final won = db.updatedRows > 0;
    if (won) {
      addPoints(uid, 'quiz', 10);
      addMerit(uid, 'quiz', 1);
    }
    return {'correct': true, 'won': won};
  }

  /// Premium: bỏ 1 đáp án sai.
  Map<String, dynamic> quizHint(int uid, int quizId) {
    if (!isPremium(uid)) throw const SpError(403, 'premium');
    final r = db.select('SELECT * FROM sp_quiz WHERE id=?', [quizId]);
    if (r.isEmpty) throw const SpError(404, 'no_quiz');
    final wrong = (jsonDecode(r.first['choices'] as String) as List)
        .where((c) => c != r.first['answer'])
        .toList();
    return {'remove': wrong[quizId % wrong.length]};
  }

  // ------------------------------------------------------------
  //  Quà, ghép đôi luyện nói
  // ------------------------------------------------------------
  Map<String, dynamic> gift(int uid, int toId, String itemId) {
    if (!on('sp_gift_enabled')) throw const SpError(503, 'off');
    if (!isPremium(uid)) throw const SpError(403, 'premium');
    if (toId == uid) throw const SpError(422, 'self');
    final i = kSpCatalogById[itemId];
    if (i == null || i.tier != 'premium' || i.kind != 'frame') {
      throw const SpError(422, 'bad_item');
    }
    take(uid, 'gift');
    grantItem(toId, itemId, 'gift', expiresAt: nowMs + 3 * 86400000);
    db.execute('INSERT INTO sp_gifts (from_id, to_id, item_id, created_at) VALUES (?,?,?,?)',
        [uid, toId, itemId, nowMs]);
    return {'token': '⟦gift:$itemId:$toId⟧', 'quota': quotaJson(uid, 'gift')};
  }

  bool _accountOldEnough(int uid) {
    if (!_tableExists('users') || !_hasColumn('users', 'created_at')) return true;
    final r = db.select('SELECT created_at FROM users WHERE id=?', [uid]);
    if (r.isEmpty) return false;
    return nowMs - (r.first['created_at'] as int) >= 7 * 86400000;
  }

  Map<String, dynamic> match(int uid, String level, String lang, String? roomCode) {
    if (!on('sp_match_enabled')) throw const SpError(503, 'off');
    if (!_accountOldEnough(uid)) throw const SpError(403, 'too_new');
    // Đang chờ và đã có người ghép vào → báo.
    final mine = db.select('SELECT * FROM sp_match WHERE user_id=?', [uid]);
    if (mine.isNotEmpty && mine.first['matched_with'] != null) {
      db.execute('DELETE FROM sp_match WHERE user_id=?', [uid]);
      return {'status': 'matched', 'roomCode': mine.first['room_code'], 'host': true};
    }
    final fresh = nowMs - 10 * 60000;
    final other = db.select(
        'SELECT * FROM sp_match WHERE user_id<>? AND level=? AND lang=? AND matched_with IS NULL '
        'AND created_at>? ORDER BY created_at LIMIT 1',
        [uid, level, lang, fresh]);
    if (other.isNotEmpty) {
      take(uid, 'match');
      db.execute('UPDATE sp_match SET matched_with=? WHERE user_id=?', [uid, other.first['user_id']]);
      db.execute('DELETE FROM sp_match WHERE user_id=?', [uid]);
      return {'status': 'matched', 'roomCode': other.first['room_code'], 'host': false};
    }
    if (mine.isNotEmpty) return {'status': 'waiting'};
    if (roomCode == null || roomCode.isEmpty) return {'status': 'need_room'};
    take(uid, 'match');
    db.execute(
        'INSERT OR REPLACE INTO sp_match (user_id, level, lang, room_code, created_at) VALUES (?,?,?,?,?)',
        [uid, level, lang, roomCode, nowMs]);
    return {'status': 'waiting'};
  }

  void cancelMatch(int uid) => db.execute('DELETE FROM sp_match WHERE user_id=?', [uid]);

  // ------------------------------------------------------------
  //  AI: sửa câu, gợi ý trả lời, chấm phát âm, sư AI
  // ------------------------------------------------------------
  void _needAi() {
    if (ai == null || !ai!.enabled) throw const SpError(503, 'ai_off');
  }

  Future<String> _ask(String prompt, {int maxTokens = 600}) async {
    final a = ai;
    if (a == null || !a.enabled) throw const SpError(503, 'ai_off');
    final r = await a.complete(prompt, maxTokens: maxTokens);
    if (r == null || r.trim().isEmpty) throw const SpError(502, 'ai_failed');
    return r.trim();
  }

  static Map<String, dynamic> _jsonFrom(String s) {
    final a = s.indexOf('{');
    final b = s.lastIndexOf('}');
    if (a < 0 || b <= a) throw const SpError(502, 'ai_bad_json');
    return Map<String, dynamic>.from(jsonDecode(s.substring(a, b + 1)) as Map);
  }

  static const _langNames = {
    'vi': 'Vietnamese',
    'id': 'Indonesian',
    'my': 'Burmese',
    'ne': 'Nepali',
    'en': 'English',
  };

  Future<Map<String, dynamic>> fix(int uid, String text, String lang) async {
    if (!on('sp_ai_fix_enabled')) throw const SpError(503, 'off');
    final t = text.trim();
    if (t.isEmpty || t.length > 300) throw const SpError(422, 'bad_text');
    _needAi();
    take(uid, 'fix');
    final out = await _ask(
        'You are a kind Japanese teacher. A learner wrote this Japanese chat message:\n'
        '"""$t"""\n'
        'If it is natural and correct, answer {"ok":true}. Otherwise answer '
        '{"ok":false,"fixed":"<corrected Japanese>","explain":"<one short sentence in '
        '${_langNames[lang] ?? 'English'} explaining the fix>"}. Reply with JSON only.');
    return {..._jsonFrom(out), 'quota': quotaJson(uid, 'fix')};
  }

  Future<Map<String, dynamic>> hint(
      int uid, List<String> recent, String level, String lang) async {
    if (!on('sp_ai_hint_enabled')) throw const SpError(503, 'off');
    if (!isPremium(uid)) throw const SpError(403, 'premium');
    _needAi();
    take(uid, 'hint');
    final ctx = recent.take(8).map((s) => '- ${s.replaceAll('\n', ' ')}').join('\n');
    final out = await _ask(
        'Japanese study chat room, learners at JLPT $level. Recent messages:\n$ctx\n'
        'Suggest 3 short natural replies a $level learner could send next. Answer JSON only: '
        '{"replies":[{"jp":"...","meaning":"<${_langNames[lang] ?? 'English'}>"}]}');
    return {..._jsonFrom(out), 'quota': quotaJson(uid, 'hint')};
  }

  /// Khoảng cách chỉnh sửa giữa hai chuỗi (theo ký tự).
  static int levenshtein(String a, String b) {
    final s = a.runes.toList(), t = b.runes.toList();
    var prev = List<int>.generate(t.length + 1, (i) => i);
    for (var i = 1; i <= s.length; i++) {
      final cur = List<int>.filled(t.length + 1, 0)..[0] = i;
      for (var j = 1; j <= t.length; j++) {
        cur[j] = [
          prev[j] + 1,
          cur[j - 1] + 1,
          prev[j - 1] + (s[i - 1] == t[j - 1] ? 0 : 1)
        ].reduce(min);
      }
      prev = cur;
    }
    return prev[t.length];
  }

  static String _norm(String s) =>
      s.replaceAll(RegExp(r'[\s、。，,.!！?？「」『』・ー〜~]'), '');

  /// Điểm 0–100: chữ máy nghe được so với câu mẫu.
  static int pronScore(String expected, String heard) {
    final a = _norm(expected), b = _norm(heard);
    if (a.isEmpty) return 0;
    final d = levenshtein(a, b);
    return (100 * (1 - d / max(a.runes.length, b.runes.length))).round().clamp(0, 100);
  }

  Future<Map<String, dynamic>> pron(int uid, String expected, List<int> audio) async {
    if (!on('sp_pron_enabled')) throw const SpError(503, 'off');
    final a = asr;
    if (a == null || !a.enabled) throw const SpError(503, 'asr_off');
    if (audio.isEmpty || audio.length > 2 * 1024 * 1024) throw const SpError(422, 'bad_audio');
    take(uid, 'pron');
    final dir = await Directory.systemTemp.createTemp('sp_pron');
    try {
      final f = File('${dir.path}/a.m4a');
      await f.writeAsBytes(audio);
      final segs = await a.transcribe(f);
      final heard = segs.map((s) => s['text']).join();
      return {
        'heard': heard,
        'score': pronScore(expected, heard),
        'quota': quotaJson(uid, 'pron'),
      };
    } finally {
      await dir.delete(recursive: true);
    }
  }

  Future<Map<String, dynamic>> monk(int uid, List<Map> turns, String lang) async {
    if (!on('sp_monk_enabled')) throw const SpError(503, 'off');
    _needAi();
    take(uid, 'monk');
    final hist = turns
        .take(10)
        .map((t) => '${t['role'] == 'user' ? 'Learner' : 'Monk'}: ${t['text']}')
        .join('\n');
    final out = await _ask(
        'You are a calm, kind monk at a small Japanese temple in a language-learning app. '
        'Speak simple Japanese (JLPT N4 level), 1–2 short sentences, never give medical, '
        'legal or financial advice, never claim to be human. Conversation:\n$hist\n'
        'Answer JSON only: {"jp":"...","reading":"<hiragana>","meaning":"<${_langNames[lang] ?? 'English'}>"}');
    return {..._jsonFrom(out), 'quota': quotaJson(uid, 'monk')};
  }

  // ------------------------------------------------------------
  //  Khu đền chùa + công đức
  // ------------------------------------------------------------
  /// Công đức CHỈ từ học (bài, chuỗi, cảm ơn, đố, thiền…) — không bán.
  void addMerit(int uid, String source, int points, {bool double_ = true}) {
    if (points <= 0) return;
    final todayTotal = db.select(
        'SELECT COALESCE(SUM(points),0) s FROM sp_merit WHERE user_id=? AND day=?',
        [uid, today]).first['s'] as int;
    final cap = num_('sp_merit_daily_cap', 300);
    var p = double_ && isPremium(uid) ? points * 2 : points;
    p = min(p, max(0, cap - todayTotal));
    if (p <= 0) return;
    db.execute(
        'INSERT INTO sp_merit (user_id, source, points, day, month, created_at) VALUES (?,?,?,?,?,?)',
        [uid, source, p, today, month, nowMs]);
  }

  int merit(int uid) => db.select(
      'SELECT COALESCE(SUM(points),0) s FROM sp_merit WHERE user_id=?', [uid]).first['s'] as int;

  Map<String, dynamic> temple(int uid) {
    if (!on('sp_temple_enabled')) throw const SpError(503, 'off');
    final m = merit(uid);
    var level = 0;
    for (var i = 0; i < kSpTempleLevels.length; i++) {
      if (m >= kSpTempleLevels[i].$1) level = i;
    }
    final groupGoal = num_('sp_group_merit_goal', 100000);
    final group = db.select('SELECT COALESCE(SUM(points),0) s FROM sp_merit WHERE month=?',
        [month]).first['s'] as int;
    final owned = db
        .select(
            "SELECT item_id FROM sp_user_items WHERE user_id=? AND (expires_at=0 OR expires_at>?)",
            [uid, nowMs])
        .map((r) => r['item_id'] as String)
        .where((i) => i.startsWith('tp_'))
        .toList();
    if (isPremium(uid)) owned.addAll(['tp_lantern_gold', 'tp_statue_jizo']);
    final studied = db.select(
        "SELECT 1 FROM sp_merit WHERE user_id=? AND day=? AND source='study'",
        [uid, today]).isNotEmpty;
    return {
      'merit': m,
      'level': level,
      'unlocked': [for (var i = 0; i <= level; i++) kSpTempleLevels[i].$2],
      'next': level + 1 < kSpTempleLevels.length ? kSpTempleLevels[level + 1].$1 : null,
      'goshuin': [for (var i = 0; i <= level; i++) 'gs_${kSpTempleLevels[i].$2}'],
      'group': {'total': group, 'goal': groupGoal, 'unlocked': group >= groupGoal},
      'decor': owned,
      'studyClaimed': studied,
      'premium': isPremium(uid),
      'lanternSeason': on('sp_lantern_enabled'),
      'quota': {
        for (final k in const ['omikuji', 'incense', 'mokugyo', 'bell', 'meditate', 'ema', 'lantern', 'monk'])
          k: quotaJson(uid, k)
      },
    };
  }

  /// Nhận công đức từ việc học hôm nay (đọc bảng progress của máy chủ).
  Map<String, dynamic> claimStudyMerit(int uid) {
    final done = db.select(
        "SELECT 1 FROM sp_merit WHERE user_id=? AND day=? AND source='study'", [uid, today]);
    if (done.isNotEmpty) throw const SpError(409, 'claimed');
    final p = _progress(uid);
    if (p.today <= 0) throw const SpError(409, 'no_study_today');
    final pts = min(p.today, 50) + (p.streak >= 7 ? 10 : 0);
    addMerit(uid, 'study', pts);
    return {'merit': merit(uid)};
  }

  Map<String, dynamic> templeAct(int uid, String action, {int minutes = 0}) {
    if (!on('sp_temple_enabled')) throw const SpError(503, 'off');
    switch (action) {
      case 'incense':
        take(uid, 'incense');
        addMerit(uid, 'incense', 3);
        final w = kSpOmikuji[_rnd.nextInt(kSpOmikuji.length)];
        return {'merit': merit(uid), 'blessing': {'jp': w.$2, 'reading': w.$3, 'vi': w.$4}};
      case 'bell':
        take(uid, 'bell');
        addMerit(uid, 'bell', 1);
        return {'merit': merit(uid)};
      case 'mokugyo':
        take(uid, 'mokugyo');
        final n = quota(uid, 'mokugyo').used;
        if (n % 10 == 0) addMerit(uid, 'mokugyo', 1);
        return {'merit': merit(uid), 'taps': n};
      case 'meditate':
        if (!const [3, 5, 10].contains(minutes)) throw const SpError(422, 'bad_minutes');
        take(uid, 'meditate');
        addMerit(uid, 'meditate', switch (minutes) { 3 => 5, 5 => 8, _ => 15 });
        final w = kSpWords[_rnd.nextInt(kSpWords.length)];
        return {'merit': merit(uid), 'phrase': {'jp': w.$1, 'reading': w.$2}};
      case 'omikuji':
        take(uid, 'omikuji');
        final o = kSpOmikuji[_rnd.nextInt(kSpOmikuji.length)];
        addMerit(uid, 'omikuji', 1);
        return {
          'merit': merit(uid),
          'fortune': {'rank': o.$1, 'jp': o.$2, 'reading': o.$3, 'vi': o.$4},
        };
      default:
        throw const SpError(422, 'bad_action');
    }
  }

  static bool isClean(String s) {
    final l = s.toLowerCase();
    return !kSpBadWords.any(l.contains) &&
        !RegExp(r'(https?://|www\.|@[a-z0-9_]{3,}|\d{8,})').hasMatch(l);
  }

  Future<Map<String, dynamic>> postEma(int uid, String text, String lang,
      {String kind = 'ema'}) async {
    final t = text.trim();
    if (t.isEmpty || t.length > 140) throw const SpError(422, 'bad_text');
    if (!isClean(t)) throw const SpError(422, 'bad_text');
    if (kind == 'lantern' && !on('sp_lantern_enabled')) throw const SpError(503, 'off');
    take(uid, kind == 'lantern' ? 'lantern' : 'ema');
    String? fixed;
    if (on('sp_ai_fix_enabled') && ai != null && ai!.enabled) {
      try {
        final r = _jsonFrom(await _ask(
            'Correct this short Japanese wish written by a learner, keep its meaning. '
            'Answer JSON only: {"fixed":"..."}\n"""$t"""',
            maxTokens: 200));
        fixed = r['fixed'] as String?;
      } catch (_) {}
    }
    db.execute('INSERT INTO sp_ema (user_id, text, fixed, kind, created_at) VALUES (?,?,?,?,?)',
        [uid, t, fixed, kind, nowMs]);
    addMerit(uid, kind, 2);
    return {'id': db.lastInsertRowId, 'fixed': fixed, 'merit': merit(uid)};
  }

  List<Map<String, dynamic>> emaWall({String kind = 'ema'}) => [
        for (final r in db.select(
            'SELECT * FROM sp_ema WHERE hidden=0 AND kind=? ORDER BY id DESC LIMIT 60', [kind]))
          {
            'id': r['id'],
            'userId': r['user_id'],
            'name': displayName(r['user_id'] as int),
            'text': r['fixed'] ?? r['text'],
            'createdAt': r['created_at'],
          }
      ];

  void reportEma(int uid, int id) {
    db.execute('INSERT OR IGNORE INTO sp_ema_reports (ema_id, user_id) VALUES (?,?)', [id, uid]);
    if (db.updatedRows == 0) return;
    db.execute('UPDATE sp_ema SET reports = reports + 1 WHERE id=?', [id]);
    db.execute('UPDATE sp_ema SET hidden = 1 WHERE id=? AND reports >= 3', [id]);
  }

  // ------------------------------------------------------------
  //  HTTP
  // ------------------------------------------------------------
  static Response _ok(Object body) => Response.ok(jsonEncode(body),
      headers: {'content-type': 'application/json; charset=utf-8'});
  static Response _err(int code, String msg) => Response(code,
      body: jsonEncode({'error': msg}),
      headers: {'content-type': 'application/json; charset=utf-8'});

  static Future<Map<String, dynamic>> _json(Request req) async {
    final s = await req.readAsString();
    if (s.length > 3 << 20) throw const SpError(413, 'too_large');
    if (s.isEmpty) return {};
    final d = jsonDecode(s);
    if (d is! Map) throw const SpError(400, 'bad_json');
    return Map<String, dynamic>.from(d);
  }

  /// Router mount ở `/sp/`. [auth] trả user id từ JWT, [isAdmin] kiểm role.
  Router router({
    required int? Function(Request) auth,
    required bool Function(int uid) isAdmin,
  }) {
    final r = Router();

    Handler user(Future<Object> Function(Request, int uid) f) => (Request req) async {
          final uid = auth(req);
          if (uid == null) return _err(401, 'login');
          try {
            return _ok(await f(req, uid));
          } on SpError catch (e) {
            return _err(e.code, e.message);
          } on FormatException {
            return _err(400, 'bad_json');
          }
        };

    Handler admin(Future<Object> Function(Request, int uid) f) => user((req, uid) async {
          if (!isAdmin(uid)) throw const SpError(403, 'admin');
          return f(req, uid);
        });

    String langOf(Request req, [Map? b]) =>
        '${b?['lang'] ?? req.url.queryParameters['lang'] ?? 'vi'}';

    int? intParam(Request req, String name) => int.tryParse(req.params[name] ?? '');

    // ---- Danh mục, hồ sơ, xu ----
    r.get('/catalog', (Request req) => _ok({
          'items': catalog(),
          'reactions': [for (final x in kSpReactions) {'id': x.$1, 'text': x.$2}],
          'coinProducts': kSpCoinProducts,
          'seasonPacks': {
            for (final e in kSpSeasonPacks.entries)
              e.key: {'items': e.value.$1, 'coins': e.value.$2}
          },
          'flags': {for (final k in kFlags.keys) k: on(k)},
        }));
    r.get('/me', user((req, uid) async => {
          'profile': effectiveProfile(uid),
          'stored': _storedProfile(uid),
          'premium': isPremium(uid),
          'coins': coins(uid),
          'owned': db
              .select(
                  'SELECT item_id, source, expires_at FROM sp_user_items WHERE user_id=? '
                  'AND (expires_at=0 OR expires_at>?)',
                  [uid, nowMs])
              .map((x) => {'id': x['item_id'], 'source': x['source'], 'expiresAt': x['expires_at']})
              .toList(),
          'badges': earnedBadges(uid).toList(),
          'quota': {for (final k in kQuota.keys) k: quotaJson(uid, k)},
          'trialAvailable': !isPremium(uid) &&
              db.select(
                  "SELECT 1 FROM sp_user_items WHERE user_id=? AND source='trial' AND created_at>?",
                  [uid, nowMs - 30 * 86400000]).isEmpty,
        }));
    r.post('/me', user((req, uid) async {
      saveProfile(uid, await _json(req));
      return {'profile': effectiveProfile(uid)};
    }));
    r.get('/profiles', user((req, uid) async {
      final ids = (req.url.queryParameters['ids'] ?? '')
          .split(',')
          .map(int.tryParse)
          .whereType<int>()
          .take(50)
          .toSet();
      return {for (final id in ids) '$id': effectiveProfile(id)};
    }));
    r.post('/trial', user((req, uid) async => trial(uid, '${(await _json(req))['itemId']}')));
    r.get('/coins', user((req, uid) async => {'coins': coins(uid)}));
    r.get('/shop', user((req, uid) async => {
          'coins': coins(uid),
          'items': [
            for (final i in catalog())
              if (i['tier'] == 'shop') {...i, 'owned': _ownsActive(uid, i['id'] as String)}
          ],
        }));
    r.post('/shop/buy', user((req, uid) async => buy(uid, '${(await _json(req))['itemId']}')));
    r.post('/coins/purchase', user((req, uid) async {
      final b = await _json(req);
      return claimStorePurchase(uid, '${b['platform']}', '${b['productId']}', '${b['evidence']}');
    }));
    r.post('/ads/reward', user((req, uid) async => adReward(uid, '${(await _json(req))['kind']}')));

    // ---- Phòng chat ----
    r.post('/reactions', user((req, uid) async {
      final b = await _json(req);
      react(uid, (b['messageId'] as num).toInt(), (b['authorId'] as num?)?.toInt(),
          '${b['reaction']}');
      return reactions(uid, [(b['messageId'] as num).toInt()]);
    }));
    r.get('/reactions', user((req, uid) async => reactions(
        uid,
        (req.url.queryParameters['ids'] ?? '')
            .split(',')
            .map(int.tryParse)
            .whereType<int>()
            .take(100)
            .toList())));
    r.post('/explain', user((req, uid) async {
      final b = await _json(req);
      return explain(uid, '${b['text']}', langOf(req, b));
    }));
    r.post('/save', user((req, uid) async {
      take(uid, 'save');
      return {'quota': quotaJson(uid, 'save')};
    }));
    r.get('/wotd', user((req, uid) async {
      final w = wotd();
      return {'word': w.$1, 'reading': w.$2, 'points': isPremium(uid) ? 10 : 5};
    }));
    r.post('/wotd/hit', user((req, uid) async => wotdHit(uid, '${(await _json(req))['text']}')));
    r.get('/challenge', user((req, uid) async => challenge(uid)));
    r.post('/challenge/claim', user((req, uid) async => claimChallenge(uid)));
    r.get('/board', user((req, uid) async => {
          'rows': board(req.url.queryParameters['kind'] ?? 'chat',
              req.url.queryParameters['period'] ?? 'week')
        }));
    r.get('/rooms/meta', user((req, uid) async {
      final ids = (req.url.queryParameters['ids'] ?? '')
          .split(',')
          .map(int.tryParse)
          .whereType<int>()
          .take(100);
      return {for (final id in ids) if (roomMeta(id) case final m?) '$id': m};
    }));
    r.get('/rooms/<id>/can-join',
        user((req, uid) async => {'ok': canJoinRoom(uid, intParam(req, 'id') ?? 0)}));
    r.get('/rooms/<id>/quiz',
        user((req, uid) async => {'quiz': quiz(uid, intParam(req, 'id') ?? 0)}));
    r.post('/rooms/<id>/quiz/answer', user((req, uid) async {
      final b = await _json(req);
      return quizAnswer(uid, intParam(req, 'id') ?? 0, (b['quizId'] as num).toInt(), '${b['choice']}');
    }));
    r.post('/rooms/<id>/quiz/hint', user((req, uid) async {
      final b = await _json(req);
      return quizHint(uid, (b['quizId'] as num).toInt());
    }));
    r.post('/gift', user((req, uid) async {
      final b = await _json(req);
      return gift(uid, (b['toUserId'] as num).toInt(), '${b['itemId']}');
    }));
    r.post('/match', user((req, uid) async {
      final b = await _json(req);
      return match(uid, '${b['level'] ?? 'N5'}', langOf(req, b), b['roomCode'] as String?);
    }));
    r.delete('/match', user((req, uid) async {
      cancelMatch(uid);
      return {'ok': true};
    }));
    r.post('/fix', user((req, uid) async {
      final b = await _json(req);
      return fix(uid, '${b['text']}', langOf(req, b));
    }));
    r.post('/hint', user((req, uid) async {
      final b = await _json(req);
      return hint(uid, ((b['recent'] as List?) ?? const []).map((e) => '$e').toList(),
          '${b['level'] ?? 'N4'}', langOf(req, b));
    }));
    r.post('/pron', user((req, uid) async {
      final b = await _json(req);
      return pron(uid, '${b['expected']}', base64Decode('${b['audio']}'));
    }));

    // ---- Đền chùa ----
    r.get('/temple', user((req, uid) async => temple(uid)));
    r.post('/temple/act', user((req, uid) async {
      final b = await _json(req);
      return templeAct(uid, '${b['action']}', minutes: (b['minutes'] as num?)?.toInt() ?? 0);
    }));
    r.post('/temple/study', user((req, uid) async => claimStudyMerit(uid)));
    r.get('/temple/ema', user((req, uid) async =>
        {'items': emaWall(kind: req.url.queryParameters['kind'] ?? 'ema')}));
    r.post('/temple/ema', user((req, uid) async {
      final b = await _json(req);
      return postEma(uid, '${b['text']}', langOf(req, b), kind: '${b['kind'] ?? 'ema'}');
    }));
    r.post('/temple/ema/<id>/report', user((req, uid) async {
      reportEma(uid, intParam(req, 'id') ?? 0);
      return {'ok': true};
    }));
    r.post('/temple/monk', user((req, uid) async {
      final b = await _json(req);
      return monk(uid, ((b['turns'] as List?) ?? const []).whereType<Map>().toList(), langOf(req, b));
    }));

    // ---- Admin ----
    r.get('/admin/stats', admin((req, uid) async => {
          'coinsSoldToday': db.select(
              "SELECT COALESCE(SUM(delta),0) s FROM sp_coin_ledger WHERE reason IN ('purchase','season') AND created_at>?",
              [nowMs - 86400000]).first['s'],
          'coinsSpentToday': db.select(
              "SELECT COALESCE(-SUM(delta),0) s FROM sp_coin_ledger WHERE reason='spend' AND created_at>?",
              [nowMs - 86400000]).first['s'],
          'meritToday': db.select('SELECT COALESCE(SUM(points),0) s FROM sp_merit WHERE day=?',
              [today]).first['s'],
          'aiUsesToday': db.select(
              "SELECT COALESCE(SUM(used),0) s FROM sp_quota WHERE period=? AND kind IN ('fix','hint','pron','monk','explain')",
              [today]).first['s'],
          'reportedEma': db.select('SELECT COUNT(*) c FROM sp_ema WHERE reports>0 AND hidden=0').first['c'],
          'flags': {for (final k in kFlags.keys) k: on(k)},
        }));
    r.post('/admin/catalog', admin((req, uid) async {
      final b = await _json(req);
      final id = '${b['itemId']}';
      if (!kSpCatalogById.containsKey(id)) throw const SpError(404, 'no_item');
      db.execute(
          'INSERT OR REPLACE INTO sp_catalog_override (item_id, active, price) VALUES (?,?,?)',
          [id, b['active'] == false ? 0 : 1, (b['price'] as num?)?.toInt()]);
      return {'ok': true};
    }));
    r.post('/admin/coins', admin((req, uid) async {
      final b = await _json(req);
      final to = (b['userId'] as num).toInt();
      addCoins(to, (b['delta'] as num).toInt(), 'admin', ref: 'admin:$uid:$nowMs');
      return {'coins': coins(to)};
    }));
    r.post('/admin/wotd', admin((req, uid) async {
      final b = await _json(req);
      db.execute('INSERT OR REPLACE INTO sp_wotd (day, word, reading) VALUES (?,?,?)',
          ['${b['day'] ?? today}', '${b['word']}', '${b['reading']}']);
      return {'ok': true};
    }));
    r.post('/admin/rooms/<id>/meta', admin((req, uid) async {
      final b = await _json(req);
      db.execute(
          'INSERT OR REPLACE INTO sp_room_meta (room_id, kind, level, exam_kind, exam_date, premium_only, background) '
          'VALUES (?,?,?,?,?,?,?)',
          [
            intParam(req, 'id'),
            '${b['kind'] ?? 'public'}',
            b['level'],
            b['examKind'],
            b['examDate'],
            b['premiumOnly'] == true ? 1 : 0,
            b['background'],
          ]);
      return {'ok': true};
    }));
    r.get('/admin/ema', admin((req, uid) async => {
          'items': [
            for (final x in db.select('SELECT * FROM sp_ema WHERE reports>0 ORDER BY reports DESC LIMIT 100'))
              {'id': x['id'], 'userId': x['user_id'], 'text': x['text'], 'reports': x['reports'],
                'hidden': x['hidden'] == 1}
          ]
        }));
    r.post('/admin/ema/<id>/hide', admin((req, uid) async {
      final b = await _json(req);
      db.execute('UPDATE sp_ema SET hidden=? WHERE id=?', [b['hidden'] == false ? 0 : 1, intParam(req, 'id')]);
      return {'ok': true};
    }));
    return r;
  }
}
