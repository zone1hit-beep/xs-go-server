import 'dart:convert';
import 'dart:io';

/// Cầu nối AI qua Claude API (Anthropic). Nếu chưa có ANTHROPIC_API_KEY thì
/// trả về fallback tất định để app vẫn chạy được khi dev (không tốn tiền).
class Ai {
  final String? apiKey;
  final String model;

  /// Model RIÊNG cho DỊCH phụ đề — dịch câu ngắn là việc Haiku làm tốt với giá
  /// rẻ ~5 lần Opus ($1/$5 vs $5/$25 mỗi triệu token). Furigana (cách đọc
  /// kanji, cần chính xác cao) vẫn dùng [model] chính.
  final String translateModel;

  Ai({this.apiKey, this.model = 'claude-opus-4-8', String? translateModel})
      : translateModel = translateModel ?? 'claude-opus-4-8';

  bool get enabled => apiKey != null && apiKey!.isNotEmpty;

  static const _langNames = {
    'vi': 'Vietnamese',
    'my': 'Burmese (Myanmar)',
    'id': 'Indonesian',
    'ne': 'Nepali',
  };

  /// TRA NGHĨA một từ tiếng Nhật trong ngữ cảnh câu. Trả `{reading, meaning}`
  /// hoặc null nếu AI tắt/lỗi. Dùng model RẺ (dịch) — đây là tra từ ngắn.
  Future<Map<String, String>?> lookupWord(String term, String lang,
      {String context = ''}) async {
    if (!enabled || term.trim().isEmpty) return null;
    final target = _langNames[lang] ?? lang;
    final ctx = context.trim().isEmpty
        ? ''
        : '\nCâu chứa từ này: $context';
    final prompt =
        'Japanese word lookup for a language-learning app. Word: "$term".$ctx\n'
        'Reply with EXACTLY two lines, nothing else:\n'
        'READING: <hiragana reading of the word, empty if it is already kana>\n'
        'MEANING: <short $target meaning, max 12 words; if the word is an '
        'inflected form, give the dictionary form in parentheses>';
    final text = await _message(prompt,
        maxTokens: 200, modelOverride: translateModel);
    if (text == null) return null;
    String pick(String key) {
      for (final line in text.split('\n')) {
        final t = line.trim();
        if (t.toUpperCase().startsWith('$key:')) {
          return t.substring(key.length + 1).trim();
        }
      }
      return '';
    }

    final meaning = pick('MEANING');
    if (meaning.isEmpty) return null;
    return {'reading': pick('READING'), 'meaning': meaning};
  }

  /// Dịch danh sách câu tiếng Nhật sang [lang]. Trả về list cùng độ dài.
  Future<List<String>> translate(List<String> jp, String lang) async {
    if (jp.isEmpty) return [];
    if (!enabled) {
      // Fallback: đánh dấu ngôn ngữ để dev thấy đường đi (vi đã có sẵn cache ở DB).
      return jp.map((s) => '[${lang.toUpperCase()}] $s').toList();
    }
    final target = _langNames[lang] ?? lang;
    final numbered = [
      for (var i = 0; i < jp.length; i++) '${i + 1}. ${jp[i]}'
    ].join('\n');
    final prompt =
        'Translate each numbered Japanese sentence into natural $target for a '
        'language-learning app. Keep the same numbering, one translation per line, '
        'no romaji, no extra commentary.\n\n$numbered';
    // max_tokens theo cỡ lô — lô lớn mà để 1024 sẽ bị cắt giữa chừng, các câu
    // cuối rơi về placeholder "[LANG] …".
    final budget = (200 + jp.length * 90).clamp(1024, 8000);
    final text =
        await _message(prompt, maxTokens: budget, modelOverride: translateModel);
    if (text == null) {
      return jp.map((s) => '[${lang.toUpperCase()}] $s').toList();
    }
    // Bóc theo số thứ tự "N. ..."
    final out = List<String>.filled(jp.length, '');
    for (final line in const LineSplitter().convert(text)) {
      final m = RegExp(r'^\s*(\d+)\.\s*(.+)$').firstMatch(line);
      if (m != null) {
        final idx = int.parse(m.group(1)!) - 1;
        if (idx >= 0 && idx < out.length) out[idx] = m.group(2)!.trim();
      }
    }
    for (var i = 0; i < out.length; i++) {
      if (out[i].isEmpty) out[i] = '[${lang.toUpperCase()}] ${jp[i]}';
    }
    return out;
  }

