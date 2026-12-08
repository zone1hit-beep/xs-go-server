import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'security.dart';
import 'secret_box.dart';
import 'totp.dart';
import 'package:sqlite3/sqlite3.dart';

/// Lớp truy cập SQLite. File DB mặc định `xs_go.db` cạnh binary.
/// Kết cục một lượt nhập video riêng, xét theo thời lượng.
enum QuyetDinhNhap { choChay, tuChoi, hoan }

class Db {
  final Database _db;
  Db(this._db);

  factory Db.open(String path) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('PRAGMA foreign_keys = ON;');
    final self = Db(db);
    self._migrate();
    self._seedIfEmpty();
    return self;
  }

  void _migrate() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        email TEXT UNIQUE NOT NULL,
        password TEXT NOT NULL,
        native_lang TEXT NOT NULL DEFAULT 'vi',
        level TEXT NOT NULL DEFAULT 'N5',
        provider TEXT NOT NULL DEFAULT 'email',
        provider_id TEXT,
        created_at INTEGER NOT NULL
      );
    ''');
    // Bổ sung cột cho DB cũ (bỏ qua nếu đã có).
    _safeAddColumn('users', 'provider', "TEXT NOT NULL DEFAULT 'email'");
    _safeAddColumn('users', 'provider_id', 'TEXT');
    // role: 'user' | 'admin'. disabled: 1 = khoá đăng nhập.
    _safeAddColumn('users', 'role', "TEXT NOT NULL DEFAULT 'user'");
    _safeAddColumn('users', 'disabled', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('users', 'billing_account_token', 'TEXT');
    // Phiên bản phiên đăng nhập. Cột này ĐÃ tồn tại trên production (do một
    // phiên bản cũ để lại — có tài khoản đang ở version 5) nhưng không dòng mã
    // nào còn đọc nó. Thêm ở đây để DB MỚI cũng có; trên production `_safeAddColumn`
    // là lệnh rỗng nên không đụng gì tới dữ liệu đang có.
    _safeAddColumn('users', 'token_version', 'INTEGER NOT NULL DEFAULT 0');
    // Tên người dùng TỰ ĐẶT. `null` = chưa đặt, và lời chào dùng bản chung —
    // suy tên từ email là đoán, mà đoán sai thì Trang chủ gọi người ta bằng một
    // chuỗi họ chưa từng chọn.
    _safeAddColumn('users', 'display_name', 'TEXT');
    // MFA cho admin. Thêm mới thuần — ảnh cũ không đọc các cột này.
    _safeAddColumn('users', 'totp_secret', 'TEXT');
    _safeAddColumn('users', 'totp_enabled', 'INTEGER NOT NULL DEFAULT 0');
    // Mã dùng-một-lần đã tiêu, để chặn PHÁT LẠI: mã TOTP sống 30 giây, ai đọc
    // trộm được qua vai là dùng lại kịp.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS mfa_used_codes (
        user_id INTEGER NOT NULL,
        code TEXT NOT NULL,
        step INTEGER NOT NULL,
        PRIMARY KEY (user_id, code, step)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS mfa_recovery_codes (
        user_id INTEGER NOT NULL,
        code_hash TEXT NOT NULL,
        used_at INTEGER,
        PRIMARY KEY (user_id, code_hash)
      );
    ''');
    // Đặt lại mật khẩu. Lưu BĂM của token, không lưu token: bảng này rò ra thì
    // kẻ đọc được vẫn không đặt lại được mật khẩu của ai.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS password_resets (
        token_hash TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        used_at INTEGER
      );
    ''');
    // Chống ghi trùng tiến độ. Thêm mới thuần: ảnh cũ không biết bảng này nên
    // quay về không cần đụng gì tới nó.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS translation_submissions (
        idem_key TEXT PRIMARY KEY,
        job_id INTEGER NOT NULL,
        video_id INTEGER NOT NULL,
        source_revision TEXT NOT NULL,
        provider TEXT,
        model TEXT,
        validator_version TEXT,
        batch_policy_version TEXT,
        units_written INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS progress_ops (
        user_id INTEGER NOT NULL,
        op_id TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, op_id)
      );
    ''');
    _db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_users_billing_token ON users(billing_account_token);');
    // Premium: premium_until = mốc hết hạn (ms epoch; 0 = không; sentinel lớn =
    // vĩnh viễn). trial_used = 1 khi đã dùng bản dùng thử 3 ngày (mỗi user 1 lần).
    _safeAddColumn('users', 'premium_until', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('users', 'trial_used', 'INTEGER NOT NULL DEFAULT 0');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS videos (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        channel TEXT NOT NULL,
        level TEXT NOT NULL,
        color INTEGER NOT NULL,
        youtube_id TEXT,
        duration_ms INTEGER NOT NULL
      );
    ''');
    // owner_user_id: null = video seed/dùng chung (không cho xoá qua API);
    // có giá trị = video do user thêm (chỉ chủ mới xoá được).
    _safeAddColumn('videos', 'owner_user_id', 'INTEGER');
    // is_official: 1 = video CHÍNH THỨC (seed + admin đăng) → hiện cho MỌI người
    // ở Khám phá. 0 = video user tự thêm → CHỈ chủ thấy (riêng tư).
    _safeAddColumn('videos', 'is_official', 'INTEGER NOT NULL DEFAULT 0');
    // hidden: admin ẩn video khỏi mọi feed (kiểm duyệt) mà không xoá hẳn.
    _safeAddColumn('videos', 'hidden', 'INTEGER NOT NULL DEFAULT 0');
    // Tiêu đề/kênh GỐC từ YouTube (oEmbed) — người xem KHÁC chủ video thấy
    // tên gốc này thay vì tên tự đặt của người thêm (chống tiêu đề misleading).
    // Mốc XS GO DUYỆT ĐƯA RA — khác hẳn mốc YouTube đăng video. Một video quay
    // năm 2019 mà hôm nay mới duyệt thì với học viên nó là video MỚI.
    //
    // `null` với mọi video có trước cột này, và cố ý để nguyên như vậy: nguồn
    // duy nhất trông giống mốc là `subs_attempted_at`, nhưng nó nằm gọn trong
    // hai ngày chạy tạo phụ đề, không phải lúc duyệt. Bịa mốc từ đó là dựng ra
    // một lịch sử không có thật.
    _safeAddColumn('videos', 'published_at', 'INTEGER');
    // Yêu thích là dữ liệu THEO NGƯỜI DÙNG, nên nằm ở bảng riêng chứ không phải
    // một cờ trong `videos`. Video là của chung; ai thích nó là chuyện riêng
    // từng người. Nhét cờ vào `videos` thì người này bấm tim là người kia thấy.
    //
    // Khoá chính `(user_id, video_id)` làm việc bấm hai lần thành vô hại ngay ở
    // tầng dữ liệu, thay vì phải nhớ kiểm ở mọi chỗ gọi.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS video_favorites (
        user_id INTEGER NOT NULL,
        video_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, video_id)
      );
    ''');
    _db.execute('CREATE INDEX IF NOT EXISTS ix_fav_user '
        'ON video_favorites(user_id, created_at DESC);');
    _safeAddColumn('videos', 'yt_title', 'TEXT');
    _safeAddColumn('videos', 'yt_channel', 'TEXT');
    // subs_attempted_at: mốc lần cuối THỬ tạo phụ đề hàng loạt (ms epoch) —
    // để video fail vĩnh viễn không chiếm đầu hàng của lượt quét sau.
    _safeAddColumn('videos', 'subs_attempted_at', 'INTEGER');

    // Admin Video Processing Pipeline statuses
    _safeAddColumn('videos', 'status', "TEXT DEFAULT 'completed'");
    _safeAddColumn('videos', 'error_reason', 'TEXT');
    _safeAddColumn('videos', 'subs_source', 'TEXT');
    _safeAddColumn('videos', 'word_timing_status', 'TEXT');
    _safeAddColumn('videos', 'furigana_status', 'TEXT');
    // Đếm lượt gắn furigana HỎNG. Thay cho việc dùng nhãn FAILED làm khoá:
    // nhãn khoá video vĩnh viễn (RC-4), còn số lượt thì có trần VÀ về 0
    // ngay khi có một lượt ghi thành công.
    _safeAddColumn('videos', 'furigana_attempts', 'INTEGER NOT NULL DEFAULT 0');
    // BẢN SAO ĐỘ PHỦ, do `capNhatDoPhuFurigana` ghi và CHỈ nó ghi.
    //
    // Vì sao cần: trang admin đọc cả thư viện trong một truy vấn, mà đếm token
    // của 88.000 câu ở mỗi lượt tải trang thì không dùng được. Nhưng cũng không
    // được để trang admin tự đếm bằng SQL riêng — đó đúng là cách sinh ra chỗ
    // tính thứ sáu. Nên: MỘT hàm tính, mọi nơi khác đọc lại kết quả của nó.
    _safeAddColumn('videos', 'furigana_can', 'INTEGER');
    _safeAddColumn('videos', 'furigana_thieu', 'INTEGER');
    _safeAddColumn('videos', 'furigana_loai', 'TEXT');
    // Lý do gắn furigana hỏng — CỘT RIÊNG, cố ý không dùng `error_reason`.
    //
    // `error_reason` là lý do chung của video, và cổng xuất bản chặn mọi video
    // có nó. Ghi "gắn furigana thất bại" vào đó nghĩa là một trục trặc furigana
    // chặn luôn việc xuất bản vì một lý do KHÁC HẲN — và sếp đọc màn hình sẽ
    // thấy một câu không liên quan gì tới thứ đang thật sự vướng.
    _safeAddColumn('videos', 'furigana_error', 'TEXT');
    _safeAddColumn('videos', 'trans_vi_status', 'TEXT');
    _safeAddColumn('videos', 'trans_id_status', 'TEXT');
    _safeAddColumn('videos', 'trans_my_status', 'TEXT');
    _safeAddColumn('videos', 'trans_ne_status', 'TEXT');

    // Video seed (owner null) mặc nhiên là chính thức.
    _db.execute(
        'UPDATE videos SET is_official = 1 WHERE owner_user_id IS NULL AND is_official = 0');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS sentences (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        ord INTEGER NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        text_jp TEXT NOT NULL,
        tokens_json TEXT NOT NULL DEFAULT '[]',
        words_json TEXT NOT NULL DEFAULT '[]',
        translations_json TEXT NOT NULL DEFAULT '{}'
      );
    ''');
    // HÀNG ĐỢI VIDEO có THUÊ (Checkpoint 2). Bảng MỚI HOÀN TOÀN — không đụng
    // một cột nào của `videos`, nên app đang chạy ngoài kia không thấy gì đổi.
    //
    // Vì sao cần: hàng đợi cũ là `List<int>` trong RAM, mất sạch mỗi lần deploy
    // (§44b). Và worker THẬT chạy ở máy nhà chứ không phải trên Fly — YouTube
    // với Groq chặn IP trung tâm dữ liệu (§31c) — nên hàng đợi phải NHẬN VIỆC
    // ĐƯỢC TỪ BÊN NGOÀI, không phải một vòng lặp trong tiến trình.
    //
    // THUÊ chứ không "gán việc": worker giữ job kèm hạn. Máy nhà chết giữa
    // chừng thì hết hạn thuê job tự về PENDING, không cần ai dọn tay.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS video_jobs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        status TEXT NOT NULL DEFAULT 'PENDING',
        stage TEXT,
        attempt INTEGER NOT NULL DEFAULT 0,
        max_attempts INTEGER NOT NULL DEFAULT 3,
        priority INTEGER NOT NULL DEFAULT 0,
        lease_owner TEXT,
        lease_expires_at INTEGER,
        last_error TEXT,
        error_code TEXT,
        error_stage TEXT,
        qa_summary TEXT,
        created_at INTEGER NOT NULL,
        started_at INTEGER,
        updated_at INTEGER NOT NULL,
        completed_at INTEGER
      );
    ''');
    // Trạng thái worker MÁY NHÀ, để sếp nhìn màn hình biết máy có đang chạy
    // không mà khỏi mở Terminal.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS home_worker (
        worker_id   TEXT PRIMARY KEY,
        trang_thai  TEXT NOT NULL DEFAULT 'IDLE',
        ghi_chu     TEXT,
        nhip_cuoi   INTEGER NOT NULL DEFAULT 0
      )
    ''');
    // Ghim video trong Admin. METADATA QUẢN TRỊ RIÊNG — cố ý KHÔNG dùng lại
    // `featured`, `published_at`, thứ tự học viên hay Yêu thích của học viên:
    // trộn hai ý nghĩa vào một cột thì sau này đổi cái này vỡ cái kia.
    // Ngôn ngữ đích của video RIÊNG, CHỐT lúc tạo việc.
    //
    // Không hỏi lại hồ sơ ở từng chặng: người dùng đổi ngôn ngữ giữa chừng thì
    // video sẽ nửa tiếng này nửa tiếng kia. Đổi hồ sơ lúc 09:05 không được làm
    // hỏng việc tạo lúc 09:01.
    // Metadata video cho Admin. Thuần THÊM, mặc định rỗng — video cũ không
    // đổi gì, và mọi màn hình cũ vẫn chạy y như trước.
    _safeAddColumn('videos', 'description', "TEXT NOT NULL DEFAULT ''");
    _safeAddColumn('videos', 'category', "TEXT NOT NULL DEFAULT ''");
    _safeAddColumn('videos', 'topic', "TEXT NOT NULL DEFAULT ''");
    _safeAddColumn('videos', 'tags', "TEXT NOT NULL DEFAULT ''");
    _safeAddColumn('videos', 'is_featured', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('videos', 'is_anime', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('videos', 'is_discovery', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('videos', 'requested_locale', 'TEXT');
    _safeAddColumn('videos', 'admin_pinned', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('videos', 'admin_pin_order', 'INTEGER');
    // Thuê việc chặng NGUỒN/ASR cho worker máy nhà.
    //
    // Vì sao THUÊ CÓ HẠN chứ không phải cờ "đang xử lý": Mac tắt giữa chừng
    // không để lại vết nào tự gỡ được, còn hạn thuê thì tự hết. Sếp đặt yêu
    // cầu 31/8: Mac tắt thì job GIỮ NGUYÊN, Mac bật lại thì tự tiếp tục —
    // không `failed`, không mất job, không bắt sếp bấm retry.
    _safeAddColumn('videos', 'nguon_lease_owner', 'TEXT');
    _safeAddColumn('videos', 'nguon_lease_den', 'INTEGER NOT NULL DEFAULT 0');
    _safeAddColumn('videos', 'nguon_lan_thu', 'INTEGER NOT NULL DEFAULT 0');
    // Đếm số VÒNG mà một việc dịch chạy xong nhưng KHÔNG thêm được ô nào.
    // Dùng để xếp hàng công bằng: việc thử mãi không xong phải nhường lượt.
    // KHÔNG dùng `attempt` được — đường hoãn vì hết hạn mức cố ý TRỪ lượt thử
    // để không đốt hạn ngạch ba-lần-thử, nên nó luôn quanh 0.
    _safeAddColumn('video_jobs', 'luot_khong_tien',
        'INTEGER NOT NULL DEFAULT 0');
    _db.execute('CREATE INDEX IF NOT EXISTS ix_video_jobs_claim '
        'ON video_jobs(status, priority DESC, luot_khong_tien, id)');
    // Một video chỉ được có MỘT job còn sống — chặn xếp hàng trùng ngay ở DB,
    // không dựa vào lời hứa của tầng trên.
    _db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_video_jobs_active '
        "ON video_jobs(video_id) WHERE status IN "
        "('PENDING','PROCESSING','QA','READY_FOR_REVIEW')");
    _db.execute('''
      CREATE TABLE IF NOT EXISTS progress (
        user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        goal_words INTEGER NOT NULL DEFAULT 10,
        today_words INTEGER NOT NULL DEFAULT 0,
        total_words INTEGER NOT NULL DEFAULT 0,
        streak INTEGER NOT NULL DEFAULT 0,
        last_study_day TEXT NOT NULL DEFAULT ''
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS translation_cache (
        hash TEXT NOT NULL,
        lang TEXT NOT NULL,
        translated TEXT NOT NULL,
        PRIMARY KEY (hash, lang)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS vocab (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        term TEXT NOT NULL,
        reading TEXT NOT NULL DEFAULT '',
        meaning TEXT NOT NULL DEFAULT '',
        jlpt TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      );
    ''');
    // Quyền sở hữu khóa học/Premium theo user (admin cấp hoặc mua thật sau).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS entitlements (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        course_key TEXT NOT NULL,
        granted_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, course_key)
      );
    ''');
    // Cấu hình app (feature flags, số bài thử, giá...) — admin sửa.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS config (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
    _db.execute(
        "INSERT OR IGNORE INTO config (key, value) VALUES ('selling_enabled_ios', '1');");
    // Danh sách phát (bộ sưu tập video theo chủ đề) — admin tạo, hiện ở Khám phá.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS playlists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        level TEXT NOT NULL DEFAULT '',
        color INTEGER NOT NULL DEFAULT 4278226409,
        position INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
    ''');
    // section: 'home' = mục "Danh sách phát" trên Home; 'explore' = mục Khám phá.
    _safeAddColumn('playlists', 'section', "TEXT NOT NULL DEFAULT 'home'");
    _db.execute('''
      CREATE TABLE IF NOT EXISTS playlist_videos (
        playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        position INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (playlist_id, video_id)
      );
    ''');
    // Phản hồi / góp ý của người dùng (từ mục Hỗ trợ & phản hồi).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS feedback (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER,
        email TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT '',
        message TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    // Báo cáo video cộng đồng (mục Khám phá) — kiểm duyệt UGC (Apple 1.2).
    // UNIQUE(video_id, reporter_id): mỗi người báo 1 video 1 lần.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS video_reports (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        reporter_id INTEGER,
        reason TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        UNIQUE(video_id, reporter_id)
      );
    ''');
    // Chặn người đăng: video của người bị chặn không hiện ở Khám phá với mình.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS user_blocks (
        user_id INTEGER NOT NULL,
        blocked_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, blocked_id)
      );
    ''');
    // Lịch sử xem ("Tiếp tục xem") đồng bộ theo tài khoản — đổi máy vẫn còn.
    // vkey = định danh ổn định phía client (yt:.. / v:.. / t:..).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS admin_audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        luc INTEGER NOT NULL,
        admin_id INTEGER,
        admin_email TEXT NOT NULL DEFAULT '',
        hanh_dong TEXT NOT NULL,
        doi_tuong TEXT NOT NULL DEFAULT '',
        chi_tiet TEXT NOT NULL DEFAULT ''
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS client_errors (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        luc INTEGER NOT NULL,
        user_id INTEGER,
        nen_tang TEXT NOT NULL DEFAULT '',
        phien_ban TEXT NOT NULL DEFAULT '',
        man TEXT NOT NULL DEFAULT '',
        loi TEXT NOT NULL,
        dau_vet TEXT NOT NULL DEFAULT '',
        van_tay TEXT NOT NULL DEFAULT '',
        so_lan INTEGER NOT NULL DEFAULT 1
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS watch_history (
        user_id INTEGER NOT NULL,
        vkey TEXT NOT NULL,
        video_id INTEGER,
        youtube_id TEXT,
        title TEXT NOT NULL DEFAULT '',
        channel TEXT NOT NULL DEFAULT '',
        level TEXT NOT NULL DEFAULT '',
        pos_ms INTEGER NOT NULL DEFAULT 0,
        dur_ms INTEGER NOT NULL DEFAULT 0,
        done INTEGER NOT NULL DEFAULT 0,
        last_seen INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (user_id, vkey)
      );
    ''');
    // Đo mức dùng AI theo kỳ (period_key = 'M:yyyy-mm' cho free / 'D:yyyy-mm-dd'
    // cho premium) — để áp hạn mức "1 tiếng AI/tháng" (free) · "1 tiếng/ngày" (premium).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS ai_usage (
        user_id INTEGER NOT NULL,
        period_key TEXT NOT NULL,
        used_sec INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (user_id, period_key)
      );
    ''');
    // ---- Google Play Billing ----
    // entitlements granular: video_monthly / video_yearly / bjt_lifetime /
    // tokutei_<ngành> / all_access_lifetime (+ key cũ 'bjt','tokutei' admin cấp).
    // expires_at: 0 = trọn đời; >0 = mốc hết hạn ms (subscription).
    _safeAddColumn('entitlements', 'expires_at', 'INTEGER NOT NULL DEFAULT 0');
    // source: 'admin' | 'google_play' — để RTDN/re-verify chỉ đụng quyền do
    // Google Play cấp, không xoá nhầm quyền admin tặng tay.
    _safeAddColumn('entitlements', 'source', "TEXT NOT NULL DEFAULT 'admin'");
    // Mỗi giao dịch Google Play (purchaseToken là định danh duy nhất).
    // Gắn CHẶT với user đầu tiên xác minh — restore trên tài khoản app khác bị
    // từ chối (chống 1 người mua, cả nhóm dùng chung token).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS purchases (
        purchase_token TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        product_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        state TEXT NOT NULL,
        order_id TEXT,
        expiry_ms INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    // Unified Apple/Google ledger. Khi user xoá account, transaction history
    // cần cho reconciliation được giữ lại với user_id = NULL.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS store_transactions (
        store TEXT NOT NULL,
        environment TEXT NOT NULL,
        transaction_id TEXT NOT NULL,
        original_transaction_id TEXT NOT NULL,
        user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
        account_token TEXT NOT NULL,
        product_id TEXT NOT NULL,
        entitlement_key TEXT NOT NULL,
        kind TEXT NOT NULL,
        status TEXT NOT NULL,
        purchased_at INTEGER NOT NULL DEFAULT 0,
        expires_at INTEGER NOT NULL DEFAULT 0,
        revoked_at INTEGER NOT NULL DEFAULT 0,
        state_changed_at INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (store, environment, transaction_id)
      );
    ''');
    _safeAddColumn(
        'store_transactions', 'state_changed_at', 'INTEGER NOT NULL DEFAULT 0');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_store_tx_original '
        'ON store_transactions(store, environment, original_transaction_id)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_store_tx_account '
        'ON store_transactions(account_token)');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS store_entitlement_grants (
        store TEXT NOT NULL,
        environment TEXT NOT NULL,
        transaction_id TEXT NOT NULL,
        original_transaction_id TEXT NOT NULL DEFAULT '',
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        entitlement_key TEXT NOT NULL,
        status TEXT NOT NULL,
        expires_at INTEGER NOT NULL DEFAULT 0,
        state_changed_at INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (store, environment, transaction_id, entitlement_key)
      );
    ''');
    _safeAddColumn('store_entitlement_grants', 'original_transaction_id',
        "TEXT NOT NULL DEFAULT ''");
    _safeAddColumn('store_entitlement_grants', 'state_changed_at',
        'INTEGER NOT NULL DEFAULT 0');

    // Dấu vết QA cho TỪNG Ô (câu × tiếng): bản dịch này đã qua bộ kiểm
    // nào. Không có dấu vết = KHÔNG ĐO ĐƯỢC = không được publish (luật
    // của sếp 30/8). Ô do đường AI trả tiền cũ ghi vào đều thuộc diện
    // này — chúng chưa từng qua bộ kiểm tất định nào.
    _safeAddColumn(
        'sentences', 'validated_json', "TEXT NOT NULL DEFAULT '{}'");
    // MỘT tài khoản giữ NHIỀU danh tính đăng nhập.
    //
    // Trước đây danh tính nằm ở hai cột `users.provider/provider_id`, tức mỗi
    // tài khoản chỉ giữ được MỘT. Gắn nhà cung cấp thứ hai là ghi đè cái thứ
    // nhất, và lần sau cái thứ nhất đẻ ra tài khoản trùng — bỏ lại tiến độ, từ
    // đã lưu, video riêng và quyền đã mua.
    //
    // Thuần THÊM: hai cột cũ giữ nguyên và vẫn được đọc làm đường lùi, nên
    // người dùng đã đăng nhập trước bản này không phải làm gì cả.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS user_identities (
        provider TEXT NOT NULL,
        provider_id TEXT NOT NULL,
        user_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (provider, provider_id)
      );
    ''');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_user_identities_user '
        'ON user_identities(user_id)');
    // Chép danh tính CŨ sang bảng mới một lần. `INSERT OR IGNORE` nên chạy lại
    // là vô hại, và không đụng gì tới hàng đã có.
    _db.execute(
        'INSERT OR IGNORE INTO user_identities '
        '(provider, provider_id, user_id, created_at) '
        "SELECT provider, provider_id, id, COALESCE(created_at, 0) FROM users "
        "WHERE COALESCE(provider,'') <> '' AND COALESCE(provider_id,'') <> ''");

    // Ô (câu × tiếng) có bản dịch nhưng TRƯỢT bộ kiểm tất định.
    //
    // Thuần thêm mới, và cố ý KHÔNG xoá bản dịch hỏng: video đã publish thì
    // học viên đang đọc chuỗi đó: xoá đi là lấy mất nội dung để đổi lấy một ô
    // trống. Giữ nguyên, đánh dấu, rồi đè khi có bản ĐẠT thay thế.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS translation_qa_quarantine (
        sentence_id INTEGER NOT NULL,
        locale TEXT NOT NULL,
        video_id INTEGER NOT NULL,
        text_sha TEXT NOT NULL,
        reasons TEXT NOT NULL,
        validator_version TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (sentence_id, locale)
      );
    ''');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_qa_quarantine_video '
        'ON translation_qa_quarantine(video_id)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_store_grants_user '
        'ON store_entitlement_grants(user_id, entitlement_key)');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS store_event_inbox (
        store TEXT NOT NULL,
        environment TEXT NOT NULL,
        event_id TEXT NOT NULL,
        event_type TEXT NOT NULL,
        payload_hash TEXT NOT NULL,
        signed_payload TEXT NOT NULL,
        signed_at INTEGER NOT NULL,
        status TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (store, environment, event_id)
      );
    ''');
    // Quota XEM video của Free (3h/tháng): period_key = 'V:yyyy-mm'.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS video_usage (
        user_id INTEGER NOT NULL,
        period_key TEXT NOT NULL,
        used_sec INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (user_id, period_key)
      );
    ''');
    // Quota NHẬP video của Video Premium (3 video/ngày): day_key = 'yyyy-mm-dd'.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS import_log (
        user_id INTEGER NOT NULL,
        day_key TEXT NOT NULL,
        count INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (user_id, day_key)
      );
    ''');
    // Câu placeholder CŨ hứa "AI tự tạo phụ đề sẽ có ở bản sau" — App Store
    // 2.1 không nhận nội dung hứa tính năng tương lai. Đổi sang hướng dẫn dùng
    // được ngay (CC của YouTube) cho các video đã nằm trong DB.
    _db.execute(
      "UPDATE sentences SET translations_json = ? "
      "WHERE text_jp = '字幕はまだありません' AND translations_json LIKE '%bản sau%'",
      [
        jsonEncode({
          'vi': 'Video này chưa có phụ đề trong XS GO. Bấm nút CC trên trình '
              'phát để dùng phụ đề của YouTube.'
        })
      ],
    );
    // ---- SỬA DỮ LIỆU CŨ: video chưa có phụ đề bị gán "dài 60 giây" ----
    fixPlaceholderDurations();
    // INDEX cho các truy vấn nóng — bắt buộc khi dữ liệu lớn (100k user):
    // không có thì mỗi lần mở video / xem thống kê là full-table-scan.
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_sentences_video ON sentences(video_id)');
    // (video_id, ord) — cho phân trang `/source` bằng `afterOrd`.
    //
    // Index chỉ có `video_id` thì SQLite vẫn phải quét và SẮP XẾP mọi câu của
    // video. Video 329 có 8.967 câu. Đo trên bản known-good 14/9:
    //
    //     nạp cả video, sắp xếp ở Dart   50,3 ms/trang
    //     cắt trong SQL, index cũ         3,0 ms/trang
    //     cắt trong SQL, index này        0,2 ms/trang
    //
    // Cùng bộ đôi với `Db.sentences(sauOrd:)`: một mình cắt-trong-SQL đã đủ
    // cứu, index này biến phần còn lại thành gần như miễn phí.
    _db.execute('CREATE INDEX IF NOT EXISTS idx_sentences_video_ord '
        'ON sentences(video_id, ord)');
    // Bảng điều hành đọc theo THỜI GIAN — không index thì mỗi lần mở là quét
    // cả bảng, và đó đúng là thứ vừa làm máy chủ nghẹt tuần này.
    _db.execute('CREATE INDEX IF NOT EXISTS idx_audit_luc '
        'ON admin_audit(luc DESC)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_cloi_luc '
        'ON client_errors(luc DESC)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_cloi_vantay '
        'ON client_errors(van_tay)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_watch_user_seen '
        'ON watch_history(user_id, last_seen)');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_users_created '
        'ON users(created_at)');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_watch_last ON watch_history(last_seen)');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_reports_video ON video_reports(video_id)');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_videos_owner ON videos(owner_user_id)');
    // ---- Mời bạn bè (1.0.4) ----
    // Mỗi user một mã mời. Tài khoản MỚI nhập mã của bạn (1 lần / tài khoản,
    // 1 lần / máy). Khi người được mời học xong bài đầu tiên, MỖI người nhận
    // một mã ưu đãi của cửa hàng (Apple offer code / Google Play promo code)
    // lấy từ kho mã admin tải lên — app KHÔNG tự mở Premium (App Store 3.1.1).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS referral_codes (
        user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        code TEXT NOT NULL UNIQUE,
        platform TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS referrals (
        invitee_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        inviter_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        device_id TEXT NOT NULL UNIQUE,
        created_at INTEGER NOT NULL,
        rewarded_at INTEGER NOT NULL DEFAULT 0
      );
    ''');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_referrals_inviter '
        'ON referrals(inviter_id)');
    // Mỗi phần thưởng = 1 mã store cho 1 người. code rỗng = đang chờ kho mã.
    _db.execute('''
      CREATE TABLE IF NOT EXISTS referral_rewards (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        invitee_id INTEGER NOT NULL,
        role TEXT NOT NULL,
        platform TEXT NOT NULL,
        code TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        UNIQUE (invitee_id, role)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS reward_code_pool (
        code TEXT PRIMARY KEY,
        platform TEXT NOT NULL,
        uploaded_at INTEGER NOT NULL,
        reward_id INTEGER
      );
    ''');
  }

  /// Tổng mức dùng AI theo THÁNG (6 tháng gần nhất) + top người dùng tháng này.
  ///
  /// ⚠️ Usage ghi dưới 2 dạng khóa: free 'M:yyyy-mm', premium 'D:yyyy-mm-dd'.
  /// Phải CHUẨN HÓA cả hai về tháng — nếu chỉ lọc 'M:' thì premium (nhóm được
  /// dùng nhiều nhất: 1h/ngày) biến mất khỏi báo cáo chi phí.
  Map<String, dynamic> aiUsageSummary(String currentMonth) {
    // currentMonth dạng 'yyyy-mm'.
    final byMonth = _db.select('''
      SELECT substr(period_key, 3, 7) month, SUM(used_sec) total,
             COUNT(DISTINCT user_id) users
      FROM ai_usage GROUP BY month ORDER BY month DESC LIMIT 6
    ''');
    final top = _db.select('''
      SELECT u.email, SUM(a.used_sec) used_sec
      FROM ai_usage a JOIN users u ON u.id = a.user_id
      WHERE substr(a.period_key, 3, 7) = ?
      GROUP BY a.user_id ORDER BY used_sec DESC LIMIT 10
    ''', [currentMonth]);
    return {
      'periods': byMonth.map((r) => Map<String, dynamic>.from(r)).toList(),
      'top': top.map((r) => Map<String, dynamic>.from(r)).toList(),
    };
  }

  /// Thống kê học tập: người dùng hoạt động + video được xem nhiều.
  // ================= BẢNG ĐIỀU HÀNH: SỐ THEO THỜI GIAN =================
  //
  // `adminStats()` trả CON SỐ ĐẾM: `users: 23`. Nó không nói tuần này tăng hay
  // giảm, người mới có quay lại không, ai sắp bỏ. Một bảng điều hành chỉ có số
  // đếm trả lời được "hiện có bao nhiêu" — còn câu cần hỏi là "đang tốt lên
  // hay xấu đi".

  static int _ngay(int ms) => ms ~/ 86400000;

  /// Người hoạt động theo ngày / tuần / tháng.
  ///
  /// "Hoạt động" = có xem video (`watch_history.last_seen`). Không dùng
  /// `last_study_day` của `progress`: nó chỉ đổi khi học viên HỌC TỪ, nên
  /// người xem video cả tối mà không mở kho từ sẽ bị đếm là không hoạt động.
  Map<String, dynamic> hoatDong({int? bayGioMs}) {
    final now = bayGioMs ?? DateTime.now().millisecondsSinceEpoch;
    int dem(int ngay) => (_db.select(
            'SELECT COUNT(DISTINCT user_id) n FROM watch_history '
            'WHERE last_seen >= ?',
            [now - ngay * 86400000]).first['n'] as int?) ??
        0;
    final dau = dem(1), tuan = dem(7), thang = dem(30);
    return {
      'dau': dau,
      'wau': tuan,
      'mau': thang,
      // DAU/MAU — "độ dính". 1.0 nghĩa ai dùng trong tháng thì ngày nào cũng
      // dùng. Trả `null` khi mẫu số 0 thay vì 0: "chưa ai dùng" khác hẳn
      // "dùng rồi nhưng không quay lại".
      'doDinh': thang == 0 ? null : dau / thang,
    };
  }

  /// Giữ chân theo NHÓM NGÀY ĐĂNG KÝ.
  ///
  /// Đây là con số nói được nhiều nhất về một app học: người mới vào hôm nay,
  /// ngày mai còn quay lại không. Tổng số người dùng có tăng mà D7 tụt thì app
  /// đang rò — chỉ là cái thùng đang được đổ thêm nhanh hơn tốc độ rò.
  ///
  /// [soNhom] nhóm gần nhất, mỗi nhóm là một ngày đăng ký. Bỏ qua nhóm chưa đủ
  /// tuổi để đo: nhóm đăng ký hôm qua KHÔNG có D7, và báo 0% cho nó là nói dối
  /// theo hướng bi quan.
  List<Map<String, dynamic>> giuChan({int soNhom = 14, int? bayGioMs}) {
    final now = bayGioMs ?? DateTime.now().millisecondsSinceEpoch;
    final homNay = _ngay(now);
    final ra = <Map<String, dynamic>>[];
    for (var i = soNhom; i >= 1; i--) {
      final ngayVao = homNay - i;
      final d0 = ngayVao * 86400000;
      final ids = _db.select(
          'SELECT id FROM users WHERE created_at >= ? AND created_at < ?',
          [d0, d0 + 86400000]);
      if (ids.isEmpty) continue;
      final tap = [for (final r in ids) r['id'] as int];
      final cho = List.filled(tap.length, '?').join(',');
      int quayLai(int n) {
        // Quay lại ở ngày thứ N = có hoạt động TỪ ngày N trở đi. Đòi đúng
        // ngày N thì một người dùng đều đặn nhưng nghỉ đúng hôm đó bị tính là
        // đã bỏ — và con số tụt vì lịch nghỉ chứ không vì sản phẩm.
        final moc = d0 + n * 86400000;
        return (_db.select(
                    'SELECT COUNT(DISTINCT user_id) c FROM watch_history '
                    'WHERE user_id IN ($cho) AND last_seen >= ?',
                    [...tap, moc]).first['c'] as int?) ??
            0;
      }

      double? ty(int n) =>
          (homNay - ngayVao) < n ? null : quayLai(n) / tap.length;
      ra.add({
        'ngay': DateTime.fromMillisecondsSinceEpoch(d0, isUtc: true)
            .toIso8601String()
            .substring(0, 10),
        'soNguoi': tap.length,
        'd1': ty(1),
        'd7': ty(7),
        'd30': ty(30),
      });
    }
    return ra;
  }

  /// Đơn hàng + quyền đã cấp. Không có màn nào xem được trước 20/9.
  Map<String, dynamic> doanhThu({int soNgay = 30, int? bayGioMs}) {
    final now = bayGioMs ?? DateTime.now().millisecondsSinceEpoch;
    final tu = now - soNgay * 86400000;
    final donGanDay = _db.select(
        'SELECT p.purchase_token, p.user_id, u.email, p.product_id, p.kind, '
        '       p.state, p.order_id, p.created_at '
        'FROM purchases p LEFT JOIN users u ON u.id = p.user_id '
        'ORDER BY p.created_at DESC LIMIT 100');
    final theoSp = _db.select(
        'SELECT product_id, state, COUNT(*) n FROM purchases '
        'GROUP BY product_id, state ORDER BY n DESC');
    final moi = (_db.select(
                'SELECT COUNT(*) n FROM purchases WHERE created_at >= ?',
                [tu]).first['n'] as int?) ??
        0;
    final quyen = _db.select(
        'SELECT course_key, COUNT(*) n FROM entitlements '
        'GROUP BY course_key ORDER BY n DESC');
    return {
      'soNgay': soNgay,
      'donMoi': moi,
      'tongDon': (_db.select('SELECT COUNT(*) n FROM purchases')
              .first['n'] as int?) ??
          0,
      'theoSanPham': [for (final r in theoSp) Map<String, dynamic>.from(r)],
      'quyenDaCap': [for (final r in quyen) Map<String, dynamic>.from(r)],
      'donGanDay': [for (final r in donGanDay) Map<String, dynamic>.from(r)],
    };
  }

  /// Ghi một việc admin đã làm. KHÔNG bao giờ ghi secret hay token.
  void ghiNhatKy(String hanhDong,
      {int? adminId, String email = '', String doiTuong = '',
      String chiTiet = ''}) {
    _db.execute(
        'INSERT INTO admin_audit (luc, admin_id, admin_email, hanh_dong, '
        'doi_tuong, chi_tiet) VALUES (?,?,?,?,?,?)',
        [
          DateTime.now().millisecondsSinceEpoch,
          adminId,
          email,
          hanhDong,
          doiTuong,
          chiTiet.length > 500 ? chiTiet.substring(0, 500) : chiTiet,
        ]);
  }

  List<Map<String, dynamic>> nhatKy({int gioiHan = 200}) => [
        for (final r in _db.select(
            // Phá hoà bằng `id`: hai thao tác trong CÙNG một mili-giây thì
            // `luc` bằng nhau và thứ tự trở nên tuỳ hứng — nhật ký mà không
            // nói đúng cái nào xảy ra trước thì mất nửa công dụng.
            'SELECT * FROM admin_audit ORDER BY luc DESC, id DESC LIMIT ?',
            [gioiHan]))
          Map<String, dynamic>.from(r)
      ];

  /// Gộp lỗi phía app theo VÂN TAY, không lưu từng lần.
  ///
  /// Một lỗi lặp 5.000 lần mà lưu 5.000 dòng thì bảng đầy rác và người đọc
  /// không thấy được lỗi thứ hai. Gộp lại thì "lỗi nào hay nhất" trả lời được
  /// ngay — và đó là câu cần hỏi.
  void ghiLoiApp({
    int? userId,
    String nenTang = '',
    String phienBan = '',
    String man = '',
    required String loi,
    String dauVet = '',
  }) {
    final vanTay = '$nenTang|$man|${loi.length > 120 ? loi.substring(0, 120) : loi}';
    final cu = _db.select(
        'SELECT id FROM client_errors WHERE van_tay = ? LIMIT 1', [vanTay]);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (cu.isNotEmpty) {
      _db.execute(
          'UPDATE client_errors SET so_lan = so_lan + 1, luc = ? WHERE id = ?',
          [now, cu.first['id']]);
      return;
    }
    _db.execute(
        'INSERT INTO client_errors (luc, user_id, nen_tang, phien_ban, man, '
        'loi, dau_vet, van_tay) VALUES (?,?,?,?,?,?,?,?)',
        [
          now, userId, nenTang, phienBan, man,
          loi.length > 400 ? loi.substring(0, 400) : loi,
          dauVet.length > 2000 ? dauVet.substring(0, 2000) : dauVet,
          vanTay,
        ]);
  }

  List<Map<String, dynamic>> loiApp({int gioiHan = 100}) => [
        for (final r in _db.select(
            'SELECT * FROM client_errors ORDER BY so_lan DESC, luc DESC, '
            'id DESC LIMIT ?',
            [gioiHan]))
          Map<String, dynamic>.from(r)
      ];

  Map<String, dynamic> learnStats() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final active7 = _db.select(
        'SELECT COUNT(DISTINCT user_id) c FROM watch_history WHERE last_seen > ?',
        [now - 7 * 86400000]).first['c'];
    final active30 = _db.select(
        'SELECT COUNT(DISTINCT user_id) c FROM watch_history WHERE last_seen > ?',
        [now - 30 * 86400000]).first['c'];
    final topVideos =
        _db.select('SELECT title, channel, COUNT(*) views, SUM(done) dones '
            'FROM watch_history GROUP BY vkey ORDER BY views DESC LIMIT 10');
    return {
      'active7d': active7,
      'active30d': active30,
      'topVideos': topVideos.map((r) => Map<String, dynamic>.from(r)).toList(),
    };
  }

  /// Video CHÍNH THỨC chưa có phụ đề thật (0 câu, hoặc chỉ 1 câu placeholder).
  /// - CHỈ is_official=1: không đốt AI vào video riêng của học viên (chủ video
  ///   có route tự tạo phụ đề riêng).
  /// - Bỏ qua video ĐÃ THỬ trong 24h (subs_attempted_at): video hỏng vĩnh viễn
  ///   (không CC + YouTube chặn tải audio) không chiếm đầu hàng mãi.
  List<Map<String, dynamic>> videosMissingSubs({int limit = 50}) {
    final dayAgo = DateTime.now().millisecondsSinceEpoch - 24 * 3600 * 1000;
    final r = _db.select('''
      SELECT v.id, v.title, v.youtube_id,
             (SELECT COUNT(*) FROM sentences s WHERE s.video_id = v.id) sc
      FROM videos v
      WHERE v.hidden = 0 AND v.youtube_id IS NOT NULL
        AND v.is_official = 1
        -- Video đã chuyển sang chờ MÁY NHÀ thì Fly đừng thử nữa: ta biết
        -- chắc sẽ bị chặn, nên gọi lại mỗi 11 phút vừa vô ích vừa làm IP
        -- bị chặn nặng hơn.
        AND COALESCE(v.status, '') <> 'waiting_local_source'
        AND COALESCE(v.subs_attempted_at, 0) < ?
        AND (SELECT COUNT(*) FROM sentences s WHERE s.video_id = v.id) <= 1
      ORDER BY v.id LIMIT ?
    ''', [dayAgo, limit]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Ghi mốc đã thử tạo phụ đề cho video (thành công hay thất bại đều ghi).
  void markSubsAttempt(int videoId) {
    _db.execute('UPDATE videos SET subs_attempted_at = ? WHERE id = ?',
        [DateTime.now().millisecondsSinceEpoch, videoId]);
  }

  void updateVideoStatus(int videoId,
      {String? status,
      String? errorReason,
      String? subsSource,
      String? wordTimingStatus,
      String? furiganaStatus,
      String? transViStatus,
      String? transIdStatus,
      String? transMyStatus,
      String? transNeStatus}) {
    final sets = <String>[];
    final args = <Object?>[];
    if (status != null) {
      sets.add('status = ?');
      args.add(status);
    }
    if (errorReason != null) {
      sets.add('error_reason = ?');
      args.add(errorReason);
    }
    if (subsSource != null) {
      sets.add('subs_source = ?');
      args.add(subsSource);
    }
    if (wordTimingStatus != null) {
      sets.add('word_timing_status = ?');
      args.add(wordTimingStatus);
    }
    if (furiganaStatus != null) {
      sets.add('furigana_status = ?');
      args.add(furiganaStatus);
    }
    if (transViStatus != null) {
      sets.add('trans_vi_status = ?');
      args.add(transViStatus);
    }
    if (transIdStatus != null) {
      sets.add('trans_id_status = ?');
      args.add(transIdStatus);
    }
    if (transMyStatus != null) {
      sets.add('trans_my_status = ?');
      args.add(transMyStatus);
    }
    if (transNeStatus != null) {
      sets.add('trans_ne_status = ?');
      args.add(transNeStatus);
    }

    if (sets.isEmpty) return;
    args.add(videoId);
    _db.execute('UPDATE videos SET ${sets.join(', ')} WHERE id = ?', args);
  }

  void _safeAddColumn(String table, String column, String type) {
    final rs = _db.select('PRAGMA table_info($table)');
    var exists = false;
    for (final row in rs) {
      if (row['name'] == column) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      try {
        _db.execute('ALTER TABLE $table ADD COLUMN $column $type;');
      } catch (e) {
        stderr.writeln('Failed to add column $column to $table: $e');
      }
    }
  }

  // ---------------- Seed ----------------

  void _seedIfEmpty() {
    // Chỉ seed ĐÚNG MỘT LẦN trong đời DB (gate bằng cờ config 'seeded').
    // Nếu chỉ dựa COUNT==0 thì sau khi admin "dọn sạch kho" bằng xoá hàng loạt,
    // lần restart kế tiếp video demo (có cả placeholder) sẽ tự mọc lại.
    final seeded = _db.select("SELECT value FROM config WHERE key = 'seeded'");
    if (seeded.isNotEmpty && seeded.first['value'] == '1') return;
    final n = _db.select('SELECT COUNT(*) c FROM videos').first['c'] as int;
    if (n > 0) {
      // DB cũ đã có dữ liệu → coi như từng seed, chỉ ghi cờ.
      setConfig('seeded', '1');
      return;
    }
    for (final v in _seedVideos) {
      _db.execute(
        // is_official=1 NGAY khi seed: cột này chỉ được _migrate cập nhật ở
        // lần khởi động SAU, nên nếu không đặt ở đây thì lần chạy đầu tiên
        // video demo bị ẩn với mọi người (phải restart lần 2 mới hiện).
        'INSERT INTO videos (title, channel, level, color, youtube_id, duration_ms, is_official) VALUES (?,?,?,?,?,?,1)',
        [v.title, v.channel, v.level, v.color, v.youtubeId, v.durationMs],
      );
      final vid = _db.lastInsertRowId;
      var ord = 0;
      for (final s in v.sentences) {
        _db.execute(
          'INSERT INTO sentences (video_id, ord, start_ms, end_ms, text_jp, tokens_json, words_json, translations_json) VALUES (?,?,?,?,?,?,?,?)',
          [
            vid,
            ord++,
            s.startMs,
            s.endMs,
            s.textJp,
            jsonEncode(s.tokens),
            jsonEncode(s.words),
            jsonEncode({'vi': s.vi}),
          ],
        );
      }
    }
    setConfig('seeded', '1'); // không bao giờ tự seed lại nữa
  }

  // ---------------- Users / Auth ----------------

  Map<String, dynamic>? userByEmail(String email) {
    final r = _db.select('SELECT * FROM users WHERE email = ?', [email]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  Map<String, dynamic>? userById(int id) {
    final r = _db.select('SELECT * FROM users WHERE id = ?', [id]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  int createUser(
      String email, String passwordHash, String nativeLang, String level) {
    _db.execute(
      'INSERT INTO users (email, password, native_lang, level, created_at) VALUES (?,?,?,?,?)',
      [
        email,
        passwordHash,
        nativeLang,
        level,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
    final id = _db.lastInsertRowId;
    _db.execute(
        'INSERT INTO progress (user_id, goal_words) VALUES (?, 10)', [id]);
    return id;
  }

  /// Cập nhật ngôn ngữ mẹ đẻ (app gọi khi user đổi ngôn ngữ trong Cài đặt).
  void setNativeLang(int userId, String lang) {
    _db.execute(
        'UPDATE users SET native_lang = ? WHERE id = ?', [lang, userId]);
  }

  // ---------------- Admin: users ----------------

  void setRole(int userId, String role) {
    _db.execute('UPDATE users SET role = ? WHERE id = ?', [role, userId]);
  }

  void setUserLevel(int userId, String level) {
    _db.execute('UPDATE users SET level = ? WHERE id = ?', [level, userId]);
  }

  void setUserDisabled(int userId, bool disabled) {
    _db.execute('UPDATE users SET disabled = ? WHERE id = ?',
        [disabled ? 1 : 0, userId]);
  }

  /// Xoá tài khoản + TOÀN BỘ dữ liệu người dùng.
  ///
  /// FK ON DELETE CASCADE chỉ dọn được: progress, vocab, entitlements,
  /// purchases (và sentences/video_reports theo video). Các bảng KHÔNG có khoá
  /// ngoại tới users phải xoá TAY ở đây — thiếu là dữ liệu cá nhân (kể cả email
  /// trong feedback) ở lại vĩnh viễn, vi phạm cam kết "xoá toàn bộ dữ liệu".
  void deleteUser(int userId) {
    _db.execute('BEGIN');
    try {
      // Video user tự thêm → xoá (sentences/video_reports cascade theo video).
      _db.execute('DELETE FROM videos WHERE owner_user_id = ?', [userId]);
      // Các bảng không có FK tới users:
      for (final t in const [
        'watch_history',
        'ai_usage',
        'video_usage',
        'import_log',
        'store_entitlement_grants',
      ]) {
        _db.execute('DELETE FROM $t WHERE user_id = ?', [userId]);
      }
      // Chặn/bị chặn 2 chiều.
      _db.execute('DELETE FROM user_blocks WHERE user_id = ? OR blocked_id = ?',
          [userId, userId]);
      // Báo cáo do người này gửi (reporter_id không có FK).
      _db.execute('DELETE FROM video_reports WHERE reporter_id = ?', [userId]);
      // Feedback: xoá hẳn phản hồi + email đính kèm của người này.
      _db.execute('DELETE FROM feedback WHERE user_id = ?', [userId]);
    // Yêu thích không có khoá ngoại tới users — phải xoá tay, nếu không thì
    // sau khi xoá tài khoản, một tài khoản mới trùng id sẽ thừa hưởng danh sách
    // thích của người cũ.
    _db.execute('DELETE FROM video_favorites WHERE user_id = ?', [userId]);
      // Cuối cùng xoá user — CASCADE dọn progress/vocab/entitlements/purchases.
      _db.execute('DELETE FROM users WHERE id = ?', [userId]);
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Danh sách người dùng kèm tiến độ + số từ + khóa sở hữu (cho trang admin).
  List<Map<String, dynamic>> adminUsers({String? q, int limit = 200}) {
    final where = (q != null && q.isNotEmpty) ? "WHERE u.email LIKE ?" : '';
    final args = <Object?>[];
    if (q != null && q.isNotEmpty) args.add('%${q.toLowerCase()}%');
    args.add(limit);
    final rows = _db.select('''
      SELECT u.id, u.email, u.native_lang, u.level, u.provider, u.role,
             u.disabled, u.created_at,
             COALESCE(p.total_words, 0) AS total_words,
             COALESCE(p.streak, 0) AS streak,
             (SELECT COUNT(*) FROM vocab v WHERE v.user_id = u.id) AS vocab_count,
             (SELECT GROUP_CONCAT(course_key) FROM entitlements e WHERE e.user_id = u.id) AS courses
      FROM users u
      LEFT JOIN progress p ON p.user_id = u.id
      $where
      ORDER BY u.id DESC
      LIMIT ?
    ''', args);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  // ---------------- Entitlements ----------------

  /// Quyền CÒN HIỆU LỰC (expires_at = 0 là trọn đời; >0 phải lớn hơn hiện tại).
  List<String> userEntitlements(int userId) {
    final r = _db.select(
        'SELECT course_key FROM entitlements '
        'WHERE user_id = ? AND (expires_at = 0 OR expires_at > ?) '
        'UNION '
        'SELECT entitlement_key AS course_key FROM store_entitlement_grants '
        "WHERE user_id = ? AND status IN ('active','grace') "
        'AND (expires_at = 0 OR expires_at > ?)',
        [
          userId,
          DateTime.now().millisecondsSinceEpoch,
          userId,
          DateTime.now().millisecondsSinceEpoch
        ]);
    return r.map((e) => e['course_key'] as String).toList();
  }

  /// Cấp quyền. [expiresAt] 0 = trọn đời. Cấp lại thì CẬP NHẬT hạn (subscription
  /// gia hạn) + nguồn cấp — INSERT OR REPLACE giữ nguyên khóa chính (user, key).
  void grantEntitlement(int userId, String courseKey,
      {int expiresAt = 0, String source = 'admin'}) {
    _db.execute(
        'INSERT INTO entitlements (user_id, course_key, granted_at, expires_at, source) '
        'VALUES (?,?,?,?,?) '
        'ON CONFLICT(user_id, course_key) DO UPDATE SET '
        'expires_at = excluded.expires_at, source = excluded.source',
        [
          userId,
          courseKey,
          DateTime.now().millisecondsSinceEpoch,
          expiresAt,
          source
        ]);
  }

  void revokeEntitlement(int userId, String courseKey) {
    _db.execute('DELETE FROM entitlements WHERE user_id = ? AND course_key = ?',
        [userId, courseKey]);
  }

  // ---------------- Google Play purchases ----------------

  Map<String, dynamic>? purchaseByToken(String token) {
    final r =
        _db.select('SELECT * FROM purchases WHERE purchase_token = ?', [token]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  void upsertPurchase({
    required String token,
    required int userId,
    required String productId,
    required String kind, // 'subs' | 'inapp'
    required String state, // 'active'|'pending'|'canceled'|'expired'|'revoked'
    String? orderId,
    int expiryMs = 0,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
        'INSERT INTO purchases (purchase_token, user_id, product_id, kind, state, order_id, expiry_ms, created_at, updated_at) '
        'VALUES (?,?,?,?,?,?,?,?,?) '
        'ON CONFLICT(purchase_token) DO UPDATE SET '
        'state = excluded.state, order_id = COALESCE(excluded.order_id, purchases.order_id), '
        'expiry_ms = excluded.expiry_ms, updated_at = excluded.updated_at',
        [token, userId, productId, kind, state, orderId, expiryMs, now, now]);
  }

  /// Các subscription ĐANG active nhưng đã quá hạn ghi nhận — cần re-verify
  /// với Google (gia hạn thành công thì cập nhật hạn mới, không thì hết quyền).
  List<Map<String, dynamic>> stalePurchasesOf(int userId, int nowMs) {
    final r = _db.select(
        "SELECT * FROM purchases WHERE user_id = ? AND kind = 'subs' "
        'AND state = ? AND expiry_ms > 0 AND expiry_ms < ?',
        [userId, 'active', nowMs]);
    return r.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  // ---------------- Unified store ledger ----------------

  String billingAccountToken(int userId) {
    final rows = _db.select(
        'SELECT billing_account_token FROM users WHERE id = ?', [userId]);
    if (rows.isEmpty) throw StateError('Account không tồn tại');
    final existing = rows.first['billing_account_token'] as String?;
    if (existing != null && existing.isNotEmpty) return existing;
    final token = _uuidV4();
    _db.execute('UPDATE users SET billing_account_token = ? WHERE id = ?',
        [token, userId]);
    return token;
  }

  int? userIdByBillingAccountToken(String token) {
    final rows = _db.select(
        'SELECT id FROM users WHERE billing_account_token = ?', [token]);
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  static String _uuidV4() {
    final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Map<String, dynamic>? storeTransaction({
    required String store,
    required String environment,
    required String transactionId,
  }) {
    final rows = _db.select(
        'SELECT * FROM store_transactions '
        'WHERE store = ? AND environment = ? AND transaction_id = ?',
        [store, environment, transactionId]);
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  List<Map<String, dynamic>> storeTransactionsForUser(int userId) => _db
      .select('SELECT * FROM store_transactions WHERE user_id = ?', [userId])
      .map((r) => Map<String, dynamic>.from(r))
      .toList();

  bool hasActiveStoreSubscription(int userId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final unified = _db.select(
        "SELECT 1 FROM store_transactions WHERE user_id=? AND kind='subscription' "
        "AND status IN ('active','grace') AND (expires_at=0 OR expires_at>?) "
        'LIMIT 1',
        [userId, now]);
    if (unified.isNotEmpty) return true;
    // Legacy Google rows vẫn authoritative cho Android build 2.
    return _db.select(
        "SELECT 1 FROM purchases WHERE user_id=? AND kind='subs' "
        "AND state='active' AND (expiry_ms=0 OR expiry_ms>?) LIMIT 1",
        [userId, now]).isNotEmpty;
  }

  Map<String, dynamic>? storeTransactionByOriginal({
    required String store,
    required String environment,
    required String originalTransactionId,
  }) {
    final rows = _db.select(
        'SELECT * FROM store_transactions WHERE store = ? AND environment = ? '
        'AND original_transaction_id = ? ORDER BY state_changed_at DESC, '
        "CASE status WHEN 'revoked' THEN 60 WHEN 'refunded' THEN 55 "
        "WHEN 'expired' THEN 50 WHEN 'canceled' THEN 45 WHEN 'grace' THEN 20 "
        "WHEN 'active' THEN 10 ELSE 0 END DESC, transaction_id DESC LIMIT 1",
        [store, environment, originalTransactionId]);
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  static int _storeStateRank(String status) => switch (status) {
        'revoked' => 60,
        'refunded' => 55,
        'expired' => 50,
        'canceled' => 45,
        'grace' => 20,
        'active' => 10,
        _ => 0,
      };

  static bool _newerStoreState(
      Map<String, dynamic>? current, int timestamp, String status) {
    if (current == null) return true;
    final currentTimestamp = current['state_changed_at'] as int? ?? 0;
    if (timestamp != currentTimestamp) return timestamp > currentTimestamp;
    return _storeStateRank(status) >
        _storeStateRank(current['status'] as String? ?? '');
  }

  bool upsertStoreTransaction({
    required String store,
    required String environment,
    required String transactionId,
    required String originalTransactionId,
    required int userId,
    required String accountToken,
    required String productId,
    required String entitlementKey,
    required String kind,
    required String status,
    required int purchasedAt,
    int expiresAt = 0,
    int revokedAt = 0,
    required int stateChangedAt,
  }) {
    final existing = storeTransaction(
        store: store, environment: environment, transactionId: transactionId);
    if (existing != null &&
        (existing['user_id'] != userId ||
            existing['account_token'] != accountToken ||
            existing['product_id'] != productId ||
            existing['original_transaction_id'] != originalTransactionId)) {
      throw StateError('Transaction ownership/product mismatch');
    }
    final current = storeTransactionByOriginal(
        store: store,
        environment: environment,
        originalTransactionId: originalTransactionId);
    if (current != null) {
      // Chủ sở hữu đổi = tín hiệu gian lận thật, luôn chặn.
      final ownershipChanged = current['user_id'] != userId ||
          current['account_token'] != accountToken;
      // Sản phẩm đổi trong CÙNG chuỗi originalTransactionId: với subscription
      // đây là hành vi HỢP LỆ của Apple — nâng/hạ cấp trong cùng subscription
      // group giữ nguyên originalTransactionId nhưng đổi productId
      // (Monthly ⇄ Yearly). Bản cũ coi đây là gian lận và ném lỗi, khiến người
      // dùng bị Apple trừ tiền mà không được cấp quyền. Với non-consumable thì
      // một chuỗi chỉ ứng với đúng một sản phẩm, nên vẫn chặn.
      final productChanged = current['product_id'] != productId;
      if (ownershipChanged || (productChanged && kind != 'subscription')) {
        throw StateError('Transaction chain ownership/product mismatch');
      }
    }
    if (!_newerStoreState(current, stateChangedAt, status)) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
        'UPDATE store_transactions SET status=?, expires_at=?, revoked_at=?, '
        'product_id=?, entitlement_key=?, '
        'state_changed_at=?, updated_at=? WHERE store=? AND environment=? '
        'AND original_transaction_id=?',
        [
          status,
          expiresAt,
          revokedAt,
          productId,
          entitlementKey,
          stateChangedAt,
          now,
          store,
          environment,
          originalTransactionId
        ]);
    _db.execute(
        'INSERT INTO store_transactions '
        '(store,environment,transaction_id,original_transaction_id,user_id,'
        'account_token,product_id,entitlement_key,kind,status,purchased_at,'
        'expires_at,revoked_at,state_changed_at,created_at,updated_at) '
        'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
        'ON CONFLICT(store,environment,transaction_id) DO UPDATE SET '
        'status=excluded.status, expires_at=excluded.expires_at, '
        'revoked_at=excluded.revoked_at, '
        'state_changed_at=excluded.state_changed_at, updated_at=excluded.updated_at',
        [
          store,
          environment,
          transactionId,
          originalTransactionId,
          userId,
          accountToken,
          productId,
          entitlementKey,
          kind,
          status,
          purchasedAt,
          expiresAt,
          revokedAt,
          stateChangedAt,
          now,
          now
        ]);
    return true;
  }

  bool upsertDetachedStoreTransaction({
    required String store,
    required String environment,
    required String transactionId,
    required String originalTransactionId,
    required String accountToken,
    required String productId,
    required String entitlementKey,
    required String kind,
    required String status,
    required int purchasedAt,
    int expiresAt = 0,
    int revokedAt = 0,
    required int stateChangedAt,
  }) {
    final original = storeTransactionByOriginal(
        store: store,
        environment: environment,
        originalTransactionId: originalTransactionId);
    if (original == null ||
        original['user_id'] != null ||
        original['account_token'] != accountToken ||
        original['product_id'] != productId) {
      throw StateError('Detached transaction identity mismatch');
    }
    if (!_newerStoreState(original, stateChangedAt, status)) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
        'UPDATE store_transactions SET status=?, expires_at=?, revoked_at=?, '
        'state_changed_at=?, updated_at=? WHERE store=? AND environment=? '
        'AND original_transaction_id=?',
        [
          status,
          expiresAt,
          revokedAt,
          stateChangedAt,
          now,
          store,
          environment,
          originalTransactionId
        ]);
    _db.execute(
        'INSERT INTO store_transactions '
        '(store,environment,transaction_id,original_transaction_id,user_id,'
        'account_token,product_id,entitlement_key,kind,status,purchased_at,'
        'expires_at,revoked_at,state_changed_at,created_at,updated_at) '
        'VALUES (?,?,?,?,NULL,?,?,?,?,?,?,?,?,?,?,?) '
        'ON CONFLICT(store,environment,transaction_id) DO UPDATE SET '
        'status=excluded.status, expires_at=excluded.expires_at, '
        'revoked_at=excluded.revoked_at, '
        'state_changed_at=excluded.state_changed_at, updated_at=excluded.updated_at',
        [
          store,
          environment,
          transactionId,
          originalTransactionId,
          accountToken,
          productId,
          entitlementKey,
          kind,
          status,
          purchasedAt,
          expiresAt,
          revokedAt,
          stateChangedAt,
          now,
          now
        ]);
    return true;
  }

  bool upsertStoreEntitlementGrant({
    required String store,
    required String environment,
    required String transactionId,
    required String originalTransactionId,
    required int userId,
    required String entitlementKey,
    required String status,
    int expiresAt = 0,
    required int stateChangedAt,
  }) {
    final rows = _db.select(
        'SELECT status,state_changed_at FROM store_entitlement_grants '
        'WHERE store=? AND environment=? AND user_id=? '
        'AND original_transaction_id=? AND entitlement_key=? '
        'ORDER BY state_changed_at DESC LIMIT 1',
        [store, environment, userId, originalTransactionId, entitlementKey]);
    final current = rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
    if (!_newerStoreState(current, stateChangedAt, status)) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
        'UPDATE store_entitlement_grants SET status=?, expires_at=?, '
        'state_changed_at=?, updated_at=? WHERE store=? AND environment=? '
        'AND user_id=? AND original_transaction_id=? AND entitlement_key=?',
        [
          status,
          expiresAt,
          stateChangedAt,
          now,
          store,
          environment,
          userId,
          originalTransactionId,
          entitlementKey
        ]);
    _db.execute(
        'INSERT INTO store_entitlement_grants '
        '(store,environment,transaction_id,original_transaction_id,user_id,'
        'entitlement_key,status,expires_at,state_changed_at,updated_at) '
        'VALUES (?,?,?,?,?,?,?,?,?,?) '
        'ON CONFLICT(store,environment,transaction_id,entitlement_key) '
        'DO UPDATE SET original_transaction_id=excluded.original_transaction_id, '
        'status=excluded.status, expires_at=excluded.expires_at, '
        'state_changed_at=excluded.state_changed_at, updated_at=excluded.updated_at',
        [
          store,
          environment,
          transactionId,
          originalTransactionId,
          userId,
          entitlementKey,
          status,
          expiresAt,
          stateChangedAt,
          now
        ]);
    return true;
  }

  bool beginStoreEvent({
    required String store,
    required String environment,
    required String eventId,
    required String eventType,
    required String payloadHash,
    required String signedPayload,
    required int signedAt,
  }) {
    final rows = _db.select(
        'SELECT status, payload_hash FROM store_event_inbox '
        'WHERE store=? AND environment=? AND event_id=?',
        [store, environment, eventId]);
    if (rows.isNotEmpty) {
      if (rows.first['payload_hash'] != payloadHash) {
        throw StateError('Event ID payload mismatch');
      }
      if (rows.first['status'] == 'processed') return false;
      _db.execute(
          'UPDATE store_event_inbox SET attempts=attempts+1, '
          "status='processing', updated_at=? "
          'WHERE store=? AND environment=? AND event_id=?',
          [DateTime.now().millisecondsSinceEpoch, store, environment, eventId]);
      return true;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
        'INSERT INTO store_event_inbox '
        '(store,environment,event_id,event_type,payload_hash,signed_payload,'
        'signed_at,status,attempts,created_at,updated_at) '
        'VALUES (?,?,?,?,?,?,?,?,1,?,?)',
        [
          store,
          environment,
          eventId,
          eventType,
          payloadHash,
          signedPayload,
          signedAt,
          'processing',
          now,
          now
        ]);
    return true;
  }

  void completeStoreEvent({
    required String store,
    required String environment,
    required String eventId,
  }) {
    _db.execute(
        "UPDATE store_event_inbox SET status='processed', updated_at=? "
        'WHERE store=? AND environment=? AND event_id=?',
        [DateTime.now().millisecondsSinceEpoch, store, environment, eventId]);
  }

  // ---------------- Quota video (xem + nhập) ----------------

  int videoUsedSec(int userId, String periodKey) {
    final r = _db.select(
        'SELECT used_sec FROM video_usage WHERE user_id = ? AND period_key = ?',
        [userId, periodKey]);
    return r.isEmpty ? 0 : (r.first['used_sec'] as int);
  }

  void addVideoUsage(int userId, String periodKey, int sec) {
    _db.execute(
        'INSERT INTO video_usage (user_id, period_key, used_sec) VALUES (?,?,?) '
        'ON CONFLICT(user_id, period_key) DO UPDATE SET '
        'used_sec = used_sec + excluded.used_sec',
        [userId, periodKey, sec]);
  }

  int importCount(int userId, String dayKey) {
    final r = _db.select(
        'SELECT count FROM import_log WHERE user_id = ? AND day_key = ?',
        [userId, dayKey]);
    return r.isEmpty ? 0 : (r.first['count'] as int);
  }

  void addImport(int userId, String dayKey) {
    _db.execute(
        'INSERT INTO import_log (user_id, day_key, count) VALUES (?,?,1) '
        'ON CONFLICT(user_id, day_key) DO UPDATE SET count = count + 1',
        [userId, dayKey]);
  }

  // ---------------- Premium / hạn mức AI ----------------

  bool isPremiumNow(int userId, int nowMs) {
    final u = userById(userId);
    if (u == null) return false;
    return ((u['premium_until'] as int?) ?? 0) > nowMs;
  }

  void setPremiumUntil(int userId, int untilMs) {
    _db.execute(
        'UPDATE users SET premium_until = ? WHERE id = ?', [untilMs, userId]);
  }

  /// Cấp trial (set hạn + đánh dấu đã dùng). Trả false nếu user đã dùng trial.
  bool grantTrial(int userId, int untilMs) {
    final u = userById(userId);
    if (u == null) return false;
    if (((u['trial_used'] as int?) ?? 0) == 1) return false;
    _db.execute(
        'UPDATE users SET premium_until = ?, trial_used = 1 WHERE id = ?',
        [untilMs, userId]);
    return true;
  }

  int aiUsedSec(int userId, String periodKey) {
    final r = _db.select(
        'SELECT used_sec FROM ai_usage WHERE user_id = ? AND period_key = ?',
        [userId, periodKey]);
    return r.isEmpty ? 0 : (r.first['used_sec'] as int);
  }

  void addAiUsage(int userId, String periodKey, int sec) {
    _db.execute(
        'INSERT INTO ai_usage (user_id, period_key, used_sec) VALUES (?,?,?) '
        'ON CONFLICT(user_id, period_key) DO UPDATE SET '
        'used_sec = used_sec + excluded.used_sec',
        [userId, periodKey, sec]);
  }

  // ---------------- Admin: config ----------------

  Map<String, String> allConfig() {
    final r = _db.select('SELECT key, value FROM config');
    return {for (final row in r) row['key'] as String: row['value'] as String};
  }

  void setConfig(String key, String value) {
    _db.execute('INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)',
        [key, value]);
  }

  // ---------------- Admin: stats ----------------

  Map<String, dynamic> adminStats() {
    int count(String sql, [List<Object?> a = const []]) =>
        _db.select(sql, a).first.values.first as int;
    return {
      'users': count('SELECT COUNT(*) FROM users'),
      'admins': count("SELECT COUNT(*) FROM users WHERE role = 'admin'"),
      'premiumUsers': count('SELECT COUNT(DISTINCT user_id) FROM entitlements'),
      'videos': count('SELECT COUNT(*) FROM videos'),
      'userVideos':
          count('SELECT COUNT(*) FROM videos WHERE owner_user_id IS NOT NULL'),
      'vocab': count('SELECT COUNT(*) FROM vocab'),
      'translationsCached': count('SELECT COUNT(*) FROM translation_cache'),
      'studyDaysActive':
          count("SELECT COUNT(*) FROM progress WHERE last_study_day != ''"),
      'feedback': count('SELECT COUNT(*) FROM feedback'),
    };
  }

  /// Đăng nhập bằng nhà cung cấp (Google/Apple/Facebook...). Tìm theo
  /// provider+providerId, rồi theo email, nếu chưa có thì tạo mới. Trả về user.
  /// [emailVerified] = nhà cung cấp đã xác minh email. CHỈ khi đó mới gộp
  /// vào tài khoản email/mật khẩu trùng email (chống chiếm tài khoản).
  /// Tài khoản gắn với một danh tính (provider + providerId), nếu có.
  ///
  /// Đọc bảng MỚI trước, rồi mới tới hai cột cũ trên `users`. Người dùng đã
  /// đăng nhập social trước bản này có danh tính nằm ở cột cũ — không nhận ra
  /// họ thì bản vá này tự tạo ra đúng thứ nó đi sửa.
  int? userIdTheoDanhTinh(String provider, String providerId) {
    final m = _db.select(
        'SELECT user_id FROM user_identities WHERE provider = ? AND provider_id = ?',
        [provider, providerId]);
    if (m.isNotEmpty) return m.first['user_id'] as int;
    final cu = _db.select(
        'SELECT id FROM users WHERE provider = ? AND provider_id = ?',
        [provider, providerId]);
    return cu.isEmpty ? null : cu.first['id'] as int;
  }

  /// Gắn một danh tính vào tài khoản. Gắn lại cùng danh tính là không-làm-gì.
  void ganDanhTinh(int userId, String provider, String providerId) {
    _db.execute(
        'INSERT OR IGNORE INTO user_identities '
        '(provider, provider_id, user_id, created_at) VALUES (?,?,?,?)',
        [provider, providerId, userId, DateTime.now().millisecondsSinceEpoch]);
  }

  /// CHỈ dùng trong test: xoá bảng danh tính để kiểm đường lùi về cột cũ.
  void xoaBangDanhTinhChoTest() =>
      _db.execute('DELETE FROM user_identities');

  /// Nhận diện / tạo tài khoản từ một lượt đăng nhập social.
  ///
  /// Bản cũ làm `UPDATE users SET provider=?, provider_id=?` khi gộp theo
  /// email — tức là gắn nhà cung cấp thứ hai sẽ GỠ MẤT cái thứ nhất. Người
  /// dùng đăng nhập Apple hôm nay, Google ngày mai, Apple ngày kia: lần thứ ba
  /// không khớp gì nữa nên tạo TÀI KHOẢN MỚI, bỏ lại toàn bộ tiến độ, từ đã
  /// lưu, video riêng và QUYỀN ĐÃ MUA ở tài khoản cũ. Mất quyền đã mua là loại
  /// lỗi người dùng không tự sửa được và cũng không tha thứ.
  ///
  /// Nay một tài khoản giữ được NHIỀU danh tính cùng lúc.
  Map<String, dynamic> upsertSocial({
    required String provider,
    required String providerId,
    String? email,
    bool emailVerified = false,
  }) {
    final daCo = userIdTheoDanhTinh(provider, providerId);
    if (daCo != null) {
      ganDanhTinh(daCo, provider, providerId); // chép dữ liệu cũ sang bảng mới
      return userById(daCo)!;
    }

    // CHỈ tin email khi nhà cung cấp KHẲNG ĐỊNH đã xác minh. Không xác minh →
    // coi như không có email: vừa không gộp tài khoản, vừa KHÔNG ghi email đó
    // vào hồ sơ (nếu ghi, kẻ xấu chiếm được chỗ email của người khác).
    final trusted = emailVerified && email != null && email.isNotEmpty;

    if (trusted) {
      final existing = userByEmail(email);
      if (existing != null) {
        // Tài khoản đang bị khoá thì không cho gắn danh tính mới vào để mở lối.
        if ((existing['disabled'] as int? ?? 0) == 1) {
          return Map<String, dynamic>.from(existing);
        }
        // GẮN THÊM, không thay thế. Hai cột cũ trên `users` chỉ điền khi
        // còn trống, để dữ liệu cũ của người dùng khác không bị đè.
        final uid = existing['id'] as int;
        ganDanhTinh(uid, provider, providerId);
        if (((existing['provider'] as String?) ?? '').isEmpty) {
          _db.execute(
              'UPDATE users SET provider = ?, provider_id = ? WHERE id = ?',
              [provider, providerId, uid]);
        }
        return userById(uid)!;
      }
    }

    final finalEmail = trusted ? email : '${provider}_$providerId@xsgo.social';
    _db.execute(
      'INSERT INTO users (email, password, native_lang, level, provider, provider_id, created_at) VALUES (?,?,?,?,?,?,?)',
      [
        finalEmail,
        'social:$provider', // placeholder — không đăng nhập được bằng mật khẩu
        'vi',
        'N5',
        provider,
        providerId,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
    final id = _db.lastInsertRowId;
    _db.execute(
        'INSERT INTO progress (user_id, goal_words) VALUES (?, 10)', [id]);
    ganDanhTinh(id, provider, providerId);
    return userById(id)!;
  }

  // ---------------- Videos ----------------

  /// Video hiển thị cho 1 người dùng ở Khám phá: video CHÍNH THỨC (mọi người
  /// thấy) + video RIÊNG của chính họ. Ẩn (hidden) bị loại. userId null (khách
  /// chưa đăng nhập) → chỉ video chính thức.
  List<Map<String, dynamic>> videosFor(int? userId) {
    final r = _db.select(
        'SELECT id,title,channel,level,color,youtube_id,duration_ms,'
        'is_official,owner_user_id FROM videos '
        'WHERE hidden = 0 AND (is_official = 1 OR owner_user_id = ?) '
        'ORDER BY is_official DESC, id',
        [userId ?? -1]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Video riêng do học viên thêm: chỉ chính chủ được thấy trong mục Khám phá.
  /// Một cơ chế promote công khai sau này phải là hành động đặc quyền riêng;
  /// không suy diễn quyền công khai từ ngôn ngữ hoặc ownership.
  List<Map<String, dynamic>> communityVideos(int? userId,
      {String lang = 'vi'}) {
    final r = _db.select(
        'SELECT v.id,v.title,v.channel,v.level,v.color,v.youtube_id,'
        'v.duration_ms,v.is_official,v.owner_user_id,v.yt_title,v.yt_channel '
        'FROM videos v '
        'WHERE v.hidden = 0 AND v.is_official = 0 '
        'AND v.owner_user_id = ? '
        'ORDER BY v.id DESC',
        [userId ?? -1]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Ghi báo cáo 1 video. Khi số người báo (khác nhau) >= [threshold] thì TỰ ẨN
  /// video khỏi Khám phá (kiểm duyệt tự động). Trả true nếu vừa bị ẩn.
  /// Ghi 1 báo cáo. [countsToward] = false (khách chưa đăng nhập) vẫn LƯU báo
  /// cáo cho admin xem nhưng KHÔNG kích hoạt tự ẩn (chống 3 khách nặc danh ẩn
  /// sạch nội dung). Chỉ báo cáo của tài khoản đã đăng nhập mới tính ngưỡng.
  bool reportVideo(int videoId, int? reporterId, String reason,
      {int threshold = 3, bool countsToward = true}) {
    _db.execute(
        'INSERT OR IGNORE INTO video_reports '
        '(video_id, reporter_id, reason, created_at) VALUES (?,?,?,?)',
        [videoId, reporterId, reason, DateTime.now().millisecondsSinceEpoch]);
    if (!countsToward) return false;
    final c = _db.select(
        'SELECT COUNT(DISTINCT reporter_id) n '
        'FROM video_reports WHERE video_id = ? AND reporter_id IS NOT NULL',
        [videoId]).first['n'] as int;
    if (c >= threshold) {
      // Chỉ TỰ ẨN video cộng đồng — video chính thức bị báo cáo thì chờ admin
      // duyệt (chống 3 tài khoản rác ẩn sạch nội dung của app).
      _db.execute(
          'UPDATE videos SET hidden = 1 WHERE id = ? AND is_official = 0',
          [videoId]);
      return _db.updatedRows > 0;
    }
    return false;
  }

  /// Video cộng đồng đang bị báo cáo (cho admin duyệt/gỡ).
  List<Map<String, dynamic>> reportedVideos() {
    final r = _db.select('''
      SELECT v.id, v.title, v.channel, v.level, v.hidden, v.owner_user_id,
             COUNT(rp.id) AS reports, MAX(rp.created_at) AS last_report
      FROM video_reports rp JOIN videos v ON v.id = rp.video_id
      GROUP BY rp.video_id
      ORDER BY reports DESC, last_report DESC
    ''', const []);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  void blockUser(int userId, int blockedId) {
    _db.execute(
        'INSERT OR IGNORE INTO user_blocks (user_id, blocked_id, created_at) '
        'VALUES (?,?,?)',
        [userId, blockedId, DateTime.now().millisecondsSinceEpoch]);
  }

  void unblockUser(int userId, int blockedId) {
    _db.execute('DELETE FROM user_blocks WHERE user_id = ? AND blocked_id = ?',
        [userId, blockedId]);
  }

  // ---------------- Lịch sử xem ("Tiếp tục xem") ----------------

  /// Lịch sử xem của 1 user, mới nhất trước (tối đa 50).
  List<Map<String, dynamic>> watchHistory(int userId) {
    final r = _db.select(
        'SELECT vkey, video_id, youtube_id, title, channel, level, '
        'pos_ms, dur_ms, done, last_seen FROM watch_history '
        'WHERE user_id = ? ORDER BY last_seen DESC LIMIT 50',
        [userId]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Ghi/hợp nhất 1 mục lịch sử. Chỉ ghi đè khi last_seen mới >= bản đang có
  /// (tránh máy cũ đẩy dữ liệu lỗi thời lên).
  void watchUpsert(int userId, Map<String, dynamic> it) {
    _db.execute(
      'INSERT INTO watch_history '
      '(user_id, vkey, video_id, youtube_id, title, channel, level, '
      'pos_ms, dur_ms, done, last_seen) VALUES (?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(user_id, vkey) DO UPDATE SET '
      'video_id=excluded.video_id, youtube_id=excluded.youtube_id, '
      'title=excluded.title, channel=excluded.channel, level=excluded.level, '
      'pos_ms=excluded.pos_ms, dur_ms=excluded.dur_ms, done=excluded.done, '
      'last_seen=excluded.last_seen '
      'WHERE excluded.last_seen >= watch_history.last_seen',
      [
        userId,
        it['key'],
        it['videoId'],
        it['youtubeId'],
        it['title'] ?? '',
        it['channel'] ?? '',
        it['level'] ?? '',
        it['posMs'] ?? 0,
        it['durMs'] ?? 0,
        (it['done'] == true) ? 1 : 0,
        it['lastSeen'] ?? 0,
      ],
    );
  }

  /// Video CHÍNH THỨC cho trang quản trị. Video user tự thêm là RIÊNG TƯ (chỉ
  /// chủ thấy) → không cần admin kiểm duyệt, nên không liệt kê ở đây.
  List<Map<String, dynamic>> adminVideos({String? q}) {
    final hasQ = q != null && q.isNotEmpty;
    final where = hasQ ? 'AND v.title LIKE ?' : '';
    final args = <Object?>[];
    if (hasQ) args.add('%$q%');
    final r = _db.select('''
      SELECT v.id, v.title, v.channel, v.level, v.color, v.youtube_id,
             v.duration_ms, v.is_official, v.hidden,
             v.status, v.error_reason, v.subs_source,
             v.admin_pinned, v.admin_pin_order, v.published_at,
             v.word_timing_status, v.furigana_status,
             v.trans_vi_status, v.trans_id_status, v.trans_my_status, v.trans_ne_status,
             (SELECT COUNT(*) FROM sentences s WHERE s.video_id = v.id) sc,
             -- Đếm THẬT: bỏ câu giữ chỗ. `sc` một mình luôn > 0 vì mọi video
             -- đều được chèn sẵn một câu 「字幕はまだありません」, nên dùng `sc`
             -- làm phép "đã có phụ đề chưa" thì câu trả lời luôn là "rồi".
             (SELECT COUNT(*) FROM sentences s
                WHERE s.video_id = v.id AND s.text_jp <> '字幕はまだありません')
               > 0 hasRealSubs
      FROM videos v
      WHERE v.is_official = 1 $where
      -- Ghim trước, trong nhóm ghim thì theo thứ tự sếp kéo; còn lại giữ
      -- nguyên nếp cũ (mới nhất trước).
      ORDER BY v.admin_pinned DESC, v.admin_pin_order ASC, v.id DESC
    ''', args);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Read model phân trang cho management API. Đây vẫn đọc trực tiếp bảng
  /// canonical; không tạo catalog mirror hoặc authority thứ hai.
  List<Map<String, dynamic>> managementVideos({
    int? beforeId,
    int limit = 20,
    String? search,
    String? status,
    String? visibility,
    String? locale,
  }) {
    final where = <String>[];
    final args = <Object?>[];
    if (beforeId != null) {
      where.add('v.id < ?');
      args.add(beforeId);
    }
    if (search != null && search.isNotEmpty) {
      where.add('(v.title LIKE ? OR v.channel LIKE ? OR v.youtube_id LIKE ?)');
      final pattern = '%$search%';
      args.addAll([pattern, pattern, pattern]);
    }
    if (status != null && status.isNotEmpty) {
      final rawStatuses = switch (status) {
        'ADDED' => ['added'],
        'QUEUED' => ['pending', 'queued'],
        'PROCESSING' => ['processing'],
        'QA' => ['qa'],
        'READY_FOR_REVIEW' => ['completed', 'ready_for_review'],
        'PUBLISHED' => ['published'],
        'FAILED' => ['failed'],
        'REVIEW_REQUIRED' => ['review_required'],
        'HIDDEN' => ['hidden'],
        _ => <String>[],
      };
      if (rawStatuses.isEmpty) {
        where.add("LOWER(COALESCE(v.status, '')) NOT IN "
            "('added','pending','queued','processing','qa','completed',"
            "'ready_for_review','published','failed','review_required','hidden')");
      } else {
        where.add(
            'LOWER(v.status) IN (${List.filled(rawStatuses.length, '?').join(',')})');
        args.addAll(rawStatuses);
      }
    }
    const localeColumns = {
      'vi': 'trans_vi_status',
      'my': 'trans_my_status',
      'ne': 'trans_ne_status',
      'id': 'trans_id_status',
    };
    if (locale != null) {
      where.add(
          "LOWER(COALESCE(v.${localeColumns[locale]}, '')) IN ('completed','verified')");
    }
    switch (visibility) {
      case 'PRIVATE':
        where.add('v.is_official = 0 AND v.owner_user_id IS NOT NULL');
      case 'PUBLIC':
        where.add('v.is_official = 1 AND v.hidden = 0');
      case 'HIDDEN':
        where.add('v.hidden = 1');
    }
    final clause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    args.add(limit);
    final rows = _db.select('''
      SELECT v.id, v.title, v.channel, v.level, v.youtube_id, v.duration_ms,
             v.owner_user_id, v.is_official, v.hidden, v.status,
             v.error_reason, v.subs_source, v.word_timing_status,
             v.furigana_status, v.furigana_can, v.furigana_thieu,
             v.furigana_loai, v.trans_vi_status, v.trans_id_status,
             v.trans_my_status, v.trans_ne_status,
             (SELECT COUNT(*) FROM sentences s WHERE s.video_id = v.id) sc
      FROM videos v
      $clause
      ORDER BY v.id DESC
      LIMIT ?
    ''', args);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Map<String, String> managementLocaleCoverage() {
    const columns = {
      'vi': 'trans_vi_status',
      'my': 'trans_my_status',
      'ne': 'trans_ne_status',
      'id': 'trans_id_status',
    };
    return {
      for (final entry in columns.entries)
        entry.key: _managementLocaleAggregate(entry.value),
    };
  }

  String _managementLocaleAggregate(String column) {
    final rows =
        _db.select("SELECT LOWER(COALESCE($column, '')) state, COUNT(*) count "
            'FROM videos GROUP BY state');
    if (rows.isEmpty) return 'MISSING';
    final counts = {
      for (final row in rows) '${row['state']}': row['count'] as int,
    };
    if ((counts['failed'] ?? 0) > 0) return 'QA_FAILED';
    if ((counts['stale'] ?? 0) > 0) return 'STALE';
    final complete = (counts['completed'] ?? 0) + (counts['verified'] ?? 0);
    final total = counts.values.fold<int>(0, (sum, value) => sum + value);
    return complete == total && total > 0 ? 'COMPLETE' : 'MISSING';
  }

  Map<String, dynamic>? video(int id) {
    final r = _db.select('''
      SELECT v.*, 
             (SELECT COUNT(*) FROM sentences s WHERE s.video_id = v.id) sc
      FROM videos v WHERE id = ?
    ''', [id]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  /// Câu của một video, theo thứ tự. [sauOrd] cắt ngay trong SQL.
  ///
  /// Vì sao [sauOrd] phải ở đây chứ không lọc ở Dart: `/source` phân trang
  /// bằng `afterOrd`, và bản trước nạp TOÀN BỘ câu rồi mới bỏ qua trong vòng
  /// lặp. Video 574 có ~8.800 câu, worker quét 200 trang ⇒ 1,76 TRIỆU lần
  /// jsonDecode cho một lần quét.
  ///
  /// Máy chủ Dart chạy MỘT luồng, nên mỗi lượt gọi 2,5 giây khoá cứng cả tiến
  /// trình — `/health` lẫn mọi học viên đang mở app. Đo 14/9: 23% lượt kiểm
  /// `/health` hết giờ khi worker chạy, 0% khi worker dừng.
  ///
  /// Đây là O(n²) đội lốt phân trang: mỗi trang làm lại việc của mọi trang
  /// trước nó.
  List<Map<String, dynamic>> sentences(int videoId, {int? sauOrd}) {
    final r = sauOrd == null
        ? _db.select(
            'SELECT * FROM sentences WHERE video_id = ? ORDER BY ord',
            [videoId])
        : _db.select(
            'SELECT * FROM sentences WHERE video_id = ? AND ord > ? '
            'ORDER BY ord',
            [videoId, sauOrd]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  // Điều kiện SQL: bản dịch [lang] coi là CHƯA CÓ khi thiếu key, rỗng, hoặc là
  // placeholder lỗi dạng "[VI] …" (AI fail/mock cũ lỡ cache) → tự chữa cache hỏng.
  static const _pendingCond = '''
    COALESCE(json_extract(translations_json, '\$."' || ?1 || '"'), '') = ''
    OR json_extract(translations_json, '\$."' || ?1 || '"')
       LIKE '[' || UPPER(?1) || ']%'
  ''';

  /// Các câu CHƯA có bản dịch [lang] của video — chỉ lấy cột cần, lọc + phân
  /// trang ngay trong SQL (không quét cả bảng mỗi vòng dịch nền).
  List<Map<String, dynamic>> pendingSentences(
      int videoId, String lang, int limit) {
    final r = _db.select(
        'SELECT id, text_jp FROM sentences '
        'WHERE video_id = ?2 AND ($_pendingCond) ORDER BY ord LIMIT ?3',
        [lang, videoId, limit]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Số câu còn thiếu bản dịch [lang] của video.
  int pendingTranslationCount(int videoId, String lang) {
    final r = _db.select(
        'SELECT COUNT(*) c FROM sentences '
        'WHERE video_id = ?2 AND ($_pendingCond)',
        [lang, videoId]);
    return r.first['c'] as int;
  }

  /// Thay TOÀN BỘ phụ đề của 1 video bằng danh sách câu mới (admin soạn phụ đề).
  /// Mỗi phần tử: {startMs, endMs, textJp, tokens (List), words (List), vi}.
  /// Vá lại những câu BỊ MẤT, không đụng vào câu đang có. Trả về SỐ CÂU ĐÃ THÊM.
  ///
  /// Đối lập có chủ ý với [replaceVideoSentences]: hàm kia xoá sạch rồi chèn
  /// lại, hàm này chỉ chèn vào những `ord` còn trống. Không có nhánh UPDATE
  /// nào — nên nó KHÔNG THỂ làm mất dữ liệu, và điều đó đúng do cấu trúc chứ
  /// không do người gọi cẩn thận.
  ///
  /// Vì sao cần: ngày 2/9/2026 video 329 mất 1.181 câu cuối. Bản lưu đã nghiệm
  /// thu vẫn còn đủ, nhưng đường ghi duy nhất là "xoá rồi chèn" — lấy đuôi về
  /// thì mất 770 ô my/ne/id đã dịch của phần còn sống. Một bản lưu không khôi
  /// phục được mà không phải hy sinh dữ liệu khác thì gần như không phải bản lưu.
  ///
  /// Câu đang chạy luôn là chân lý: bản vá khác nội dung thì bản vá thua.
  int vaCauThieu(int videoId, List<Map<String, dynamic>> sents) {
    final daCo = {
      for (final r in _db.select(
          'SELECT ord FROM sentences WHERE video_id = ?', [videoId]))
        r['ord'] as int
    };
    var them = 0;
    for (var i = 0; i < sents.length; i++) {
      final s = sents[i];
      final ord = (s['ord'] as num?)?.toInt() ?? i;
      if (daCo.contains(ord)) continue;
      _db.execute(
        'INSERT INTO sentences (video_id, ord, start_ms, end_ms, text_jp, '
        'tokens_json, words_json, translations_json) VALUES (?,?,?,?,?,?,?,?)',
        [
          videoId,
          ord,
          s['startMs'],
          s['endMs'],
          s['textJp'],
          jsonEncode(s['tokens'] ?? const []),
          jsonEncode(s['words'] ?? const []),
          jsonEncode(s['translations'] is Map
              ? Map<String, dynamic>.from(s['translations'] as Map)
              : {'vi': (s['vi'] as String?) ?? ''}),
        ],
      );
      them++;
    }
    if (them > 0) capNhatDoPhuFurigana(videoId);
    return them;
  }

  /// Trần thời lượng (giây) cho video riêng, theo quyền đã mua.
  ///
  /// Trần do MÁY CHỦ quyết. Không tin thời lượng máy khách khai: đây là tài
  /// nguyên tính phí, và một con số client tự gửi thì sửa được bằng một dòng.
  ///
  /// BJT/Tokutei không mở quyền nhập video riêng — chúng bán nội dung khoá
  /// học, không bán hạn mức xử lý.
  static int tranThoiLuongGiay(Set<String> quyen) {
    if (quyen.contains('all_access_lifetime')) return 7200;
    if (quyen.contains('video_yearly')) return 3600;
    if (quyen.contains('video_monthly')) return 1800;
    return 0;
  }

  /// Cho chạy, từ chối, hay hoãn?
  ///
  /// YouTube oEmbed KHÔNG trả thời lượng, và đường lấy chính xác thì cần API
  /// trả tiền — `PAID_ALLOWED=false`. Nên trần này không chặn được lúc THÊM;
  /// nó chặn tại lúc thời lượng TRỞ NÊN BIẾT ĐƯỢC, khi máy phụ nạp nguồn về.
  ///
  /// Chưa biết thì HOÃN. Đoán "chắc ngắn" rồi cho chạy là cách một video bốn
  /// tiếng lọt vào hàng đợi miễn phí; đoán "chắc dài" rồi từ chối là cắt oan
  /// người đã trả tiền. Hoãn cho tới khi biết là câu trả lời duy nhất đúng.
  static QuyetDinhNhap quyetDinhThoiLuong(Set<String> quyen,
      {required int? giay, bool dangLive = false}) {
    final tran = tranThoiLuongGiay(quyen);
    if (tran <= 0) return QuyetDinhNhap.tuChoi;
    // Đang phát trực tiếp thì không có điểm kết thúc để mà đo.
    if (dangLive) return QuyetDinhNhap.tuChoi;
    if (giay == null || giay <= 0) return QuyetDinhNhap.hoan;
    return giay <= tran ? QuyetDinhNhap.choChay : QuyetDinhNhap.tuChoi;
  }

  /// Có được phép THAY phụ đề của video này bằng `incoming` không?
  ///
  /// null = cho ghi. Chuỗi = LÝ DO TỪ CHỐI (đưa thẳng cho người đọc).
  ///
  /// `replaceVideoSentences` XOÁ sạch rồi chèn lại, nên một lượt tải caption
  /// bị cụt sẽ nuốt luôn phần đuôi đang tốt. Đây là lưới duy nhất chặn việc đó.
  ///
  /// Bản đầu chỉ chặn khi bản mới DƯỚI 50% bản đang có. Ngưỡng ấy sinh ra để
  /// chặn ca "nguồn trả về 2 câu", và nó không bảo vệ được video dài: ngày
  /// 2/9/2026 video 329 (anime 24 tập) tụt 8.967 → 7.786 câu — mất 1.181 câu
  /// LIỀN MẠCH ở cuối. 86,8% thì lọt qua cả ba lằn ranh, và hơn một nghìn câu
  /// biến mất không một dòng log. Cổng nghiệm thu backup phát hiện, một ngày sau.
  ///
  /// Luật bây giờ: **tải lại cùng một video thì phải ra bằng hoặc nhiều hơn.**
  /// Ngắn đi chỉ tha khi lệch đủ nhỏ để coi là dao động của bộ ngắt câu —
  /// tối đa [_soCauLechThaDuoc] câu VÀ tối đa [_tyLeLechThaDuoc]. Video càng
  /// dài, tỷ lệ càng không nói lên điều gì; số câu mất mới là số câu mất.
  ///
  /// Chặn nhầm thì chỉ tốn một lượt tải lại. Cho lọt thì mất dữ liệu vĩnh viễn.
  static const _soCauLechThaDuoc = 10;
  static const _tyLeLechThaDuoc = 0.02;

  String? tuChoiThayPhuDe(int videoId, List<Map<String, dynamic>> incoming) {
    bool giuCho(String t) => t.contains(kSubPlaceholder);
    final moi = incoming
        .map((s) => ((s['textJp'] as String?) ?? '').trim())
        .where((t) => t.isNotEmpty && !giuCho(t))
        .length;
    if (moi == 0) return 'nguồn không trả về câu phụ đề thật nào';

    final cu = sentences(videoId)
        .where((r) => !giuCho((r['text_jp'] as String?) ?? ''))
        .toList();
    if (cu.isEmpty) return null; // chưa có gì để mất → cho ghi

    final mat = cu.length - moi;
    if (mat > 0 &&
        (mat > _soCauLechThaDuoc || mat > cu.length * _tyLeLechThaDuoc)) {
      return 'phụ đề mới NGẮN HƠN bản đang có: ${cu.length} → $moi câu '
          '(mất $mat) — nghi nguồn tải cụt, giữ nguyên bản cũ';
    }

    // Ít câu nhưng dài, hoặc đủ câu nhưng toàn câu cụt: soi thêm tổng thời
    // lượng lời nói, không chỉ đếm đầu câu.
    int tong(Iterable<Map<String, dynamic>> xs, String a, String b) {
      var t = 0;
      for (final x in xs) {
        final s0 = (x[a] as num?)?.toInt() ?? 0;
        final s1 = (x[b] as num?)?.toInt() ?? 0;
        if (s1 > s0) t += s1 - s0;
      }
      return t;
    }

    final gioMoi = tong(incoming, 'startMs', 'endMs');
    final gioCu = tong(cu.map((e) => e.cast<String, dynamic>()), 'start_ms', 'end_ms');
    if (gioCu > 0 && gioMoi < gioCu * 0.5) {
      return 'độ phủ thời lượng tụt mạnh: ${gioCu ~/ 1000}s → '
          '${gioMoi ~/ 1000}s (dưới 50%)';
    }
    return null;
  }

  void replaceVideoSentences(int videoId, List<Map<String, dynamic>> sents) {
    // Giữ DẤU VẾT QA qua lượt thay câu. Route furigana gọi hàm này để gắn
    // ruby, và nếu không giữ thì mọi ô đã qua bộ kiểm bỗng thành 'không đo
    // được' — cổng xuất bản chặn video đã dịch xong. Gặp thật ở video 301.
    final qaCu = {
      for (final r in _db.select(
          'SELECT ord, validated_json FROM sentences WHERE video_id = ?',
          [videoId]))
        r['ord'] as int: (r['validated_json'] as String?) ?? '{}'
    };
    _db.execute('DELETE FROM sentences WHERE video_id = ?', [videoId]);
    var ord = 0;
    for (final s in sents) {
      _db.execute(
        'INSERT INTO sentences (video_id, ord, start_ms, end_ms, text_jp, tokens_json, words_json, translations_json) VALUES (?,?,?,?,?,?,?,?)',
        [
          videoId,
          ord++,
          s['startMs'],
          s['endMs'],
          s['textJp'],
          jsonEncode(s['tokens'] ?? const []),
          jsonEncode(s['words'] ?? const []),
          // Giữ ĐỦ 4 ngôn ngữ nếu caller gửi map `translations`; caller cũ chỉ
          // gửi `vi` thì vẫn chạy y như trước (tương thích ngược).
          jsonEncode(s['translations'] is Map
              ? Map<String, dynamic>.from(s['translations'] as Map)
              : {'vi': (s['vi'] as String?) ?? ''}),
        ],
      );
    }
  

    for (final e in qaCu.entries) {
      if (e.value == '{}') continue;
      _db.execute(
          'UPDATE sentences SET validated_json = ? WHERE video_id = ? AND ord = ?',
          [e.value, videoId, e.key]);
    }
    // Token vừa đổi ⇒ độ phủ furigana vừa đổi. Tính lại NGAY, tại đúng chỗ
    // dữ liệu thay đổi: bản sao độ phủ mà cũ đi thì nó lại thành một cái nhãn
    // nói dối nữa, đúng thứ vừa phải đi vá.
    capNhatDoPhuFurigana(videoId);
  }


  /// Cập nhật token/mốc-từ của ĐÚNG những câu vừa được gắn ruby.
  ///
  /// Thay cho `replaceVideoSentences` ở đường furigana. Hai lý do, cả hai đều
  /// quan trọng:
  ///
  ///  1. **An toàn.** `replaceVideoSentences` XOÁ rồi CHÈN LẠI toàn bộ câu của
  ///     video, và phải tự tay chép `validated_json` sang bản mới. Đúng chỗ đó
  ///     đã làm mất dấu vết QA của video 301 (§91). Ở đây không xoá dòng nào,
  ///     nên `translations_json` và `validated_json` không cần được "giữ" —
  ///     chúng không bị đụng tới, theo cấu trúc chứ không theo cẩn thận.
  ///
  ///  2. **Chi phí.** Video 329 có 8.967 câu và thiếu 7.788. Vá nó theo lối
  ///     ghi-đè-cả-video là ~278.000 lượt chèn dòng cho một việc chỉ cần sửa
  ///     7.788. Máy chủ có 512MB và một isolate — học viên đang xem bài phải
  ///     chờ theo.
  ///
  /// Trả về số dòng THẬT SỰ được cập nhật.
  int capNhatTokenCau(int videoId, Map<int, Map<String, dynamic>> theoOrd) {
    if (theoOrd.isEmpty) return 0;
    var n = 0;
    _db.execute('BEGIN IMMEDIATE');
    try {
      for (final e in theoOrd.entries) {
        _db.execute(
            'UPDATE sentences SET tokens_json = ?, words_json = ? '
            'WHERE video_id = ? AND ord = ?',
            [
              jsonEncode(e.value['tokens'] ?? const []),
              jsonEncode(e.value['words'] ?? const []),
              videoId,
              e.key
            ]);
        n += _db.updatedRows;
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    capNhatDoPhuFurigana(videoId);
    return n;
  }

  /// Gộp bản dịch worker gửi kèm vào câu, KHÔNG đụng ngôn ngữ không gửi.
  int gopBanDichTheoOrd(int videoId, Map<int, Map<String, String>> theoOrd) {
    if (theoOrd.isEmpty) return 0;
    var n = 0;
    for (final e in theoOrd.entries) {
      final r = _db.select(
          'SELECT translations_json FROM sentences '
          'WHERE video_id = ? AND ord = ?',
          [videoId, e.key]);
      if (r.isEmpty) continue;
      final m = _map(r.first['translations_json'] as String?);
      var doi = false;
      e.value.forEach((k, v) {
        if ((m[k] as String?) != v) {
          m[k] = v;
          doi = true;
        }
      });
      if (!doi) continue;
      _db.execute(
          'UPDATE sentences SET translations_json = ? '
          'WHERE video_id = ? AND ord = ?',
          [jsonEncode(m), videoId, e.key]);
      n++;
    }
    return n;
  }

  /// Lưu bản dịch đã sinh cho một câu (cache theo ngôn ngữ).
  void cacheTranslation(int sentenceId, String lang, String text) {
    final r = _db.select(
        'SELECT translations_json FROM sentences WHERE id = ?', [sentenceId]);
    if (r.isEmpty) return;
    final map = Map<String, dynamic>.from(
        jsonDecode(r.first['translations_json'] as String) as Map);
    map[lang] = text;
    _db.execute('UPDATE sentences SET translations_json = ? WHERE id = ?',
        [jsonEncode(map), sentenceId]);
  }

  /// HOÃN một việc: trả về hàng đợi mà KHÔNG tính là một lần thử.
  ///
  /// Khác `failVideoJob` ở đúng chỗ quan trọng nhất: hết hạn mức miễn phí
  /// không phải là hỏng việc. Mỗi lần nhận việc `attempt` tăng 1 và
  /// `max_attempts` là 3 — nếu ba lần chờ hạn mức cũng bị tính, thì một video
  /// dài (phải chia nhiều ngày) chắc chắn chết dù chẳng có gì sai cả.
  ///
  /// Nên ở đây trả lại đúng lượt mà `claimVideoJob` vừa cộng vào, và KHÔNG
  /// đặt `completed_at` — việc chưa xong, chỉ đang chờ.
  /// Mã lý do HOÃN được phép. Tách rõ vì gộp hết vào một mã là lỗi
  /// production 1/9: Admin hiện "CHỜ QUOTA" cho 64 video trong khi 7/8 nhà
  /// đang rảnh — sếp nhìn nhãn đó thì kết luận phải chờ hạn mức, còn việc thật
  /// sự cần làm là đổi nhà.
  static const kMaHoan = {
    // Đã xác nhận MỌI nhà miễn phí hợp lệ đều đang hết lượt / bị giới hạn nhịp.
    'WAIT_FOR_FREE_QUOTA',
    // Nhà trả 5xx / timeout / lỗi mạng tạm thời. KHÔNG phải hết hạn mức.
    'PROVIDER_TEMPORARY_ERROR',
    // Nhà trả JSON hỏng hoặc schema không dùng được.
    'PROVIDER_BAD_RESPONSE',
    // Đã dịch được một phần nhưng chưa đủ tiếng bắt buộc.
    'TRANSLATION_INCOMPLETE',
    // Việc bị giữ lease nhưng không thuộc lượt chạy này.
    'WAIT_FOR_RETRY',
  };

  bool hoanVideoJob(int id,
      {required String worker,
      String? ly_do,
      String maLoi = 'WAIT_FOR_FREE_QUOTA'}) {
    if (!kMaHoan.contains(maLoi)) {
      throw ArgumentError('mã hoãn lạ: $maLoi');
    }
    final job = videoJob(id);
    if (job == null ||
        job['status'] != 'PROCESSING' ||
        job['lease_owner'] != worker) {
      return false;
    }
    _db.execute(
        'UPDATE video_jobs SET status = ?, lease_owner = NULL, '
        'lease_expires_at = NULL, attempt = MAX(0, attempt - 1), '
        'luot_khong_tien = luot_khong_tien + 1, '
        'error_code = ?, last_error = ?, updated_at = ? WHERE id = ?',
        ['PENDING', maLoi, ly_do, _now(), id]);
    return true;
  }

  /// BỐN khái niệm locale — cố ý là BỐN danh sách, không phải một.
  ///
  /// Gộp chúng lại là lỗi đã đo được 2/9: `_supportedLangs` dùng chung cho cả
  /// UI lẫn dịch, nên người dùng si/bn/fil bị coi là "không hỗ trợ" và bị ép
  /// ngầm về tiếng Việt.

  /// (A) Locale SẢN PHẨM — ngôn ngữ UI/hồ sơ của người dùng. Bảy.
  ///
  /// CỐ Ý không thu theo lần 27/9. Đây là cửa NHẬN mã ngôn ngữ hồ sơ: thu nó
  /// xuống bốn thì `locHopLe('si')` trả null, và người đã chọn සිංහල bị coi là
  /// mã lạ — đúng lỗi đã đo 2/9 mà cả tệp test `locale_nguon_su_that_test`
  /// dựng lên để chặn. Bảng chuỗi UI si/bn/fil vẫn phủ 100%, nên nhận rộng ở
  /// đây không tốn gì, mà lại là thứ giữ cho việc MỞ LẠI chỉ là một dòng.
  static const kLocaleSanPham = [
    'vi', 'my', 'ne', 'id', 'si', 'bn', 'fil',
  ];

  /// (C) Locale mà CỔNG XUẤT BẢN ĐÒI. **Bốn.**
  ///
  /// Đây là "phải có đủ mới được đưa ra cho học viên", KHÔNG phải "được đem đi
  /// dịch" — hai chuyện khác nhau, xem (E).
  ///
  /// Thêm si/bn/fil vào ĐÂY là đóng băng toàn bộ việc xuất bản: cả 231 video
  /// lập tức vướng `DICH_THIEU:si/bn/fil` cho tới khi dịch xong cả thư viện.
  static const kTiengDangBat = ['vi', 'my', 'ne', 'id'];

  /// (E) Locale ĐƯỢC ĐEM ĐI DỊCH. **Bảy** từ 4/9/2026 theo lệnh sếp.
  ///
  /// Tách khỏi (C) có chủ ý. Gộp hai thứ này lại thì "bật thêm một tiếng" đồng
  /// nghĩa với "chặn xuất bản cho tới khi tiếng đó xong cả kho" — không ai muốn
  /// thế, và cũng không ai nhận ra cho tới lúc nhìn số.
  ///
  /// si/bn/fil TẮT HẲN lần hai — 27/9/2026, sếp: "7 ngôn ngữ lâu quá".
  ///
  /// Lần bật 4/9 có kèm cảnh báo ngay tại dòng này: "không nhà nào được chứng
  /// nhận cho ba tiếng này, nên sản lượng sẽ rất thấp". Số đo 23 ngày sau
  /// (bản sao KNOWN_GOOD 26/9, 91.570 câu) cho thấy cái giá thật:
  ///
  ///   còn thiếu 4 tiếng:  5.191 ô
  ///   còn thiếu 7 tiếng: 38.035 ô   ⇒ si/bn/fil = **86%** phần còn lại
  ///   139 video còn treo, trong đó **47** đã xong cả bốn tiếng chính và chỉ
  ///   treo vì ba tiếng này
  ///
  /// Nên thu không phải là bỏ ba thị trường: là thôi bắt bốn thị trường ĐANG
  /// MỞ trả giá cho ba thị trường CHƯA mở.
  ///
  /// `_kTiengPhatViec` trong `job_queue.dart` đi theo đây, nên đây là điểm duy
  /// nhất quyết định hàng đợi phát ra tiếng nào. Mở lại = sửa đúng dòng này.
  static const kTiengDich = [
    'vi', 'my', 'ne', 'id',
  ];

  /// (D) Locale dịch video RIÊNG của Premium.
  ///
  /// Danh sách RIÊNG có chủ ý: mở video riêng cho một tiếng là quyết định
  /// khác với mở video công khai, và người trả tiền cho Video Premium mà
  /// không nhập được video bằng tiếng mình là một lời hứa hụt.
  ///
  /// 27/9/2026 — thu về BỐN, theo `kTiengDich`.
  ///
  /// Ngày 5/9 chỗ này mở bảy với lý do: "chờ một bản dịch ĐANG TỚI thì khác
  /// hẳn với bị chặn ở cửa". Lý do đó đúng — nhưng chỉ khi bản dịch thật sự
  /// đang tới. Sau khi `kTiengDich` về bốn thì với si/bn/fil nó KHÔNG còn tới,
  /// nên nhận video vào là để người ta chờ một thứ đã dừng. Bị chặn ở cửa mà
  /// biết lý do còn hơn chờ vô hạn mà không ai nói.
  static const kLocaleVideoRieng = [
    'vi', 'my', 'ne', 'id',
  ];

  /// Locale hợp lệ thì trả về NGUYÊN, lạ thì trả `null`.
  ///
  /// KHÔNG ép về `'vi'`. Chỗ gọi phải tự quyết định làm gì với `null` — ép ngầm
  /// nghĩa là người Sri Lanka chọn සිංහල rồi nhận tiếng Việt mà không ai biết.
  static String? locHopLe(String? l) =>
      (l != null && kLocaleSanPham.contains(l)) ? l : null;

  /// Video RIÊNG có dịch được sang tiếng này chưa.
  static bool videoRiengDichDuoc(String? l) =>
      l != null && kLocaleVideoRieng.contains(l);

  /// Ngôn ngữ hồ sơ của người dùng — NGUỒN SỰ THẬT phía máy chủ.
  String? localeCuaNguoiDung(int userId) =>
      locHopLe(userById(userId)?['native_lang'] as String?);

  /// Khoá cache bản dịch — PHẢI gồm cả ngôn ngữ đích.
  ///
  /// Thiếu ngôn ngữ trong khoá thì bản dịch tiếng Miến sẽ được tái dùng cho
  /// người dùng tiếng Indonesia.
  String khoaCacheDich(String sourceHash, String locale) =>
      '$sourceHash::$locale';

  /// Bao nhiêu lượt KHÔNG TIẾN thì một việc bị coi là CHẾT và mất ưu tiên.
  ///
  /// Chọn từ SỐ ĐO, không phải từ cảm giác. Phân bố trên production 27/9 là
  /// hai cực rõ rệt, không có vùng giữa:
  ///
  ///   việc còn dịch được : luot_khong_tien = 0
  ///   việc đã chết       : luot_khong_tien = 863–864
  ///
  /// Nên giá trị chính xác không nhạy — bất cứ số nào trong khoảng rộng đó đều
  /// phân loại đúng. Lấy 50 vì hai ràng buộc ngược chiều:
  ///
  ///   • đủ CAO để một đợt hết hạn mức miễn phí hay dính 429 không hạ oan một
  ///     việc đang lành (bộ đếm cũng tăng trong những lượt đó)
  ///   • đủ THẤP để việc chết nhường chỗ trong vòng khoảng một giờ chạy, chứ
  ///     không phải sau 864 lượt như đã xảy ra
  ///
  /// Hạ oan cũng không gây hại lâu: trong lúc hết hạn mức thì KHÔNG việc nào
  /// tiến được, nên thứ tự lúc đó không quyết định gì; và lượt tiến đầu tiên
  /// sau đó đưa bộ đếm về 0, ưu tiên trở lại ngay.
  static const kNguongViecChet = 50;

  /// Video đủ điều kiện xếp hàng dịch, GẦN XONG đứng trước.
  ///
  /// Ba điều kiện, giống hệt cửa admin — bộ xếp lịch tự động không được lỏng
  /// tay hơn con người:
  ///   • có phụ đề THẬT (không phải câu giữ chỗ)
  ///   • còn thiếu ít nhất một tiếng ĐANG BẬT
  ///   • chưa có việc nào còn sống
  ///
  /// Sắp theo số ô còn thiếu tăng dần: video gần hoàn chỉnh lên trước thì mỗi
  /// giờ hạn mức miễn phí đổi được nhiều video HOÀN CHỈNH nhất (§3).
  List<Map<String, dynamic>> videoCanDich({int gioiHan = 20}) {
    // Xếp hàng theo (E) — tiếng ĐƯỢC ĐEM ĐI DỊCH, không phải (C) tiếng cổng
    // xuất bản đòi. Dùng (C) ở đây thì video thiếu si/bn/fil không bao giờ vào
    // hàng, và ba tiếng đó vĩnh viễn không có ai dịch.
    final dk = kTiengDich
        .map((l) =>
            "SUM(CASE WHEN COALESCE(json_extract(s.translations_json, "
            "'\$.\"$l\"'), '') = '' THEN 1 ELSE 0 END)")
        .join(' + ');
    final r = _db.select(
        'SELECT v.id, v.title, ($dk) thieu, COUNT(s.id) so_cau '
        'FROM videos v JOIN sentences s ON s.video_id = v.id '
        'WHERE s.text_jp <> ?1 '
        // CÙNG ĐIỀU KIỆN với cửa `/source` (`Db.coChuDeDich`). Thiếu vế này,
        // bộ xếp lịch đếm cả những câu KHÔNG CÓ CHỮ NHẬT — `Ok！`,
        // `Thankyousomuchforwatching`, `HowHaveYouBeenjaan` — là "thiếu bản
        // dịch", trong khi `/source` không bao giờ phát chúng ra.
        //
        // Hậu quả đo được trên production 2/9: video 429/362/356 đã dịch xong
        // (93/93, 223/223, 226/226 đủ bốn tiếng) vẫn bị xếp hàng lại mỗi 5
        // phút. Và vì sắp GẦN-XONG-TRƯỚC với trần 20 việc/vòng, mấy video "thiếu
        // vài ô rác" đó luôn đứng đầu hàng, CHẶN CHỖ của video 247 đang cần
        // ~5.580 ô. Đường dịch quay vòng vô ích, 160 video đứng im.
        //
        // Đây là cùng một loại lỗi với vụ furigana: HAI CHỖ TÍNH CÙNG MỘT THỨ
        // THEO HAI CÁCH.
        "  AND s.text_jp GLOB '$_globNhat' "
        '  AND NOT EXISTS (SELECT 1 FROM video_jobs j '
        "                  WHERE j.video_id = v.id AND j.status IN $_jobAlive) "
        'GROUP BY v.id HAVING thieu > 0 '
        'ORDER BY thieu ASC, v.id ASC LIMIT ?2',
        [kSubPlaceholder, gioiHan]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// Tự xếp hàng dịch cho các video đủ điều kiện. Trả số việc VỪA tạo.
  int tuXepHangDich({int gioiHan = 20}) {
    var n = 0;
    for (final v in videoCanDich(gioiHan: gioiHan)) {
      final id = v['id'] as int;
      if (videoJobDangSong(id) != null) continue;
      final ct = (video(id)?['is_official'] as int? ?? 0) == 1;
      enqueueVideoJob(id, priority: ct ? 10 : 0);
      n++;
    }
    return n;
  }


  // ---------------- ĐỘ PHỦ FURIGANA — NGUỒN SỰ THẬT DUY NHẤT ----------------
  //
  // Trước bản này có NĂM chỗ tự trả lời câu hỏi "video đã có furigana chưa",
  // và cả năm đều hỏi sai câu: chúng hỏi *có ruby nào không* thay vì *có đủ
  // ruby không*. Hậu quả đo được ngày 1/9: 72 video mang nhãn FURIGANA_READY
  // trong khi thiếu 23.197 câu — một câu có ruby là đủ để cả video được coi là
  // xong.
  //
  // Nay chỉ còn MỘT hàm. Cửa `pending`, route ghi, trạng thái video, cổng xuất
  // bản và giao diện admin đều gọi nó. Không có chỗ nào tự tính lại.

  /// Cổng xuất bản có đòi ĐỦ furigana chưa, hay chỉ đòi "có ruby nào đó".
  ///
  /// Mặc định TẮT. Bật lên là siết cổng, và siết trước khi backlog tự vá xong
  /// thì hàng loạt video rơi sang `needs_attention` — nên nó phải là một cú
  /// gạt công tắc có người chịu trách nhiệm, không đi kèm bản deploy nào.
  static bool _congFuriganaChat() =>
      (Platform.environment['FURIGANA_STRICT_GATE'] ?? '').trim() == '1';

  /// Câu này có chữ Hán không — tức có CẦN ruby không.
  ///
  /// Câu thuần kana KHÔNG bao giờ tính là thiếu furigana: không có gì để chú.
  static bool canRuby(String s) => RegExp(r'[一-鿿㐀-䶿]').hasMatch(s);

  /// Token này đòi reading mà đang bỏ trống?
  static bool _tokenThieuReading(Map t) =>
      canRuby((t['surface'] as String?) ?? '') &&
      ((t['reading'] as String?) ?? '').trim().isEmpty;

  /// Token của một câu. Câu chưa từng được tách ⇒ coi cả câu là MỘT token.
  ///
  /// Bỏ qua chỗ này thì câu chưa xử lý bao giờ lại đếm thành "không thiếu" —
  /// `[].any(...)` là false, nên câu trắng trơn trông y hệt câu hoàn hảo.
  static List<Map<String, dynamic>> _tokenCua(Map<String, dynamic> s) {
    final raw = jsonDecode((s['tokens_json'] as String?) ?? '[]');
    final ts = raw is List
        ? [
            for (final x in raw)
              if (x is Map) Map<String, dynamic>.from(x)
          ]
        : <Map<String, dynamic>>[];
    if (ts.isNotEmpty) return ts;
    return [
      {'surface': (s['text_jp'] as String?) ?? ''}
    ];
  }

  /// ĐỘ PHỦ FURIGANA THẬT của một video, đọc từ `tokens_json`.
  ///
  /// `loai` là một trong FURIGANA_COMPLETE / _PARTIAL / _MISSING /
  /// _NOT_APPLICABLE. Nó được TÍNH, không bao giờ được đọc từ cột
  /// `furigana_status` — cột đó là nhãn, và nhãn đã nói dối ba lần.
  ({
    String loai,
    int cauNguon,
    int can,
    int duPhu,
    int thieu,
    int coBatKy,
    int tokenCan,
    int tokenThieu,
    double tyLe,
  }) doPhuFurigana(int videoId) {
    var cauNguon = 0, can = 0, duPhu = 0, thieu = 0, coBatKy = 0;
    var tokenCan = 0, tokenThieu = 0;
    for (final s in sentences(videoId)) {
      final jp = (s['text_jp'] as String?) ?? '';
      if (jp == kSubPlaceholder) continue;
      cauNguon++;
      final ts = _tokenCua(s);
      if (ts.any((t) => ((t['reading'] as String?) ?? '').trim().isNotEmpty)) {
        coBatKy++;
      }
      if (!canRuby(jp)) continue; // thuần kana ⇒ không đòi gì
      can++;
      var thieuTok = 0;
      for (final t in ts) {
        if (!canRuby((t['surface'] as String?) ?? '')) continue;
        tokenCan++;
        if (_tokenThieuReading(t)) {
          tokenThieu++;
          thieuTok++;
        }
      }
      if (thieuTok > 0) {
        thieu++;
      } else {
        duPhu++;
      }
    }
    final loai = can == 0
        ? 'FURIGANA_NOT_APPLICABLE'
        : thieu == 0
            ? 'FURIGANA_COMPLETE'
            : coBatKy == 0
                ? 'FURIGANA_MISSING'
                : 'FURIGANA_PARTIAL';
    return (
      loai: loai,
      cauNguon: cauNguon,
      can: can,
      duPhu: duPhu,
      thieu: thieu,
      coBatKy: coBatKy,
      tokenCan: tokenCan,
      tokenThieu: tokenThieu,
      tyLe: can == 0 ? 1.0 : duPhu / can,
    );
  }

  /// Độ phủ ĐẠT = được phép mang nhãn READY, và được qua cổng xuất bản.
  static bool phuDat(String loai) =>
      loai == 'FURIGANA_COMPLETE' || loai == 'FURIGANA_NOT_APPLICABLE';

  /// Đúng những câu CÒN THIẾU reading, để worker chỉ làm lại phần thiếu.
  ///
  /// Video 247 thiếu 1.439/1.916 câu: gửi lại cả video là làm lại 477 câu đã
  /// đúng, và mở thêm một cửa cho lỗi ghi đè mà không đổi lấy điều gì.
  List<Map<String, dynamic>> cauCanFurigana(int videoId, {int gioiHan = 5000}) {
    final ra = <Map<String, dynamic>>[];
    for (final s in sentences(videoId)) {
      final jp = (s['text_jp'] as String?) ?? '';
      if (jp == kSubPlaceholder || !canRuby(jp)) continue;
      if (!_tokenCua(s).any(_tokenThieuReading)) continue;
      ra.add({'ord': s['ord'], 'jp': jp});
      if (ra.length >= gioiHan) break;
    }
    return ra;
  }

  /// Nhãn `furigana_status` ĐÚNG theo dữ liệu hiện tại.
  ///
  /// Máy chủ TÍNH nhãn này; không client hay worker nào được gán nó. Đó là bản
  /// vá then chốt: sau nó, một nhãn xanh giả không dựng được từ bất kỳ đường
  /// nào — kể cả đường mà lượt ghi trả về `updated: 0`.
  String nhanFuriganaTheoDuLieu(int videoId) =>
      phuDat(doPhuFurigana(videoId).loai)
          ? 'FURIGANA_READY'
          : 'FURIGANA_PENDING';

  /// Tính lại độ phủ, ghi nhãn VÀ bản sao độ phủ. Trả về kết quả vừa tính.
  ///
  /// Đây là chỗ DUY NHẤT ghi `furigana_status` / `furigana_can` /
  /// `furigana_thieu` / `furigana_loai`. Mọi nơi khác — trang admin, cổng xuất
  /// bản, cửa `pending` — đọc lại kết quả của nó chứ không tự đếm.
  ({String loai, int can, int thieu, String nhan}) capNhatDoPhuFurigana(
      int videoId) {
    final p = doPhuFurigana(videoId);
    final nhan = phuDat(p.loai) ? 'FURIGANA_READY' : 'FURIGANA_PENDING';
    _db.execute(
        'UPDATE videos SET furigana_status = ?, furigana_can = ?, '
        '       furigana_thieu = ?, furigana_loai = ? WHERE id = ?',
        [nhan, p.can, p.thieu, p.loai, videoId]);
    return (loai: p.loai, can: p.can, thieu: p.thieu, nhan: nhan);
  }

  /// Ghi lại nhãn cho ĐÚNG dữ liệu. Trả về nhãn vừa đặt.
  String dongBoNhanFurigana(int videoId) => capNhatDoPhuFurigana(videoId).nhan;

  /// Video còn THIẾU furigana theo DỮ LIỆU — không theo nhãn.
  ///
  /// RC-4 (kiểm toán 1/9): bản cũ lọc `furigana_status NOT IN (READY,
  /// PROCESSING, FAILED)`, nên cửa này trả về 29 video trong khi dữ liệu nói
  /// 103 — bỏ sót 74. Hai video FAILED (14.788 câu, 32% backlog) bị khoá vĩnh
  /// viễn vì hỏng đúng một lần.
  ///
  /// Nay chỉ hỏi một câu: **còn câu nào thiếu reading không**. Nhãn không
  /// tham gia quyết định, chỉ [tranLuot] chặn vòng lặp vô hạn khi một video
  /// hỏng thật.
  ///
  /// Sắp GẦN-XONG-TRƯỚC: mỗi lượt worker chạy dứt điểm được nhiều video hoàn
  /// chỉnh nhất, thay vì rải mỏng trên nhiều video dở dang.
  List<Map<String, dynamic>> videoCanGanFurigana(
      {int gioiHan = 10, int tranLuot = 3}) {
    // LỌC bằng BẢN SAO độ phủ, ĐO lại bằng hàm thật chỉ cho những video sắp
    // trả về. Đọc hết 89.000 câu ở mỗi lượt hỏi hàng chờ là không dùng được:
    // worker hỏi mỗi 120 giây, và máy chủ chỉ có một isolate — quét cả kho ở
    // đó là chặn luôn đường học viên xem bài.
    //
    // Bản sao do `capNhatDoPhuFurigana` ghi và chỉ nó ghi, nên vẫn là cùng một
    // nguồn sự thật; `furigana_loai IS NULL` = CHƯA ĐO BAO GIỜ, và chưa đo thì
    // phải đo, không được đoán là xong.
    final rows = _db.select(
        'SELECT v.id, v.title, v.furigana_status, v.furigana_loai, '
        '       COALESCE(v.furigana_thieu, 0) AS thieuCu, '
        '       COALESCE(v.furigana_attempts, 0) AS luot '
        'FROM videos v '
        'WHERE EXISTS (SELECT 1 FROM sentences s '
        '              WHERE s.video_id = v.id AND s.text_jp <> ?1) '
        "  AND COALESCE(v.furigana_status, '') <> 'FURIGANA_PROCESSING' "
        '  AND COALESCE(v.furigana_attempts, 0) < ?2 '
        '  AND (v.furigana_loai IS NULL '
        "       OR v.furigana_loai NOT IN ('FURIGANA_COMPLETE', "
        "                                  'FURIGANA_NOT_APPLICABLE')) "
        // Gần-xong-trước: mỗi lượt worker dứt điểm được nhiều video hoàn chỉnh
        // nhất, thay vì rải mỏng trên nhiều video dở dang. Video chưa đo bao
        // giờ lên trước — không biết thì phải đi xem.
        'ORDER BY (v.furigana_loai IS NULL) DESC, thieuCu ASC, v.id DESC '
        'LIMIT ?3',
        [kSubPlaceholder, tranLuot, gioiHan]);
    final ra = <Map<String, dynamic>>[];
    for (final row in rows) {
      final vid = row['id'] as int;
      // ĐO LẠI cho đúng trước khi giao việc: bản sao có thể cũ, và giao một
      // video đã đủ ruby là đốt công máy nhà cho việc không tồn tại.
      final p = capNhatDoPhuFurigana(vid);
      if (phuDat(p.loai)) continue;
      ra.add({
        ...Map<String, dynamic>.from(row),
        'can': p.can,
        'thieu': p.thieu,
        'loai': p.loai,
      });
    }
    return ra;
  }

  /// TỰ XUẤT BẢN những video đã CHỜ DUYỆT và qua cổng cứng. Trả số vừa publish.
  ///
  /// Chỉ nhìn tới job ở `READY_FOR_REVIEW` — tức đã qua cổng hoàn thành của
  /// máy chủ. Sạch thì publish; không sạch thì chuyển `needs_attention` kèm
  /// ĐÚNG danh sách lý do, để sếp biết phải sửa gì thay vì mò.
  ///
  /// Không có chế độ "cứ publish đi": mọi lý do trượt đều chặn.
  /// [gioiHan] là trần SỐ LƯỢT PUBLISH mỗi vòng, KHÔNG phải số job được soi.
  ///
  /// Bản đầu đặt `LIMIT gioiHan` ngay trong câu truy vấn, và điều đó làm kẹt
  /// đầu hàng: job trượt cổng KHÔNG rời khỏi `READY_FOR_REVIEW` (chỉ trạng
  /// thái VIDEO đổi sang `needs_attention`), nên vòng sau lại lấy đúng mấy
  /// job hỏng ấy. Đo được trên production 3/9: 34 job chờ duyệt, 11 job ĐẦU
  /// đều trượt, job sạch đầu tiên ở vị trí 12 — 17 video sạch đứng im vô hạn
  /// trong khi máy chủ chạy đủ mọi vòng 7 phút.
  ///
  /// Soi một job chỉ là một lượt tính cổng; publish mới là việc cần dè chừng.
  /// Nên trần đặt ở publish, còn lượt soi chỉ chặn trên bằng [tranSoi] để một
  /// hàng đợi phình to không biến vòng này thành lượt quét toàn bảng.
  int tuXuatBan({int gioiHan = 10, int tranSoi = 200}) {
    var n = 0;
    final cho = _db.select(
        "SELECT id, video_id FROM video_jobs WHERE status = 'READY_FOR_REVIEW' "
        'ORDER BY id ASC LIMIT ?',
        [tranSoi]);
    for (final j in cho) {
      if (n >= gioiHan) break;
      final vid = j['video_id'] as int;
      final r = congXuatBan(vid);
      // "Đã publish rồi" KHÔNG phải hỏng — nó nghĩa là job này THỪA.
      //
      // Đo trên production 3/9: 13 video đang phục vụ học viên bị ghi
      // `needs_attention` với lý do "Cổng xuất bản chưa đạt: DA_PUBLISH", vì
      // mỗi video có hai job và mã cũ coi MỌI lý do trượt là hỏng. Gắn nhãn
      // hỏng lên một video đang chạy tốt là đúng loại nhãn nói dối mà cả dự án
      // này đi sửa.
      //
      // Cho job thừa rời hàng (nếu không nó chặn chỗ mãi mãi) và KHÔNG đụng
      // tới trạng thái video.
      if (!r.ok && r.thieu.length == 1 && r.thieu.first == 'DA_PUBLISH') {
        _db.execute(
            "UPDATE video_jobs SET status = 'PUBLISHED', updated_at = ? "
            'WHERE id = ?',
            [_now(), j['id']]);
        // Gỡ luôn nhãn SAI mà bản cũ đã lỡ ghi. Sửa mã để không ghi thêm là
        // chưa đủ: nhãn đã ghi vẫn nói dối cho tới khi có người gỡ, và không
        // ai đi gỡ tay 13 cái. Chỉ gỡ khi DA_PUBLISH là lý do DUY NHẤT —
        // video hỏng thật vẫn phải mang nhãn hỏng.
        final v = video(vid);
        final ly = (v?['error_reason'] as String?) ?? '';
        if (v?['status'] == 'needs_attention' &&
            ly.contains('DA_PUBLISH') &&
            !ly.contains('THIEU') &&
            !ly.contains('CHEP_NGUYEN') &&
            !ly.contains('MOC_THOI_GIAN') &&
            !ly.contains('VIEC_HONG')) {
          updateVideoStatus(vid, status: 'completed', errorReason: '');
        }
        continue;
      }
      if (!r.ok) {
        updateVideoStatus(vid,
            status: 'needs_attention',
            errorReason: 'Cổng xuất bản chưa đạt: ${r.thieu.join(', ')}');
        // Ghi ra nhật ký luôn: cổng chặn mà chỉ ghi vào DB thì muốn biết lý do
        // phải có quyền admin — trong khi đây đúng là lúc cần nhìn thấy nhất.
        stdout.writeln('AUTO_PUBLISH_BLOCKED '
            '{"videoId":$vid,"thieu":${jsonEncode(r.thieu)}}');
        continue;
      }
      if (publishVideoJob(j['id'] as int)) n++;
    }
    return n;
  }

  /// Lỗi này là YouTube CHẶN NGUỒN, hay video hỏng thật?
  ///
  /// Phân biệt quyết định số phận công việc: bị chặn thì máy ở nhà làm được
  /// (đã chứng minh — cùng video đó lấy được 554 câu từ máy cá nhân), còn video
  /// bị xoá/riêng tư thì máy nào cũng chịu.
  ///
  /// Bằng chứng production 30/8: Fly nhận `Sign in to confirm you're not a
  /// bot` cho MỌI video, cả đường caption lẫn đường tải audio.
  static bool laChanNguon(String loi) {
    final l = loi.toLowerCase();
    // Nhãn do CHÍNH máy chủ ghi khi yt-dlp chạy xong mà không ra tệp nào.
    // Ở production đó luôn là bị chặn IP — nhưng kể cả khi video hỏng thật thì
    // vẫn nên đưa cho máy nhà thử MỘT lần: chỉ máy nhà mới phân biệt được dứt
    // khoát, và nó báo `permanent` nếu đúng là hỏng.
    //
    // Bỏ sót chỗ này khiến bộ chuyển việc tìm thấy 0 video: lý do lỗi là câu
    // tiếng Việt, không chứa chuỗi yt-dlp gốc nào.
    if (l.contains('source_unavailable')) return true;
    return l.contains("not a bot") ||
        l.contains('sign in to confirm') ||
        l.contains('403') ||
        l.contains('forbidden') ||
        l.contains('too many requests') ||
        l.contains('429');
  }

  /// Chuyển video sang CHỜ MÁY NHÀ lấy nguồn.
  ///
  /// Không phải `failed`: chẳng có gì hỏng cả, chỉ là Fly không vào được
  /// YouTube. Đánh `failed` thì video nằm im vĩnh viễn và sếp phải bấm lại
  /// từng cái — đúng thứ zero-touch phải bỏ.
  void datChoNguonLocal(int videoId, String lyDo) => updateVideoStatus(videoId,
      status: 'waiting_local_source',
      errorReason: 'SOURCE_UNAVAILABLE (chờ máy nhà): $lyDo');

  /// Máy nhà cũng chịu, và chịu VĨNH VIỄN (video bị xoá, riêng tư...).
  /// Worker máy nhà báo còn sống + đang làm gì.
  void ghiNhipMayNha(String workerId, String trangThai, {String? ghiChu}) =>
      _db.execute(
          'INSERT INTO home_worker (worker_id, trang_thai, ghi_chu, nhip_cuoi) '
          'VALUES (?,?,?,?) ON CONFLICT(worker_id) DO UPDATE SET '
          'trang_thai = excluded.trang_thai, ghi_chu = excluded.ghi_chu, '
          'nhip_cuoi = excluded.nhip_cuoi',
          [workerId, trangThai, ghiChu, _now()]);

  /// Đẩy lùi nhịp cuối — mô phỏng "worker chết đột ngột" trong test.
  void epNhipMayNhaCu(String workerId, int giayTruoc) => _db.execute(
      'UPDATE home_worker SET nhip_cuoi = ? WHERE worker_id = ?',
      [_now() - giayTruoc * 1000, workerId]);

  /// Trạng thái máy nhà + số việc còn trong từng hàng chờ.
  ///
  /// ONLINE/OFFLINE suy ra từ ĐỒNG HỒ, không tin vào chữ đã ghi: worker chết
  /// đột ngột không kịp ghi OFFLINE, và một chữ "ONLINE" cũ là thông tin sai
  /// nguy hiểm hơn không có thông tin.
  Map<String, dynamic> trangThaiMayNha({int hetHanGiay = 120}) {
    final now = _now();
    final may = [
      for (final r in _db.select(
          'SELECT * FROM home_worker ORDER BY nhip_cuoi DESC LIMIT 10'))
        {
          'workerId': r['worker_id'],
          'trangThai': (now - (r['nhip_cuoi'] as int)) > hetHanGiay * 1000
              ? 'OFFLINE'
              : r['trang_thai'],
          'ghiChu': r['ghi_chu'],
          'nhipCuoi': r['nhip_cuoi'],
          'giayTruoc': ((now - (r['nhip_cuoi'] as int)) / 1000).round(),
        }
    ];
    return {
      'may': may,
      'hangCho': {
        'caption': videoCanLayNguonLocal(gioiHan: 1000).length,
        'asr': videoCanAsr(gioiHan: 1000).length,
        'dangThue': _db.select(
            'SELECT COUNT(*) n FROM videos WHERE nguon_lease_den > ?',
            [now]).first['n'],
      },
    };
  }

  /// Gắn token cho một câu — dùng trong test và công cụ.
  void setSentenceTokens(int sentenceId, List<Map<String, dynamic>> tokens) =>
      _db.execute('UPDATE sentences SET tokens_json = ? WHERE id = ?',
          [jsonEncode(tokens), sentenceId]);

  /// Bật/tắt xuất bản. Gỡ publish đưa video ra khỏi MỌI mục công khai ngay.
  void datXuatBan(int videoId, bool xuatBan) => _db.execute(
      xuatBan
          ? 'UPDATE videos SET published_at = COALESCE(published_at, ?) WHERE id = ?'
          : 'UPDATE videos SET published_at = NULL WHERE id = ?',
      xuatBan ? [_now(), videoId] : [videoId]);

  /// Cờ mục Trang chủ. Mỗi cờ ĐỘC LẬP — đặt cờ này không được xoá cờ kia.
  ///
  /// Video RIÊNG của học viên KHÔNG bao giờ nhận cờ nào: đưa nó lên trang chủ
  /// là rò dữ liệu của người khác, và một lượt bấm nhầm ở Admin không được
  /// làm nổi chuyện đó.
  void datMucTrangChu(int videoId,
      {bool? featured, bool? anime, bool? discovery}) {
    final sets = <String>[];
    final args = <Object?>[];
    for (final e in {
      'is_featured': featured,
      'is_anime': anime,
      'is_discovery': discovery,
    }.entries) {
      if (e.value != null) {
        sets.add('${e.key} = ?');
        args.add(e.value! ? 1 : 0);
      }
    }
    if (sets.isEmpty) return;
    args.add(videoId);
    _db.execute(
        'UPDATE videos SET ${sets.join(', ')} '
        'WHERE id = ? AND is_official = 1 AND owner_user_id IS NULL',
        args);
  }

  /// Đặt mốc xuất bản — dùng trong test và công cụ.
  void danhDauDaXuatBan(int videoId) => _db.execute(
      'UPDATE videos SET published_at = COALESCE(published_at, ?) WHERE id = ?',
      [_now(), videoId]);

  /// Chữ Nhật trong SQL — PHẢI khớp `coChuDeDich`. Đo được: GLOB của SQLite
  /// hiểu dải ký tự Unicode, nên hai bên cho cùng kết quả và ta gộp được phép
  /// đếm vào MỘT câu truy vấn thay vì lặp trong Dart cho từng video.
  static const _globNhat = '*[぀-ゟ゠-ヿ一-鿿]*';

  /// TOÀN CẢNH điều hành cho Admin > Video — mỗi video một dòng, mọi con số
  /// SUY RA TỪ DỮ LIỆU SỐNG.
  ///
  /// Vì sao không đọc nhãn: đã quá nhiều lần nhãn nói dối — FURIGANA_READY mà
  /// 0 dòng ruby, waiting_local_source dù nguồn đã có, completed mà chỉ có câu
  /// giữ chỗ, QA xanh mà validated_json trống. Nhãn chỉ được tin ở chỗ nó LÀ
  /// sự thật, ví dụ `published_at`.
  ///
  /// MỘT truy vấn gộp cho mọi video, không lặp từng cái: 500 video mà mỗi
  /// video một truy vấn thì Admin mở trên iPhone sẽ đứng.
  /// [chuSoHuu] khác null ⇒ trả video RIÊNG của đúng người đó thay vì video
  /// chính thức. Dùng cho thẻ "Video của tôi": học viên phải thấy mình đang
  /// chờ gì, và trạng thái ấy suy từ DỮ LIỆU chứ không từ nhãn `videos.status`
  /// — chính nhãn ấy từng nói dối 119 video là đã xong.
  ///
  /// Lọc theo chủ nằm NGAY TRONG câu truy vấn, không lọc sau: lọc sau là chỗ
  /// dữ liệu người khác đã kịp đi qua bộ nhớ rồi mới bị bỏ.
  List<Map<String, dynamic>> opsVideos(
      {String? q, int? gioiHan, int? boQua, int? chuSoHuu}) {
    final dk = <String>[
      if (chuSoHuu == null)
        'v.is_official = 1'
      else
        'v.owner_user_id = ${chuSoHuu.toInt()}'
    ];
    final args = <Object?>[kSubPlaceholder];
    if (q != null && q.trim().isNotEmpty) {
      final t = q.trim();
      dk.add('(v.title LIKE ?2 OR v.youtube_id LIKE ?2 '
          'OR CAST(v.id AS TEXT) = ?3)');
      args..add('%$t%')..add(t);
    }
    String demDich(String l) =>
        'SUM(CASE WHEN s.text_jp <> ?1 AND s.text_jp GLOB \'$_globNhat\' '
        'AND COALESCE(json_extract(s.translations_json, \'\$."$l"\'), \'\') <> \'\' '
        'THEN 1 ELSE 0 END)';
    String demQa(String l) =>
        'SUM(CASE WHEN s.text_jp <> ?1 AND s.text_jp GLOB \'$_globNhat\' '
        'AND COALESCE(json_extract(s.validated_json, \'\$."$l"\'), \'\') <> \'\' '
        'THEN 1 ELSE 0 END)';
    String demChep(String l) =>
        'SUM(CASE WHEN s.text_jp <> ?1 '
        'AND json_extract(s.translations_json, \'\$."$l"\') = s.text_jp '
        'THEN 1 ELSE 0 END)';

    final rows = _db.select(
        'SELECT v.id, v.title, v.channel, v.level, v.youtube_id, v.status, '
        '       v.error_reason, v.published_at, v.hidden, '
        '       v.admin_pinned, v.admin_pin_order, '
        // Cờ mục Trang chủ + metadata: Admin cần ĐỌC được trước khi sửa.
        '       v.is_featured, v.is_anime, v.is_discovery, v.is_official, '
        '       v.description, v.category, v.topic, v.tags, '
        '       v.furigana_status, v.word_timing_status, v.subs_source, '
        '       v.furigana_can, v.furigana_thieu, v.furigana_loai, '
        '       v.furigana_error, v.furigana_attempts, '
        '       v.nguon_lease_den, v.nguon_lease_owner, '
        '       COUNT(s.id) tongCau, '
        '       SUM(CASE WHEN s.text_jp <> ?1 THEN 1 ELSE 0 END) cauThat, '
        '       COUNT(DISTINCT s.ord) ordKhac, '
        '       SUM(CASE WHEN s.text_jp <> ?1 '
        '           AND s.text_jp GLOB \'$_globNhat\' THEN 1 ELSE 0 END) cauCanDich, '
        '       SUM(CASE WHEN s.text_jp <> ?1 AND s.text_jp GLOB \'$_globNhat\' '
        '           AND s.tokens_json LIKE \'%"reading":"_%\' '
        '           THEN 1 ELSE 0 END) coRuby, '
        '       SUM(CASE WHEN s.text_jp <> ?1 '
        '           AND COALESCE(s.end_ms,0) <= COALESCE(s.start_ms,0) '
        '           THEN 1 ELSE 0 END) mocSai, '
        // Đếm đủ BẢY tiếng — `kTiengDich`, không phải `kTiengDangBat`.
        //
        // Bảng này báo TIẾN ĐỘ DỊCH, nên phải theo danh sách (E) "đem đi
        // dịch". Trước đây nó lấy (C) "cổng xuất bản đòi" — nên Admin chỉ
        // thấy vi/my/ne/id và si/bn/fil vô hình, dù worker vẫn đang dịch
        // chúng và chúng chiếm phần lớn khối lượng còn lại.
        //
        // KHÔNG đổi `kTiengDangBat` sang bảy: nó là cổng xuất bản, và thêm
        // si/bn/fil vào đó sẽ đóng băng cả 231 video cho tới khi ba tiếng mới
        // dịch xong cả thư viện. Hai danh sách tách nhau có chủ ý.
        '       ${kTiengDich.map((l) => "${demDich(l)} d$l").join(', ')}, '
        '       ${kTiengDich.map((l) => "${demQa(l)} q$l").join(', ')}, '
        '       ${kTiengDich.map((l) => "${demChep(l)} c$l").join(', ')} '
        'FROM videos v LEFT JOIN sentences s ON s.video_id = v.id '
        'WHERE ${dk.join(' AND ')} '
        'GROUP BY v.id '
        'ORDER BY v.admin_pinned DESC, v.admin_pin_order ASC, v.id DESC '
        '${gioiHan != null ? 'LIMIT $gioiHan OFFSET ${boQua ?? 0}' : ''}',
        args);

    // Việc dịch còn sống + lượt ghi gần nhất (nhà nào đã dịch) — hai truy vấn
    // NHỎ cho cả danh sách, không phải một truy vấn cho mỗi video.
    final viec = <int, Map<String, dynamic>>{};
    for (final j in _db.select(
        'SELECT video_id, id, status, stage, attempt, error_code, last_error, '
        'updated_at FROM video_jobs '
        "WHERE status IN ('PENDING','PROCESSING','QA','READY_FOR_REVIEW','FAILED')")) {
      viec[j['video_id'] as int] = Map<String, dynamic>.from(j);
    }
    final nha = <int, Map<String, dynamic>>{};
    for (final r in _db.select(
        'SELECT video_id, provider, model, MAX(created_at) t '
        'FROM translation_submissions GROUP BY video_id')) {
      nha[r['video_id'] as int] = Map<String, dynamic>.from(r);
    }

    // Cùng điều kiện với cổng xuất bản (`videoCoViecHongThat`). Bản trước đọc
    // trạng thái của MỘT việc trong `viec` — vừa bỏ sót việc hỏng cũ (Admin
    // ghi "Hoàn thiện" cho video cổng thật đang chặn), vừa phụ thuộc thứ tự
    // dòng trả về.
    final hong = _videoCoViecHongThat();
    final now = _now();
    return [
      for (final r in rows)
        _motDongOps(Map<String, dynamic>.from(r), viec, nha, now, hong)
    ];
  }

  Map<String, dynamic> _motDongOps(
      Map<String, dynamic> r,
      Map<int, Map<String, dynamic>> viec,
      Map<int, Map<String, dynamic>> nha,
      int now,
      Set<int> hong) {
    final id = r['id'] as int;
    final cauThat = (r['cauThat'] as int?) ?? 0;
    final canDich = (r['cauCanDich'] as int?) ?? 0;
    final coRuby = (r['coRuby'] as int?) ?? 0;
    // Độ phủ furigana lấy từ BẢN SAO do `capNhatDoPhuFurigana` ghi — cùng con
    // số mà cổng xuất bản và cửa `pending` dùng. Chưa đo lần nào ⇒ null ⇒ giao
    // diện phải nói "chưa đo", không được đoán là xong.
    final fCan = r['furigana_can'] as int?;
    final fThieu = r['furigana_thieu'] as int?;
    final fLoai = r['furigana_loai'] as String?;
    final ly = ((r['error_reason'] as String?) ?? '').trim();
    final st = (r['status'] as String?) ?? '';
    final j = viec[id];

    final oDaDich = {
      for (final l in kTiengDich) l: (r['d$l'] as int?) ?? 0,
    };
    final oQa = {
      for (final l in kTiengDich) l: (r['q$l'] as int?) ?? 0,
    };
    final chep = kTiengDich.fold<int>(
        0, (n, l) => n + ((r['c$l'] as int?) ?? 0));

    // --- nguồn: DỮ LIỆU trước, nhãn chỉ dùng để phân biệt KIỂU chờ ---
    final String nguon;
    if (cauThat > 0) {
      nguon = 'CAPTION_READY';
    } else if (ly.startsWith('SOURCE_PERMANENT')) {
      nguon = 'SOURCE_PERMANENT';
    } else if (ly.startsWith('NEEDS_ASR')) {
      nguon = ((r['nguon_lease_den'] as int?) ?? 0) > now
          ? 'ASR_PROCESSING'
          : 'NEEDS_ASR';
    } else {
      nguon = 'WAITING_LOCAL_WORKER';
    }

    // --- cổng xuất bản, dựng lại từ chính các con số trên ---
    final chan = <String>[];
    if ((st != 'completed' && st != 'needs_attention') ||
        ((r['hidden'] as int?) ?? 0) == 1) {
      chan.add('TRANG_THAI_VIDEO');
    }
    if (r['published_at'] != null) chan.add('DA_PUBLISH');
    if (cauThat == 0) {
      chan.add('PHU_DE');
    } else {
      if ((r['ordKhac'] as int?) != (r['tongCau'] as int?)) {
        chan.add('ORD_TRUNG');
      }
      // Cùng luật với `congXuatBan`: mặc định chỉ chặn khi ruby rỗng hoàn
      // toàn; bật `FURIGANA_STRICT_GATE` thì đòi ĐỦ. Hai chỗ phải nói y hệt
      // nhau, nếu không màn hình sếp nhìn sẽ khác quyết định thật.
      if (_congFuriganaChat()) {
        if (fLoai == null || !phuDat(fLoai)) {
          chan.add('FURIGANA_THIEU:${fThieu ?? '?'}');
        }
      } else if (coRuby == 0) {
        chan.add('FURIGANA_RONG');
      }
      if (((r['mocSai'] as int?) ?? 0) > 0) chan.add('MOC_THOI_GIAN');
      if (chep > 0) chan.add('CHEP_NGUYEN');
      for (final l in kTiengDangBat) {
        // Hai phép kiểm ĐỘC LẬP, không phải if/else: cổng thật báo cả hai khi
        // thiếu bản dịch (thiếu dịch thì đương nhiên cũng thiếu dấu QA). Dùng
        // `else if` ở đây làm danh sách chặn của Admin ngắn hơn danh sách
        // chặn THẬT — tức con số sếp nhìn khác con số quyết định xuất bản.
        if (oDaDich[l]! < canDich) chan.add('DICH_THIEU:$l');
        if (oQa[l]! < canDich) chan.add('QA_THIEU:$l');
      }
    }
    final hongThat = hong.contains(id);
    if (hongThat) chan.add('VIEC_HONG');

    // --- nhóm lớn. Thứ tự xét = thứ tự sếp cần nhìn thấy ---
    final String nhom;
    if (r['published_at'] != null) {
      nhom = 'DA_PUBLISH';
    } else if (chan.isEmpty) {
      nhom = 'HOAN_THIEN';
    } else if (nguon == 'SOURCE_PERMANENT') {
      nhom = 'CAN_XU_LY';
    } else if (nguon == 'NEEDS_ASR' || nguon == 'ASR_PROCESSING') {
      nhom = 'CHO_ASR';
    } else if (cauThat == 0) {
      nhom = 'CHO_NGUON';
    } else if (j != null && j['status'] == 'PROCESSING') {
      nhom = 'DANG_DICH';
    } else if (j != null && j['error_code'] == 'WAIT_FOR_FREE_QUOTA') {
      nhom = 'CHO_QUOTA';
    } else if (j != null &&
        (j['error_code'] == 'PROVIDER_TEMPORARY_ERROR' ||
            j['error_code'] == 'PROVIDER_BAD_RESPONSE')) {
      // Nhà lỗi TẠM: hệ tự đổi nhà ở lượt sau, sếp không phải làm gì.
      nhom = 'NHA_LOI_TAM';
    } else if (j != null && j['error_code'] == 'TRANSLATION_INCOMPLETE') {
      nhom = 'DANG_XU_LY';
    } else if (hongThat ||
        st == 'failed' ||
        chan.every((c) => c.startsWith('QA_THIEU'))) {
      nhom = 'CAN_XU_LY';
    } else {
      nhom = 'DANG_XU_LY';
    }

    final oThieu = kTiengDangBat.fold<int>(
        0, (a, l) => a + (canDich - oDaDich[l]!).clamp(0, canDich));

    return {
      'id': id,
      'title': r['title'],
      'channel': r['channel'],
      'level': r['level'],
      'youtubeId': r['youtube_id'],
      'pinned': ((r['admin_pinned'] as int?) ?? 0) == 1,
      'pinOrder': r['admin_pin_order'],
      // Ba cờ mục Trang chủ, để Admin BIẾT video đang nằm ở mục nào trước khi
      // bấm. Một công tắc không đọc được trạng thái thì bấm là đoán.
      'featured': ((r['is_featured'] as int?) ?? 0) == 1,
      'anime': ((r['is_anime'] as int?) ?? 0) == 1,
      'discovery': ((r['is_discovery'] as int?) ?? 0) == 1,
      'description': r['description'],
      'category': r['category'],
      'topic': r['topic'],
      'tags': r['tags'],
      'official': ((r['is_official'] as int?) ?? 0) == 1,
      'hidden': ((r['hidden'] as int?) ?? 0) == 1,
      'nhom': nhom,
      'nguon': nguon,
      'lyDoNgan': ly.isEmpty ? null : ly.split('\n').first,
      'publishedAt': r['published_at'],
      'tongCau': r['tongCau'],
      'cauThat': cauThat,
      'cauCanDich': canDich,
      'oDaDich': oDaDich,
      'oQa': oQa,
      'oThieu': oThieu,
      'qaDat': oQa.values.fold<int>(0, (a, b) => a + b),
      'qaCan': canDich * kTiengDangBat.length,
      // Con số THẬT cho giao diện: "294/428 · còn 134", không phải một chip
      // xanh/cam. `furiganaCan == null` nghĩa là CHƯA ĐO, và giao diện phải
      // nói đúng thế thay vì đoán.
      'furiganaCo': coRuby,
      'furiganaCan': fCan,
      'furiganaDuPhu': fCan == null || fThieu == null ? null : fCan - fThieu,
      'furiganaThieu': fThieu,
      'furiganaLoai': fLoai,
      'furiganaLoi': r['furigana_error'],
      'furiganaLuotHong': r['furigana_attempts'],
      'furiganaXong': fLoai != null && phuDat(fLoai),
      'congXuatBan': chan,
      'viec': j == null
          ? null
          : {
              'jobId': j['id'],
              'status': j['status'],
              'stage': j['stage'],
              'attempt': j['attempt'],
              'maLoi': j['error_code'],
              'lyDo': j['last_error'],
              'capNhat': j['updated_at'],
            },
      'nhaGanNhat': nha[id] == null
          ? null
          : {
              'provider': nha[id]!['provider'],
              'model': nha[id]!['model'],
              'luc': nha[id]!['t'],
            },
    };
  }

  /// Đếm theo nhóm — mỗi video thuộc ĐÚNG một nhóm, nên cộng lại bằng tổng.
  ///
  /// Nhận sẵn danh sách để KHỎI quét lần hai: một lượt quét 500 video mất
  /// ~300ms, và cửa Admin cần cả danh sách lẫn bảng đếm — quét hai lần là trả
  /// giá gấp đôi cho cùng một sự thật.
  Map<String, dynamic> opsTomTat([List<Map<String, dynamic>>? sanCo]) {
    final ds = sanCo ?? opsVideos();
    final d = <String, int>{
      'dangXuLy': 0, 'dangDich': 0, 'choQuota': 0, 'nhaLoiTam': 0,
      'choNguon': 0, 'choAsr': 0, 'canXuLy': 0, 'hoanThien': 0,
      'daPublish': 0,
    };
    const ten = {
      'DANG_XU_LY': 'dangXuLy',
      'DANG_DICH': 'dangDich',
      'CHO_QUOTA': 'choQuota',
      'NHA_LOI_TAM': 'nhaLoiTam',
      'CHO_NGUON': 'choNguon',
      'CHO_ASR': 'choAsr',
      'CAN_XU_LY': 'canXuLy',
      'HOAN_THIEN': 'hoanThien',
      'DA_PUBLISH': 'daPublish',
    };
    for (final v in ds) {
      final k = ten[v['nhom']]!;
      d[k] = d[k]! + 1;
    }
    return {
      'tong': ds.length,
      ...d,
      'daGhim': ds.where((v) => v['pinned'] == true).length,
    };
  }

  /// Chạy một câu SELECT thô — chỉ dùng cho công cụ đo và test.
  List<Map<String, dynamic>> raw(String sql, [List<Object?> args = const []]) =>
      _db.select(sql, args).map((r) => Map<String, dynamic>.from(r)).toList();

  /// Đưa một ô vào diện CÁCH LY (bản dịch trượt bộ kiểm).
  ///
  /// Tách ra thành hàm để test dựng được tình huống mà không phải đi qua cả
  /// đường backfill — và để chỗ nào cần cách ly một ô cũng gọi cùng một chỗ.
  void batOCachLy({
    required int videoId,
    required int sentenceId,
    required String locale,
    required String textSha,
    required List<String> reasons,
    required String validatorVersion,
  }) =>
      _db.execute(
          'INSERT OR REPLACE INTO translation_qa_quarantine '
          '(sentence_id, locale, video_id, text_sha, reasons, '
          ' validator_version, attempts, created_at) VALUES (?,?,?,?,?,?,'
          ' COALESCE((SELECT attempts FROM translation_qa_quarantine '
          '           WHERE sentence_id = ?1 AND locale = ?2), 0), ?)',
          [sentenceId, locale, videoId, textSha, reasons.join(' · '),
           validatorVersion, _now()]);

  int tongCachLy() =>
      _db.select('SELECT COUNT(*) n FROM translation_qa_quarantine')
          .first['n'] as int;

  int soCachLyMoCoi() => _db.select(
      'SELECT COUNT(*) n FROM translation_qa_quarantine q '
      'WHERE NOT EXISTS (SELECT 1 FROM sentences s WHERE s.id = q.sentence_id)'
      ).first['n'] as int;

  Map<String, dynamic>? oCachLyCua(int sentenceId, String locale) {
    final r = _db.select(
        'SELECT * FROM translation_qa_quarantine '
        'WHERE sentence_id = ? AND locale = ?', [sentenceId, locale]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  /// Nối lại những dòng cách ly MỒ CÔI. Trả về số dòng đã nối.
  ///
  /// Ngày 30/8/2026, trong đúng ba phút, một lượt thay câu hàng loạt (xoá rồi
  /// chèn lại, cấp id mới) làm 856 dòng `translation_qa_quarantine` trỏ vào
  /// `sentence_id` không còn tồn tại. Chúng không bao giờ được xử lý lại và
  /// làm phồng số đếm cách ly lên 40%.
  ///
  /// Soi ra: 814/856 nối lại được CHẮC CHẮN qua `text_sha` (băm BẢN DỊCH)
  /// trong cùng video, 42 khớp nhiều câu nên mơ hồ, và KHÔNG dòng nào vô
  /// nghĩa. Mỗi dòng mồ côi vẫn mô tả một bản dịch CÓ THẬT — xoá đi là mất
  /// thông tin QA thật, không phải dọn rác. Nên hàm này chỉ NỐI LẠI.
  ///
  /// Khớp nhiều câu thì để nguyên: gắn nhầm câu là nói dối, và một dòng mồ côi
  /// nằm im thì vô hại, còn một dấu QA gắn sai chỗ thì không.
  ///
  /// KHÔNG có nhánh DELETE nào trong hàm này — bảo đảm bằng cấu trúc.
  int noiLaiCachLyMoCoi() {
    final moCoi = _db.select(
        'SELECT sentence_id, locale, video_id, text_sha '
        'FROM translation_qa_quarantine q '
        'WHERE NOT EXISTS (SELECT 1 FROM sentences s WHERE s.id = q.sentence_id)');
    var noi = 0;
    for (final q in moCoi) {
      final vid = q['video_id'] as int;
      final loc = q['locale'] as String;
      final sha = q['text_sha'] as String;
      final ungVien = <int>[];
      for (final s in _db.select(
          'SELECT id, translations_json FROM sentences WHERE video_id = ?',
          [vid])) {
        final t = _map(s['translations_json'] as String?)[loc];
        if (t is String && t.isNotEmpty && bamBanDich(t) == sha) {
          ungVien.add(s['id'] as int);
        }
      }
      if (ungVien.length != 1) continue;
      _db.execute(
          'UPDATE OR IGNORE translation_qa_quarantine SET sentence_id = ? '
          'WHERE sentence_id = ? AND locale = ?',
          [ungVien.first, q['sentence_id'], loc]);
      if (_db.updatedRows > 0) noi++;
    }
    return noi;
  }

  /// Gỡ một ô khỏi diện cách ly.
  void goOCachLy(int sentenceId, String locale) => _db.execute(
      'DELETE FROM translation_qa_quarantine '
      'WHERE sentence_id = ? AND locale = ?',
      [sentenceId, locale]);

  /// Video này còn ô nào đang cách ly không.
  ///
  /// Dùng ở cửa xếp hàng: `thieuBanDich` chỉ đếm ô RỖNG, mà ô cách ly thì CÓ
  /// chữ — chữ hỏng. Không hỏi thêm câu này thì cửa nhìn thấy "đủ tiếng rồi"
  /// và chặn đúng những video cần dịch lại nhất.
  bool coOCachLy(int videoId) => _db
      .select('SELECT 1 FROM translation_qa_quarantine WHERE video_id = ? '
          'LIMIT 1', [videoId])
      .isNotEmpty;

  /// Ghim / bỏ ghim một video trong Admin.
  ///
  /// Ghim thì xếp CUỐI nhóm đã ghim (sếp ghim sau thì nằm sau), bỏ ghim thì
  /// xoá số thứ tự và dồn lại — không để lỗ hổng số.
  ///
  /// Ghim hai lần liên tiếp KHÔNG được đẻ hai chỗ.
  bool ghimVideo(int videoId, bool ghim) {
    if (video(videoId) == null) return false;
    _db.execute('BEGIN IMMEDIATE');
    try {
      final dangGhim = (_db.select(
              'SELECT admin_pinned FROM videos WHERE id = ?',
              [videoId]).first['admin_pinned'] as int) == 1;
      if (ghim && !dangGhim) {
        final max = _db.select(
            'SELECT COALESCE(MAX(admin_pin_order), 0) m FROM videos '
            'WHERE admin_pinned = 1').first['m'] as int;
        _db.execute(
            'UPDATE videos SET admin_pinned = 1, admin_pin_order = ? '
            'WHERE id = ?', [max + 1, videoId]);
      } else if (!ghim && dangGhim) {
        _db.execute(
            'UPDATE videos SET admin_pinned = 0, admin_pin_order = NULL '
            'WHERE id = ?', [videoId]);
        _donSoGhim();
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return true;
  }

  /// Đánh lại số 1..n theo thứ tự hiện có — gọi sau khi bỏ ghim.
  void _donSoGhim() {
    final ds = _db.select(
        'SELECT id FROM videos WHERE admin_pinned = 1 '
        'ORDER BY admin_pin_order ASC, id DESC');
    for (var i = 0; i < ds.length; i++) {
      _db.execute('UPDATE videos SET admin_pin_order = ? WHERE id = ?',
          [i + 1, ds[i]['id']]);
    }
  }

  /// Sắp lại thứ tự nhóm đã ghim. Trả lý do TRƯỢT, hoặc null nếu xong.
  ///
  /// Ghi trong MỘT giao dịch và luôn đánh lại 1..n: hai lượt kéo gần nhau từ
  /// hai máy thì lượt sau thắng trọn vẹn, không để lại số trùng hay số hổng.
  String? sapXepGhim(List<int> ids) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final dangGhim = {
        for (final r in _db.select(
            'SELECT id FROM videos WHERE admin_pinned = 1'))
          r['id'] as int
      };
      for (final id in ids) {
        if (!dangGhim.contains(id)) {
          _db.execute('ROLLBACK');
          return 'Video $id chưa được ghim — sắp thứ tự cho nó là lệnh mâu thuẫn';
        }
      }
      if (ids.toSet().length != ids.length) {
        _db.execute('ROLLBACK');
        return 'Danh sách có video trùng';
      }
      for (var i = 0; i < ids.length; i++) {
        _db.execute('UPDATE videos SET admin_pin_order = ? WHERE id = ?',
            [i + 1, ids[i]]);
      }
      // Video đã ghim mà không có trong danh sách gửi lên (máy khác vừa ghim
      // thêm) thì xếp sau, không bị mất.
      var n = ids.length;
      for (final r in _db.select(
          'SELECT id FROM videos WHERE admin_pinned = 1 '
          'ORDER BY admin_pin_order ASC, id DESC')) {
        final id = r['id'] as int;
        if (ids.contains(id)) continue;
        _db.execute('UPDATE videos SET admin_pin_order = ? WHERE id = ?',
            [++n, id]);
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return null;
  }

  /// Thử tối đa bấy nhiêu lượt cho một video ở chặng nguồn/ASR.
  ///
  /// Không phải để "bỏ cuộc sớm" mà để một video hỏng theo kiểu ta chưa lường
  /// trước không quay vòng vô hạn, chiếm lượt của video lành.
  static const kNguonThuToiDa = 5;

  /// Worker máy nhà NHẬN một việc chặng nguồn. `loai`: CAPTION hoặc ASR.
  ///
  /// Hai hàng tách nhau vì tốc độ khác nhau một trời một vực: lấy caption vài
  /// giây, bóc tiếng vài phút. Trộn chung thì một video dài chặn cả loạt video
  /// lấy caption nhanh — sếp cấm đúng điều đó.
  Map<String, dynamic>? nhanViecNguon(
      {required String worker, required String loai, int giay = 900}) {
    Map<String, dynamic>? ra;
    _db.execute('BEGIN IMMEDIATE');
    try {
      final ds = loai == 'ASR'
          ? videoCanAsr(gioiHan: 30)
          : videoCanLayNguonLocal(gioiHan: 30);
      final now = _now();
      for (final v in ds) {
        final id = v['id'] as int;
        final r = _db.select(
            'SELECT nguon_lease_den, nguon_lan_thu FROM videos WHERE id = ?',
            [id]).first;
        if ((r['nguon_lease_den'] as int) > now) continue;   // máy khác đang giữ
        if ((r['nguon_lan_thu'] as int) >= kNguonThuToiDa) {
          // Hết lượt: nói rõ lý do rồi thôi, đừng im lặng biến mất.
          if (!(((v['error_reason'] as String?) ?? '')
              .startsWith('SOURCE_QUA_NHIEU_LUOT'))) {
            _db.execute(
                'UPDATE videos SET error_reason = ? WHERE id = ?',
                ['SOURCE_QUA_NHIEU_LUOT: đã thử $kNguonThuToiDa lượt ở chặng '
                 '$loai mà không lấy được nguồn', id]);
          }
          continue;
        }
        _db.execute(
            'UPDATE videos SET nguon_lease_owner = ?, nguon_lease_den = ?, '
            'nguon_lan_thu = nguon_lan_thu + 1 WHERE id = ?',
            [worker, now + giay * 1000, id]);
        ra = {...v, 'loai': loai};
        break;
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return ra;
  }

  /// Gia hạn thuê. CHỈ chủ thuê gia hạn được.
  bool nhipTimNguon(int videoId, {required String worker, int giay = 900}) {
    _db.execute(
        'UPDATE videos SET nguon_lease_den = ? '
        'WHERE id = ? AND nguon_lease_owner = ?',
        [_now() + giay * 1000, videoId, worker]);
    return _db.updatedRows > 0;
  }

  /// Trả việc sớm (worker dừng có trật tự) — máy khác nhận được ngay.
  bool traViecNguon(int videoId, {required String worker}) {
    _db.execute(
        'UPDATE videos SET nguon_lease_owner = NULL, nguon_lease_den = 0 '
        'WHERE id = ? AND nguon_lease_owner = ?',
        [videoId, worker]);
    return _db.updatedRows > 0;
  }

  /// Lấy nguồn XONG: xoá thuê và ĐẶT LẠI bộ đếm lượt thử.
  void xongViecNguon(int videoId) => _db.execute(
      'UPDATE videos SET nguon_lease_owner = NULL, nguon_lease_den = 0, '
      'nguon_lan_thu = 0 WHERE id = ?', [videoId]);

  /// Ép hết hạn thuê — mô phỏng "Mac tắt giữa chừng" trong test, và dùng được
  /// cho lượt gỡ tay nếu một máy treo cứng.
  void epHetHanThueNguon(int videoId) => _db.execute(
      'UPDATE videos SET nguon_lease_den = 0 WHERE id = ?', [videoId]);

  /// Video CÓ tiếng Nhật nhưng YouTube KHÔNG có phụ đề `ja` thật.
  ///
  /// Khác `SOURCE_PERMANENT` ở chỗ nguyên liệu VẪN CÒN — chỉ là phải bóc từ âm
  /// thanh chứ không lấy sẵn được. Và khác `THU_LAI_SAU` ở chỗ đây là kết cục:
  /// thử lại lấy caption thêm một nghìn lần cũng không làm phụ đề xuất hiện.
  ///
  /// Sếp chốt 31/8: việc này chạy ở MÁY NHÀ, không gọi dịch vụ trả tiền.
  void datCanAsr(int videoId, String lyDo) => updateVideoStatus(videoId,
      status: 'needs_attention', errorReason: 'NEEDS_ASR: $lyDo');

  /// Video đang chờ BÓC TIẾNG ở máy nhà.
  ///
  /// Loại sẵn video đã có câu thật: nhãn có thể cũ, nhưng có nguyên liệu rồi
  /// thì không cần bóc tiếng nữa.
  List<Map<String, dynamic>> videoCanAsr({int gioiHan = 5}) {
    final r = _db.select(
        'SELECT id, title, youtube_id, error_reason FROM videos '
        'WHERE hidden = 0 AND is_official = 1 '
        "  AND COALESCE(error_reason, '') LIKE 'NEEDS_ASR%' "
        // Ẩn việc ĐANG có máy khác giữ: vòng ống cũ đọc thẳng hàng chờ mà
        // không thuê, nên nếu không lọc ở đây thì hai tiến trình cùng tải một
        // video — tốn băng thông và hai lượt ghi đè nhau.
        '  AND COALESCE(nguon_lease_den, 0) <= ?3 '
        '  AND COALESCE(youtube_id, \'\') <> \'\' '
        '  AND NOT EXISTS (SELECT 1 FROM sentences s '
        '                  WHERE s.video_id = videos.id AND s.text_jp <> ?1) '
        'ORDER BY id ASC LIMIT ?2',
        [kSubPlaceholder, gioiHan, _now()]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  void datNguonHongVinhVien(int videoId, String lyDo) => updateVideoStatus(
      videoId,
      status: 'needs_attention',
      errorReason: 'SOURCE_PERMANENT: $lyDo');

  /// Video đang chờ máy nhà lấy nguồn — worker ở nhà đọc cửa này.
  ///
  /// Loại sẵn video ĐÃ có phụ đề thật: trạng thái có thể bị đặt nhầm, nhưng dữ
  /// liệu mới là thứ quyết định.
  /// Video kẹt ở `waiting_local_source` NHƯNG đã có câu thật trong DB.
  ///
  /// Nhãn nói "đang chờ nguồn", dữ liệu nói "đã có nguồn". Dữ liệu thắng — y
  /// như lượt sửa nhãn furigana. Gặp thật ở video 332: máy nhà đẩy 305 câu lên
  /// thành công nhưng đường máy nhà quên chốt `status`, nên cổng xuất bản chặn
  /// mãi ở TRANG_THAI_VIDEO. Vá đường ghi rồi thì vẫn còn những video đã kẹt
  /// sẵn; hàm này gỡ chúng ra mà không cần ai sửa tay từng cái.
  int suaTrangThaiNguonSai({int gioiHan = 200}) {
    // Hai nhãn cùng nghĩa "chưa có nguồn": `waiting_local_source` (đang chờ
    // máy nhà) và `pending` (chưa có gì xảy ra). Cả hai đều SAI khi trong DB
    // đã có câu thật, và cả hai đều làm cổng xuất bản chặn ở TRANG_THAI_VIDEO
    // — đo được 31/8 trên 15 video ĐÃ DỊCH XONG cả bốn tiếng.
    //
    // KHÔNG đụng `failed` (tự gỡ nhãn thất bại là giấu lỗi) và KHÔNG đụng
    // `processing` (việc đang chạy, chưa tới lượt kết luận).
    final rows = _db.select(
        "SELECT id FROM videos WHERE status IN ('waiting_local_source', "
        "                                       'pending') "
        '  AND EXISTS (SELECT 1 FROM sentences s '
        '              WHERE s.video_id = videos.id AND s.text_jp <> ?1) '
        'LIMIT ?2',
        [kSubPlaceholder, gioiHan]);
    for (final v in rows) {
      updateVideoStatus(v['id'] as int,
          status: 'completed', errorReason: '', subsSource: 'caption-push');
    }
    return rows.length;
  }

  List<Map<String, dynamic>> videoCanLayNguonLocal({int gioiHan = 5}) {
    // Điều kiện là DỮ LIỆU, không phải NHÃN: chưa có câu thật thì còn phải đi
    // lấy nguồn, dù nhãn đang nói gì.
    //
    // Bản trước đòi đúng `status = 'waiting_local_source'`, nên 119 video mang
    // nhãn `completed` mà trong DB chỉ có câu giữ chỗ nằm im vô thời hạn: máy
    // nhà không thấy chúng, còn đường Fly thì 24h mới thử lại một lần và đang
    // bị YouTube chặn 100%. Sếp thêm link xong, nguyên liệu không ai đi lấy.
    //
    // Vẫn loại hai nhóm: video đã chốt HỎNG VĨNH VIỄN (`needs_attention` +
    // SOURCE_PERMANENT — thử lại vô hạn một video đã chết là đốt lượt của
    // video sống), và video RIÊNG của học viên (chủ video có đường riêng).
    final r = _db.select(
        'SELECT id, title, youtube_id, error_reason FROM videos '
        'WHERE hidden = 0 AND is_official = 1 '
        '  AND COALESCE(youtube_id, \'\') <> \'\' '
        "  AND COALESCE(error_reason, '') NOT LIKE 'SOURCE_PERMANENT%' "
        // NEEDS_ASR cũng là KẾT CỤC của chặng lấy caption: nguyên liệu còn,
        // nhưng phải bóc từ âm thanh. Để nó ở lại đây là quay vòng vô hạn.
        "  AND COALESCE(error_reason, '') NOT LIKE 'NEEDS_ASR%' "
        // Ẩn việc đang bị thuê — xem `videoCanAsr`.
        '  AND COALESCE(nguon_lease_den, 0) <= ?3 '
        '  AND NOT EXISTS (SELECT 1 FROM sentences s '
        '                  WHERE s.video_id = videos.id AND s.text_jp <> ?1) '
        // Video đang chờ đúng nhãn thì lên trước — chúng đã qua một lượt thử
        // và biết chắc Fly không lấy được.
        "ORDER BY CASE WHEN status = 'waiting_local_source' THEN 0 ELSE 1 END, "
        '         id ASC LIMIT ?2',
        [kSubPlaceholder, gioiHan, _now()]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  /// §9: video đang `failed` vì BỊ CHẶN nguồn → tự chuyển sang đường máy nhà.
  ///
  /// Không bắt sếp bấm lại từng cái. Chỉ chuyển những video mà máy nhà THẬT SỰ
  /// cứu được: video bị xoá/riêng tư thì chuyển sang cũng chỉ quay vòng vô ích.
  ///
  /// Trả số video vừa chuyển.
  int chuyenViecBiChanSangLocal({int gioiHan = 50}) {
    final r = _db.select(
        "SELECT id, error_reason FROM videos WHERE status = 'failed' "
        "  AND COALESCE(youtube_id, '') <> '' "
        '  AND NOT EXISTS (SELECT 1 FROM sentences s '
        '                  WHERE s.video_id = videos.id AND s.text_jp <> ?1) '
        'LIMIT ?2',
        [kSubPlaceholder, gioiHan]);
    var n = 0;
    for (final v in r) {
      final ly = (v['error_reason'] as String?) ?? '';
      if (!laChanNguon(ly)) continue;
      datChoNguonLocal(v['id'] as int, ly);
      n++;
    }
    return n;
  }

  /// Câu này có chữ Nhật để dịch không.
  ///
  /// Ca thật (video 301, ord 39): câu phụ đề là đúng một dấu `。`. Model trả
  /// `。` — chẳng có gì để dịch; bộ kiểm chặn vì "chép nguyên bản". Cả hai đều
  /// đúng. Sai là ở chỗ coi một dấu câu là câu CẦN dịch, khiến video kẹt vĩnh
  /// viễn vì hai ô không thể nào điền đúng.
  ///
  /// "Có chữ" = có ít nhất một kana hoặc chữ Hán. Số và dấu câu không tính.
  static bool coChuDeDich(String jp) =>
      RegExp(r'[぀-ゟ゠-ヿ一-鿿]').hasMatch(jp);

  /// Hệ chữ BẮT BUỘC của từng tiếng đích. Chỉ những tiếng có bảng chữ riêng —
  /// vi/id/fil đều dùng chữ Latin nên không phân biệt được bằng cách này.
  static final heChuDich = <String, RegExp>{
    'my': RegExp(r'[\u1000-\u109f]'),
    'ne': RegExp(r'[\u0900-\u097f]'),
    'si': RegExp(r'[\u0d80-\u0dff]'),
    'bn': RegExp(r'[\u0980-\u09ff]'),
  };

  /// Bốn mức tin cậy khi xét một ô bản dịch.
  ///
  /// Có `KHONG_RO` là cố ý: vi/id/fil đều viết bằng chữ Latin, nên tiếng Anh
  /// lọt vào ô Indonesia trông y hệt một bản dịch Indonesia đúng. Gộp
  /// "không biết" vào "đúng" thì tiếng Anh ở lại vĩnh viễn; gộp vào "sai" thì
  /// hệ thống xoá và dịch lại hàng chục nghìn bản dịch tốt. Nên tách riêng, và
  /// KHÔNG bao giờ ngầm tính là xong (mục 2 sếp đặt 7/9).
  static const dichDUNG = 'DUNG';
  static const dichNGHI = 'NGHI';
  static const dichSAI = 'SAI';
  static const dichKHONG_RO = 'KHONG_RO';

  /// Từ chức năng đặc trưng — thứ xuất hiện ở gần như mọi câu của một tiếng
  /// và gần như không bao giờ ở tiếng khác. Dùng để phân biệt các tiếng Latin.
  static final _tuDacTrung = <String, RegExp>{
    'vi': RegExp(r'\b(và|của|những|được|không|là|cho|với|này|các)\b', caseSensitive: false),
    'id': RegExp(r'\b(yang|dan|untuk|dengan|tidak|ini|adalah|dari|akan|bisa)\b', caseSensitive: false),
    'fil': RegExp(r'\b(ang|ng|sa|mga|ay|hindi|para|ito|niya|kung)\b', caseSensitive: false),
  };
  static final _tuAnh = RegExp(
      r'\b(the|and|with|for|your|you|this|that|from|have|is|are|was|were|'
      r'will|would|about|there|because|they)\b',
      caseSensitive: false);

  /// Xếp loại một ô bản dịch — bốn mức, không phải đúng/sai.
  static String xepLoaiDich(String lang, String? banDich) {
    final t = (banDich ?? '').trim();
    if (t.isEmpty) return dichSAI;
    final r = heChuDich[lang];
    if (r != null) {
      // Tiếng có bảng chữ riêng: có ký tự của nó hay không là bằng chứng chắc.
      return r.hasMatch(t) ? dichDUNG : dichSAI;
    }
    final dacTrung = _tuDacTrung[lang];
    final coDacTrung = dacTrung != null && dacTrung.hasMatch(t);
    final soAnh = _tuAnh.allMatches(t).length;
    if (coDacTrung) return dichDUNG;
    // Nhiều từ chức năng tiếng Anh mà KHÔNG có từ đặc trưng của tiếng đích:
    // đủ để nghi, chưa đủ để kết luận — câu ngắn có thể không chứa từ nào.
    if (soAnh >= 3) return dichNGHI;
    return dichKHONG_RO;
  }

  /// Bản dịch này CÓ THẬT ở tiếng [lang] không.
  ///
  /// Ra đời 7/9 vì một lỗ hổng nhìn thấy trên máy thật của sếp: 166/231 video
  /// trả TIẾNG ANH khi chọn tiếng Sinhala. Không phải fallback — cột `si`
  /// trong DB chứa sẵn tiếng Anh, là dữ liệu cũ ghi trước khi có bộ kiểm hệ
  /// chữ.
  ///
  /// Chỗ chết người: hàng đợi coi "ô không rỗng" là "đã dịch". Nên một ô chứa
  /// tiếng Anh vừa SAI vừa KHÔNG BAO GIỜ được xếp lại vào việc — video đó
  /// không thể tự lành, và không có cảnh báo nào cả.
  ///
  /// Chỉ trả false khi CHẮC CHẮN sai: thiếu hẳn ký tự thuộc hệ chữ đích. Với
  /// tiếng dùng chữ Latin thì luôn trả true — thà bỏ sót còn hơn xoá nhầm một
  /// bản dịch đúng.
  static bool dungHeChuDich(String lang, String? banDich) {
    final t = (banDich ?? '').trim();
    if (t.isEmpty) return false;
    final r = heChuDich[lang];
    if (r == null) return true;
    return r.hasMatch(t);
  }

  /// Đồng bộ nhãn `furigana_status` với ĐỘ PHỦ THẬT của từng video.
  ///
  /// RC-2 (kiểm toán 1/9): bản cũ dùng `cau.any(có ruby)` — một câu có ruby là
  /// cả video giữ nhãn READY. Video 265 có 29/498 câu vẫn xanh. Bản vá 30/8 chỉ
  /// chữa đúng triệu chứng của §88 (0 dòng ghi), không chữa loại lỗi.
  ///
  /// Nay so nhãn với `doPhuFurigana`: PARTIAL và MISSING đều bị trả về hàng
  /// chờ. Trả về số video vừa đổi nhãn.
  int suaTrangThaiFuriganaSai({int gioiHan = 40}) {
    var n = 0;

    // VÒNG 1 — RẺ: nhãn không khớp BẢN SAO độ phủ thì sửa nhãn, không cần đọc
    // câu nào. Đây là chỗ bắt được nhãn do đường khác gán bừa.
    for (final v in _db.select(
        'SELECT id, furigana_status, furigana_loai FROM videos '
        'WHERE furigana_loai IS NOT NULL '
        "  AND COALESCE(furigana_status, '') <> 'FURIGANA_PROCESSING'")) {
      final loai = v['furigana_loai'] as String;
      final dung = phuDat(loai) ? 'FURIGANA_READY' : 'FURIGANA_PENDING';
      if (((v['furigana_status'] as String?) ?? '') == dung) continue;
      updateVideoStatus(v['id'] as int, furiganaStatus: dung);
      n++;
    }

    // VÒNG 2 — ĐẮT, CÓ TRẦN: video CHƯA ĐO BAO GIỜ. Đọc hết 89.000 câu ở mỗi
    // lượt hỏi hàng chờ là chặn luôn đường học viên xem bài (máy chủ một
    // isolate), nên mỗi lượt chỉ đo thêm [gioiHan] video. Sau vài lượt là cả
    // kho có bản sao, và vòng này thành no-op — đó là ý muốn.
    //
    // `furigana_loai IS NULL` = CHƯA ĐO, và chưa đo thì phải đi đo, không được
    // đoán là xong.
    for (final v in _db.select(
        'SELECT id, furigana_status FROM videos '
        'WHERE furigana_loai IS NULL '
        '  AND EXISTS (SELECT 1 FROM sentences s '
        '              WHERE s.video_id = videos.id AND s.text_jp <> ?1) '
        'LIMIT ?2',
        [kSubPlaceholder, gioiHan])) {
      final cu = (v['furigana_status'] as String?) ?? '';
      if (cu == 'FURIGANA_PROCESSING') continue;
      if (capNhatDoPhuFurigana(v['id'] as int).nhan != cu) n++;
    }
    return n;
  }

  /// Ghi lý do gắn furigana hỏng + đếm lượt. KHÔNG đụng `error_reason`.
  ///
  /// Trả về số lượt đã hỏng liên tiếp.
  int ghiLoiFurigana(int videoId, String lyDo) {
    _db.execute(
        'UPDATE videos SET furigana_error = ?, '
        '       furigana_attempts = COALESCE(furigana_attempts,0) + 1 '
        'WHERE id = ?',
        [lyDo, videoId]);
    final r = _db
        .select('SELECT furigana_attempts FROM videos WHERE id = ?', [videoId]);
    return r.isEmpty ? 0 : (r.first['furigana_attempts'] as int? ?? 0);
  }

  /// Đếm một lượt thử gắn furigana HỎNG cho video này.
  ///
  /// Có trần để một video hỏng thật không quay vòng vô hạn; nhưng khác bản cũ,
  /// nhãn FAILED **không** còn khoá video ra khỏi hàng chờ — chỉ số lượt mới
  /// làm được điều đó, và số lượt về 0 ngay khi có lượt ghi thành công.
  int demLuotFuriganaHong(int videoId) {
    _db.execute(
        'UPDATE videos SET furigana_attempts = COALESCE(furigana_attempts,0) + 1 '
        'WHERE id = ?',
        [videoId]);
    final r =
        _db.select('SELECT furigana_attempts FROM videos WHERE id = ?', [videoId]);
    return r.isEmpty ? 0 : (r.first['furigana_attempts'] as int? ?? 0);
  }

  void xoaLuotFuriganaHong(int videoId) => _db.execute(
      'UPDATE videos SET furigana_attempts = 0, furigana_error = NULL '
      'WHERE id = ?',
      [videoId]);

  /// Ghi DẤU VẾT QA cho một ô (câu × tiếng): bản dịch này đã qua bộ kiểm nào.
  ///
  /// Không có dấu vết nghĩa là KHÔNG ĐO ĐƯỢC — và theo luật của sếp,
  /// không đo được thì không publish. Ô do đường AI trả tiền cũ ghi vào đều
  /// thuộc diện này: chúng chưa từng qua bộ kiểm tất định nào.
  void ghiDauQa(int sentenceId, String lang, String validatorVersion) {
    final r = _db.select(
        'SELECT validated_json FROM sentences WHERE id = ?', [sentenceId]);
    if (r.isEmpty) return;
    final m = Map<String, dynamic>.from(
        jsonDecode((r.first['validated_json'] as String?) ?? '{}') as Map);
    m[lang] = validatorVersion;
    _db.execute('UPDATE sentences SET validated_json = ? WHERE id = ?',
        [jsonEncode(m), sentenceId]);
  }


  // ---------------- BACKFILL DẤU VẾT QA (di sản đường AI trả tiền) ----------

  /// Băm bản dịch để hai đầu chứng minh đang nói về CÙNG một chuỗi.
  ///
  /// Worker chạy bộ kiểm ở máy nhà rồi mới báo "ĐẠT". Giữa lúc nó đọc và lúc
  /// nó nộp, bản dịch có thể đã bị đổi. Không có băm này thì dấu vết QA sẽ gắn
  /// lên một chuỗi CHƯA TỪNG qua bộ kiểm — đúng thứ cột `validated_json` sinh
  /// ra để chặn.
  static String bamBanDich(String s) =>
      sha256.convert(utf8.encode(s)).toString().substring(0, 16);

  static Map<String, dynamic> _map(String? raw) {
    try {
      final v = jsonDecode((raw ?? '{}').trim().isEmpty ? '{}' : raw!);
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Ô ĐÃ CÓ bản dịch nhưng CHƯA CÓ dấu vết QA.
  ///
  /// Di sản của đường AI trả tiền cũ: bản dịch có thật, nhưng chưa từng đi qua
  /// bộ kiểm tất định nào. Theo luật "UNKNOWN = FAIL" thì cổng xuất bản coi
  /// chúng là không đo được và chặn vĩnh viễn — đó là lý do có cửa này.
  ///
  /// Chỉ xét BỐN tiếng đang bật. si/bn/fil tắt hoàn toàn: kéo chúng vào đây là
  /// dựng việc cho thứ không ai dịch.
  List<Map<String, dynamic>> oCanDauQa(int videoId,
      {int? sauOrd, int gioiHan = 100}) {
    final ra = <Map<String, dynamic>>[];
    for (final c in sentences(videoId)) {
      final ord = c['ord'] as int;
      if (sauOrd != null && ord <= sauOrd) continue;
      final jp = c['text_jp'] as String;
      // Câu giữ chỗ và câu không có gì để dịch không bị cổng đòi bản dịch, nên
      // cũng không bị đòi dấu vết — xem `congXuatBan`.
      if (jp == kSubPlaceholder || !coChuDeDich(jp)) continue;
      final tr = _map(c['translations_json'] as String?);
      final qa = _map(c['validated_json'] as String?);
      final o = <String, String>{};
      for (final l in kTiengDangBat) {
        final t = ((tr[l] as String?) ?? '').trim();
        if (t.isEmpty) continue; // thiếu HẲN bản dịch: việc của cửa /source
        if (((qa[l] as String?) ?? '').trim().isNotEmpty) continue; // đã có dấu
        o[l] = t;
      }
      if (o.isEmpty) continue;
      ra.add({
        'stableId': stableIdCua(videoId, ord, jp),
        'ord': ord,
        'jp': jp,
        'cells': o,
      });
      if (ra.length >= gioiHan) break;
    }
    return ra;
  }

  /// Video nào còn ô thiếu dấu vết QA, và bao nhiêu ô — để ĐO, không để ghi.
  List<Map<String, dynamic>> videoCanDauQa({int gioiHan = 50, int sauId = 0}) {
    final vs = _db.select(
        'SELECT id FROM videos WHERE id > ? ORDER BY id ASC LIMIT ?',
        [sauId, gioiHan]);
    final ra = <Map<String, dynamic>>[];
    for (final v in vs) {
      final vid = v['id'] as int;
      var o = 0, cau = 0;
      for (final c in oCanDauQa(vid, gioiHan: 1000000)) {
        cau++;
        o += (c['cells'] as Map).length;
      }
      ra.add({'videoId': vid, 'cells': o, 'sentences': cau});
    }
    return ra;
  }

  /// Ghi dấu vết QA cho một mẻ ô ĐẠT, và xếp mẻ ô TRƯỢT vào diện dịch lại.
  ///
  /// Máy chủ KHÔNG tin worker. Bộ kiểm chạy ở máy nhà (Python), máy chủ không
  /// chạy lại được — nhưng nó kiểm được ba điều rẻ mà quyết định tính đúng đắn
  /// của dấu vết: ô có thuộc video này không, tiếng có đang bật không, và
  /// **bản dịch bây giờ có đúng là chuỗi worker đã kiểm không** (so băm). Đó là
  /// cùng ranh giới tin cậy `ghiBanDich` đang dùng, không nới thêm.
  ///
  /// Trả về CON SỐ THẬT của từng nhánh. HTTP 200 không có nghĩa là đã ghi —
  /// bài học phải trả giá hai lần trong phiên 30/8.
  ({int viet, int daCo, int cachLy, int tuChoi, List<String> lyDo})
      backfillDauQa({
    required int videoId,
    required String validatorVersion,
    required List<Map<String, dynamic>> dat,
    required List<Map<String, dynamic>> truot,
  }) {
    var viet = 0, daCo = 0, cachLy = 0, tuChoi = 0;
    final lyDo = <String>[];
    final banDo = banDoStableId(videoId);
    final nguon = {
      for (final c in sentences(videoId))
        c['id'] as int: c['text_jp'] as String
    };

    void bac(String sid, String l, String vi) {
      tuChoi++;
      if (lyDo.length < 40) lyDo.add('$sid/$l: $vi');
    }

    /// Ba kiểm tra chung. Trả id câu, hoặc null nếu ô này không được đụng tới.
    int? soi(String sid, String l, String sha) {
      final id = banDo[sid];
      if (id == null) {
        bac(sid, l, 'stableId không thuộc video này');
        return null;
      }
      if (!kTiengDangBat.contains(l)) {
        bac(sid, l, 'tiếng không nằm trong danh sách đang bật');
        return null;
      }
      final r = _db.select(
          'SELECT translations_json FROM sentences WHERE id = ?', [id]);
      if (r.isEmpty) {
        bac(sid, l, 'không tìm thấy câu');
        return null;
      }
      final text = ((_map(r.first['translations_json'] as String?)[l]
              as String?) ??
          '')
          .trim();
      if (text.isEmpty) {
        bac(sid, l, 'ô chưa có bản dịch — không có gì để đóng dấu');
        return null;
      }
      if (bamBanDich(text) != sha) {
        bac(sid, l, 'bản dịch đã đổi kể từ lúc worker kiểm');
        return null;
      }
      return id;
    }

    _db.execute('BEGIN IMMEDIATE');
    try {
      for (final m in dat) {
        final sid = ((m['stableId'] as String?) ?? '').trim();
        final l = ((m['locale'] as String?) ?? '').trim();
        final sha = ((m['textSha'] as String?) ?? '').trim();
        final id = soi(sid, l, sha);
        if (id == null) continue;
        final r = _db.select(
            'SELECT translations_json, validated_json FROM sentences '
            'WHERE id = ?',
            [id]);
        final text =
            ((_map(r.first['translations_json'] as String?)[l] as String?) ?? '')
                .trim();
        // Lưới cuối máy chủ tự giăng được: chép nguyên câu nguồn không phải là
        // bản dịch, dù worker có báo ĐẠT.
        if (text == (nguon[id] ?? '').trim()) {
          bac(sid, l, 'chép nguyên câu nguồn');
          continue;
        }
        final qa = _map(r.first['validated_json'] as String?);
        if (((qa[l] as String?) ?? '').trim().isNotEmpty) {
          daCo++;
          continue;
        }
        qa[l] = validatorVersion;
        _db.execute('UPDATE sentences SET validated_json = ? WHERE id = ?',
            [jsonEncode(qa), id]);
        // Ô này vừa được chứng nhận ĐẠT ⇒ không còn nằm trong diện dịch lại.
        _db.execute(
            'DELETE FROM translation_qa_quarantine '
            'WHERE sentence_id = ? AND locale = ?',
            [id, l]);
        viet++;
      }
      for (final m in truot) {
        final sid = ((m['stableId'] as String?) ?? '').trim();
        final l = ((m['locale'] as String?) ?? '').trim();
        final sha = ((m['textSha'] as String?) ?? '').trim();
        final id = soi(sid, l, sha);
        if (id == null) continue;
        final vs = (m['reasons'] as List?)?.join(' · ') ?? '';
        _db.execute(
            'INSERT OR REPLACE INTO translation_qa_quarantine '
            '(sentence_id, locale, video_id, text_sha, reasons, '
            ' validator_version, attempts, created_at) '
            'VALUES (?,?,?,?,?,?,'
            ' COALESCE((SELECT attempts FROM translation_qa_quarantine '
            '           WHERE sentence_id = ? AND locale = ?), 0), ?)',
            [id, l, videoId, sha, vs, validatorVersion, id, l, _now()]);
        cachLy++;
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return (viet: viet, daCo: daCo, cachLy: cachLy, tuChoi: tuChoi, lyDo: lyDo);
  }

  /// Ô đang nằm trong diện dịch lại và CÒN hợp lệ để đưa ra dịch lại.
  ///
  /// "Còn hợp lệ" = bản dịch chưa đổi kể từ lúc bị loại (so băm) và chưa thử
  /// quá [tranLuot] lần. Không có trần thì một ô mà Groq dịch sai mãi sẽ được
  /// phát ra vô hạn và đốt sạch hạn mức miễn phí — đúng cái bẫy `afterOrd` đã
  /// phải sinh ra để gỡ một lần rồi.
  Map<int, Set<String>> oDangCachLy(int videoId, {int tranLuot = 3}) {
    final ra = <int, Set<String>>{};
    final rows = _db.select(
        'SELECT q.sentence_id, q.locale, q.text_sha, q.attempts, '
        '       s.translations_json '
        'FROM translation_qa_quarantine q '
        'JOIN sentences s ON s.id = q.sentence_id '
        'WHERE q.video_id = ?',
        [videoId]);
    for (final r in rows) {
      if ((r['attempts'] as int? ?? 0) >= tranLuot) continue;
      final l = r['locale'] as String;
      if (!kTiengDangBat.contains(l)) continue;
      final t =
          ((_map(r['translations_json'] as String?)[l] as String?) ?? '').trim();
      // Bản dịch đã đổi ⇒ hồ sơ cách ly nói về một chuỗi không còn tồn tại.
      if (t.isEmpty || bamBanDich(t) != (r['text_sha'] as String)) continue;
      (ra[r['sentence_id'] as int] ??= <String>{}).add(l);
    }
    return ra;
  }

  /// Đếm một lượt phát ô cách ly ra ngoài để dịch lại.
  ///
  /// Ghi ở nhánh ĐỌC (`/source`) vì đó là chỗ DUY NHẤT nhìn thấy lượt thử: ô
  /// dịch lại vẫn trượt thì worker không nộp gì cả, nên nhánh ghi không bao giờ
  /// biết đã tốn thêm một lượt.
  void demLuotCachLy(int videoId, Map<int, Set<String>> o) {
    for (final e in o.entries) {
      for (final l in e.value) {
        _db.execute(
            'UPDATE translation_qa_quarantine SET attempts = attempts + 1 '
            'WHERE sentence_id = ? AND locale = ?',
            [e.key, l]);
      }
    }
  }

  /// Id video theo trang, để công cụ đo quét cả kho mà không kéo về một cục.
  List<int> videoIdSau({int sauId = 0, int gioiHan = 25}) => _db
      .select('SELECT id FROM videos WHERE id > ? ORDER BY id ASC LIMIT ?',
          [sauId, gioiHan])
      .map((r) => r['id'] as int)
      .toList();

  /// Toàn cảnh diện dịch lại — để BÁO CÁO, không để ghi.
  List<Map<String, dynamic>> tomTatCachLy({int gioiHan = 500}) => _db
      .select(
          'SELECT video_id, locale, COUNT(*) AS so, MAX(attempts) AS luot '
          'FROM translation_qa_quarantine '
          'GROUP BY video_id, locale ORDER BY video_id, locale LIMIT ?',
          [gioiHan])
      .map((r) => Map<String, dynamic>.from(r))
      .toList();

  // --- chỉ dùng trong test: bẻ đúng một thứ để chứng minh cổng bắt được ---
  void xoaBanDichChoTest(int sentenceId, String lang) {
    final r = _db.select(
        'SELECT translations_json FROM sentences WHERE id = ?', [sentenceId]);
    final m = Map<String, dynamic>.from(
        jsonDecode(r.first['translations_json'] as String) as Map)..remove(lang);
    _db.execute('UPDATE sentences SET translations_json = ? WHERE id = ?',
        [jsonEncode(m), sentenceId]);
  }

  void xoaDauQaChoTest(int sentenceId, String lang) {
    final r = _db.select(
        'SELECT validated_json FROM sentences WHERE id = ?', [sentenceId]);
    final m = Map<String, dynamic>.from(
        jsonDecode((r.first['validated_json'] as String?) ?? '{}') as Map)
      ..remove(lang);
    _db.execute('UPDATE sentences SET validated_json = ? WHERE id = ?',
        [jsonEncode(m), sentenceId]);
  }

  void xoaRubyChoTest(int videoId) =>
      _db.execute("UPDATE sentences SET tokens_json = '[]' WHERE video_id = ?",
          [videoId]);

  void datMocThoiGianChoTest(int videoId, int ord, int start, int end) =>
      _db.execute(
          'UPDATE sentences SET start_ms = ?, end_ms = ? '
          'WHERE video_id = ? AND ord = ?',
          [start, end, videoId, ord]);

  void datOrdChoTest(int videoId, int ordCu, int ordMoi) => _db.execute(
      'UPDATE sentences SET ord = ? WHERE video_id = ? AND ord = ?',
      [ordMoi, videoId, ordCu]);

  /// CỔNG XUẤT BẢN CỨNG. Trả `(đạt, danh sách lý do trượt)`.
  ///
  /// Luật của sếp: **UNKNOWN = FAIL = KHÔNG PUBLISH**. Nên cổng này nhìn DỮ
  /// LIỆU, không nhìn trạng thái — trạng thái đã nói dối một lần hôm nay (chip
  /// furigana xanh khi không có ruby nào).
  ///
  /// Liệt kê ĐỦ mọi lý do thay vì dừng ở cái đầu: sếp cần thấy hết vấn đề
  /// trong một lần, không phải sửa từng cái rồi chạy lại.
  ({bool ok, List<String> thieu}) congXuatBan(int videoId) {
    final thieu = <String>[];
    final v = video(videoId);
    if (v == null) return (ok: false, thieu: ['KHONG_CO_VIDEO']);

    // `needs_attention` do CHÍNH cổng này đặt ở vòng trước cũng phải được xét
    // lại — nếu không, lần chặn đầu tiên khoá video vĩnh viễn dù nguyên nhân
    // gốc đã được sửa. Đó là bẫy tự-khoá, gặp thật ở video 301.
    final st = (v['status'] as String?) ?? '';
    final ly = ((v['error_reason'] as String?) ?? '').trim();
    final lyDoCuaCong = ly.startsWith('Cổng xuất bản chưa đạt');
    if ((st != 'completed' && st != 'needs_attention') ||
        (ly.isNotEmpty && !lyDoCuaCong)) {
      thieu.add('TRANG_THAI_VIDEO');
    }
    if ((v['published_at']) != null) thieu.add('DA_PUBLISH');

    final cau = sentences(videoId)
        .where((s) => (s['text_jp'] as String) != kSubPlaceholder)
        .toList();
    if (cau.isEmpty) {
      thieu.add('PHU_DE');
      return (ok: false, thieu: thieu);
    }

    final ords = cau.map((s) => s['ord'] as int).toList();
    if (ords.toSet().length != ords.length) thieu.add('ORD_TRUNG');

    // Cổng KHÔNG đọc `furigana_status` nữa, kể cả khi nhãn đó nay do máy chủ
    // tính: nhãn là bản sao, và bản sao thì có lúc cũ. Cổng đọc thẳng dữ liệu.
    //
    // Bỏ luôn lý do `FURIGANA` (suy từ nhãn) — video chưa từng được gắn ruby
    // rơi vào `FURIGANA_RONG`, còn video gắn dở rơi vào `FURIGANA_THIEU:<n>`
    // khi cờ chặt bật. Hai lý do đó nói được nhiều hơn hẳn.
    //
    // KHÔNG tin trạng thái: đo ĐỘ PHỦ THẬT trong dữ liệu.
    //
    // Hai mức, và mức chặt nằm sau công tắc CÓ CHỦ Ý:
    //
    //  • mặc định (`FURIGANA_STRICT_GATE` chưa bật): giữ nếp cũ — chỉ chặn khi
    //    KHÔNG có ruby nào. Yếu, và biết là yếu: một câu có ruby trên 498 câu
    //    vẫn qua. Nhưng siết cổng TRƯỚC khi backlog được vá xong sẽ đẩy hàng
    //    loạt video sang `needs_attention` và làm đường ống zero-touch đứng im.
    //
    //  • bật cờ: chỉ COMPLETE hoặc NOT_APPLICABLE mới qua. PARTIAL và MISSING
    //    đều fail-closed, kèm ĐÚNG số câu còn thiếu để sếp biết còn bao xa.
    //
    // Cùng một `doPhuFurigana` với cửa `pending`, route ghi, nhãn video và
    // giao diện admin — không có chỗ nào tự tính lại.
    final phu = doPhuFurigana(videoId);
    if (_congFuriganaChat()) {
      if (!phuDat(phu.loai)) thieu.add('FURIGANA_THIEU:${phu.thieu}');
    } else if (phu.coBatKy == 0 && phu.can > 0) {
      thieu.add('FURIGANA_RONG');
    }

    var mocSai = 0, chepNguyen = 0;
    for (final s in cau) {
      final st = (s['start_ms'] as num?)?.toInt() ?? 0;
      final en = (s['end_ms'] as num?)?.toInt() ?? 0;
      if (en <= st) mocSai++;

      final tr = Map<String, dynamic>.from(
          jsonDecode(s['translations_json'] as String) as Map);
      final qa = Map<String, dynamic>.from(
          jsonDecode((s['validated_json'] as String?) ?? '{}') as Map);
      final jp = (s['text_jp'] as String).trim();
      // Câu không có chữ Nhật thì không đòi bản dịch — xem `coChuDeDich`.
      if (!coChuDeDich(jp)) continue;
      for (final l in kTiengDangBat) {
        final vTr = ((tr[l] as String?) ?? '').trim();
        if (vTr.isEmpty) {
          if (!thieu.contains('DICH_THIEU:$l')) thieu.add('DICH_THIEU:$l');
        } else if (vTr == jp) {
          chepNguyen++;
        }
        if (((qa[l] as String?) ?? '').isEmpty &&
            !thieu.contains('QA_THIEU:$l')) {
          thieu.add('QA_THIEU:$l');
        }
      }
    }
    if (mocSai > 0) thieu.add('MOC_THOI_GIAN');
    if (chepNguyen > 0) thieu.add('CHEP_NGUYEN');

    // Việc còn HỎNG ⇒ chưa xong, chưa publish. Chỉ tính việc hỏng CHƯA ĐƯỢC
    // GIẢI QUYẾT — xem `videoCoViecHongThat`.
    if (videoCoViecHongThat(videoId)) thieu.add('VIEC_HONG');
    return (ok: thieu.isEmpty, thieu: thieu);
  }

  /// Điều kiện SQL: việc hỏng `f` CHƯA được một lần làm lại thành công nào
  /// SAU nó giải quyết.
  ///
  /// Một lượt worker mất liên lạc (LEASE_EXPIRED) để lại dòng FAILED vĩnh
  /// viễn, kể cả khi việc làm lại ngay sau đó đã XONG. Bản trước tính MỌI
  /// dòng FAILED trong lịch sử, nên đo trên production 8/12: 16 video đủ phụ
  /// đề, furigana, dịch và QA vẫn bị chặn mãi — video 495 mang 15 dòng hỏng
  /// cũ. Không có lối ra: "chạy lại" việc hỏng bị chỉ mục một-việc-sống chặn
  /// (việc đã xong đang CHỜ DUYỆT vẫn là việc sống), còn "từ chối" lại đẻ
  /// thêm một dòng FAILED.
  ///
  /// Chỉ PUBLISHED / READY_FOR_REVIEW SAU (id lớn hơn) mới xoá được một lần
  /// hỏng. PENDING/PROCESSING chưa chứng minh gì; việc hỏng MỚI NHẤT vẫn chặn.
  static const _sqlHongChuaGiai = "f.status = 'FAILED' AND NOT EXISTS ("
      'SELECT 1 FROM video_jobs k WHERE k.video_id = f.video_id '
      "AND k.id > f.id AND k.status IN ('READY_FOR_REVIEW','PUBLISHED'))";

  /// Video này còn việc hỏng CHƯA được giải quyết không. Cổng xuất bản và
  /// bảng điều hành Admin cùng gọi điều kiện này — không chỗ nào tự tính.
  bool videoCoViecHongThat(int videoId) => _db.select(
      'SELECT 1 FROM video_jobs f WHERE f.video_id = ? AND $_sqlHongChuaGiai '
      'LIMIT 1',
      [videoId]).isNotEmpty;

  /// Tập video còn việc hỏng chưa giải quyết — MỘT truy vấn cho cả bảng ops.
  Set<int> _videoCoViecHongThat() => {
        for (final r in _db.select(
            'SELECT DISTINCT f.video_id FROM video_jobs f '
            'WHERE $_sqlHongChuaGiai'))
          r['video_id'] as int
      };

  /// Việc còn SỐNG của video này (PENDING/PROCESSING/CHỜ DUYỆT), nếu có.
  ///
  /// Dùng để bấm "Dịch" hai lần không đẻ ra hai việc. `enqueueVideoJob` đã tự
  /// chống trùng, nhưng nó trả về việc cũ một cách im lặng — trang admin cần
  /// biết là "đã có rồi" để báo cho sếp, chứ không báo "vừa xếp xong".
  Map<String, dynamic>? videoJobDangSong(int videoId) {
    final r = _db.select(
        'SELECT * FROM video_jobs WHERE video_id = ? AND status IN $_jobAlive '
        'ORDER BY id DESC LIMIT 1',
        [videoId]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  /// Những thứ tiếng còn thiếu bản dịch ở BẤT KỲ câu nào của video.
  ///
  /// Khác `missingRequiredLocales` (chỉ xét 4 tiếng của cổng hoàn thành): ở đây
  /// xét cả bảy, vì nút của sếp ghi "Dịch 7 ngôn ngữ" — còn thiếu tiếng nào thì
  /// vẫn còn việc để làm.
  /// Số câu THẬT SỰ cần bản dịch (bỏ câu giữ chỗ và câu chỉ có dấu câu).
  /// Đây là mẫu số của tiến độ; tính cả câu không có gì để dịch thì tiến độ
  /// không bao giờ chạm đáy.
  int soCauCanDich(int videoId) => _db
      .select('SELECT text_jp FROM sentences WHERE video_id = ?', [videoId])
      .where((r) {
        final jp = (r['text_jp'] as String?) ?? '';
        return jp != kSubPlaceholder && coChuDeDich(jp);
      })
      .length;

  /// Đã dịch được bao nhiêu ô, theo từng tiếng đang bật. Chỉ ĐỌC — dùng để
  /// nhìn tiến độ bên trong một tiếng chưa xong.
  Map<String, int> demODaDich(int videoId,
      {List<String> locales = kTiengDangBat}) {
    final rows = _db.select(
        'SELECT text_jp, translations_json FROM sentences WHERE video_id = ?',
        [videoId]);
    final dem = {for (final l in locales) l: 0};
    for (final r in rows) {
      final jp = (r['text_jp'] as String?) ?? '';
      if (jp == kSubPlaceholder || !coChuDeDich(jp)) continue;
      final m = jsonDecode((r['translations_json'] as String?) ?? '{}');
      if (m is! Map) continue;
      for (final l in locales) {
        if (((m[l] as String?) ?? '').trim().isNotEmpty) dem[l] = dem[l]! + 1;
      }
    }
    return dem;
  }

  /// Mặc định theo BỐN tiếng đang dịch (thu 27/9). Trước đây là bảy, và đó
  /// chính là chỗ 47 video đã xong cả bốn tiếng chính vẫn bị đếm là còn thiếu.
  List<String> thieuBanDich(int videoId,
      {List<String> locales = const ['vi', 'my', 'ne', 'id']}) {
    // Lọc ở Dart chứ không nhét thêm điều kiện vào SQL: chỉ cần một câu CÓ CHỮ
    // mà thiếu bản dịch là đủ kết luận, và đọc thẳng dữ liệu thì rõ ràng hơn
    // một biểu thức GLOB dài trong chuỗi.
    //
    // Câu chỉ có dấu câu (`。`) không có gì để dịch — đưa cho worker chỉ tốn
    // một lượt gọi rồi bị bộ kiểm chặn, và video kẹt vĩnh viễn (ca thật: video
    // 301 ord 39).
    final rows = _db.select(
        'SELECT text_jp, translations_json FROM sentences WHERE video_id = ?',
        [videoId]);
    final thieu = <String>[];
    for (final l in locales) {
      for (final r in rows) {
        final jp = (r['text_jp'] as String?) ?? '';
        if (jp == kSubPlaceholder || !coChuDeDich(jp)) continue;
        final m = jsonDecode((r['translations_json'] as String?) ?? '{}');
        if (m is! Map) continue;
        if (((m[l] as String?) ?? '').trim().isEmpty) {
          thieu.add(l);
          break;
        }
      }
    }
    return thieu;
  }

  // ---------------- Nạp bản dịch từ worker ngoài ----------------

  /// Khoá ổn định của một câu, phải KHỚP với thứ worker gửi lên.
  ///
  /// Gắn cả nội dung câu vào khoá: đổi câu là đổi khoá, nên không thể lặng lẽ
  /// tráo nội dung mà vẫn giữ khoá cũ.
  static String stableIdCua(int videoId, int ord, String textJp) {
    final h = sha256.convert(utf8.encode('$videoId:$ord:$textJp'))
        .toString()
        .substring(0, 10);
    return 'v$videoId-s$ord-$h';
  }

  /// Vân tay của TOÀN BỘ nguồn một video.
  ///
  /// Worker claim job xong, phụ đề có thể bị xử lý lại. Nếu nguồn đã đổi thì
  /// bản dịch worker gửi về là dịch của một văn bản KHÁC — ghi vào là làm hỏng
  /// dữ liệu một cách âm thầm. Vân tay này để máy chủ từ chối kết quả cũ.
  String sourceRevision(int videoId) {
    final rs = _db.select(
        'SELECT ord, text_jp FROM sentences WHERE video_id = ? ORDER BY ord',
        [videoId]);
    final b = StringBuffer();
    for (final r in rs) {
      b..write(r['ord'])..write('\u0001')..write(r['text_jp'])..write('\u0002');
    }
    return sha256.convert(utf8.encode(b.toString())).toString().substring(0, 16);
  }

  /// stable_id → id câu, để đối chiếu thứ worker gửi lên.
  Map<String, int> banDoStableId(int videoId) {
    final rs = _db.select(
        'SELECT id, ord, text_jp FROM sentences WHERE video_id = ? ORDER BY ord',
        [videoId]);
    return {
      for (final r in rs)
        stableIdCua(videoId, r['ord'] as int, r['text_jp'] as String):
            r['id'] as int
    };
  }

  /// Lượt nộp này đã ghi rồi chưa? Trả số đơn vị đã ghi, hoặc null.
  int? luotNopDaCo(String idemKey) {
    final r = _db.select(
        'SELECT units_written FROM translation_submissions WHERE idem_key = ?',
        [idemKey]);
    return r.isEmpty ? null : r.first['units_written'] as int;
  }

  /// Ghi bản dịch trong MỘT giao dịch. Hỏng giữa chừng thì không ghi gì.
  ///
  /// [ganDe] = false: không đè bản dịch đã có. Đè một bản đã qua kiểm duyệt chỉ
  /// vì worker chạy lại là mất công người ta đã soát.
  ({int viet, int boQua}) ghiBanDich({
    required String idemKey,
    required int jobId,
    required int videoId,
    required String sourceRevision,
    required Map<int, Map<String, String>> theoCauId,
    String? provider,
    String? model,
    String? validatorVersion,
    String? batchPolicyVersion,
    bool ganDe = false,
    Set<String> choDe = const {},
  }) {
    var viet = 0;
    var boQua = 0;
    _db.execute('BEGIN IMMEDIATE');
    try {
      for (final e in theoCauId.entries) {
        final r = _db.select(
            'SELECT translations_json, validated_json FROM sentences '
            'WHERE id = ?',
            [e.key]);
        if (r.isEmpty) continue;
        final m = Map<String, dynamic>.from(
            jsonDecode(r.first['translations_json'] as String) as Map);
        final qa = Map<String, dynamic>.from(
            jsonDecode((r.first['validated_json'] as String?) ?? '{}') as Map);
        var doi = false;
        for (final t in e.value.entries) {
          final cu = (m[t.key] as String?) ?? '';
          // `choDe` chỉ chứa những ô ĐANG NẰM TRONG DIỆN DỊCH LẠI: bản dịch cũ
          // đã trượt bộ kiểm tất định và băm vẫn khớp. Đè lên một ô như thế là
          // thay thứ hỏng bằng thứ đã qua kiểm, không phải xoá công người soát.
          final duocDe = ganDe || choDe.contains('${e.key}|${t.key}');
          if (cu.trim().isNotEmpty && !duocDe) {
            boQua++;
            continue;
          }
          m[t.key] = t.value;
          // Ghi kèm DẤU VẾT QA: ô này qua bộ kiểm phiên bản nào. Cổng xuất bản
          // đòi dấu vết cho mọi ô — không có nghĩa là không đo được, và không
          // đo được thì không publish.
          qa[t.key] = validatorVersion ?? '?';
          doi = true;
          viet++;
        }
        if (doi) {
          _db.execute(
              'UPDATE sentences SET translations_json = ?, validated_json = ? '
              'WHERE id = ?',
              [jsonEncode(m), jsonEncode(qa), e.key]);
          // Ô vừa nhận bản dịch MỚI kèm dấu vết ⇒ rời diện dịch lại. Không xoá
          // ở đây thì cửa /source cứ phát lại mãi một ô đã sửa xong.
          for (final t in e.value.keys) {
            _db.execute(
                'DELETE FROM translation_qa_quarantine '
                'WHERE sentence_id = ? AND locale = ?',
                [e.key, t]);
          }
        }
      }
      _db.execute(
          'INSERT OR REPLACE INTO translation_submissions '
          '(idem_key, job_id, video_id, source_revision, provider, model, '
          'validator_version, batch_policy_version, units_written, created_at) '
          'VALUES (?,?,?,?,?,?,?,?,?,?)',
          [idemKey, jobId, videoId, sourceRevision, provider, model,
           validatorVersion, batchPolicyVersion, viet, _now()]);
      // Có tiến ⇒ xoá dấu "vòng không tiến". Không xoá thì một video đông câu
      // (dịch nhiều vòng mới xong) sẽ tụt hạng dần y như một video kẹt thật,
      // và rốt cuộc không bao giờ xong.
      if (viet > 0) {
        _db.execute(
            'UPDATE video_jobs SET luot_khong_tien = 0 WHERE id = ?', [jobId]);
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return (viet: viet, boQua: boQua);
  }

  // ---------------- Progress ----------------

  Map<String, dynamic> progress(int userId) {
    final r = _db.select('SELECT * FROM progress WHERE user_id = ?', [userId]);
    if (r.isEmpty) {
      _db.execute('INSERT INTO progress (user_id) VALUES (?)', [userId]);
      return progress(userId);
    }
    return Map<String, dynamic>.from(r.first);
  }

  void saveProgress(int userId, Map<String, dynamic> p) {
    _db.execute(
      'UPDATE progress SET goal_words=?, today_words=?, total_words=?, streak=?, last_study_day=? WHERE user_id=?',
      [
        p['goal_words'],
        p['today_words'],
        p['total_words'],
        p['streak'],
        p['last_study_day'],
        userId,
      ],
    );
  }

  // ---------------- Vocabulary ----------------

  List<Map<String, dynamic>> vocabList(int userId) {
    final r = _db.select(
        'SELECT id, term, reading, meaning, jlpt FROM vocab WHERE user_id = ? ORDER BY id DESC',
        [userId]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  int vocabCount(int userId) => _db.select(
          'SELECT COUNT(*) c FROM vocab WHERE user_id = ?', [userId]).first['c']
      as int;

  /// Thêm từ; nếu đã có (cùng term) thì trả về bản cũ, không tạo trùng.
  Map<String, dynamic> addVocab(
      int userId, String term, String reading, String meaning, String jlpt) {
    final dup = _db.select(
        'SELECT id, term, reading, meaning, jlpt FROM vocab WHERE user_id = ? AND term = ?',
        [userId, term]);
    if (dup.isNotEmpty) return Map<String, dynamic>.from(dup.first);
    _db.execute(
      'INSERT INTO vocab (user_id, term, reading, meaning, jlpt, created_at) VALUES (?,?,?,?,?,?)',
      [
        userId,
        term,
        reading,
        meaning,
        jlpt,
        DateTime.now().millisecondsSinceEpoch
      ],
    );
    final id = _db.lastInsertRowId;
    return {
      'id': id,
      'term': term,
      'reading': reading,
      'meaning': meaning,
      'jlpt': jlpt
    };
  }

  void deleteVocab(int userId, int id) {
    _db.execute('DELETE FROM vocab WHERE user_id = ? AND id = ?', [userId, id]);
  }

  /// Đã có video OFFICIAL với youtubeId này chưa (chặn thêm trùng hàng loạt).
  bool officialVideoExists(String youtubeId) {
    final r = _db.select(
        'SELECT 1 FROM videos WHERE youtube_id = ? AND is_official = 1 LIMIT 1',
        [youtubeId]);
    return r.isNotEmpty;
  }

  /// Câu phụ đề GIẢ chèn kèm khi tạo video (giữ màn Study không rỗng cho tới
  /// khi có phụ đề thật). Nhận diện video "chưa có phụ đề" đều dựa vào hằng này.
  static const kSubPlaceholder = '字幕はまだありません';

  /// Đưa video CHƯA có phụ đề thật (chỉ có câu placeholder) về duration 0.
  ///
  /// Trước 11/8/2026 câu placeholder có end_ms=60000 và video duration_ms=60000
  /// → app lấy mốc cuối của phụ đề làm độ dài bài, nên video 20 phút tự bắn
  /// màn "đã học xong bài" sau đúng 1 phút. Đưa cả hai về 0 để app biết
  /// "chưa có phụ đề" thay vì "bài dài 1 phút". Tách thành hàm để test được.
  void fixPlaceholderDurations() {
    _db.execute(
        'UPDATE sentences SET end_ms = 0 WHERE text_jp = ? AND end_ms <> 0',
        [kSubPlaceholder]);
    _db.execute(
        'UPDATE videos SET duration_ms = 0 WHERE duration_ms > 0 AND NOT EXISTS '
        '(SELECT 1 FROM sentences s WHERE s.video_id = videos.id AND s.text_jp <> ?)',
        [kSubPlaceholder]);
  }

  /// Video đã có phụ đề THẬT chưa (có ít nhất 1 câu không phải placeholder).
  bool videoHasRealSubs(int videoId) {
    final r = _db.select(
        'SELECT 1 FROM sentences WHERE video_id = ? AND text_jp <> ? LIMIT 1',
        [videoId, kSubPlaceholder]);
    return r.isNotEmpty;
  }

  /// Tạo video người dùng thêm (YouTube). Kèm 1 câu placeholder để màn Study
  /// hoạt động; phụ đề AI (ASR) là tính năng sau.
  ///
  /// ⚠️ duration_ms và end_ms của câu placeholder đều = 0 CÓ CHỦ Ý: app tính
  /// "đã học xong bài" theo mốc cuối của phụ đề, nên mọi giá trị > 0 (trước đây
  /// là 60000) sẽ khiến video dài 20 phút tự báo hoàn thành sau 1 phút.
  int createVideo({
    required String title,
    required String channel,
    required String level,
    required String youtubeId,
    int? ownerUserId,
    /// Ngôn ngữ đích cho video RIÊNG — CHỐT tại lúc tạo, xem `requested_locale`.
    String? requestedLocale,
    bool official = false,
    String? ytTitle,
    String? ytChannel,
  }) {
    _db.execute(
      'INSERT INTO videos (title, channel, level, color, youtube_id, '
      'duration_ms, owner_user_id, is_official, yt_title, yt_channel, '
      'requested_locale) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [
        title,
        channel,
        level,
        0xFF0EA5E9,
        youtubeId,
        0,
        ownerUserId,
        official ? 1 : 0,
        ytTitle,
        ytChannel,
        requestedLocale,
      ],
    );
    final vid = _db.lastInsertRowId;
    _db.execute(
      'INSERT INTO sentences (video_id, ord, start_ms, end_ms, text_jp, tokens_json, words_json, translations_json) VALUES (?,?,?,?,?,?,?,?)',
      [
        vid,
        0,
        0,
        0, // end_ms = 0 → app KHÔNG coi đây là video dài 60 giây
        kSubPlaceholder,
        jsonEncode([
          {'surface': kSubPlaceholder, 'tappable': false}
        ]),
        '[]',
        // KHÔNG hứa tính năng tương lai ở đây: câu này hiện trong app nên phải
        // nói đúng việc người học làm được NGAY (App Store 2.1 loại nội dung
        // kiểu "sẽ có ở bản sau").
        jsonEncode({
          'vi': 'Video này chưa có phụ đề trong XS GO. Bấm nút CC trên trình '
              'phát để dùng phụ đề của YouTube.'
        }),
      ],
    );
    return vid;
  }

  /// Xoá video CỦA user (chỉ khi owner_user_id khớp). Trả số dòng đã xoá:
  /// 0 = không phải video của user (hoặc video seed dùng chung) → không xoá.
  int deleteVideo(int id, int userId) {
    _db.execute(
        'DELETE FROM videos WHERE id = ? AND owner_user_id = ?', [id, userId]);
    final n = _db.updatedRows;
    if (n > 0) _donFavoriteTheoVideo(id);
    return n;
  }

  // ---------------- Admin: videos (kiểm duyệt mọi video) ----------------

  /// Admin xoá BẤT KỲ video nào (kể cả seed/của user khác).
  void adminDeleteVideo(int id) {
    _db.execute('DELETE FROM videos WHERE id = ?', [id]);
    _donFavoriteTheoVideo(id);
  }

  /// Admin sửa video: đổi tiêu đề/kênh/level, gắn/bỏ cờ official, ẩn/hiện.
  /// Cấp độ hợp lệ. Giá trị lạ bị BỎ QUA (giữ nguyên giá trị cũ) thay vì ghi
  /// vào — một cấp độ rác làm video biến mất khỏi mọi bộ lọc.
  static const kCapDo = {'N5', 'N4', 'N3', 'N2', 'N1'};

  /// Sửa metadata video. Trường KHÔNG gửi thì GIỮ NGUYÊN.
  ///
  /// Đó là điểm quan trọng nhất ở đây: một màn hình sửa tiêu đề gửi thiếu mô
  /// tả không được xoá mô tả. Muốn đặt về rỗng thì gửi chuỗi rỗng — cố ý, chứ
  /// không phải do quên.
  void adminUpdateVideo(int id,
      {String? title,
      String? channel,
      String? level,
      String? description,
      String? category,
      String? topic,
      String? tags,
      bool? official,
      bool? hidden}) {
    final sets = <String>[];
    final args = <Object?>[];
    for (final e in {
      'description': description,
      'category': category,
      'topic': topic,
      'tags': tags,
    }.entries) {
      if (e.value != null) {
        sets.add('${e.key} = ?');
        args.add(e.value);
      }
    }
    if (title != null) {
      sets.add('title = ?');
      args.add(title);
    }
    if (channel != null) {
      sets.add('channel = ?');
      args.add(channel);
    }
    if (level != null && kCapDo.contains(level)) {
      sets.add('level = ?');
      args.add(level);
    }
    if (official != null) {
      sets.add('is_official = ?');
      args.add(official ? 1 : 0);
    }
    if (hidden != null) {
      sets.add('hidden = ?');
      args.add(hidden ? 1 : 0);
    }
    if (sets.isEmpty) return;
    args.add(id);
    _db.execute('UPDATE videos SET ${sets.join(', ')} WHERE id = ?', args);
  }

  // ---------------- Playlists (danh sách phát) ----------------

  /// Danh sách phát kèm video (chỉ video chính thức & không ẩn) — cho Khám phá.
  List<Map<String, dynamic>> playlists() {
    final pls = _db.select('SELECT * FROM playlists ORDER BY position, id');
    return pls.map((p) {
      final vids = _db.select('''
        SELECT v.id, v.title, v.channel, v.level, v.color, v.youtube_id,
               v.duration_ms
        FROM playlist_videos pv
        JOIN videos v ON v.id = pv.video_id
        WHERE pv.playlist_id = ? AND v.hidden = 0 AND v.is_official = 1
        ORDER BY pv.position, pv.video_id
      ''', [p['id']]);
      return {
        ...Map<String, dynamic>.from(p),
        'videos': vids.map((r) => Map<String, dynamic>.from(r)).toList(),
      };
    }).toList();
  }

  int createPlaylist(
      {required String title,
      String description = '',
      String level = '',
      int color = 0xFF0EA5E9,
      int position = 0,
      String section = 'home'}) {
    _db.execute(
      'INSERT INTO playlists (title, description, level, color, position, section, created_at) VALUES (?,?,?,?,?,?,?)',
      [
        title,
        description,
        level,
        color,
        position,
        section,
        DateTime.now().millisecondsSinceEpoch
      ],
    );
    return _db.lastInsertRowId;
  }

  /// Xoá nhiều video một lần (admin dọn nhanh — kể cả video seed/official).
  /// Sentences + playlist_videos tự xoá theo (ON DELETE CASCADE).
  /// Gói trong MỘT transaction: nhanh hơn hẳn (1 fsync) và không xoá dở dang.
  int adminDeleteVideos(List<int> ids) {
    var n = 0;
    _db.execute('BEGIN');
    try {
      for (final id in ids) {
        _db.execute('DELETE FROM videos WHERE id = ?', [id]);
        n += _db.updatedRows;
        _donFavoriteTheoVideo(id);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return n;
  }

  void updatePlaylist(int id,
      {String? title,
      String? description,
      String? level,
      int? position,
      String? section}) {
    final sets = <String>[];
    final args = <Object?>[];
    if (title != null) {
      sets.add('title = ?');
      args.add(title);
    }
    if (description != null) {
      sets.add('description = ?');
      args.add(description);
    }
    if (level != null) {
      sets.add('level = ?');
      args.add(level);
    }
    if (position != null) {
      sets.add('position = ?');
      args.add(position);
    }
    if (section != null) {
      sets.add('section = ?');
      args.add(section);
    }
    if (sets.isEmpty) return;
    args.add(id);
    _db.execute('UPDATE playlists SET ${sets.join(', ')} WHERE id = ?', args);
  }

  void deletePlaylist(int id) {
    _db.execute('DELETE FROM playlists WHERE id = ?', [id]);
  }

  bool playlistExists(int id) =>
      _db.select('SELECT 1 FROM playlists WHERE id = ?', [id]).isNotEmpty;

  void addVideoToPlaylist(int playlistId, int videoId, {int position = 0}) {
    _db.execute(
      'INSERT OR REPLACE INTO playlist_videos (playlist_id, video_id, position) VALUES (?,?,?)',
      [playlistId, videoId, position],
    );
  }

  void removeVideoFromPlaylist(int playlistId, int videoId) {
    _db.execute(
        'DELETE FROM playlist_videos WHERE playlist_id = ? AND video_id = ?',
        [playlistId, videoId]);
  }

  // ---------------- Phản hồi người dùng ----------------

  int addFeedback(
      {int? userId,
      String email = '',
      String category = '',
      required String message}) {
    _db.execute(
      'INSERT INTO feedback (user_id, email, category, message, created_at) VALUES (?,?,?,?,?)',
      [userId, email, category, message, DateTime.now().millisecondsSinceEpoch],
    );
    return _db.lastInsertRowId;
  }

  List<Map<String, dynamic>> feedbackList({int limit = 200}) {
    final r = _db.select('''
      SELECT f.id, f.email, f.category, f.message, f.created_at, u.email AS user_email
      FROM feedback f
      LEFT JOIN users u ON u.id = f.user_id
      ORDER BY f.id DESC
      LIMIT ?
    ''', [limit]);
    return r.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  void deleteFeedback(int id) {
    _db.execute('DELETE FROM feedback WHERE id = ?', [id]);
  }

  // ---------------- Translation cache ----------------

  String? cachedTranslation(String hash, String lang) {
    final r = _db.select(
        'SELECT translated FROM translation_cache WHERE hash = ? AND lang = ?',
        [hash, lang]);
    return r.isEmpty ? null : r.first['translated'] as String;
  }

  void putTranslation(String hash, String lang, String translated) {
    _db.execute(
        'INSERT OR REPLACE INTO translation_cache (hash, lang, translated) VALUES (?,?,?)',
        [hash, lang, translated]);
  }

  /// P1 — GỘP DỮ LIỆU TỪ DB CŨ (`incoming.db`) VÀO DB ĐANG CHẠY.
  ///
  /// Bối cảnh: 11/08/2026 app chuyển Fly region sin → sjc và được cấp ổ đĩa
  /// TRẮNG; DB cũ chỉ được copy sang thành `/data/incoming.db` chứ chưa bao giờ
  /// nạp vào. Hàm này nạp phần còn thiếu.
  ///
  /// BẤT BIẾN: chỉ INSERT. Không UPDATE, không DELETE một dòng nào đang có.
  /// Khoá tự nhiên để so trùng: user theo `email`, video theo `youtube_id`,
  /// playlist theo `title`. Trùng → ánh xạ id cũ sang id đang chạy và BỎ QUA.
  /// Chạy nhiều lần vẫn an toàn: lần sau ra toàn số 0.
  ///
  /// Danh sách cột được ĐỌC TỪ SCHEMA lúc chạy (giao của hai DB), không viết
  /// cứng — hai DB lệch cột là chuyện bình thường (DB đang chạy có thêm cột
  /// pipeline `status`, `error_reason`... mà DB cũ không có).
  Map<String, dynamic> mergeFromIncoming(String path, {bool apply = false}) {
    final counts = <String, int>{
      'users': 0,
      'videos': 0,
      'sentences': 0,
      'playlists': 0,
      'playlist_videos': 0,
      'progress': 0,
      'translation_cache': 0,
    };
    final conflicts = <String>[];
    if (!File(path).existsSync()) return {'error': 'Không thấy file $path'};

    /// Cột có ở CẢ HAI bảng (giao) — chỉ copy những cột này.
    List<String> common(String t) {
      final o = _db
          .select('PRAGMA old.table_info($t)')
          .map((r) => r['name'] as String)
          .toSet();
      return _db
          .select('PRAGMA table_info($t)')
          .map((r) => r['name'] as String)
          .where(o.contains)
          .toList();
    }

    /// Dựng `INSERT INTO t (cols) SELECT ... FROM old.t WHERE <where>`.
    /// [override] : cột nào lấy giá trị truyền vào thay vì copy từ DB cũ.
    void copyRow(String table, List<String> cols, Map<String, Object?> override,
        String where, List<Object?> whereArgs) {
      final names = <String>[];
      final exprs = <String>[];
      final args = <Object?>[];
      for (final c in cols) {
        names.add(c);
        if (override.containsKey(c)) {
          exprs.add('?');
          args.add(override[c]);
        } else {
          exprs.add(c);
        }
      }
      override.forEach((k, v) {
        if (!cols.contains(k)) {
          names.add(k);
          exprs.add('?');
          args.add(v);
        }
      });
      _db.execute(
          'INSERT INTO $table (${names.join(',')}) '
          'SELECT ${exprs.join(',')} FROM old.$table WHERE $where',
          [...args, ...whereArgs]);
    }

    _db.execute('ATTACH DATABASE ? AS old', [path]);
    try {
      _db.execute('BEGIN');

      // ---- users: so theo email ----
      final userCols = common('users');
      final liveEmail = <String, int>{};
      for (final r in _db.select('SELECT id, lower(email) e FROM users')) {
        liveEmail[(r['e'] as String?) ?? ''] = r['id'] as int;
      }
      final liveUserIds =
          _db.select('SELECT id FROM users').map((r) => r['id'] as int).toSet();
      final umap = <int, int>{};
      for (final r in _db.select('SELECT id, email FROM old.users')) {
        final oldId = r['id'] as int;
        final em = ((r['email'] as String?) ?? '').toLowerCase();
        final hit = liveEmail[em];
        if (hit != null) {
          umap[oldId] = hit;
          conflicts.add("user '$em' đã có (#$hit) → giữ bản đang chạy");
          continue;
        }
        final newId = liveUserIds.contains(oldId)
            ? liveUserIds.reduce((a, b) => a > b ? a : b) + 1
            : oldId;
        umap[oldId] = newId;
        liveUserIds.add(newId);
        counts['users'] = counts['users']! + 1;
        if (apply) {
          copyRow('users', userCols, {'id': newId}, 'id = ?', [oldId]);
        }
      }

      // ---- videos: so theo youtube_id ----
      final videoCols = common('videos');
      // Khoá tự nhiên: youtube_id. Video KHÔNG có youtube_id (video seed/demo)
      // thì lấy 'title|channel' làm khoá phụ — nếu không, mỗi lần chạy lại sẽ
      // chèn trùng chúng (test `subtitle_guard_test` bắt đúng ca này).
      String vkey(String? yt, String? title, String? channel) =>
          (yt != null && yt.isNotEmpty)
              ? 'yt:$yt'
              : 'tc:${(title ?? '').trim().toLowerCase()}|'
                  '${(channel ?? '').trim().toLowerCase()}';
      final liveYt = <String, int>{};
      for (final r
          in _db.select('SELECT id, youtube_id, title, channel FROM videos')) {
        liveYt[vkey(r['youtube_id'] as String?, r['title'] as String?,
            r['channel'] as String?)] = r['id'] as int;
      }
      final liveVidIds = _db
          .select('SELECT id FROM videos')
          .map((r) => r['id'] as int)
          .toSet();
      final realSubs = _db
          .select("SELECT DISTINCT video_id v FROM old.sentences "
              "WHERE text_jp NOT LIKE '%字幕はまだありません%'")
          .map((r) => r['v'] as int)
          .toSet();
      final hasStatus = _db
          .select('PRAGMA table_info(videos)')
          .any((r) => r['name'] == 'status');
      final vmap = <int, int>{};
      final newVideoIds = <int>{};
      for (final r in _db.select(
          'SELECT id, youtube_id, owner_user_id, title, channel FROM old.videos')) {
        final oldId = r['id'] as int;
        final key = vkey(r['youtube_id'] as String?, r['title'] as String?,
            r['channel'] as String?);
        final hit = liveYt[key];
        if (hit != null) {
          vmap[oldId] = hit;
          conflicts
              .add('video $key đã có (#$hit) → bỏ qua, giữ phụ đề đang chạy');
          continue;
        }
        final newId = liveVidIds.contains(oldId)
            ? liveVidIds.reduce((a, b) => a > b ? a : b) + 1
            : oldId;
        vmap[oldId] = newId;
        liveVidIds.add(newId);
        liveYt[key] = newId;
        newVideoIds.add(newId);
        counts['videos'] = counts['videos']! + 1;
        if (apply) {
          final owner = r['owner_user_id'] as int?;
          final ov = <String, Object?>{'id': newId};
          if (owner != null) ov['owner_user_id'] = umap[owner] ?? owner;
          // Trạng thái phải nói THẬT (P2): chỉ video có phụ đề thật mới xong.
          if (hasStatus) {
            ov['status'] = realSubs.contains(oldId) ? 'completed' : 'pending';
          }
          copyRow('videos', videoCols, ov, 'id = ?', [oldId]);
        }
      }

      // ---- sentences: CHỈ cho video mới chèn (không đụng phụ đề đang chạy) ----
      final sentCols = common('sentences')..remove('id');
      for (final r
          in _db.select('SELECT id, video_id FROM old.sentences ORDER BY id')) {
        final v = vmap[r['video_id'] as int];
        if (v == null || !newVideoIds.contains(v)) continue;
        counts['sentences'] = counts['sentences']! + 1;
        if (apply) {
          copyRow('sentences', sentCols, {'video_id': v}, 'id = ?', [r['id']]);
        }
      }

      // ---- playlists: so theo title ----
      final plCols = common('playlists');
      final livePl = <String, int>{};
      for (final r in _db.select('SELECT id,title FROM playlists')) {
        livePl[((r['title'] as String?) ?? '').trim().toLowerCase()] =
            r['id'] as int;
      }
      final livePlIds = _db
          .select('SELECT id FROM playlists')
          .map((r) => r['id'] as int)
          .toSet();
      final pmap = <int, int>{};
      for (final r in _db.select('SELECT id,title FROM old.playlists')) {
        final oldId = r['id'] as int;
        final key = ((r['title'] as String?) ?? '').trim().toLowerCase();
        final hit = livePl[key];
        if (hit != null) {
          pmap[oldId] = hit;
          conflicts.add("playlist '${r['title']}' đã có (#$hit) → bỏ qua");
          continue;
        }
        final newId = livePlIds.contains(oldId)
            ? livePlIds.reduce((a, b) => a > b ? a : b) + 1
            : oldId;
        pmap[oldId] = newId;
        livePlIds.add(newId);
        counts['playlists'] = counts['playlists']! + 1;
        if (apply)
          copyRow('playlists', plCols, {'id': newId}, 'id = ?', [oldId]);
      }

      // ---- playlist_videos ----
      final pvCols = common('playlist_videos')
        ..remove('playlist_id')
        ..remove('video_id');
      final pvSeen = <String>{};
      for (final r in _db
          .select('SELECT playlist_id p, video_id v FROM playlist_videos')) {
        pvSeen.add('${r['p']}:${r['v']}');
      }
      for (final r in _db
          .select('SELECT playlist_id, video_id FROM old.playlist_videos')) {
        final p = pmap[r['playlist_id'] as int];
        final v = vmap[r['video_id'] as int];
        if (p == null || v == null || pvSeen.contains('$p:$v')) continue;
        pvSeen.add('$p:$v');
        counts['playlist_videos'] = counts['playlist_videos']! + 1;
        if (apply) {
          copyRow(
              'playlist_videos',
              pvCols,
              {'playlist_id': p, 'video_id': v},
              'playlist_id = ? AND video_id = ?',
              [r['playlist_id'], r['video_id']]);
        }
      }

      // ---- progress: chỉ chèn cho user CHƯA có tiến độ (không đè bản mới) ----
      final prCols = common('progress')..remove('user_id');
      final progUsers = _db
          .select('SELECT user_id FROM progress')
          .map((r) => r['user_id'] as int)
          .toSet();
      for (final r in _db.select('SELECT user_id FROM old.progress')) {
        final u = umap[r['user_id'] as int];
        if (u == null) continue;
        if (progUsers.contains(u)) {
          conflicts.add('progress user #$u đã có bản mới hơn → giữ nguyên');
          continue;
        }
        progUsers.add(u);
        counts['progress'] = counts['progress']! + 1;
        if (apply) {
          copyRow('progress', prCols, {'user_id': u}, 'user_id = ?',
              [r['user_id']]);
        }
      }

      // ---- translation_cache: khoá (hash,lang); trùng thì giữ bản đang chạy ----
      counts['translation_cache'] = _db
          .select(
              'SELECT COUNT(*) c FROM old.translation_cache o WHERE NOT EXISTS '
              '(SELECT 1 FROM translation_cache t WHERE t.hash=o.hash AND t.lang=o.lang)')
          .first['c'] as int;
      if (apply) {
        _db.execute(
            'INSERT OR IGNORE INTO translation_cache (hash,lang,translated) '
            'SELECT hash,lang,translated FROM old.translation_cache');
      }

      _db.execute(apply ? 'COMMIT' : 'ROLLBACK');
    } catch (e) {
      try {
        _db.execute('ROLLBACK');
      } catch (_) {}
      _db.execute('DETACH DATABASE old');
      rethrow;
    }
    _db.execute('DETACH DATABASE old');
    return {
      'applied': apply,
      'inserted': counts,
      'updated': 0,
      'deleted': 0,
      'conflicts': conflicts.length,
      'conflictDetails': conflicts.take(20).toList(),
    };
  }


  // ---------------- HÀNG ĐỢI VIDEO (Checkpoint 2) ----------------

  static const _jobAlive =
      "('PENDING','PROCESSING','QA','READY_FOR_REVIEW')";

  int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Xếp video vào hàng. Đã có job còn sống thì TRẢ LẠI job đó, không tạo thêm.
  int enqueueVideoJob(int videoId, {int priority = 0, int maxAttempts = 3}) {
    final existing = _db.select(
        'SELECT id FROM video_jobs WHERE video_id = ? AND status IN $_jobAlive',
        [videoId]);
    if (existing.isNotEmpty) return existing.first['id'] as int;
    final now = _now();
    _db.execute(
        'INSERT INTO video_jobs (video_id, status, priority, max_attempts, '
        "created_at, updated_at) VALUES (?, 'PENDING', ?, ?, ?, ?)",
        [videoId, priority, maxAttempts, now, now]);
    return _db.lastInsertRowId;
  }

  Map<String, dynamic>? videoJob(int id) {
    final r = _db.select('SELECT * FROM video_jobs WHERE id = ?', [id]);
    return r.isEmpty ? null : Map<String, dynamic>.from(r.first);
  }

  List<Map<String, dynamic>> listVideoJobs({String? status, int limit = 100}) {
    final r = status == null
        ? _db.select('SELECT * FROM video_jobs ORDER BY id DESC LIMIT ?', [limit])
        : _db.select(
            'SELECT * FROM video_jobs WHERE status = ? ORDER BY id DESC LIMIT ?',
            [status, limit]);
    return r.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  /// Nhận MỘT job và giữ thuê tới [leaseSeconds] giây.
  ///
  /// Cả bước chọn lẫn bước đánh dấu nằm trong MỘT giao dịch: hai worker gọi
  /// cùng lúc thì chỉ một bên nhận được, bên kia thấy hàng đợi rỗng.
  Map<String, dynamic>? claimVideoJob(
      {required String worker, int leaseSeconds = 900}) {
    Map<String, dynamic>? out;
    _db.execute('BEGIN IMMEDIATE');
    try {
      final r = _db.select(
          "SELECT id FROM video_jobs WHERE status = 'PENDING' "
          // `luot_khong_tien` trước `id`: một việc THỬ MÃI KHÔNG XONG chỉ được
          // chiếm MỘT suất trong vòng quay, không giữ đầu hàng vĩnh viễn.
          //
          // Sự cố 31/8: video 225 còn đúng một ô mà ô đó không bao giờ qua bộ
          // kiểm (bản dịch giữ nguyên chữ Hán 爆笑). Bộ xếp lịch xếp "gần xong
          // đứng trước", cửa nhận việc xếp theo id tăng dần ⇒ nó thắng MỌI
          // lượt, và video sếp vừa thêm không bao giờ tới lượt.
          //
          // CON BUG ĐÓ QUAY LẠI 27/9 qua khe hở bản vá 31/8 để lại: đặt
          // `luot_khong_tien` SAU `priority DESC` chỉ gỡ được bỏ đói TRONG
          // CÙNG một bậc ưu tiên. Giữa hai bậc thì không, và đo được trên
          // production:
          //
          //   ưu tiên 10 · 32 việc · luot_khong_tien 863–864 · chết hẳn
          //   ưu tiên  0 ·  2 việc · luot_khong_tien 0 · giữ 564 ô nguồn SẠCH
          //
          // 32 việc kia mỗi việc đã được xin lại ~864 lần và chưa lần nào tiến
          // được một ô (mọi ô đều trượt bộ kiểm ≥6 lần nên bị treo). Chúng
          // khoá cửa cho hai việc còn dịch được, và bộ đếm đã hô 864 suốt bấy
          // lâu mà không chỗ nào đọc để hành động. Một con số không ai đọc thì
          // bằng không có.
          //
          // Nên việc đã CHỨNG MINH là không tiến được thì MẤT ưu tiên. Không
          // phải bị xoá, không phải bị treo: chỉ xuống cuối hàng, vì ô của nó
          // vẫn cứu được nếu bộ kiểm được vá hoặc sếp hạ ngưỡng treo.
          //
          // Tự đảo lại, không cần ai gỡ tay: `luot_khong_tien` về 0 ngay khi có
          // tiến triển thật, nên ưu tiên trở lại cùng lúc. Không có trạng thái
          // riêng nào phải dọn.
          'ORDER BY (CASE WHEN luot_khong_tien >= $kNguongViecChet THEN -1 '
          '          ELSE priority END) DESC, luot_khong_tien ASC, id ASC '
          'LIMIT 1');
      if (r.isNotEmpty) {
        final id = r.first['id'] as int;
        final now = _now();
        _db.execute(
            "UPDATE video_jobs SET status = 'PROCESSING', lease_owner = ?, "
            'lease_expires_at = ?, attempt = attempt + 1, '
            'started_at = COALESCE(started_at, ?), updated_at = ? WHERE id = ?',
            [worker, now + leaseSeconds * 1000, now, now, id]);
        out = videoJob(id);
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return out;
  }

  /// Gia hạn thuê. Chỉ CHỦ THUÊ mới gia hạn được.
  bool heartbeatVideoJob(int id,
      {required String worker, int leaseSeconds = 900, String? stage}) {
    final now = _now();
    _db.execute(
        'UPDATE video_jobs SET lease_expires_at = ?, updated_at = ?, '
        'stage = COALESCE(?, stage) WHERE id = ? AND lease_owner = ? '
        "AND status = 'PROCESSING'",
        [now + leaseSeconds * 1000, now, stage, id, worker]);
    return _db.updatedRows > 0;
  }

  /// Job hết hạn thuê → trả về PENDING (hoặc FAILED nếu đã hết lượt thử).
  ///
  /// Không có bước này thì worker chết giữa chừng để job kẹt PROCESSING vĩnh
  /// viễn — đúng thứ đã xảy ra với #232 khi DNS chớp một nhịp.
  int releaseStaleVideoJobs() {
    final now = _now();
    final stale = _db.select(
        "SELECT id, attempt, max_attempts FROM video_jobs "
        "WHERE status = 'PROCESSING' AND lease_expires_at IS NOT NULL "
        'AND lease_expires_at < ?',
        [now]);
    for (final row in stale) {
      final done = (row['attempt'] as int) >= (row['max_attempts'] as int);
      _db.execute(
          'UPDATE video_jobs SET status = ?, lease_owner = NULL, '
          'lease_expires_at = NULL, error_code = ?, last_error = ?, '
          'updated_at = ?, completed_at = ? WHERE id = ?',
          [
            done ? 'FAILED' : 'PENDING',
            'LEASE_EXPIRED',
            'Worker mất liên lạc, hết hạn thuê',
            now,
            done ? now : null,
            row['id']
          ]);
    }
    return stale.length;
  }

  /// Worker báo XONG. Trạng thái cuối là READY_FOR_REVIEW — **worker không có
  /// quyền publish**, việc đó phải do admin quyết.
  ///
  /// Gọi nhiều lần vẫn ra một kết quả: đẩy trùng là chuyện thường khi mạng chập
  /// chờn, không được coi là lỗi.
  /// Ngôn ngữ mà nội dung CHÍNH THỨC bắt buộc phải có đủ.
  ///
  /// Bốn thứ tiếng này là lời hứa của XS GO với học viên, không phải tuỳ chọn.
  /// Ai cần chính sách khác (nhập video riêng chẳng hạn) thì truyền
  /// [required] — nhưng đường nội dung chính thức không được hạ xuống.
  static const requiredLocales = ['vi', 'my', 'ne', 'id'];

  /// Ngôn ngữ nào CHƯA dịch xong cho video này, đọc từ DỮ LIỆU ĐÃ LƯU.
  ///
  /// Cố ý không nhận báo cáo của worker làm bằng chứng. Ngày 26/8 worker báo
  /// "xong" hoàn toàn thật thà — nó dịch trọn vẹn đúng những gì được bảo dịch,
  /// mà nó chỉ được bảo dịch tiếng Việt. Lời khai đúng vẫn dẫn tới kết luận
  /// sai; thứ duy nhất đáng tin là đếm cái đang nằm trong bảng.
  ///
  /// Một ngôn ngữ chỉ tính là XONG khi MỌI câu đều có bản dịch không rỗng —
  /// dịch được 90/113 câu không phải là xong.
  List<String> missingRequiredLocales(int videoId, {List<String>? required}) {
    final want = required ?? requiredLocales;
    // Chỉ xét câu CÓ CHỮ. Câu chỉ có dấu câu (`。`) không có gì để dịch —
    // đòi bản dịch cho nó là bắt hệ thống làm điều bất khả.
    final tatCa = _db.select(
        'SELECT text_jp, translations_json FROM sentences WHERE video_id = ?',
        [videoId]);
    // Video KHÔNG có câu nào ⇒ thiếu hết. Đây không phải "đã đủ": chưa có gì
    // để đủ cả.
    if (tatCa.isEmpty) return List<String>.from(want);
    // Chỉ xét câu CÓ CHỮ. Câu chỉ có dấu câu (`。`) không có gì để dịch — đòi
    // bản dịch cho nó là bắt hệ thống làm điều bất khả (ca thật: video 301
    // ord 39, kẹt hai ô vi/id không thể nào điền đúng).
    final rows = tatCa
        .where((r) => coChuDeDich((r['text_jp'] as String?) ?? ''))
        .toList();
    // Có câu nhưng KHÔNG câu nào có chữ ⇒ cũng thiếu hết: một video toàn dấu
    // câu không phải là bài học hoàn chỉnh.
    if (rows.isEmpty) return List<String>.from(want);
    final co = {for (final l in want) l: 0};
    for (final r in rows) {
      final m = jsonDecode((r['translations_json'] as String?) ?? '{}');
      if (m is! Map) continue;
      for (final l in want) {
        if (((m[l] as String?) ?? '').trim().isNotEmpty) co[l] = co[l]! + 1;
      }
    }
    return [for (final l in want) if (co[l]! < rows.length) l];
  }

  /// Worker báo XONG. Trạng thái cuối là READY_FOR_REVIEW — **worker không có
  /// quyền publish**, việc đó phải do admin quyết.
  ///
  /// Trước khi cho qua, ĐẾM LẠI dữ liệu đã lưu. Sửa cờ `--langs` của worker chỉ
  /// vá đúng một đường đi sai; cổng ở đây chặn mọi đường — worker cũ, worker bị
  /// sửa, hay ai đó gọi thẳng bằng `curl`.
  ///
  /// Gọi nhiều lần vẫn ra một kết quả: đẩy trùng là chuyện thường khi mạng chập
  /// chờn, không được coi là lỗi.
  ({bool ok, List<String> missingLocales}) completeVideoJob(int id,
      {required String worker,
      String? qaSummary,
      List<String>? requiredLocalesOverride}) {
    final job = videoJob(id);
    if (job == null) return (ok: false, missingLocales: const <String>[]);
    if (job['status'] == 'READY_FOR_REVIEW' && job['lease_owner'] == worker) {
      return (ok: true, missingLocales: const <String>[]); // đã xong rồi
    }
    if (job['lease_owner'] != worker || job['status'] != 'PROCESSING') {
      return (ok: false, missingLocales: const <String>[]);
    }
    final thieu = missingRequiredLocales(job['video_id'] as int,
        required: requiredLocalesOverride);
    final now = _now();
    if (thieu.isNotEmpty) {
      // Giữ nguyên PROCESSING và GHI LẠI lý do. Job biến mất khỏi hàng đợi mà
      // không để lại dấu vết là thứ không ai gỡ nổi lúc 2 giờ sáng.
      _db.execute(
          "UPDATE video_jobs SET error_code = 'INCOMPLETE_REQUIRED_LOCALES', "
          'luot_khong_tien = luot_khong_tien + 1, '
          "last_error = ?, error_stage = 'QA', updated_at = ? WHERE id = ?",
          ['Thiếu ngôn ngữ bắt buộc: ${thieu.join(', ')}', now, id]);
      return (ok: false, missingLocales: thieu);
    }
    _db.execute(
        "UPDATE video_jobs SET status = 'READY_FOR_REVIEW', stage = 'QA', "
        'qa_summary = COALESCE(?, qa_summary), completed_at = ?, '
        'error_code = NULL, last_error = NULL, error_stage = NULL, '
        "updated_at = ? WHERE id = ? AND lease_owner = ? AND status = 'PROCESSING'",
        [qaSummary, now, now, id, worker]);
    return (ok: _db.updatedRows > 0, missingLocales: const <String>[]);
  }

  /// Worker báo LỖI. [retryable] false ⇒ FAILED ngay, không thử lại.
  bool failVideoJob(int id,
      {required String worker,
      required String errorCode,
      String? message,
      String? stage,
      bool retryable = true}) {
    final job = videoJob(id);
    if (job == null || job['lease_owner'] != worker) return false;
    final done = !retryable ||
        (job['attempt'] as int) >= (job['max_attempts'] as int);
    final now = _now();
    _db.execute(
        'UPDATE video_jobs SET status = ?, lease_owner = NULL, '
        'lease_expires_at = NULL, error_code = ?, last_error = ?, '
        'error_stage = COALESCE(?, stage), updated_at = ?, completed_at = ? '
        'WHERE id = ?',
        [
          done ? 'FAILED' : 'PENDING',
          errorCode,
          message,
          stage,
          now,
          done ? now : null,
          id
        ]);
    return true;
  }

  /// Admin cho chạy lại một job: về PENDING và ĐẶT LẠI số lần thử.
  ///
  /// Trả `false` khi việc chạy lại sẽ gây hại, và có đúng hai trường hợp như
  /// vậy:
  ///
  /// * **Đã PUBLISHED.** Video đang phát cho học viên. Kéo nó về hàng đợi
  ///   nghĩa là nội dung có thể đổi dưới chân người đang học giữa buổi.
  ///   Muốn làm lại thật thì gỡ xuất bản trước — một hành động riêng, có ý
  ///   thức, chứ không phải hệ quả phụ của nút "chạy lại".
  /// * **Đang PROCESSING mà hạn thuê CÒN.** Có worker đang thật sự làm. Đưa
  ///   job về PENDING thì worker thứ hai nhận ngay trong lúc worker thứ nhất
  ///   vẫn đang dịch — chạy TRÙNG, đốt đôi tiền, hai bên ghi đè nhau. Hạn thuê
  ///   HẾT rồi thì ngược lại: đó chính là đường cứu job kẹt.
  bool retryVideoJob(int id) {
    final job = videoJob(id);
    if (job == null) return false;
    if (job['status'] == 'PUBLISHED') return false;
    if (job['status'] == 'PROCESSING' &&
        (job['lease_expires_at'] as int? ?? 0) > _now()) return false;
    final now = _now();
    _db.execute(
        "UPDATE video_jobs SET status = 'PENDING', attempt = 0, "
        'lease_owner = NULL, lease_expires_at = NULL, error_code = NULL, '
        'last_error = NULL, error_stage = NULL, completed_at = NULL, '
        'updated_at = ? WHERE id = ?',
        [now, id]);
    return true;
  }

  /// Admin duyệt và ĐƯA RA cho học viên. **Chỉ admin** — worker không có
  /// đường nào tới đây.
  /// Chỉ đi được từ READY_FOR_REVIEW. Điều kiện này đã có ở tầng HTTP, nhưng
  /// nó phải nằm ở ĐÂY nữa: tầng HTTP là thứ dễ mọc thêm route mới nhất, và
  /// một route quên kiểm sẽ đưa thẳng video chưa ai xem ra cho học viên.
  bool publishVideoJob(int id) {
    final job = videoJob(id);
    if (job == null || job['status'] != 'READY_FOR_REVIEW') return false;
    final now = _now();
    _db.execute(
        "UPDATE video_jobs SET status = 'PUBLISHED', completed_at = ?, "
        "updated_at = ? WHERE id = ? AND status = 'READY_FOR_REVIEW'",
        [now, now, id]);
    final ok = _db.updatedRows > 0;
    if (ok) {
      // COALESCE: lần duyệt ĐẦU TIÊN đặt mốc, các lần sau giữ nguyên. Sửa một
      // lỗi chính tả rồi duyệt lại không được biến video thành "mới" và đẩy
      // một video thật sự mới ra khỏi danh sách.
      //
      // `owner_user_id IS NULL` — video RIÊNG của người dùng không bao giờ
      // nhận mốc xuất bản công khai.
      _db.execute(
          'UPDATE videos SET published_at = COALESCE(published_at, ?) '
          'WHERE id = ? AND owner_user_id IS NULL',
          [now, job['video_id']]);
    }
    return ok;
  }

  /// Admin từ chối — job thành FAILED kèm lý do để còn lần theo.
  /// Admin từ chối — job thành FAILED kèm lý do để còn lần theo.
  ///
  /// Không từ chối được job ĐÃ PUBLISHED: nó đang phát cho học viên, và đánh
  /// dấu FAILED sau lưng chỉ làm bảng trạng thái nói dối chứ không gỡ nó xuống.
  bool rejectVideoJob(int id, {required String reason}) {
    final job = videoJob(id);
    if (job == null || job['status'] == 'PUBLISHED') return false;
    final now = _now();
    _db.execute(
        "UPDATE video_jobs SET status = 'FAILED', error_code = 'REJECTED', "
        'last_error = ?, completed_at = ?, updated_at = ? WHERE id = ?',
        [reason, now, now, id]);
    return true;
  }

  // ---------------- Tên hiển thị ----------------

  String? displayName(int userId) {
    final r = _db.select(
        'SELECT display_name FROM users WHERE id = ?', [userId]);
    if (r.isEmpty) return null;
    final v = (r.first['display_name'] as String?)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Đặt tên. Chuỗi rỗng ⇒ XOÁ tên (quay về lời chào chung).
  ///
  /// Quá dài thì TỪ CHỐI chứ không cắt cụt: cắt tạo ra một cái tên người ta
  /// không chọn, còn từ chối thì họ tự sửa. Ký tự điều khiển bị bỏ — không để
  /// ai chèn xuống dòng vào lời chào trên Trang chủ.
  static const maxDisplayName = 60;

  bool setDisplayName(int userId, String? ten) {
    if (userById(userId) == null) return false;
    final sach = (ten ?? '')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (sach.length > maxDisplayName) return false;
    _db.execute('UPDATE users SET display_name = ? WHERE id = ?',
        [sach.isEmpty ? null : sach, userId]);
    return true;
  }

  // ---------------- Yêu thích ----------------

  /// Video này có nằm trong tầm với của người dùng không?
  ///
  /// Video CHÍNH THỨC thì ai cũng chạm được; video RIÊNG chỉ chủ của nó. Kiểm ở
  /// đây chứ không ở route: thích một video là ghi vào DB, và nếu chốt nằm xa
  /// dữ liệu thì một route mới quên kiểm sẽ để người này đụng vào thư viện
  /// riêng của người kia.
  bool _videoTrongTamVoi(int userId, int videoId) {
    final r = _db.select(
        'SELECT owner_user_id FROM videos WHERE id = ?', [videoId]);
    if (r.isEmpty) return false;
    final chu = r.first['owner_user_id'] as int?;
    return chu == null || chu == userId;
  }

  /// Đặt/bỏ yêu thích. Trả `false` khi video không tồn tại hoặc không được phép.
  ///
  /// Gọi nhiều lần cùng một hướng vẫn ra một kết quả — bấm nhanh hai cái hay
  /// mạng chập rồi client gửi lại đều là chuyện thường.
  bool setFavorite(int userId, int videoId, bool thich) {
    if (!_videoTrongTamVoi(userId, videoId)) return false;
    if (thich) {
      _db.execute(
          'INSERT OR IGNORE INTO video_favorites (user_id, video_id, created_at) '
          'VALUES (?,?,?)',
          [userId, videoId, _now()]);
    } else {
      _db.execute(
          'DELETE FROM video_favorites WHERE user_id = ? AND video_id = ?',
          [userId, videoId]);
    }
    return true;
  }

  /// Dọn tim của một video vừa bị xoá.
  ///
  /// `video_favorites` không có khoá ngoại tới `videos` — thêm FK vào bảng đang
  /// có phải dựng lại bảng, không phải thay đổi thêm-mới-thuần. Nên dọn tay ở
  /// MỌI chỗ xoá video; bỏ sót một chỗ là `favoriteVideoIds` trả về id của video
  /// đã biến mất, và số mục Yêu thích người dùng thấy không khớp số thẻ hiện ra.
  void _donFavoriteTheoVideo(int videoId) => _db.execute(
      'DELETE FROM video_favorites WHERE video_id = ?', [videoId]);

  /// Số bản ghi tim trỏ tới video không còn tồn tại. Phải luôn bằng 0.
  int orphanFavoriteCount() => _db.select(
          'SELECT COUNT(*) c FROM video_favorites f '
          'WHERE NOT EXISTS (SELECT 1 FROM videos v WHERE v.id = f.video_id)')
      .first['c'] as int;

  bool isFavorite(int userId, int videoId) => _db
      .select(
          'SELECT 1 FROM video_favorites WHERE user_id = ? AND video_id = ?',
          [userId, videoId])
      .isNotEmpty;

  /// Id video đã thích, MỚI NHẤT trước.
  List<int> favoriteVideoIds(int userId) => _db
      .select(
          'SELECT video_id FROM video_favorites WHERE user_id = ? '
          'ORDER BY created_at DESC, video_id DESC',
          [userId])
      .map((r) => r['video_id'] as int)
      .toList();

  // ---------------- Mốc xuất bản ----------------

  /// Ẩn một video. Dùng trong test để kiểm mục "Video mới" loại video ẩn.
  void hideVideoForTest(int videoId) =>
      _db.execute('UPDATE videos SET hidden = 1 WHERE id = ?', [videoId]);

  int? publishedAt(int videoId) {
    final r = _db.select(
        'SELECT published_at FROM videos WHERE id = ?', [videoId]);
    return r.isEmpty ? null : r.first['published_at'] as int?;
  }

  /// Video CÔNG KHAI mới duyệt, mới nhất trước.
  ///
  /// Chỉ lấy video đã có mốc: video cũ mang `null` nên vắng mặt ở đây, và
  /// **thà mục này ngắn còn hơn xếp sai thứ tự bằng một mốc bịa**.
  ///
  /// Loại video riêng và video ẩn ngay trong câu truy vấn, không lọc ở client:
  /// một mục trên Trang chủ mà rò video riêng của người khác là lỗi nặng, và
  /// chỗ chặn phải nằm cạnh dữ liệu.
  /// "Xem nhiều nhất" — gộp TOÀN CỤC theo SỐ NGƯỜI, không theo số lượt.
  ///
  /// Đếm lượt thì một người mở đi mở lại một video là đủ đẩy nó lên đầu trang
  /// chủ. Đếm NGƯỜI thì phải nhiều người thật sự xem.
  ///
  /// Bộ lọc nằm trong câu truy vấn, không lọc sau: mục này gộp hành vi của
  /// MỌI người rồi đem ra trưng, nên một chỗ lỏng tay là video một học viên tự
  /// nhập — có thể là video gia đình — xuất hiện trên trang chủ người lạ, kèm
  /// bằng chứng rằng nhiều người đã xem nó.
  ///
  /// Chỉ: chính thức · đã publish · không ẩn · không có chủ.
  List<Map<String, dynamic>> videoXemNhieuNhat({int gioiHan = 10}) => _db
      .select(
          'SELECT v.*, COUNT(DISTINCT w.user_id) AS soNguoiXem '
          'FROM watch_history w JOIN videos v ON v.id = w.video_id '
          'WHERE v.is_official = 1 AND v.hidden = 0 '
          '  AND v.published_at IS NOT NULL AND v.owner_user_id IS NULL '
          'GROUP BY v.id '
          'ORDER BY soNguoiXem DESC, v.published_at DESC, v.id DESC '
          'LIMIT ?',
          [gioiHan])
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  /// Video mục ANIME cho Trang chủ.
  ///
  /// Cột `is_anime` có từ trước nhưng CHƯA AI ĐỌC — nó được ghi ở route Admin
  /// rồi nằm im. Nên mục Anime vắng mặt trên Trang chủ suốt: không phải quên
  /// làm giao diện, mà là không có đường đọc.
  ///
  /// Bộ lọc GIỐNG HỆT các mục công khai khác, và đó là chủ ý: video riêng của
  /// học viên, video ẩn, video chưa xuất bản KHÔNG được lọt vào Anime chỉ vì
  /// ai đó bật nhầm một cờ.
  List<Map<String, dynamic>> videoAnime({int gioiHan = 20}) => _db
      .select(
          'SELECT * FROM videos '
          'WHERE is_anime = 1 AND is_official = 1 AND hidden = 0 '
          '  AND published_at IS NOT NULL AND owner_user_id IS NULL '
          'ORDER BY published_at DESC, id DESC '
          'LIMIT ?',
          [gioiHan])
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  List<Map<String, dynamic>> recentlyPublished({int limit = 20}) => _db
      .select(
          'SELECT * FROM videos '
          'WHERE published_at IS NOT NULL AND owner_user_id IS NULL '
          'AND is_official = 1 AND hidden = 0 '
          'ORDER BY published_at DESC, id DESC LIMIT ?',
          [limit])
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  // ---------------- Đặt lại mật khẩu ----------------

  /// Tạo token đặt lại. Trả token TRẦN — gọi một lần, gửi đi, rồi quên.
  ///
  /// DB chỉ giữ bản băm: nếu bảng này rò ra, kẻ đọc được vẫn không đặt lại
  /// được mật khẩu của ai. Hạn ngắn vì token đặt lại là chìa khoá vạn năng vào
  /// tài khoản — càng sống lâu càng nhiều thời gian để bị chặn đường thư.
  String createPasswordReset(int userId, {Duration ttl = const Duration(minutes: 30)}) {
    final token = base32Encode(
        List<int>.generate(32, (_) => Random.secure().nextInt(256))).replaceAll('=', '');
    // Mỗi lần yêu cầu mới thì token cũ chết — không để nhiều chìa cùng mở.
    _db.execute('DELETE FROM password_resets WHERE user_id = ?', [userId]);
    _db.execute(
        'INSERT INTO password_resets (token_hash, user_id, expires_at) VALUES (?,?,?)',
        [hashRecoveryCode(token), userId, _now() + ttl.inMilliseconds]);
    return token;
  }

  /// Tiêu token và đổi mật khẩu. Trả id người dùng, hoặc null nếu token hỏng.
  ///
  /// Dùng một lần: token đã tiêu thì lần sau trượt, kể cả còn hạn. Và đổi mật
  /// khẩu xong thì THU HỒI mọi phiên — nếu ai đó đã vào được bằng mật khẩu cũ,
  /// việc đổi mật khẩu phải đá họ ra, không thì đặt lại chẳng để làm gì.
  /// CHỈ dùng trong test: token TRẦN có nằm trong bảng không?
  ///
  /// Lưu token trần nghĩa là ai đọc được bản sao DB thì đổi được mật khẩu mọi
  /// tài khoản đang có token sống. Test canh điều đó, vì nó là loại lỗi không
  /// ai nhìn thấy cho tới lúc đã muộn.
  bool coTokenTranTrongDbChoTest(String token) =>
      (_db.select(
                  'SELECT COUNT(*) n FROM password_resets WHERE token_hash = ?',
                  [token]).first['n'] as int) >
          0;

  int? consumePasswordReset(String token, String newPasswordHash) {
    final h = hashRecoveryCode(token);
    final r = _db.select(
        'SELECT user_id, expires_at, used_at FROM password_resets WHERE token_hash = ?',
        [h]);
    if (r.isEmpty) return null;
    final row = r.first;
    if (row['used_at'] != null) return null;
    if ((row['expires_at'] as int) < _now()) return null;
    final uid = row['user_id'] as int;
    _db.execute('UPDATE password_resets SET used_at = ? WHERE token_hash = ?',
        [_now(), h]);
    _db.execute('UPDATE users SET password = ? WHERE id = ?',
        [newPasswordHash, uid]);
    revokeSessions(uid);
    return uid;
  }

  int prunePasswordResets() {
    _db.execute('DELETE FROM password_resets WHERE expires_at < ?', [_now()]);
    return _db.updatedRows;
  }

  // ---------------- MFA cho admin ----------------

  bool mfaEnabled(int userId) {
    final r = _db.select(
        'SELECT totp_enabled FROM users WHERE id = ?', [userId]);
    return r.isNotEmpty && (r.first['totp_enabled'] as int? ?? 0) == 1;
  }

  /// Khoá mã hoá TOTP secret. Ưu tiên `XSGO_TOTP_KEY`; không có thì dẫn xuất
  /// từ `XSGO_JWT_SECRET` với nhãn riêng.
  ///
  /// Dẫn xuất có cái giá của nó: đổi khoá ký JWT sẽ làm mọi TOTP secret không
  /// giải được nữa. Nhưng mã khôi phục băm riêng nên vẫn dùng được — Owner
  /// không bị khoá ra ngoài, chỉ phải ghi danh lại. Đó là đánh đổi có ý thức
  /// để lần deploy này không cần thêm một secret bắt buộc.
  SecretBox get _hopBiMat => _hopCache ??= SecretBox(
      Platform.environment['XSGO_TOTP_KEY']?.trim().isNotEmpty == true
          ? Platform.environment['XSGO_TOTP_KEY']!
          : 'totp-v1:${Platform.environment['XSGO_JWT_SECRET'] ?? kDefaultJwtSecret}');
  SecretBox? _hopCache;

  /// TOTP secret ĐÃ GIẢI MÃ, sẵn sàng để tính mã. `null` nếu chưa ghi danh
  /// hoặc không giải được (đổi khoá) — không giải được thì coi như chưa có,
  /// và người dùng dùng mã khôi phục rồi ghi danh lại.
  String? totpSecret(int userId) {
    final r = _db.select('SELECT totp_secret FROM users WHERE id = ?', [userId]);
    if (r.isEmpty) return null;
    final v = r.first['totp_secret'] as String?;
    if (v == null || v.isEmpty) return null;
    return _hopBiMat.mo(v);
  }

  /// Giá trị THÔ trong cột — chỉ dùng để test rằng nó KHÔNG phải bản rõ.
  String? rawTotpSecret(int userId) {
    final r = _db.select('SELECT totp_secret FROM users WHERE id = ?', [userId]);
    return r.isEmpty ? null : r.first['totp_secret'] as String?;
  }

  /// Cấp secret mới nhưng CHƯA bật MFA.
  ///
  /// Tách ghi danh làm hai bước là điều quan trọng nhất ở đây: bật ngay lúc
  /// cấp secret thì một cái QR quét hỏng, một app cài nhầm, hay một đồng hồ
  /// lệch giờ sẽ khoá Owner ra khỏi chính hệ thống của mình. Chỉ bật sau khi
  /// họ đọc được một mã và gõ lại đúng.
  String beginMfaEnrollment(int userId) {
    final u = userById(userId);
    if (u == null || u['role'] != 'admin') {
      throw StateError('MFA chỉ dành cho tài khoản admin');
    }
    final secret = newTotpSecret();
    // Vào DB ở dạng MÃ HOÁ. Trả về bản rõ cho người dùng quét QR — đó là lần
    // duy nhất nó rời khỏi máy chủ.
    _db.execute(
        'UPDATE users SET totp_secret = ?, totp_enabled = 0 WHERE id = ?',
        [_hopBiMat.dong(secret), userId]);
    _db.execute('DELETE FROM mfa_recovery_codes WHERE user_id = ?', [userId]);
    return secret;
  }

  bool confirmMfaEnrollment(int userId, String code, {int? now}) {
    final s = totpSecret(userId);
    if (s == null) return false;
    if (!verifyTotp(base32Decode(s), code, now: now)) return false;
    _db.execute('UPDATE users SET totp_enabled = 1 WHERE id = ?', [userId]);
    return true;
  }

  /// Kiểm mã lúc đăng nhập. Mã đã dùng thì KHÔNG dùng lại được.
  bool verifyMfa(int userId, String code, {int? now}) {
    final s = totpSecret(userId);
    if (s == null || !mfaEnabled(userId)) return false;
    if (!verifyTotp(base32Decode(s), code, now: now)) return false;
    final sach = code.replaceAll(RegExp(r'[\s-]'), '');
    final step = (now ?? _now() ~/ 1000) ~/ 30;
    try {
      _db.execute(
          'INSERT INTO mfa_used_codes (user_id, code, step) VALUES (?,?,?)',
          [userId, sach, step]);
    } catch (_) {
      return false; // đã dùng rồi
    }
    // Dọn mã cũ — chỉ cần chặn phát lại trong vòng đời của mã.
    _db.execute('DELETE FROM mfa_used_codes WHERE user_id = ? AND step < ?',
        [userId, step - 3]);
    return true;
  }

  /// Cấp bộ mã khôi phục MỚI. Mã cũ chết hết — không thể có hai bộ cùng sống.
  List<String> issueRecoveryCodes(int userId) {
    final codes = newRecoveryCodes();
    _db.execute('DELETE FROM mfa_recovery_codes WHERE user_id = ?', [userId]);
    for (final c in codes) {
      _db.execute(
          'INSERT INTO mfa_recovery_codes (user_id, code_hash) VALUES (?,?)',
          [userId, hashRecoveryCode(c)]);
    }
    return codes;
  }

  List<String> recoveryCodeHashes(int userId) => _db
      .select('SELECT code_hash FROM mfa_recovery_codes WHERE user_id = ?',
          [userId])
      .map((r) => r['code_hash'] as String)
      .toList();

  /// Tiêu một mã khôi phục. Dùng một lần rồi thôi.
  bool useRecoveryCode(int userId, String code) {
    final h = hashRecoveryCode(code);
    _db.execute(
        'DELETE FROM mfa_recovery_codes WHERE user_id = ? AND code_hash = ?',
        [userId, h]);
    return _db.updatedRows > 0;
  }

  void disableMfa(int userId) {
    _db.execute(
        'UPDATE users SET totp_secret = NULL, totp_enabled = 0 WHERE id = ?',
        [userId]);
    _db.execute('DELETE FROM mfa_recovery_codes WHERE user_id = ?', [userId]);
    _db.execute('DELETE FROM mfa_used_codes WHERE user_id = ?', [userId]);
  }

  // ---------------- Chống ghi trùng tiến độ ----------------

  /// Ghi nhận một thao tác tiến độ. Trả `false` nếu ĐÃ xử lý rồi.
  ///
  /// `POST /progress` CỘNG DỒN số từ chứ không đặt giá trị, nên ca "server ghi
  /// xong rồi client mới hết giờ chờ" sẽ thành cộng đôi khi client gửi lại. Với
  /// hàng đợi bền phía app, gửi lại là chuyện thường ngày chứ không phải hi hữu.
  ///
  /// Khoá chính gồm CẢ `user_id`: hai người dùng tình cờ trùng chuỗi opId là
  /// hai việc khác nhau, không được để việc của người này nuốt việc của người kia.
  bool claimProgressOp(int userId, String opId) {
    try {
      _db.execute(
          'INSERT INTO progress_ops (user_id, op_id, created_at) VALUES (?,?,?)',
          [userId, opId, _now()]);
      return true;
    } catch (_) {
      return false; // trùng khoá chính = đã xử lý
    }
  }

  /// Dọn bản ghi cũ. Giữ 30 ngày là quá đủ: một mục trong hàng đợi mà 30 ngày
  /// chưa gửi được thì cái hỏng không phải ở đây.
  int pruneProgressOps({int keepDays = 30}) {
    _db.execute('DELETE FROM progress_ops WHERE created_at < ?',
        [_now() - keepDays * 86400000]);
    return _db.updatedRows;
  }

  // ---------------- Phiên đăng nhập ----------------

  /// Phiên bản phiên hiện tại của một tài khoản. Không có tài khoản → 0.
  int tokenVersion(int userId) {
    final r = _db.select(
        'SELECT token_version FROM users WHERE id = ?', [userId]);
    if (r.isEmpty) return 0;
    return (r.first['token_version'] as int?) ?? 0;
  }

  /// Tăng phiên bản và trả về giá trị MỚI — mọi token cũ chết ngay.
  ///
  /// Làm trong MỘT câu lệnh để hai lần đăng nhập gần như cùng lúc không thể
  /// cùng đọc một giá trị rồi cùng ghi đè: nếu xảy ra, hai thiết bị sẽ cùng
  /// hợp lệ và luật một-thiết-bị thành vô nghĩa.
  int bumpTokenVersion(int userId) {
    _db.execute(
        'UPDATE users SET token_version = COALESCE(token_version, 0) + 1 '
        'WHERE id = ?', [userId]);
    return tokenVersion(userId);
  }

  /// Ép đăng xuất: mọi thiết bị của tài khoản này phải đăng nhập lại.
  int revokeSessions(int userId) => bumpTokenVersion(userId);

  /// Token này còn thuộc về phiên đang hoạt động không?
  ///
  /// Token CŨ không mang claim `ver` — hiểu là 0. Người dùng đang ở version 0
  /// thì token cũ vẫn dùng được, nên bản deploy không đá ai ra khỏi app.
  ///
  /// So sánh BẰNG chứ không phải "đủ lớn": chữ ký JWT đã chặn việc bịa claim,
  /// nhưng nếu chấp nhận `ver` lớn hơn thì một lần rò secret sẽ thành quyền
  /// vĩnh viễn không thu hồi nổi.
  bool sessionValid(int userId, Map<String, dynamic> claims) {
    final v = claims['ver'];
    final tuToken = v is int ? v : 0;
    return tuToken == tokenVersion(userId);
  }

  // ---------------- Mời bạn bè ----------------

  /// Mã mời của [userId]; tạo mới nếu chưa có. 8 ký tự, bỏ chữ dễ nhầm
  /// (0/O, 1/I/L) để đọc qua điện thoại cũng không sai. [platform]
  /// ('ios'|'android') ghi lại máy gần nhất — để biết phát mã store nào.
  String referralCodeOf(int userId, {String platform = ''}) {
    final r = _db.select(
        'SELECT code FROM referral_codes WHERE user_id = ?', [userId]);
    if (r.isNotEmpty) {
      if (kNenTangThuong.contains(platform)) {
        _db.execute('UPDATE referral_codes SET platform = ? WHERE user_id = ?',
            [platform, userId]);
      }
      return r.first['code'] as String;
    }
    const chu = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    while (true) {
      final code =
          List.generate(8, (_) => chu[rng.nextInt(chu.length)]).join();
      try {
        _db.execute(
            'INSERT INTO referral_codes (user_id, code, platform, created_at) '
            'VALUES (?,?,?,?)',
            [
              userId,
              code,
              kNenTangThuong.contains(platform) ? platform : '',
              DateTime.now().millisecondsSinceEpoch
            ]);
        return code;
      } on SqliteException {
        // Trùng mã (gần như không xảy ra) → sinh lại.
      }
    }
  }

  int referralInvitedCount(int inviterId) => _db.select(
          'SELECT COUNT(*) n FROM referrals WHERE inviter_id = ?', [inviterId])
      .first['n'] as int;

  int referralRewardedCount(int inviterId) => _db.select(
          'SELECT COUNT(*) n FROM referrals '
          'WHERE inviter_id = ? AND rewarded_at > 0',
          [inviterId]).first['n'] as int;

  bool referralClaimed(int userId) => _db
      .select('SELECT 1 FROM referrals WHERE invitee_id = ?', [userId])
      .isNotEmpty;

  /// Phần thưởng của [userId]: [{platform, code (rỗng = đang chờ), role, created_at}].
  List<Map<String, dynamic>> referralRewardsOf(int userId) => _db
      .select(
          'SELECT platform, code, role, created_at FROM referral_rewards '
          'WHERE user_id = ? ORDER BY id DESC',
          [userId])
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  /// Nhập mã mời. Trả `null` khi thành công, ngược lại là mã lỗi:
  /// `invalid` · `self` · `already` · `device` · `too_old` · `inviter_full`.
  String? claimReferral(int inviteeId, String rawCode, String deviceId,
      String platform, int nowMs) {
    final code = rawCode.trim().toUpperCase();
    final r = _db.select(
        'SELECT user_id FROM referral_codes WHERE code = ?', [code]);
    if (r.isEmpty) return 'invalid';
    final inviterId = r.first['user_id'] as int;
    if (inviterId == inviteeId) return 'self';
    if (referralClaimed(inviteeId)) return 'already';
    if (_db.select('SELECT 1 FROM referrals WHERE device_id = ?', [deviceId])
        .isNotEmpty) {
      return 'device';
    }
    final u = userById(inviteeId);
    if (u == null) return 'invalid';
    // Chỉ tài khoản MỚI được nhập mã — chặn hai người cũ đổi mã cho nhau.
    if (nowMs - (u['created_at'] as int) > kTuoiTaiKhoanMoiNgay * 86400000) {
      return 'too_old';
    }
    if (referralInvitedCount(inviterId) >= kSoBanMoiToiDa) {
      return 'inviter_full';
    }
    _db.execute(
        'INSERT INTO referrals (invitee_id, inviter_id, device_id, created_at) '
        'VALUES (?,?,?,?)',
        [inviteeId, inviterId, deviceId, nowMs]);
    referralCodeOf(inviteeId, platform: platform);
    return null;
  }

  /// Người được mời học xong bài đầu: tạo 2 phần thưởng (mời + được mời) và
  /// phát mã store nếu kho còn. Gọi nhiều lần vô hại. Trả true nếu vừa thưởng.
  bool rewardReferralOnFirstLesson(int inviteeId, String platform, int nowMs) {
    final r = _db.select(
        'SELECT inviter_id, rewarded_at FROM referrals WHERE invitee_id = ?',
        [inviteeId]);
    if (r.isEmpty || (r.first['rewarded_at'] as int) > 0) return false;
    final inviterId = r.first['inviter_id'] as int;
    referralCodeOf(inviteeId, platform: platform);
    String nenTang(int uid) {
      final p = _db.select(
          'SELECT platform FROM referral_codes WHERE user_id = ?', [uid]);
      final v = p.isEmpty ? '' : p.first['platform'] as String;
      return kNenTangThuong.contains(v) ? v : platform;
    }

    _db.execute('BEGIN');
    try {
      _db.execute('UPDATE referrals SET rewarded_at = ? WHERE invitee_id = ?',
          [nowMs, inviteeId]);
      for (final (uid, role) in [(inviteeId, 'invitee'), (inviterId, 'inviter')]) {
        _db.execute(
            'INSERT OR IGNORE INTO referral_rewards '
            '(user_id, invitee_id, role, platform, created_at) VALUES (?,?,?,?,?)',
            [uid, inviteeId, role, nenTang(uid), nowMs]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    assignPendingRewardCodes();
    return true;
  }

  /// Nạp mã store vào kho. Trả số mã MỚI (trùng thì bỏ qua), rồi phát ngay
  /// cho các phần thưởng đang chờ.
  int addRewardCodes(String platform, Iterable<String> codes) {
    if (!kNenTangThuong.contains(platform)) {
      throw ArgumentError('platform phải là ios hoặc android');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    var them = 0;
    for (final c in codes.map((e) => e.trim()).where((e) => e.isNotEmpty)) {
      _db.execute(
          'INSERT OR IGNORE INTO reward_code_pool (code, platform, uploaded_at) '
          'VALUES (?,?,?)',
          [c, platform, now]);
      them += _db.updatedRows;
    }
    assignPendingRewardCodes();
    return them;
  }

  /// Phát mã còn trong kho cho phần thưởng đang chờ, cũ trước.
  void assignPendingRewardCodes() {
    final cho = _db.select("SELECT id, platform FROM referral_rewards "
        "WHERE code = '' ORDER BY id");
    for (final w in cho) {
      final c = _db.select(
          'SELECT code FROM reward_code_pool WHERE platform = ? '
          'AND reward_id IS NULL ORDER BY uploaded_at, code LIMIT 1',
          [w['platform']]);
      if (c.isEmpty) continue;
      final code = c.first['code'] as String;
      _db.execute('UPDATE reward_code_pool SET reward_id = ? WHERE code = ?',
          [w['id'], code]);
      _db.execute(
          'UPDATE referral_rewards SET code = ? WHERE id = ?', [code, w['id']]);
    }
  }

  /// Số liệu cho admin: mã còn trong kho + phần thưởng đang chờ, theo nền tảng.
  Map<String, dynamic> referralAdminStats() {
    int dem(String sql, [List<Object?> a = const []]) =>
        _db.select(sql, a).first['n'] as int;
    return {
      for (final p in kNenTangThuong)
        p: {
          'pool': dem(
              'SELECT COUNT(*) n FROM reward_code_pool '
              'WHERE platform = ? AND reward_id IS NULL',
              [p]),
          'waiting': dem(
              "SELECT COUNT(*) n FROM referral_rewards "
              "WHERE platform = ? AND code = ''",
              [p]),
          'given': dem(
              "SELECT COUNT(*) n FROM referral_rewards "
              "WHERE platform = ? AND code != ''",
              [p]),
        },
      'referrals': dem('SELECT COUNT(*) n FROM referrals'),
      'rewarded': dem('SELECT COUNT(*) n FROM referrals WHERE rewarded_at > 0'),
    };
  }

  void dispose() => _db.dispose();
}

/// Nền tảng có kho mã thưởng (Apple offer code / Google Play promo code).
const kNenTangThuong = {'ios', 'android'};

/// Mỗi lần mời thành công: người mời và người được mời mỗi người 1 mã store
/// 7 ngày Premium (thời hạn do mã cấu hình trên store quyết định).
const kNgayThuongMoi = 7;

/// Chỉ tài khoản tạo trong vòng 7 ngày được nhập mã.
const kTuoiTaiKhoanMoiNgay = 7;

/// Một người tối đa mời 5 bạn — chặn tự tạo nick ảo để vét kho mã.
const kSoBanMoiToiDa = 5;
// ---------------- Dữ liệu seed (khớp app Flutter) ----------------

class _SeedSentence {
  final int startMs, endMs;
  final String textJp;
  final List<Map<String, dynamic>> tokens;
  final List<Map<String, dynamic>> words;
  final String vi;
  const _SeedSentence(
      this.startMs, this.endMs, this.textJp, this.tokens, this.words, this.vi);
}

class _SeedVideo {
  final String title, channel, level;
  final int color, durationMs;
  final String? youtubeId;
  final List<_SeedSentence> sentences;
  const _SeedVideo(this.title, this.channel, this.level, this.color,
      this.durationMs, this.youtubeId, this.sentences);
}

const _seedVideos = <_SeedVideo>[
  _SeedVideo(
    '毎日の挨拶 — Chào hỏi hằng ngày',
    'XS GO · Bite Size Japanese',
    'N5',
    0xFF2563EB,
    17000,
    null,
    [
      _SeedSentence(
          0,
          3000,
          'お早うございます。',
          [
            {'surface': 'お早う', 'reading': 'おはよう', 'tappable': true},
            {'surface': 'ございます', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': 'お早う',
              'reading': 'おはよう',
              'meaning': 'chào buổi sáng (thân mật)',
              'jlpt': 'N5'
            },
            {
              'term': 'ございます',
              'reading': 'ございます',
              'meaning': 'kính ngữ, thể lịch sự',
              'jlpt': 'N5'
            },
          ],
          'Chào buổi sáng ạ.'),
      _SeedSentence(
          3000,
          7000,
          '初めまして、田中です。',
          [
            {'surface': '初めまして', 'reading': 'はじめまして', 'tappable': true},
            {'surface': '、', 'tappable': false},
            {'surface': '田中', 'reading': 'たなか', 'tappable': true},
            {'surface': 'です', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': '初めまして',
              'reading': 'はじめまして',
              'meaning': 'rất vui được gặp (lần đầu)',
              'jlpt': 'N5'
            },
            {
              'term': '田中',
              'reading': 'たなか',
              'meaning': 'Tanaka (tên người)',
              'jlpt': 'N5'
            },
            {
              'term': 'です',
              'reading': 'です',
              'meaning': 'là (thể lịch sự)',
              'jlpt': 'N5'
            },
          ],
          'Rất vui được gặp bạn, tôi là Tanaka.'),
      _SeedSentence(
          7000,
          12000,
          '日本語を勉強しています。',
          [
            {'surface': '日本語', 'reading': 'にほんご', 'tappable': true},
            {'surface': 'を', 'tappable': false},
            {'surface': '勉強', 'reading': 'べんきょう', 'tappable': true},
            {'surface': 'して', 'tappable': false},
            {'surface': 'います', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': '日本語',
              'reading': 'にほんご',
              'meaning': 'tiếng Nhật',
              'jlpt': 'N5'
            },
            {
              'term': '勉強',
              'reading': 'べんきょう',
              'meaning': 'học tập, học hành',
              'jlpt': 'N5'
            },
            {
              'term': 'しています',
              'reading': 'しています',
              'meaning': 'đang làm (thể tiếp diễn)',
              'jlpt': 'N5'
            },
          ],
          'Tôi đang học tiếng Nhật.'),
      _SeedSentence(
          12000,
          17000,
          'よろしくお願いします。',
          [
            {'surface': 'よろしく', 'tappable': true},
            {'surface': 'お願い', 'reading': 'おねがい', 'tappable': true},
            {'surface': 'します', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': 'よろしく',
              'reading': 'よろしく',
              'meaning': 'mong được giúp đỡ / chiếu cố',
              'jlpt': 'N5'
            },
            {
              'term': 'お願いします',
              'reading': 'おねがいします',
              'meaning': 'xin nhờ, làm ơn',
              'jlpt': 'N5'
            },
          ],
          'Rất mong được giúp đỡ.'),
    ],
  ),
  _SeedVideo(
    'ビジネス日本語 — Chào hỏi công sở',
    'XS GO · Business Talk',
    'N3',
    0xFF0EA5E9,
    9000,
    null,
    [
      _SeedSentence(
          0,
          4000,
          'お世話になっております。',
          [
            {'surface': 'お世話', 'reading': 'おせわ', 'tappable': true},
            {'surface': 'になっております', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': 'お世話',
              'reading': 'おせわ',
              'meaning': 'sự chăm sóc, giúp đỡ',
              'jlpt': 'N3'
            },
          ],
          'Cảm ơn anh/chị đã luôn giúp đỡ.'),
      _SeedSentence(
          4000,
          9000,
          '本日はよろしくお願いいたします。',
          [
            {'surface': '本日', 'reading': 'ほんじつ', 'tappable': true},
            {'surface': 'は', 'tappable': false},
            {'surface': 'よろしく', 'tappable': true},
            {'surface': 'お願いいたします', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': '本日',
              'reading': 'ほんじつ',
              'meaning': 'hôm nay (trang trọng)',
              'jlpt': 'N3'
            },
          ],
          'Hôm nay rất mong được hợp tác.'),
    ],
  ),
  // Video có YouTube thật để test player. ⚠️ youtubeId là PLACEHOLDER (video
  // embed được để chứng minh tích hợp) — sếp thay bằng video học tiếng Nhật thật.
  _SeedVideo(
    'Tích hợp YouTube (demo) — thay video thật sau',
    'XS GO · YouTube player',
    'N5',
    0xFF06B6D4,
    17000,
    'dQw4w9WgXcQ',
    [
      _SeedSentence(
          0,
          3000,
          'お早うございます。',
          [
            {'surface': 'お早う', 'reading': 'おはよう', 'tappable': true},
            {'surface': 'ございます', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': 'お早う',
              'reading': 'おはよう',
              'meaning': 'chào buổi sáng',
              'jlpt': 'N5'
            },
          ],
          'Chào buổi sáng ạ.'),
      _SeedSentence(
          3000,
          8000,
          '日本語を勉強しています。',
          [
            {'surface': '日本語', 'reading': 'にほんご', 'tappable': true},
            {'surface': 'を', 'tappable': false},
            {'surface': '勉強', 'reading': 'べんきょう', 'tappable': true},
            {'surface': 'しています', 'tappable': false},
            {'surface': '。', 'tappable': false},
          ],
          [
            {
              'term': '日本語',
              'reading': 'にほんご',
              'meaning': 'tiếng Nhật',
              'jlpt': 'N5'
            },
            {
              'term': '勉強',
              'reading': 'べんきょう',
              'meaning': 'học tập',
              'jlpt': 'N5'
            },
          ],
          'Tôi đang học tiếng Nhật.'),
    ],
  ),
];
