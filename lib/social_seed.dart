/// Dữ liệu gốc cho gói Phòng chat Premium + Khu đền chùa (bản 1.0.7+).
///
/// Danh mục đồ trang trí sống Ở ĐÂY (máy chủ là sổ cái tier/giá). App có bản
/// sao id + hình; admin chỉ bật/tắt hoặc đổi giá qua bảng `sp_catalog_override`.
library;

/// Một món trong danh mục.
class SpItem {
  final String id;

  /// avatar | frame | name_effect | name_color | bubble | entrance |
  /// background | sticker | reaction | temple
  final String kind;

  /// free | premium | shop | season
  final String tier;

  /// Giá xu (chỉ tier shop).
  final int price;
  final String pack;
  const SpItem(this.id, this.kind, this.tier, {this.price = 0, this.pack = ''});

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'tier': tier,
        if (price > 0) 'price': price,
        if (pack.isNotEmpty) 'pack': pack,
      };
}

List<SpItem> _many(String kind, String tier, String prefix, int n,
        {String pack = ''}) =>
    [for (var i = 1; i <= n; i++) SpItem('${prefix}_$i', kind, tier, pack: pack)];

/// Toàn bộ danh mục. Thứ tự = thứ tự hiện trong Tủ đồ.
final List<SpItem> kSpCatalog = [
  // ---- Avatar: 12 free + 36 premium (6 bộ × 6) ----
  for (final a in const [
    'cat', 'dog', 'fox', 'owl', 'onigiri', 'daruma', 'fuji', 'sakura', 'koi',
    'crane', 'tanuki', 'bamboo'
  ])
    SpItem('av_$a', 'avatar', 'free'),
  for (final p in const ['neko', 'hana', 'samurai', 'shigoto', 'yokai', 'tabemono'])
    ..._many('avatar', 'premium', 'av_$p', 6, pack: p),
  // ---- Khung: 2 free, 12 premium, 4 theo mùa ----
  const SpItem('fr_basic', 'frame', 'free'),
  const SpItem('fr_wood', 'frame', 'free'),
  for (final f in const [
    'gold', 'sakura', 'wave', 'torii', 'lantern', 'dragon', 'crane', 'bamboo',
    'fuji', 'neon', 'kumo', 'ume'
  ])
    SpItem('fr_$f', 'frame', 'premium'),
  for (final f in const ['tet', 'obon', 'xmas', 'hanami'])
    SpItem('fr_$f', 'frame', 'season', pack: f),
  // ---- Hiệu ứng tên ----
  const SpItem('ne_plain', 'name_effect', 'free'),
  for (final e in const [
    'gold', 'shine', 'rainbow', 'neon', 'sakura', 'wave', 'fire', 'ice'
  ])
    SpItem('ne_$e', 'name_effect', 'premium'),
  // ---- Màu tên: 3 free + 9 premium ----
  for (var i = 1; i <= 12; i++)
    SpItem('nc_$i', 'name_color', i <= 3 ? 'free' : 'premium'),
  // ---- Bong bóng: 2 free + 8 premium ----
  for (var i = 1; i <= 10; i++)
    SpItem('bb_$i', 'bubble', i <= 2 ? 'free' : 'premium'),
  // ---- Hiệu ứng vào phòng (premium) ----
  for (final e in const ['sakura', 'hanabi', 'lantern', 'snow', 'wave'])
    SpItem('en_$e', 'entrance', 'premium'),
  // ---- Nền phòng ----
  const SpItem('bg_default', 'background', 'free'),
  for (final b in const ['fuji', 'kyoto', 'tokyo_night', 'onsen', 'classroom', 'station'])
    SpItem('bg_$b', 'background', 'premium'),
  for (final b in const ['tet', 'obon', 'xmas', 'hanami'])
    SpItem('bg_$b', 'background', 'season', pack: b),
  // ---- Sticker: 4 bộ × 12, 4 đầu mỗi bộ free ----
  for (final p in const ['aisatsu', 'ouen', 'keigo', 'kimochi'])
    for (var i = 1; i <= 12; i++)
      SpItem('st_${p}_$i', 'sticker', i <= 4 ? 'free' : 'premium', pack: p),
  // ---- Biểu cảm chữ Nhật: 4 free + 8 premium ----
  for (var i = 0; i < kSpReactions.length; i++)
    SpItem('re_${kSpReactions[i].$1}', 'reaction', i < 4 ? 'free' : 'premium'),
  // ---- Cửa hàng xu (ai cũng mua được, giữ mãi) ----
  const SpItem('av_maneki', 'avatar', 'shop', price: 200),
  const SpItem('av_golden_daruma', 'avatar', 'shop', price: 200),
  const SpItem('fr_kimono', 'frame', 'shop', price: 300),
  const SpItem('fr_koinobori', 'frame', 'shop', price: 250),
  for (var i = 1; i <= 8; i++)
    SpItem('st_matsuri_$i', 'sticker', 'shop', price: 60, pack: 'matsuri'),
  const SpItem('tp_incense_sandal', 'temple', 'shop', price: 50),
  const SpItem('tp_incense_lotus', 'temple', 'shop', price: 80),
  const SpItem('tp_lantern_red', 'temple', 'shop', price: 120),
  const SpItem('tp_lantern_stone', 'temple', 'shop', price: 300),
  const SpItem('tp_omamori_study', 'temple', 'shop', price: 150),
  const SpItem('tp_omamori_luck', 'temple', 'shop', price: 150),
  const SpItem('tp_bonsai', 'temple', 'shop', price: 400),
  const SpItem('tp_statue_fox', 'temple', 'shop', price: 600),
  // Đồ trang trí đền dành riêng Premium.
  const SpItem('tp_lantern_gold', 'temple', 'premium'),
  const SpItem('tp_furin', 'temple', 'premium'), // chuông gió; tượng Phật không bán
  // Phần thưởng thử thách nhóm (chỉ nhận qua thử thách).
  const SpItem('fr_challenge', 'frame', 'reward'),
];