  /// Dịch một loạt chuỗi giao diện/giáo trình (nguồn thường là tiếng Việt, có
  /// thể lẫn tiếng Nhật) sang [lang]. Giữ nguyên chữ Nhật. Trả về cùng độ dài.
  Future<List<String>> translateTexts(List<String> texts, String lang) async {
    if (texts.isEmpty) return [];
    if (!enabled) return List<String>.from(texts); // fallback: giữ nguyên nguồn
    final target = _langNames[lang] ?? lang;
    final numbered = [
      for (var i = 0; i < texts.length; i++) '${i + 1}. ${texts[i]}'
    ].join('\n');
    final prompt =
        'You are localizing a Japanese-learning app. Translate each numbered line '
        'into natural $target. The source is Vietnamese and may contain Japanese '
        'words/phrases — KEEP any Japanese (kanji/kana) exactly as-is, translate '
        'only the surrounding explanation. Preserve meaning and tone for learners. '
        'Keep the same numbering, one line each, no extra commentary.\n\n$numbered';
    final text =
        await _message(prompt, maxTokens: 2048, modelOverride: translateModel);
    if (text == null) return List<String>.from(texts);
    final out = List<String>.from(texts); // mặc định nguồn nếu bóc thiếu
    for (final line in const LineSplitter().convert(text)) {
      final m = RegExp(r'^\s*(\d+)\.\s*(.+)$').firstMatch(line);
      if (m != null) {
        final idx = int.parse(m.group(1)!) - 1;
        if (idx >= 0 && idx < out.length) out[idx] = m.group(2)!.trim();
      }
    }
    return out;
  }

  // GỠ BỎ: `furigana()` — đường furigana bằng model TRẢ TIỀN.
  //
  // Kiểm toán 1/9/2026 (RC-1): hàm này nhét toàn bộ câu của một video vào MỘT
  // prompt rồi giới hạn đầu ra ở 2.048 token. Model đánh số được ~30 câu thì
  // hết chỗ, phần còn lại im lặng giữ nguyên câu trơn, và không có phép đếm
  // nào so đầu vào với đầu ra. 72 video mang nhãn FURIGANA_READY trong khi
  // thiếu 23.197 câu đều ra từ đây.
  //
  // Không khôi phục. Furigana là việc của SudachiPy offline: tất định, chạy
  // lại cho cùng kết quả, ¥0, và có kiểm độ phủ sau khi ghi.
  // Xem `scripts/furigana_offline.py` + `scripts/furigana_worker.py`.

  /// Gọi Anthropic Messages API. Trả về text hoặc null nếu lỗi.
  Future<String?> _message(String prompt,
      {int maxTokens = 1024, String? modelOverride}) async {
    try {
      final client = HttpClient();
      final req = await client
          .postUrl(Uri.parse('https://api.anthropic.com/v1/messages'));
      req.headers.set('content-type', 'application/json');
      req.headers.set('x-api-key', apiKey!);
      req.headers.set('anthropic-version', '2023-06-01');
      req.add(utf8.encode(jsonEncode({
        'model': modelOverride ?? model,
        'max_tokens': maxTokens,
        'messages': [
          {'role': 'user', 'content': prompt}
        ],
      })));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      client.close();
      if (resp.statusCode != 200) {
        stderr.writeln('[AI] ${resp.statusCode}: $body');
        return null;
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      final content = data['content'] as List?;
      if (content == null) return null;
      final buf = StringBuffer();
      for (final block in content) {
        if (block is Map && block['type'] == 'text') {
          buf.write(block['text']);
        }
      }
      return buf.toString().trim();
    } catch (e) {
      stderr.writeln('[AI] error: $e');
      return null;
    }
  }
}
