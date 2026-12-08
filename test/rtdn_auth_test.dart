// Xác thực webhook RTDN của Google.
//
// Secret nằm trong query string thì nó bị ghi vào access log của Fly, vào mọi
// proxy trên đường, và vào lịch sử của bất cứ công cụ nào từng gọi thử. Nó rò
// rỉ đều đặn mà không ai làm gì sai cả.
//
// Nhưng Pub/Sub đang trỏ vào URL cũ. Tắt phăng đường cũ là làm gãy đường ghi
// nhận thanh toán của Google trước khi Owner kịp đổi cấu hình — nên phải qua
// hai bước: nhận cả hai, rồi khoá lại bằng cờ khi đã chuyển xong.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<int> goi({String? header, String? query}) async {
    final u = Uri.parse('http://x/billing/google/rtdn'
        '${query != null ? '?token=$query' : ''}');
    final r = await api(Request('POST', u,
        headers: {
          'content-type': 'application/json',
          if (header != null) 'x-rtdn-token': header,
        },
        body: jsonEncode({'message': {}})));
    return r.statusCode;
  }

  test('chưa cấu hình secret thì route TẮT HẲN (fail-closed)', () async {
    // Không đặt XSGO_RTDN_TOKEN trong test ⇒ 404, không phải "cho qua".
    expect(await goi(header: 'bất kỳ'), 404);
  });

  test('không có token nào thì từ chối', () async {
    expect(await goi(), isNot(200));
  });

  test('token sai ở header thì từ chối', () async {
    expect(await goi(header: 'sai'), isNot(200));
  });

  test('token sai ở query thì từ chối', () async {
    expect(await goi(query: 'sai'), isNot(200));
  });
}