final Map<String, SpItem> kSpCatalogById = {for (final i in kSpCatalog) i.id: i};

/// Biểu cảm chữ Nhật: (id, chữ). 4 đầu free.
const List<(String, String)> kSpReactions = [
  ('sugoi', 'すごい'),
  ('arigatou', 'ありがとう'),
  ('naruhodo', 'なるほど'),
  ('ganbatte', 'がんばって'),
  ('kawaii', 'かわいい'),
  ('omedetou', 'おめでとう'),
  ('wakaru', 'わかる'),
  ('erai', 'えらい'),
  ('otsukare', 'お疲れ様'),
  ('jouzu', 'じょうず'),
  ('maji', 'まじ？'),
  ('yoroshiku', 'よろしく'),
];

/// Gói xu (Product ID → số xu). Giá đặt trên App Store Connect / Play Console.
const Map<String, int> kSpCoinProducts = {
  'xsgo_coins_100': 100,
  'xsgo_coins_550': 550,
  'xsgo_coins_1200': 1200,
  'xsgo_coins_3300': 3300,
};

/// Gói theo mùa: Product ID → (món tặng, xu kèm).
const Map<String, (List<String>, int)> kSpSeasonPacks = {
  'xsgo_season_tet': (['fr_tet', 'bg_tet'], 100),
  'xsgo_season_hanami': (['fr_hanami', 'bg_hanami'], 100),
  'xsgo_season_obon': (['fr_obon', 'bg_obon'], 100),
  'xsgo_season_xmas': (['fr_xmas', 'bg_xmas'], 100),
};

/// Từ của ngày (xoay vòng theo ngày): (từ, cách đọc).
const List<(String, String)> kSpWords = [
  ('勉強', 'べんきょう'), ('会社', 'かいしゃ'), ('電車', 'でんしゃ'),
  ('約束', 'やくそく'), ('練習', 'れんしゅう'), ('仕事', 'しごと'),
  ('天気', 'てんき'), ('友達', 'ともだち'), ('季節', 'きせつ'),
  ('準備', 'じゅんび'), ('経験', 'けいけん'), ('連絡', 'れんらく'),
  ('相談', 'そうだん'), ('予定', 'よてい'), ('説明', 'せつめい'),
  ('安全', 'あんぜん'), ('健康', 'けんこう'), ('料理', 'りょうり'),
  ('旅行', 'りょこう'), ('試験', 'しけん'), ('趣味', 'しゅみ'),
  ('病院', 'びょういん'), ('掃除', 'そうじ'), ('出発', 'しゅっぱつ'),
  ('到着', 'とうちゃく'), ('残業', 'ざんぎょう'), ('休憩', 'きゅうけい'),
  ('丁寧', 'ていねい'), ('努力', 'どりょく'), ('目標', 'もくひょう'),
];

