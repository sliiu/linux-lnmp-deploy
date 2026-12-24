#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_DIR="${DATA_DIR:-${TMPDIR:-/tmp}/lnmp-webhook-match-test-$$}"
NGINX_CONF="${NGINX_CONF:-${DATA_DIR}/nginx/conf.d}"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
serve_pid=""
trap 'if [[ -n "${serve_pid:-}" ]]; then kill "$serve_pid" 2>/dev/null || true; fi; rm -rf "$DATA_DIR"' EXIT
export WEBHOOK_SSH_CONFIG="${DATA_DIR}/no-ssh-config"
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
rm -f "$incoming"
_webhook_remember_delivery "abc-123"
assert_ok "remembered delivery is done" _webhook_delivery_done "abc-123"
assert_fail "unknown delivery is not done" _webhook_delivery_done "no-such"

body_only_dir="${DATA_DIR}/webhook/incoming-hdr"
mkdir -p "$body_only_dir"
printf '{"ping":1}\n' > "${body_only_dir}/payload.json"
body_did="$(_webhook_delivery_id_from_headers "" "${body_only_dir}/payload.json")"
[[ "$body_did" == body-* ]] || { echo "FAIL: headerless delivery id should have body- prefix (got '${body_did}')" >&2; fail=1; }
_webhook_remember_delivery "$body_did"
assert_ok "fresh body-hash delivery is deduplicated within short window" _webhook_delivery_done "$body_did"
WEBHOOK_BODY_DEDUP_TTL=-1 assert_fail "expired body-hash delivery does not block future re-push" _webhook_delivery_done "$body_did"
WEBHOOK_BODY_DEDUP_TTL=-1 assert_ok "explicit header delivery id remains deduplicated" _webhook_delivery_done "abc-123"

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

