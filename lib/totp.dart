import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// TOTP theo RFC 6238 — mã sáu số đổi mỗi 30 giây, thứ mà Google
/// Authenticator / 1Password sinh ra.
///
/// Tự cài thay vì thêm phụ thuộc: thuật toán chỉ vài chục dòng, đã đóng băng
/// từ 2011, và được kiểm bằng chính vector chuẩn trong RFC. Thêm một package
/// cho ngần này mã là thêm một thứ phải theo dõi lỗ hổng.

const _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

String base32Encode(List<int> bytes) {
  if (bytes.isEmpty) return '';
  final sb = StringBuffer();
  var bits = 0, value = 0;
  for (final b in bytes) {
    value = (value << 8) | b;
    bits += 8;
    while (bits >= 5) {
      sb.write(_b32[(value >> (bits - 5)) & 31]);
      bits -= 5;
    }
  }
  if (bits > 0) sb.write(_b32[(value << (5 - bits)) & 31]);
  // Đệm cho tròn khối 8 ký tự — vài app xác thực khó tính về chuyện này.
  while (sb.length % 8 != 0) {
    sb.write('=');
  }
  return sb.toString();
}

List<int> base32Decode(String s) {
  final clean = s.toUpperCase().replaceAll(RegExp(r'[=\s]'), '');
  final out = <int>[];
  var bits = 0, value = 0;
  for (final c in clean.split('')) {
    final i = _b32.indexOf(c);
    if (i < 0) continue;
    value = (value << 5) | i;
    bits += 5;
    if (bits >= 8) {
      out.add((value >> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return out;
}

/// Mã TOTP tại một mốc thời gian (giây từ epoch).
String totpAt(List<int> secret, int seconds,
    {int digits = 6, int step = 30}) {
  final counter = seconds ~/ step;
  final msg = Uint8List(8);
  var c = counter;
  for (var i = 7; i >= 0; i--) {
    msg[i] = c & 0xff;
    c >>= 8;
  }
  final mac = Hmac(sha1, secret).convert(msg).bytes;
  // Cắt động theo RFC 4226: bốn bit cuối chọn vị trí đọc.
  final off = mac[mac.length - 1] & 0x0f;
  final bin = ((mac[off] & 0x7f) << 24) |
      ((mac[off + 1] & 0xff) << 16) |
      ((mac[off + 2] & 0xff) << 8) |
      (mac[off + 3] & 0xff);
  final mod = bin % pow(10, digits).toInt();
  return mod.toString().padLeft(digits, '0');
}

/// Kiểm mã người dùng gõ.
///
/// Chấp nhận lệch MỘT bước về mỗi phía: đồng hồ điện thoại hiếm khi khớp
/// tuyệt đối với máy chủ, và bắt khớp chính xác thì Owner sẽ bị chặn ngoài cửa
/// vì lý do chẳng liên quan gì tới bảo mật. Nhưng chỉ một bước — cửa sổ rộng
/// là cửa sổ mở cho người khác.
bool verifyTotp(List<int> secret, String code,
    {int? now, int digits = 6, int step = 30, int window = 1}) {
  final sach = code.replaceAll(RegExp(r'[\s-]'), '');
  if (sach.length != digits || int.tryParse(sach) == null) return false;
  final t = now ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (var w = -window; w <= window; w++) {
    // So sánh hằng thời gian: mã chỉ có sáu số, rò thời gian là dò được.
    if (_constEq(totpAt(secret, t + w * step, digits: digits, step: step),
        sach)) {
      return true;
    }
  }
  return false;
}

bool _constEq(String a, String b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return d == 0;
}

final _rnd = Random.secure();

/// Secret mới, 20 byte (160 bit) — đúng mức RFC 4226 khuyến nghị cho SHA-1.
String newTotpSecret() =>
    base32Encode(List<int>.generate(20, (_) => _rnd.nextInt(256)));

/// URI `otpauth://` để dựng QR cho app xác thực.
String totpUri({required String secret, required String account,
    String issuer = 'XS GO'}) {
  final i = Uri.encodeComponent(issuer);
  final a = Uri.encodeComponent(account);
  return 'otpauth://totp/$i:$a?secret=$secret&issuer=$i&algorithm=SHA1'
      '&digits=6&period=30';
}

/// Mã khôi phục — dùng khi mất điện thoại.
///
/// Không có đường này thì Owner mất máy là mất luôn quyền admin, và cách sửa
/// duy nhất sẽ là sửa thẳng DB production lúc nửa đêm.
List<String> newRecoveryCodes({int count = 10}) => List.generate(count, (_) {
      final b = List<int>.generate(5, (_) => _rnd.nextInt(256));
      final s = base32Encode(b).replaceAll('=', '');
      return '${s.substring(0, 4)}-${s.substring(4)}';
    });

/// Băm mã khôi phục trước khi lưu — chúng là mật khẩu dùng một lần.
String hashRecoveryCode(String code) =>
    sha256.convert(utf8.encode(code.toUpperCase().replaceAll(RegExp(r'[\s-]'), '')))
        .toString();