/// Đố kanji: (kanji, cách đọc đúng, 3 cách đọc sai).
const List<(String, String, List<String>)> kSpKanjiQuiz = [
  ('山', 'やま', ['かわ', 'うみ', 'もり']),
  ('川', 'かわ', ['やま', 'いけ', 'たに']),
  ('水', 'みず', ['ひ', 'き', 'つち']),
  ('火', 'ひ', ['みず', 'かぜ', 'そら']),
  ('木', 'き', ['め', 'て', 'ひ']),
  ('金', 'かね', ['いし', 'ほし', 'つき']),
  ('雨', 'あめ', ['ゆき', 'くも', 'かぜ']),
  ('空', 'そら', ['うみ', 'ほし', 'やま']),
  ('花', 'はな', ['くさ', 'き', 'たね']),
  ('魚', 'さかな', ['とり', 'いぬ', 'うし']),
  ('駅', 'えき', ['みち', 'まち', 'むら']),
  ('店', 'みせ', ['いえ', 'へや', 'にわ']),
  ('朝', 'あさ', ['よる', 'ひる', 'ゆう']),
  ('夜', 'よる', ['あさ', 'ひる', 'よい']),
  ('道', 'みち', ['えき', 'はし', 'かど']),
  ('海', 'うみ', ['かわ', 'いけ', 'そら']),
  ('春', 'はる', ['なつ', 'あき', 'ふゆ']),
  ('秋', 'あき', ['はる', 'なつ', 'ふゆ']),
  ('学生', 'がくせい', ['せんせい', 'がっこう', 'かいしゃ']),
  ('先生', 'せんせい', ['がくせい', 'せんぱい', 'こうはい']),
  ('電話', 'でんわ', ['でんき', 'でんしゃ', 'かいわ']),
  ('時間', 'じかん', ['じしん', 'しかん', 'ちかん']),
  ('仕事', 'しごと', ['しあい', 'しけん', 'しょくじ']),
  ('会議', 'かいぎ', ['かいしゃ', 'かいわ', 'かいけい']),
  ('病院', 'びょういん', ['びよういん', 'ぎんこう', 'ゆうびん']),
  ('銀行', 'ぎんこう', ['りょこう', 'ひこう', 'きんこう']),
  ('新聞', 'しんぶん', ['しんせん', 'じぶん', 'しんぱい']),
  ('天気', 'てんき', ['でんき', 'げんき', 'てんち']),
  ('大切', 'たいせつ', ['たいへん', 'だいじ', 'たいせい']),
  ('約束', 'やくそく', ['やくしょ', 'きそく', 'やくそう']),
];

/// Quẻ omikuji: (bậc, câu tiếng Nhật, cách đọc, nghĩa tiếng Việt).
/// Bản dịch ngôn ngữ khác lấy qua /translate của app.
const List<(String, String, String, String)> kSpOmikuji = [
  ('大吉', '努力が実を結ぶでしょう。', 'どりょくがみをむすぶでしょう。', 'Nỗ lực sẽ đơm hoa kết trái.'),
  ('大吉', '新しい友達ができます。', 'あたらしいともだちができます。', 'Bạn sẽ có bạn mới.'),
  ('中吉', '毎日少しずつ進みましょう。', 'まいにちすこしずつすすみましょう。', 'Mỗi ngày tiến một chút.'),
  ('中吉', '試験はうまくいきます。', 'しけんはうまくいきます。', 'Kỳ thi sẽ suôn sẻ.'),
  ('中吉', '笑顔が幸運を呼びます。', 'えがおがこううんをよびます。', 'Nụ cười gọi may mắn tới.'),
  ('小吉', '焦らずに待ちましょう。', 'あせらずにまちましょう。', 'Đừng nóng vội, hãy chờ.'),
  ('小吉', '身近な人を大切に。', 'みぢかなひとをたいせつに。', 'Hãy trân trọng người bên cạnh.'),
  ('小吉', '早起きが良いでしょう。', 'はやおきがよいでしょう。', 'Dậy sớm sẽ tốt.'),
  ('吉', '言葉を一つ覚えましょう。', 'ことばをひとつおぼえましょう。', 'Hãy nhớ thêm một từ.'),
  ('吉', '健康に気をつけて。', 'けんこうにきをつけて。', 'Hãy chú ý sức khỏe.'),
  ('吉', '旅に良い日です。', 'たびによいひです。', 'Ngày tốt để đi xa.'),
  ('末吉', '小さな幸せを見つけて。', 'ちいさなしあわせをみつけて。', 'Hãy tìm niềm vui nhỏ.'),
  ('末吉', '休むことも大切です。', 'やすむこともたいせつです。', 'Nghỉ ngơi cũng quan trọng.'),
  ('末吉', '失敗から学べます。', 'しっぱいからまなべます。', 'Có thể học từ thất bại.'),
  ('大吉', '願いがかなうでしょう。', 'ねがいがかなうでしょう。', 'Điều ước sẽ thành.'),
  ('中吉', '仕事で褒められます。', 'しごとでほめられます。', 'Bạn sẽ được khen trong công việc.'),
  ('小吉', '部屋を片付けましょう。', 'へやをかたづけましょう。', 'Hãy dọn dẹp phòng.'),
  ('吉', '感謝を伝えましょう。', 'かんしゃをつたえましょう。', 'Hãy nói lời cảm ơn.'),
  ('末吉', '明日はもっと良い日。', 'あしたはもっとよいひ。', 'Ngày mai sẽ tốt hơn.'),
  ('中吉', '日本語が上手になります。', 'にほんごがじょうずになります。', 'Tiếng Nhật của bạn sẽ giỏi lên.'),
];

