import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// Mã hoá những bí mật mà máy chủ PHẢI đọc lại được.
///
/// Mã khôi phục thì băm một chiều là xong — chỉ cần so khớp. TOTP secret thì
/// không: muốn tính mã sáu số phải có lại chính nó. Để trần trong DB nghĩa là
/// bất kỳ ai cầm được bản sao — một file backup, một snapshot volume, một lần
/// `sftp get` như chính mình vẫn làm để kiểm tra — đều tự sinh được mã hợp lệ,
/// và lớp thứ hai của MFA biến mất.
///
/// AES-256-GCM qua pointycastle. Không tự chế: mã hoá tự viết là thứ trông
/// đúng cho tới ngày nó không đúng, và ở giữa thì không ai biết.
class SecretBox {
  SecretBox(String key) : _key = _dan(key);

  final Uint8List _key;
  static final _rnd = Random.secure();

  /// Dàn khoá về đúng 32 byte. Nhận chuỗi bất kỳ vì khoá tới từ biến môi
  /// trường, mà biến môi trường thì người ta đặt độ dài tuỳ ý.
  static Uint8List _dan(String key) =>
      Uint8List.fromList(sha256.convert(utf8.encode(key)).bytes);

  /// Khoá 96-bit nonce theo khuyến nghị của GCM.
  static const _nonceLen = 12;
  static const _tagLen = 16;

  String dong(String plaintext) {
    final nonce = Uint8List.fromList(
        List<int>.generate(_nonceLen, (_) => _rnd.nextInt(256)));
    final gcm = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(_key), _tagLen * 8, nonce,
          Uint8List(0)));
    final out = gcm.process(Uint8List.fromList(utf8.encode(plaintext)));
    return base64.encode([...nonce, ...out]);
  }

  /// Trả `null` khi bản mã hỏng, bị sửa, hoặc sai khoá.
  ///
  /// Cố ý KHÔNG ném: chỗ gọi là đường đăng nhập, và một ngoại lệ ở đó thành
  /// lỗi 500 khó hiểu thay vì một câu "mã không đúng".
  String? mo(String blob) {
    try {
      final all = base64.decode(blob);
      if (all.length < _nonceLen + _tagLen) return null;
      final nonce = Uint8List.fromList(all.sublist(0, _nonceLen));
      final body = Uint8List.fromList(all.sublist(_nonceLen));
      final gcm = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(_key), _tagLen * 8, nonce,
            Uint8List(0)));
      return utf8.decode(gcm.process(body));
    } catch (_) {
      return null;
    }
  }
}
