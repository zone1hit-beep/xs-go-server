// Gửi lại tiến độ KHÔNG được cộng điểm hai lần.
//
// `POST /progress` cộng dồn `wordsLearned` chứ không đặt giá trị. Nghĩa là ca
// kinh điển "server đã ghi xong nhưng client hết giờ chờ" sẽ thành: client gửi
// lại, và người học được cộng đôi. Với một hàng đợi bền — thứ sắp có để tiến
// độ không bị mất khi phiên bị thu hồi — việc gửi lại sẽ là chuyện THƯỜNG
// XUYÊN, nên phải chặn từ bây giờ.
//
// Cách chặn: client gắn `opId` ổn định cho mỗi lần ghi nhận. Server thấy opId
// đã xử lý thì bỏ qua phần cộng, nhưng VẪN trả về tiến độ hiện tại — client
// cần con số đúng để hiển thị, và cần biết là "đã nhận rồi" để xoá khỏi hàng đợi.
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
  late int uidA, uidB;
  late String tokA, tokB;

  Future<Map<String, dynamic>> post(String tok, Map<String, dynamic> body) async {
    final r = await api(Request('POST', Uri.parse('http://x/progress'),
        headers: {'content-type': 'application/json', 'authorization': 'Bearer $tok'},
        body: jsonEncode(body)));
    return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
  }

  setUp(() {
    db = Db.open(':memory:');
    uidA = db.createUser('a@x.vn', hashPassword('MatKhau!123'), 'vi', 'N5');
    uidB = db.createUser('b@x.vn', hashPassword('MatKhau!456'), 'vi', 'N5');
    tokA = signJwt({'sub': uidA, 'email': 'a@x.vn', 'ver': 0});
    tokB = signJwt({'sub': uidB, 'email': 'b@x.vn', 'ver': 0});
    api = buildRouter(db, Ai(), Asr()).call;
  });

  tearDown(() => db.dispose());

  group('không có opId — giữ nguyên hành vi cũ', () {
    test('vẫn cộng dồn như trước (tương thích ngược)', () async {
      await post(tokA, {'wordsLearned': 5});
      final r = await post(tokA, {'wordsLearned': 3});
      expect(r['totalWords'], 8);
    });
  });

  group('có opId — gửi lại KHÔNG cộng thêm', () {
    test('gửi HAI LẦN cùng opId chỉ cộng MỘT lần', () async {
      final r1 = await post(tokA, {'wordsLearned': 7, 'opId': 'op-1'});
      final r2 = await post(tokA, {'wordsLearned': 7, 'opId': 'op-1'});
      expect(r1['totalWords'], 7);
      expect(r2['totalWords'], 7, reason: 'gửi lại không được cộng đôi');
    });

    test('gửi lại vẫn TRẢ VỀ tiến độ hiện tại, không phải lỗi', () async {
      await post(tokA, {'wordsLearned': 7, 'opId': 'op-1'});
      final r = await post(tokA, {'wordsLearned': 7, 'opId': 'op-1'});
      expect(r['totalWords'], isNotNull);
      expect(r['error'], isNull, reason: 'client cần xoá khỏi hàng đợi, không cần lỗi');
    });

    test('gửi lại NĂM lần vẫn chỉ cộng một', () async {
      for (var i = 0; i < 5; i++) {
        await post(tokA, {'wordsLearned': 4, 'opId': 'op-x'});
      }
      final r = await post(tokA, {'wordsLearned': 0});
      expect(r['totalWords'], 4);
    });

    test('opId KHÁC nhau thì cộng riêng từng cái', () async {
      await post(tokA, {'wordsLearned': 2, 'opId': 'op-1'});
      await post(tokA, {'wordsLearned': 3, 'opId': 'op-2'});
      final r = await post(tokA, {'wordsLearned': 0});
      expect(r['totalWords'], 5);
    });

    test('đến SAI THỨ TỰ vẫn ra đúng tổng', () async {
      await post(tokA, {'wordsLearned': 3, 'opId': 'op-2'});
      await post(tokA, {'wordsLearned': 2, 'opId': 'op-1'});
      await post(tokA, {'wordsLearned': 3, 'opId': 'op-2'});
      final r = await post(tokA, {'wordsLearned': 0});
      expect(r['totalWords'], 5);
    });
  });

  group('opId thuộc về TỪNG NGƯỜI DÙNG', () {
    test('cùng opId ở hai tài khoản là hai việc khác nhau', () async {
      // Nếu opId là chung toàn hệ thống thì việc của B sẽ bị bỏ qua oan chỉ vì
      // A tình cờ dùng cùng chuỗi.
      await post(tokA, {'wordsLearned': 5, 'opId': 'trùng'});
      await post(tokB, {'wordsLearned': 9, 'opId': 'trùng'});
      final a = await post(tokA, {'wordsLearned': 0});
      final b = await post(tokB, {'wordsLearned': 0});
      expect(a['totalWords'], 5);
      expect(b['totalWords'], 9);
    });
  });

  group('opId bẩn không làm hỏng gì', () {
    test('opId rỗng thì coi như không có', () async {
      await post(tokA, {'wordsLearned': 3, 'opId': ''});
      final r = await post(tokA, {'wordsLearned': 3, 'opId': ''});
      expect(r['totalWords'], 6);
    });

    test('opId dài khủng bị từ chối, không ghi vào DB', () async {
      final r = await post(tokA, {'wordsLearned': 3, 'opId': 'x' * 500});
      expect(r['error'], isNotNull);
    });
  });
}
