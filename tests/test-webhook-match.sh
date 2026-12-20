#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_DIR="${DATA_DIR:-/tmp/lnmp-webhook-match-test}"
NGINX_CONF="${NGINX_CONF:-${DATA_DIR}/nginx/conf.d}"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
# shellcheck disable=SC1091
. "${ROOT}/lib/common.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/webhook.sh"

fail=0
assert_ok() {
  local msg="$1"; shift
  if "$@"; then
    return 0
  fi
  echo "FAIL: ${msg}" >&2
  fail=1
}
assert_fail() {
  local msg="$1"; shift
  if "$@"; then
    echo "FAIL: ${msg}" >&2
    fail=1
  fi
}

assert_ok "admin matches app when release is tag" \
  _webhook_ci_release_match "admin" "v0.1.0" "admin" "v0.1.0"
assert_ok "checkout matches app when release is tag" \
  _webhook_ci_release_match "checkout" "v0.1.0" "checkout" "v0.1.0"
assert_ok "empty expected matches any payload" \
  _webhook_ci_release_match "" "v0.1.0" "admin" "v0.1.0"
assert_ok "tag prefix still matches" \
  _webhook_ci_release_match "v" "v0.1.0" "admin" "v0.1.0"
assert_ok "release prefix slimppt matches slimppt-v1.0.2" \
  _webhook_ci_release_match "slimppt" "slimppt-v1.0.2" "slimppt" "slimppt-v1.0.2"
assert_ok "app-only payload still matches" \
  _webhook_ci_release_match "admin" "" "admin" "v0.1.0"
assert_ok "app match is case-insensitive" \
  _webhook_ci_release_match "Admin" "v0.1.0" "admin" "v0.1.0"
assert_fail "unrelated app does not match" \
  _webhook_ci_release_match "admin" "v0.1.0" "checkout" "v0.1.0"
assert_fail "app prefix admin-panel does not match admin" \
  _webhook_ci_release_match "admin" "v0.1.0" "admin-panel" "v0.1.0"
assert_fail "app suffix admin2 does not match admin" \
  _webhook_ci_release_match "admin" "v0.1.0" "admin2" "v0.1.0"
assert_fail "release tag alone does not match admin" \
  _webhook_release_name_match "admin" "v0.1.0" "v0.1.0"

incoming="${DATA_DIR}/webhook/incoming"
mkdir -p "$incoming"
ok_body="${incoming}/body.json"
printf '{}\n' > "$ok_body"
outside="${DATA_DIR}/outside.json"
printf '{}\n' > "$outside"
assert_ok "incoming body accepted" _webhook_incoming_file_ok "$ok_body"
assert_fail "outside body rejected" _webhook_incoming_file_ok "$outside"
ln -s "$outside" "${incoming}/escape.json"
assert_fail "symlink escape rejected" _webhook_incoming_file_ok "${incoming}/escape.json"
snap="$(_webhook_snapshot_incoming "$ok_body")"
[[ -f "$snap" && ! -L "$snap" ]] || { echo "FAIL: snapshot missing"; fail=1; }
[[ "$(cat "$snap")" = "$(cat "$ok_body")" ]] || { echo "FAIL: snapshot content mismatch"; fail=1; }
rm -f "$snap"
rm -rf "$incoming"
mkdir -p "${DATA_DIR}/outside-dir"
printf '{}\n' > "${DATA_DIR}/outside-dir/shadow.json"
ln -s "${DATA_DIR}/outside-dir" "$incoming"
assert_fail "incoming dir symlink rejected" _webhook_incoming_file_ok "${incoming}/shadow.json"
_webhook_remember_delivery "abc-123"
assert_ok "remembered delivery is done" _webhook_delivery_done "abc-123"
assert_fail "unknown delivery is not done" _webhook_delivery_done "no-such"

mkdir -p "$NGINX_CONF"
cat > "${NGINX_CONF}/api.pay.example.com.webhook" <<'EOF'
enabled=1
mode=tag
git_repo=git@github-backend:sliiu/sliiupay-backend.git
secret=test-secret
EOF
cat > "${NGINX_CONF}/api.gitee.example.com.webhook" <<'EOF'
enabled=1
mode=tag
git_repo=git@gitee.com:sliiu/sliiupay-backend.git
secret=test-secret
EOF
got="$(_webhook_sites_for_repo "github:sliiu/sliiupay-backend")"
[[ "$got" == "api.pay.example.com|tag" ]] || { echo "FAIL: SSH alias site should match GitHub payload (got '${got}')" >&2; fail=1; }
got="$(_webhook_sites_for_repo "gitee:sliiu/sliiupay-backend")"
[[ "$got" == "api.gitee.example.com|tag" ]] || { echo "FAIL: Gitee payload should match only the Gitee site (got '${got}')" >&2; fail=1; }
assert_ok "alias normalize matches github payload" \
  _webhook_normalized_repo_matches "github-backend:sliiu/sliiupay-backend" "github:sliiu/sliiupay-backend"
assert_fail "alias does not match gitee payload" \
  _webhook_normalized_repo_matches "github-backend:sliiu/sliiupay-backend" "gitee:sliiu/sliiupay-backend"
assert_fail "github and gitee stay distinct" \
  _webhook_normalized_repo_matches "gitee:sliiu/sliiupay-backend" "github:sliiu/sliiupay-backend"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "webhook match ok"