# ssh:// URLs, multi-level subgroups, gitee-* aliases, and SSH config HostName resolution
[[ "$(_webhook_normalize_repo "ssh://git@github.com/Org/Repo.git")" == "github:org/repo" ]] \
  || { echo "FAIL: ssh:// github repo normalize failed" >&2; fail=1; }
[[ "$(_webhook_normalize_repo "ssh://git@git.example.com:2222/group/sub/repo.git")" == "git.example.com:group/sub/repo" ]] \
  || { echo "FAIL: ssh:// custom port subgroup normalize failed" >&2; fail=1; }
[[ "$(_webhook_normalize_repo "https://gitlab.example.com/group/sub/repo.git")" == "gitlab.example.com:group/sub/repo" ]] \
  || { echo "FAIL: https multi-level subgroup normalize failed" >&2; fail=1; }
assert_ok "gitee-* alias matches gitee payload" \
  _webhook_normalized_repo_matches "$(_webhook_normalize_repo "git@gitee-api:sliiu/sliiupay-backend.git")" "gitee:sliiu/sliiupay-backend"
assert_fail "gitee-* alias does not match github payload" \
  _webhook_normalized_repo_matches "$(_webhook_normalize_repo "git@gitee-api:sliiu/sliiupay-backend.git")" "github:sliiu/sliiupay-backend"
assert_fail "multi-level subgroup stays distinct from sibling subgroup" \
  _webhook_normalized_repo_matches "gitlab.example.com:group/sub-a/repo" "gitlab.example.com:group/sub-b/repo"

ssh_cfg="${DATA_DIR}/ssh_config_test"
cat > "$ssh_cfg" <<'EOF'
Host corp-gt
  HostName gitee.com
  User git
EOF
[[ "$(WEBHOOK_SSH_CONFIG="$ssh_cfg" _webhook_normalize_repo "git@corp-gt:team/service.git")" == "gitee:team/service" ]] \
  || { echo "FAIL: WEBHOOK_SSH_CONFIG HostName resolution failed" >&2; fail=1; }

DEVOPS_USER="${DEVOPS_USER:-$(id -un)}"
arch_dir="${DATA_DIR}/archives"
mkdir -p "${arch_dir}/zip-src" "${arch_dir}/tar-src"
printf 'zip-ok\n' > "${arch_dir}/zip-src/index.html"
printf 'tar-ok\n' > "${arch_dir}/tar-src/index.html"
python3 - "${arch_dir}/zip-src/index.html" "${arch_dir}/pkg.tar.gz" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[2], "w") as z:
    z.write(sys.argv[1], "index.html")
PY
tar -czf "${arch_dir}/pkg.zip" -C "${arch_dir}/tar-src" index.html
printf 'not-an-archive\n' > "${arch_dir}/plain.txt"
python3 - "${arch_dir}/evil.tar.gz" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("../escape.txt", "nope")
PY

kind="$(_webhook_archive_kind "${arch_dir}/pkg.tar.gz")"
[[ "$kind" == "zip" ]] || { echo "FAIL: zip magic named .tar.gz should be zip (got '${kind}')" >&2; fail=1; }
kind="$(_webhook_archive_kind "${arch_dir}/pkg.zip")"
[[ "$kind" == "tar.gz" ]] || { echo "FAIL: gzip magic named .zip should be tar.gz (got '${kind}')" >&2; fail=1; }
assert_fail "plain file is not an archive" _webhook_archive_kind "${arch_dir}/plain.txt"
assert_ok "zip named .tar.gz is safe" _webhook_archive_members_safe "${arch_dir}/pkg.tar.gz"
assert_ok "tar.gz named .zip is safe" _webhook_archive_members_safe "${arch_dir}/pkg.zip"
assert_fail "zip path traversal rejected" _webhook_archive_members_safe "${arch_dir}/evil.tar.gz"

_webhook_extract_archive "${arch_dir}/pkg.tar.gz" "${arch_dir}/zip-out"
[[ "$(cat "${arch_dir}/zip-out/index.html")" == "zip-ok" ]] \
  || { echo "FAIL: zip content named .tar.gz was not extracted as zip" >&2; fail=1; }
_webhook_extract_archive "${arch_dir}/pkg.zip" "${arch_dir}/tar-out"
[[ "$(cat "${arch_dir}/tar-out/index.html")" == "tar-ok" ]] \
  || { echo "FAIL: tar.gz content named .zip was not extracted as tar.gz" >&2; fail=1; }

# Reject tar/zip symlinks and hardlinks (P0-13), and preserve single top-level asset dir (P2-8)
python3 - "${arch_dir}/evil-tar-symlink.tar.gz" "${arch_dir}/evil-tar-hardlink.tar.gz" "${arch_dir}/evil-zip-symlink.zip" <<'PY'
import io, stat, sys, tarfile, zipfile

with tarfile.open(sys.argv[1], "w:gz") as tf:
    ti = tarfile.TarInfo("leak.txt")
    ti.type = tarfile.SYMTYPE
    ti.linkname = "/etc/passwd"
    tf.addfile(ti)

with tarfile.open(sys.argv[2], "w:gz") as tf:
    data = b"hello\n"
    t1 = tarfile.TarInfo("a.txt")
    t1.size = len(data)
    tf.addfile(t1, io.BytesIO(data))
    t2 = tarfile.TarInfo("b.txt")
    t2.type = tarfile.LNKTYPE
    t2.linkname = "a.txt"
    tf.addfile(t2)

with zipfile.ZipFile(sys.argv[3], "w") as zf:
    zi = zipfile.ZipInfo("sym.txt")
    zi.create_system = 3
    zi.external_attr = (stat.S_IFLNK | 0o777) << 16
    zf.writestr(zi, "/etc/passwd")
PY
assert_fail "tar symlink rejected" _webhook_archive_members_safe "${arch_dir}/evil-tar-symlink.tar.gz"
assert_fail "tar hardlink rejected" _webhook_archive_members_safe "${arch_dir}/evil-tar-hardlink.tar.gz"
assert_fail "zip symlink rejected" _webhook_archive_members_safe "${arch_dir}/evil-zip-symlink.zip"

mkdir -p "${arch_dir}/assets-pkg/assets" "${arch_dir}/wrap-pkg/release-v1"
printf 'console.log(1);\n' > "${arch_dir}/assets-pkg/assets/app.js"
printf 'wrapped-ok\n' > "${arch_dir}/wrap-pkg/release-v1/index.html"
tar -czf "${arch_dir}/only-assets.tar.gz" -C "${arch_dir}/assets-pkg" assets
tar -czf "${arch_dir}/wrapped.tar.gz" -C "${arch_dir}/wrap-pkg" release-v1
_webhook_extract_archive "${arch_dir}/only-assets.tar.gz" "${arch_dir}/assets-out"
[[ -f "${arch_dir}/assets-out/assets/app.js" ]] \
  || { echo "FAIL: single top-level assets/ directory must not be flattened" >&2; fail=1; }
_webhook_extract_archive "${arch_dir}/wrapped.tar.gz" "${arch_dir}/wrapped-out"
[[ -f "${arch_dir}/wrapped-out/index.html" ]] \
  || { echo "FAIL: single release wrapper directory should be flattened" >&2; fail=1; }

# P2-12: delivery lock file tightened to 0600 (and handed to _webhook_chown_devops) so root replay never blocks devops redelivery
chown_seen="${DATA_DIR}/delivery-chown.log"
: > "$chown_seen"
(
  _webhook_chown_devops() { printf '%s\n' "$*" >> "$chown_seen"; }
  _webhook_acquire_delivery_lock "guid-p2-12-test"
  _webhook_release_delivery_lock
) || { echo "FAIL: _webhook_acquire_delivery_lock failed" >&2; fail=1; }
dl_lock="$(_webhook_delivery_dir)/guid-p2-12-test.lock"
if [[ -f "$dl_lock" ]]; then
  dl_mode="$(stat -c '%a' "$dl_lock" 2>/dev/null || stat -f '%Lp' "$dl_lock" 2>/dev/null || true)"
  [[ "$dl_mode" = "600" ]] || { echo "FAIL: delivery lock mode expected 600, got '${dl_mode}'" >&2; fail=1; }
  grep -Fq "$dl_lock" "$chown_seen" || { echo "FAIL: delivery lock was not passed to _webhook_chown_devops" >&2; fail=1; }
fi

# Early die inside cmd_webhook_handle (e.g. body > WEBHOOK_MAX_BODY_BYTES) must still clean up incoming/ and handle-tmp/
early_inc="${DATA_DIR}/webhook/incoming"
mkdir -p "$early_inc"
early_body="${early_inc}/oversize-body.json"
early_hdr="${early_inc}/oversize-hdr.txt"
printf '{"oversize":"0123456789abcdef0123456789abcdef"}\n' > "$early_body"
printf 'Content-Type: application/json\n' > "$early_hdr"
assert_fail "cmd_webhook_handle dies on oversized body" \
  bash -c '
    set -euo pipefail
    LNMP_FORCE_NO_TTY=1
    _ops_notified=1
    DATA_DIR="$2"
    NGINX_CONF="${DATA_DIR}/nginx/conf.d"
    . "$1/lib/common.sh"
    . "$1/lib/deploy/webhook.sh"
    . "$1/lib/deploy/state.sh"
    . "$1/lib/deploy/cmd-webhook.sh"
    WEBHOOK_MAX_BODY_BYTES=10
    parse_args --body-file "$3" --headers-file "$4" --event ""
    cmd_webhook_handle 2>/dev/null
  ' bash "$ROOT" "$DATA_DIR" "$early_body" "$early_hdr"
[[ ! -e "$early_body" && ! -e "$early_hdr" ]] \
  || { echo "FAIL: early die in cmd_webhook_handle leaked incoming files" >&2; fail=1; }
if [[ -d "${DATA_DIR}/webhook/handle-tmp" ]] && [[ -n "$(ls -A "${DATA_DIR}/webhook/handle-tmp" 2>/dev/null || true)" ]]; then
  echo "FAIL: early die in cmd_webhook_handle leaked handle-tmp snapshot files" >&2
  fail=1
fi

stub="${DATA_DIR}/slow-deploy-site.sh"
cat > "$stub" <<EOF
#!/usr/bin/env bash
set -euo pipefail
LNMP_FORCE_NO_TTY=1
_ops_notified=1
. "${ROOT}/lib/common.sh"
. "${ROOT}/lib/deploy/state.sh"
if [[ "\${1:-}" == "webhook" && "\${2:-}" == "handle" ]]; then
  shift 2
  printf '%s\n' "\$*" > "${DATA_DIR}/slow-handle-args.txt"
  parse_args "\$@"
  [[ -n "\$WEBHOOK_BODY_FILE" && -f "\$WEBHOOK_BODY_FILE" ]]
  [[ -n "\$WEBHOOK_HEADERS_FILE" && -f "\$WEBHOOK_HEADERS_FILE" ]]
  sleep 2.5
  rm -f "\$WEBHOOK_BODY_FILE" "\$WEBHOOK_HEADERS_FILE"
  exit 0
fi
exit 0
EOF
chmod +x "$stub"
port="$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
WEBHOOK_PORT="$port" WEBHOOK_BIND=127.0.0.1 WEBHOOK_PATH=/hooks WEBHOOK_PUBLIC_MODE=local \
  _webhook_run_python_server "$stub" >/dev/null 2>"${DATA_DIR}/serve.err" &
serve_pid=$!
ready=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if curl --noproxy '*' -fsS "http://127.0.0.1:${port}/hooks" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 0.2
done
if [[ "$ready" -ne 1 ]]; then
  echo "FAIL: webhook listener did not start" >&2
  cat "${DATA_DIR}/serve.err" >&2 || true
  kill "$serve_pid" 2>/dev/null || true
  fail=1
else
  start_ts="$(python3 -c 'import time; print(time.time())')"
  http_code="$(curl --noproxy '*' -sS -o "${DATA_DIR}/hook.out" -w '%{http_code}' \
    -X POST -H 'Content-Type: application/json' -H 'X-GitHub-Delivery: async-test' \
    --data '{}' "http://127.0.0.1:${port}/hooks")"
  end_ts="$(python3 -c 'import time; print(time.time())')"
  elapsed="$(python3 -c "print(float('${end_ts}') - float('${start_ts}'))")"
  body="$(cat "${DATA_DIR}/hook.out")"
  reaped=0
  for _ in $(seq 1 25); do
    if grep -q "webhook handle finished rc=0" "${DATA_DIR}/serve.err" 2>/dev/null; then
      reaped=1
      break
    fi
    sleep 0.2
  done
  kill "$serve_pid" 2>/dev/null || true
  wait "$serve_pid" 2>/dev/null || true
  serve_pid=""
  [[ "$http_code" == "202" ]] || { echo "FAIL: async webhook should return 202 (got '${http_code}')" >&2; fail=1; }
  [[ "$body" == "accepted" ]] || { echo "FAIL: async webhook body should be accepted (got '${body}')" >&2; fail=1; }
  python3 -c "import sys; sys.exit(0 if float('${elapsed}') < 2 else 1)" \
    || { echo "FAIL: webhook waited for handle (${elapsed}s)" >&2; fail=1; }
  [[ "$reaped" -eq 1 ]] || {
    echo "FAIL: headerless async webhook handle did not finish with rc=0" >&2
    cat "${DATA_DIR}/serve.err" >&2 || true
    fail=1
  }
  if grep -q -- '--event' "${DATA_DIR}/slow-handle-args.txt" 2>/dev/null; then
    echo "FAIL: headerless webhook should not pass empty --event flag (got: $(cat "${DATA_DIR}/slow-handle-args.txt"))" >&2
    fail=1
  fi
fi

# End-to-end verification against real deploy-site.sh without X-GitHub-Event / X-Gitee-Event (e.g. Gateway Release custom webhook)
port2="$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
DEVOPS_USER="$DEVOPS_USER" LNMP_DATA_DIR="$DATA_DIR" \
  LNMP_CONF_FILE="${DATA_DIR}/no-lnmp-env.conf" LNMP_SECRETS_FILE="${DATA_DIR}/no-lnmp-secrets.conf" \
  WEBHOOK_PORT="$port2" WEBHOOK_BIND=127.0.0.1 WEBHOOK_PATH=/hooks WEBHOOK_PUBLIC_MODE=local \
  _webhook_run_python_server "${ROOT}/deploy-site.sh" >/dev/null 2>"${DATA_DIR}/serve-real.err" &
serve_pid=$!
ready2=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if curl --noproxy '*' -fsS "http://127.0.0.1:${port2}/hooks" >/dev/null 2>&1; then
    ready2=1
    break
  fi
  sleep 0.2
done
if [[ "$ready2" -ne 1 ]]; then
  echo "FAIL: real deploy-site.sh webhook listener did not start" >&2
  cat "${DATA_DIR}/serve-real.err" >&2 || true
  kill "$serve_pid" 2>/dev/null || true
  fail=1
else
  http_code2="$(curl --noproxy '*' -sS -o "${DATA_DIR}/hook-real.out" -w '%{http_code}' \
    -X POST -H 'Content-Type: application/json' \
    --data '{"event":"gateway-release","repository":"https://github.com/sliiu/unmatched-gateway-test","tag":"v1.0.0","artifact":"gateway.tar.gz"}' \
    "http://127.0.0.1:${port2}/hooks")"
  reaped2=0
  for _ in $(seq 1 25); do
    if grep -q "webhook handle finished rc=" "${DATA_DIR}/serve-real.err" 2>/dev/null; then
      if grep -q "webhook handle finished rc=0" "${DATA_DIR}/serve-real.err" 2>/dev/null; then
        reaped2=1
      fi
      break
    fi
    sleep 0.2
  done
  kill "$serve_pid" 2>/dev/null || true
  wait "$serve_pid" 2>/dev/null || true
  serve_pid=""
  [[ "$http_code2" == "202" ]] || { echo "FAIL: real headerless gateway webhook should return 202 (got '${http_code2}')" >&2; fail=1; }
  [[ "$reaped2" -eq 1 ]] || {
    echo "FAIL: real deploy-site.sh headerless gateway webhook failed" >&2
    cat "${DATA_DIR}/serve-real.err" >&2 || true
    fail=1
  }
fi

# Pretty-printed JSON (e.g. `jq -n` in GitHub Actions release.yml) with space after colon must parse ref cleanly
pretty_body="${DATA_DIR}/pretty-tag-push.json"
cat > "$pretty_body" <<'EOF'
{
  "ref": "refs/tags/v0.1.2",
  "repository": {
    "full_name": "sliiu/sliiupay-backend",
    "clone_url": "https://github.com/sliiu/sliiupay-backend.git",
    "html_url": "https://github.com/sliiu/sliiupay-backend"
  }
}
EOF
parsed_ref="$(_webhook_json_field "$pretty_body" '"ref"[[:space:]]*:[[:space:]]*"[^"]+"')"
[[ "$parsed_ref" = "refs/tags/v0.1.2" ]] \
  || { echo "FAIL: _webhook_json_field must trim space after colon (got '${parsed_ref}')" >&2; fail=1; }

mkdir -p "${NGINX_CONF}"
cat > "${NGINX_CONF}/tagtest.example.com.webhook" <<'EOF'
enabled=1
mode=tag
git_repo=https://github.com/sliiu/sliiupay-backend.git
secret=test-tag-secret
EOF
printf 'tagtest.example.com\n' > "${NGINX_CONF}/tagtest.example.com.site-type"
pretty_sig="sha256=$(python3 -c 'import hmac,hashlib,sys; print(hmac.new(b"test-tag-secret", open(sys.argv[1],"rb").read(), hashlib.sha256).hexdigest())' "$pretty_body")"
deployed_tag=""
_webhook_deploy_tag() {
  deployed_tag="${1}:${2}"
  return 0
}
_webhook_process_payload "$pretty_body" "push" "$pretty_sig" "" "" >/dev/null
[[ "$deployed_tag" = "tagtest.example.com:v0.1.2" ]] \
  || { echo "FAIL: pretty-printed jq tag push payload must trigger tag deploy (got '${deployed_tag}')" >&2; fail=1; }
rm -f "${NGINX_CONF}/tagtest.example.com.webhook" "${NGINX_CONF}/tagtest.example.com.site-type"

grep -Fq '_webhook_notify_bind_event "$norm" "$ref" "${rel_tag:-}"' "${ROOT}/lib/deploy/webhook.sh" \
  || { echo "FAIL: webhook payload parse must bind repo/ref/tag for notifications" >&2; fail=1; }
grep -Fq '_webhook_notify_update_ok "$domain" "release" "$ver"' "${ROOT}/lib/deploy/webhook.sh" \
  || { echo "FAIL: successful release webhook deploy must notify" >&2; fail=1; }
grep -Fq '_webhook_notify_update_ok "$domain" "tag" "$tag"' "${ROOT}/lib/deploy/webhook.sh" \
  || { echo "FAIL: successful tag webhook deploy must notify" >&2; fail=1; }
grep -Fq '_webhook_notify_update_ok "$domain" "gateway release" "$ver"' "${ROOT}/lib/deploy/webhook.sh" \
  || { echo "FAIL: successful gateway webhook deploy must notify" >&2; fail=1; }

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "webhook match ok"
