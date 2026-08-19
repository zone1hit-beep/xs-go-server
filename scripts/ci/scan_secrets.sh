#!/usr/bin/env bash
# ============================================================
#  QUÉT SECRET — chặn khoá/mật khẩu lọt vào Git
# ============================================================
#
# Chạy được cả trên máy (bash scripts/ci/scan_secrets.sh) lẫn trong CI.
# Thoát khác 0 ⇒ CI đỏ.
#
# Quét 2 lớp:
#   1. TÊN FILE nhạy cảm trong toàn bộ lịch sử git (.p8/.p12/.jks/.keystore/
#      service-account/.env…). Xoá file ở commit sau KHÔNG cứu được — khoá vẫn
#      nằm trong lịch sử và BẮT BUỘC phải rotate.
#   2. NỘI DUNG nhạy cảm trong các file đang được tracked.
#
# Script KHÔNG in giá trị secret ra log (log CI là công khai với người có quyền
# đọc repo) — chỉ in đường dẫn và loại.
set -uo pipefail

fail=0
note() { printf '%s\n' "$*"; }

echo "=== 1/2 · Tên file nhạy cảm trong LỊCH SỬ git ==="
history_hits="$(
  git log --all --name-only --pretty=format: 2>/dev/null \
    | sed '/^$/d' | sort -u \
    | grep -Ei '\.(p8|p12|pfx|jks|keystore|mobileprovision)$|(^|/)\.env($|\.)|service[-_]?account.*\.json$|(^|/)key\.properties$|(^|/)id_(rsa|ed25519)$' \
    || true
)"
if [ -n "$history_hits" ]; then
  note "❌ Phát hiện file nhạy cảm trong lịch sử git:"
  note "$history_hits"
  note ""
  note "   → KHÔNG chỉ xoá file. Phải ROTATE khoá tương ứng (App Store Connect"
  note "     API key, service account, keystore, Fly token…) rồi mới nộp store."
  fail=1
else
  note "✅ Không có file nhạy cảm nào trong lịch sử."
fi

echo
echo "=== 2/2 · Nội dung nhạy cảm trong file đang tracked ==="
# Loại trừ: khoá CÔNG KHAI (client ID OAuth, chứng chỉ gốc Apple) không phải bí mật.
patterns='-----BEGIN (RSA |EC |OPENSSH |)PRIVATE KEY|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|xox[baprs]-[A-Za-z0-9-]{10,}|fly[_-][A-Za-z0-9_-]{30,}|gh[pousr]_[A-Za-z0-9]{30,}|AIza[0-9A-Za-z_-]{35}|"private_key"\s*:\s*"-----BEGIN'

# Mật khẩu tài khoản viết thẳng vào tài liệu. Thêm mẫu này sau khi phát hiện
# PROJECT.md từng chứa mật khẩu THẬT của tài khoản App Review — đã push lên
# origin/main và nằm trong 2 tag đã nộp store. Bộ mẫu cũ không bắt được vì nó
# chỉ tìm khoá API, không tìm mật khẩu người dùng.
password_patterns='([Mm]ật khẩu|[Pp]assword|[Pp]wd|[Pp]asswd).{0,6}[:=][ *]{0,4}["'"'"'`][A-Za-z0-9!@#$%^&*_+-]{8,}["'"'"'`]'

content_hits="$(git grep -nIE "$patterns" -- \
    ':!*.lock' ':!**/node_modules' ':!*.cer' ':!apple_verifier/certs' \
    2>/dev/null | cut -d: -f1,2 | sort -u || true)"

pw_hits="$(git grep -nIE "$password_patterns" -- \
    ':!*.lock' ':!**/node_modules' ':!*.example' ':!scripts/ci/scan_secrets.sh' \
    2>/dev/null | grep -viE 'placeholder|<[a-z_]+>|\*{4,}|xxxx|your[_ -]?password|đặt ở|xem App Store Connect' \
    | cut -d: -f1,2 | sort -u || true)"

if [ -n "$pw_hits" ]; then
  note "❌ Có mật khẩu viết thẳng trong file (chỉ in file:dòng):"
  note "$pw_hits"
  note "   → Gỡ giá trị VÀ ĐỔI mật khẩu đó. Xoá khỏi HEAD là chưa đủ:"
  note "     giá trị vẫn còn trong lịch sử git của mọi ref/tag cũ."
  fail=1
else
  note "✅ Không phát hiện mật khẩu viết thẳng."
fi

if [ -n "$content_hits" ]; then
  note "❌ Phát hiện chuỗi giống secret (chỉ in file:dòng, KHÔNG in giá trị):"
  note "$content_hits"
  fail=1
else
  note "✅ Không phát hiện chuỗi secret trong file đang tracked."
fi

echo
echo "=== Kiểm tra .gitignore che đúng các đường quen thuộc ==="
required_ignores=(
  '*.db'
  '.env'
  'node_modules/'
)
for entry in "${required_ignores[@]}"; do
  if grep -qxF "$entry" .gitignore 2>/dev/null; then
    note "✅ .gitignore có: $entry"
  else
    note "⚠️  .gitignore thiếu: $entry"
  fi
done

echo
if [ "$fail" -ne 0 ]; then
  note "KẾT QUẢ: FAIL — xử lý các mục ❌ ở trên trước khi release."
  exit 1
fi
note "KẾT QUẢ: PASS"
