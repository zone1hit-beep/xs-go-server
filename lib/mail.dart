/// Kênh gửi thư — sếp chỉ cắm credential, không ai phải viết thêm logic.
///
/// Hiện CHƯA có nhà cung cấp nào được cấu hình, và đó là trạng thái ĐÚNG.
/// Nhưng phần quanh nó phải xong trước: nếu để tới lúc có credential mới
/// dựng, người ta sẽ vừa dựng vừa vội — và cái vội ấy rơi đúng vào đường đặt
/// lại mật khẩu, chỗ không được phép cẩu thả.
///
/// Ba kiểu, cùng một hợp đồng:
///   · `smtp` — máy chủ SMTP thường
///   · `http` — API HTTP của nhà cung cấp (SendGrid, Resend, Postmark…)
///   · `thu`  — chế độ THỬ: thư vào sổ trong bộ nhớ, KHÔNG ra ngoài
///
/// Thiếu khoá thì TẮT và nói THIẾU CÁI GÌ. Không đoán, không lùi về chế độ
/// thử: một hệ thống production âm thầm nuốt thư đặt lại mật khẩu là một hệ
/// thống khoá người dùng ra khỏi tài khoản của họ mà không ai biết.
library;

class KetQuaGui {
  final bool ok;
  final String lyDo;
  const KetQuaGui(this.ok, [this.lyDo = '']);
}

class KenhThu {
  final String kieu;
  final bool sanSang;
  final String lyDo;
  final Map<String, String> _c;

  /// Sổ thư của chế độ THỬ. Rỗng ở mọi kiểu khác.
  final List<Map<String, String>> hopThuThu = [];

  KenhThu._(this.kieu, this.sanSang, this.lyDo, this._c);

  static const _canTheoKieu = <String, List<String>>{
    'smtp': ['XSGO_MAIL_HOST', 'XSGO_MAIL_USER', 'XSGO_MAIL_PASS',
             'XSGO_MAIL_FROM'],
    'http': ['XSGO_MAIL_URL', 'XSGO_MAIL_TOKEN', 'XSGO_MAIL_FROM'],
    'thu': ['XSGO_MAIL_FROM'],
  };

  static KenhThu tuMoiTruong(Map<String, String> m) {
    final kieu = (m['XSGO_MAIL_KIEU'] ?? '').trim();
    if (kieu.isEmpty) {
      return KenhThu._('', false, 'chưa cấu hình kênh gửi thư '
          '(đặt XSGO_MAIL_KIEU = smtp | http | thu)', const {});
    }
    final can = _canTheoKieu[kieu];
    if (can == null) {
      return KenhThu._(kieu, false,
          'kiểu kênh không hỗ trợ: $kieu (chỉ smtp | http | thu)', const {});
    }
    final thieu = can.where((k) => (m[k] ?? '').trim().isEmpty).toList();
    if (thieu.isNotEmpty) {
      return KenhThu._(kieu, false, 'thiếu: ${thieu.join(', ')}', const {});
    }
    return KenhThu._(kieu, true, '', Map.of(m));
  }

  /// Trạng thái để đưa lên màn Admin. KHÔNG bao giờ chứa mật khẩu/token.
  Map<String, dynamic> trangThai() => {
        'kieu': kieu.isEmpty ? null : kieu,
        'sanSang': sanSang,
        'lyDo': lyDo,
        // Chỉ HOST và FROM — hai thứ không phải bí mật và giúp nhìn ra cấu
        // hình sai. Mật khẩu không có đường nào ra khỏi đây.
        'host': _c['XSGO_MAIL_HOST'],
        'from': _c['XSGO_MAIL_FROM'],
      };

  Future<KetQuaGui> gui({
    required String toi,
    required String tieuDe,
    required String than,
  }) async {
    if (!sanSang) {
      // Từ chối THẤY ĐƯỢC. Nuốt lặng lẽ nghĩa là người dùng ngồi chờ mãi một
      // lá thư không bao giờ tới, và không ai trong đội biết chuyện đó.
      return KetQuaGui(false, lyDo);
    }
    if (kieu == 'thu') {
      hopThuThu.add({'toi': toi, 'tieuDe': tieuDe, 'than': than});
      return const KetQuaGui(true);
    }
    // smtp/http: chờ credential thật của sếp. Cố ý KHÔNG viết sẵn một lượt
    // gọi mạng không thể kiểm được — nó sẽ mục đi trước khi có ai dùng.
    return const KetQuaGui(false,
        'kênh đã cấu hình nhưng lớp truyền chưa nối — OWNER_ACTION_REQUIRED');
  }
}