/// Danh hiệu theo tổng điểm học: (ngưỡng, id, chữ).
const List<(int, String, String)> kSpTitles = [
  (0, 'shinjin', '新人'),
  (100, 'kohai', '後輩'),
  (500, 'senpai', '先輩'),
  (2000, 'sensei', '先生'),
  (5000, 'tatsujin', '達人'),
];

/// Cấp tu học theo công đức: (ngưỡng, id khu mở thêm).
const List<(int, String)> kSpTempleLevels = [
  (0, 'sando'), // đường vào, cổng, sân chính
  (100, 'bell_tower'),
  (300, 'koi_pond'),
  (700, 'zen_garden'),
  (1500, 'pagoda'),
  (3000, 'bamboo_path'),
  (6000, 'moon_hall'),
];

/// Lời lọc thô (bổ sung cho bộ lọc kaiwa trên máy chủ chính).
const List<String> kSpBadWords = [
  'fuck', 'shit', 'đụ', 'địt', 'lồn', 'cặc', 'buồi', 'đéo', 'vãi lồn',
  'kontol', 'memek', 'anjing', 'bangsat', '死ね', 'ころす', '殺す',
];

/// Mã sản phẩm iOS (App Store Connect) ↔ mã chuẩn dùng chung với Android.
/// iOS: com.xsgo.xsGo.coins.100 / com.xsgo.xsGo.season.tet …
String spToAppleProduct(String id) {
  if (id.startsWith('xsgo_coins_')) {
    return 'com.xsgo.xsGo.coins.${id.substring('xsgo_coins_'.length)}';
  }
  if (id.startsWith('xsgo_season_')) {
    return 'com.xsgo.xsGo.season.${id.substring('xsgo_season_'.length)}';
  }
  return id;
}

String spFromAppleProduct(String apple) {
  const coins = 'com.xsgo.xsGo.coins.';
  const season = 'com.xsgo.xsGo.season.';
  if (apple.startsWith(coins)) return 'xsgo_coins_${apple.substring(coins.length)}';
  if (apple.startsWith(season)) return 'xsgo_season_${apple.substring(season.length)}';
  return apple;
}

/// Câu soạn sẵn cho khu chùa đi lại cùng nhau (không có chat chữ tự do).
/// App giữ phần dịch; máy chủ chỉ kiểm tra mã.
const List<(String, String)> kSpChuaCau = [
  ('ohayo', 'おはようございます'),
  ('konnichiwa', 'こんにちは'),
  ('konbanwa', 'こんばんは'),
  ('hajimemashite', 'はじめまして'),
  ('yoroshiku', 'よろしくお願いします'),
  ('otsukare', 'お疲れさまです'),
  ('arigatou', 'ありがとうございます'),
  ('sumimasen', 'すみません'),
  ('ganbatte', 'がんばってください'),
  ('ganbarimasu', 'がんばります'),
  ('omedetou', 'おめでとうございます'),
  ('kirei', 'きれいですね'),
  ('shizuka', '静かですね'),
  ('issho', '一緒に行きましょう'),
  ('mata_ne', 'またね'),
  ('sayounara', 'さようなら'),
];

final Set<String> kSpChuaCauIds = {for (final c in kSpChuaCau) c.$1};
