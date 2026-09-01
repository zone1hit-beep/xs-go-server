// Chạy trong TIẾN TRÌNH RIÊNG để đo cổng furigana chặt.
//
// `FURIGANA_STRICT_GATE` đọc qua `Platform.environment`, và biến môi trường
// không đổi được từ trong tiến trình đang chạy — nên muốn kiểm bản chặt thì
// phải dựng hẳn một tiến trình có cờ. Kiểm bằng cách soi chuỗi mã nguồn thì chỉ
// chứng minh mã có chữ đó, không chứng minh cổng chặn thật.
//
// In ra một dòng JSON cho `furigana_strict_gate_test.dart` đọc.
import 'dart:convert';

import 'package:xs_go_server/db.dart';

int _v(Db db, String yt, {required int tong, required int coRuby}) {
  final v = db.createVideo(
      title: 'v', channel: 'c', level: 'N5', youtubeId: yt, official: true);
  db.replaceVideoSentences(v, [
    for (var i = 0; i < tong; i++)
      {
        'ord': i,
        'startMs': i * 1000,
        'endMs': i * 1000 + 900,
        'textJp': '日本語$i。',
        'tokens': [
          if (i < coRuby)
            {'surface': '日本語', 'reading': 'にほんご', 'tappable': true}
          else
            {'surface': '日本語', 'tappable': true},
          {'surface': '$i。', 'tappable': false}
        ],
        'words': const <Map<String, dynamic>>[],
        'translations': const <String, String>{},
      }
  ]);
  for (final s in db.sentences(v)) {
    for (final l in Db.kTiengDangBat) {
      db.cacheTranslation(s['id'] as int, l, '$l-dịch');
      db.ghiDauQa(s['id'] as int, l, 'v1');
    }
  }
  db.updateVideoStatus(v, status: 'completed', errorReason: '');
  db.dongBoNhanFurigana(v);
  return v;
}

void main() {
  final db = Db.open(':memory:');
  final du = _v(db, 'ytdu', tong: 10, coRuby: 10);
  final thieu = _v(db, 'ytthieu', tong: 10, coRuby: 1);
  final khong = _v(db, 'ytkhong', tong: 10, coRuby: 0);
  print(jsonEncode({
    'du': db.congXuatBan(du).thieu,
    'thieu': db.congXuatBan(thieu).thieu,
    'khong': db.congXuatBan(khong).thieu,
  }));
  db.dispose();
}
