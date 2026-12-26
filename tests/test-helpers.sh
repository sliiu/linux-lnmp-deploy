#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
. "${ROOT}/lib/common.sh"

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
assert_eq() {
  local msg="$1" got="$2" want="$3"
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: ${msg} (got '${got}', want '${want}')" >&2
    fail=1
  fi
}

# ─── Domain & Subdir & Basic Validators ──────────────────────────────────────
assert_ok "plain domain" _validate_domain "example.com"
assert_ok "subdomain" _validate_domain "api.sub-1.example.com"
assert_ok "punycode tld (.中国)" _validate_domain "example.xn--fiqs8s"
assert_ok "punycode tld uppercase" _validate_domain "shop.XN--55QX5D"
assert_fail "wildcard domain rejected" _validate_domain "*.example.com"
assert_fail "single label rejected" _validate_domain "localhost"
assert_fail "ipv4 rejected as domain" _validate_domain "127.0.0.1"
assert_fail "path domain" _validate_domain "../etc/passwd"
assert_fail "slash domain" _validate_domain "example.com/evil"
assert_fail "empty domain" _validate_domain ""

assert_ok "empty rel subdir" _validate_rel_subdir ""
assert_ok "single rel subdir" _validate_rel_subdir "dist"
assert_ok "multi-level rel subdir" _validate_rel_subdir "apps/web/dist"
assert_ok "deep monorepo rel subdir" _validate_rel_subdir "packages/frontend/admin/build"
assert_ok "trailing slash rel subdir" _validate_rel_subdir "dist/spa/"
assert_fail "leading slash rel subdir" _validate_rel_subdir "/etc/passwd"
assert_fail "double slash rel subdir" _validate_rel_subdir "apps//dist"
assert_fail "dotdot rel subdir" _validate_rel_subdir "apps/../dist"
assert_fail "dot segment rel subdir" _validate_rel_subdir "./dist"
assert_fail ".git root rel subdir" _validate_rel_subdir ".git"
assert_fail ".git nested rel subdir" _validate_rel_subdir "public/.git/hooks"

assert_ok "git branch" _validate_git_ref "main"
assert_ok "git tag" _validate_git_ref "v1.2.3"
assert_fail "git ref dash" _validate_git_ref "-evil"
assert_fail "git ref dotdot" _validate_git_ref "foo..bar"

assert_ok "image ref" _validate_image_ref "mysql:8.0.40"
assert_fail "image inject" _validate_image_ref 'mysql:8.0;id'
assert_ok "php 8.3" _validate_php_version "8.3"
assert_fail "php 7.4" _validate_php_version "7.4"
assert_ok "port 443" _validate_port "443"
assert_fail "port 0" _validate_port "0"

assert_eq "slug strips slash" "$(_deploy_log_safe_slug "a/b")" "a_b"
assert_eq "slug strips dotdot" "$(_deploy_log_safe_slug "..")" "_"
assert_eq "slug nested dotdot" "$(_deploy_log_safe_slug "foo..bar")" "foo_bar"
assert_eq "slug lone dot" "$(_deploy_log_safe_slug ".")" "_invalid"

# ─── Secret Redaction (CLI argv, CLI raw string, Log text) ───────────────────
redacted="$(_redact_cli_args "--mysql-pwd=secret --domain=example.com --redis-pwd hunter2 --env=DB_PASSWORD=s3cret --webhook-notify-url=https://oapi.dingtalk.com/robot/send?access_token=topsecret")"
[[ "$redacted" == *secret* ]] && { echo "FAIL: mysql/notify secret leaked in redact" >&2; fail=1; }
[[ "$redacted" == *hunter2* ]] && { echo "FAIL: redis password leaked in redact" >&2; fail=1; }
[[ "$redacted" == *s3cret* ]] && { echo "FAIL: --env secret leaked in redact" >&2; fail=1; }
[[ "$redacted" == *example.com* ]] || { echo "FAIL: domain missing after redact" >&2; fail=1; }

redacted_spaced="$(_redact_cli_args "--mysql-pwd=my s3cr3tW1 p4ssW2 --domain=a.com --ali-key k3yChunk1 k3yChunk2 --ali-secret s3cChunk1 s3cChunk2")"
[[ "$redacted_spaced" == *s3cr3tW1* || "$redacted_spaced" == *p4ssW2* || "$redacted_spaced" == *k3yChunk* || "$redacted_spaced" == *s3cChunk* ]] && {
  echo "FAIL: multi-word secret leaked in _redact_cli_args: ${redacted_spaced}" >&2
  fail=1
}
[[ "$redacted_spaced" == *"--domain=a.com"* ]] || { echo "FAIL: --domain lost after spaced secret redact" >&2; fail=1; }

redacted="$(_redact_cli_argv --mysql-pwd "secret with space" --domain=example.com --env "DB_PASSWORD=s3cret value" --webhook-notify-url "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=mykey123")"
[[ "$redacted" == *secret* ]] && { echo "FAIL: spaced mysql password leaked in argv redact" >&2; fail=1; }
[[ "$redacted" == *s3cret* ]] && { echo "FAIL: spaced --env secret leaked in argv redact" >&2; fail=1; }
[[ "$redacted" == *mykey123* ]] && { echo "FAIL: webhook notify url leaked in argv redact" >&2; fail=1; }
[[ "$redacted" == *example.com* ]] || { echo "FAIL: domain missing after argv redact" >&2; fail=1; }

redacted_mercure_args="$(_redact_cli_args "--mercure-publisher-key=pubSecretKey123456789012345678901234 --mercure-subscriber-key subSecretKey123456789012345678901234 MERCURE_PUBLISHER_JWT_KEY=pubJwtKey123456789012345678901234 MERCURE_SUBSCRIBER_JWT_KEY=subJwtKey123456789012345678901234 --domain=mercure.example.com")"
for leaked in pubSecretKey subSecretKey pubJwtKey subJwtKey; do
  if [[ "$redacted_mercure_args" == *"$leaked"* ]]; then
    echo "FAIL: mercure secret leaked in _redact_cli_args: ${redacted_mercure_args}" >&2
    fail=1
  fi
done
[[ "$redacted_mercure_args" == *"--domain=mercure.example.com"* ]] || { echo "FAIL: domain missing after mercure args redact" >&2; fail=1; }

redacted_mercure_argv="$(_redact_cli_argv --mercure-publisher-key "pubArgvKey123456789012345678901234" --mercure-subscriber-key=subArgvKey123456789012345678901234 "MERCURE_PUBLISHER_JWT_KEY=pubJwtArgv123456789012345678901234" "MERCURE_SUBSCRIBER_JWT_KEY=subJwtArgv123456789012345678901234" --domain=mercure.example.com)"
for leaked in pubArgvKey subArgvKey pubJwtArgv subJwtArgv; do
  if [[ "$redacted_mercure_argv" == *"$leaked"* ]]; then
    echo "FAIL: mercure secret leaked in _redact_cli_argv: ${redacted_mercure_argv}" >&2
    fail=1
  fi
done
[[ "$redacted_mercure_argv" == *"--domain=mercure.example.com"* ]] || { echo "FAIL: domain missing after mercure argv redact" >&2; fail=1; }

log_redacted="$(printf '%s\n' \
  'Authorization: Bearer ghp_SUPERSECRETTOKEN123' \
  'authorization: basic dXNlcjpwYXNz' \
  'Authorization: rawtoken999' \
  'DB_PASSWORD=my_db_pass' \
  'https://oapi.dingtalk.com/robot/send?access_token=ding_tok_1&sign=s' \
  'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=wecom_key_2' \
  | _redact_log_text)"
for leaked in ghp_SUPERSECRETTOKEN123 dXNlcjpwYXNz rawtoken999 my_db_pass ding_tok_1 wecom_key_2; do
  if [[ "$log_redacted" == *"$leaked"* ]]; then
    echo "FAIL: _redact_log_text leaked ${leaked}: ${log_redacted}" >&2
    fail=1
  fi
done

# ─── _conf_get & _shell_unquote_bash (with and without python3) ──────────────
_test_conf_unquote() {
  local tmpf
  tmpf="$(mktemp)"
  {
    printf '%s=%q\n' "NOTIFY_URL" "https://oapi.dingtalk.com/robot/send?access_token=123&sign=abc"
    printf '%s=%s\n' "SHLEX_SQ" "'foo'\"'\"'bar'"
    printf '%s=%s\n' "ESCAPED_SQ" "'foo'\\''bar'"
    printf '%s=%s\n' "DQ_VAL" '"hello \"world\" \\ slash"'
    printf '%s=%q\n' "SPACED_HOME" "/home/dev ops"
  } > "$tmpf"
  assert_eq "_conf_get printf %q url" "$(_conf_get "$tmpf" NOTIFY_URL)" "https://oapi.dingtalk.com/robot/send?access_token=123&sign=abc"
  assert_eq "_conf_get shlex single-quote" "$(_conf_get "$tmpf" SHLEX_SQ)" "foo'bar"
  assert_eq "_shell_unquote_bash printf %q url" \
    "$(_shell_unquote_bash 'https://oapi.dingtalk.com/robot/send\?access_token=123\&sign=abc')" \
    "https://oapi.dingtalk.com/robot/send?access_token=123&sign=abc"
  assert_eq "_shell_unquote_bash shlex quote" "$(_shell_unquote_bash "'foo'\"'\"'bar'")" "foo'bar"
  assert_eq "_shell_unquote_bash escaped sq" "$(_shell_unquote_bash "'foo'\\''bar'")" "foo'bar"
  assert_eq "_shell_unquote_bash double quote" "$(_shell_unquote_bash '"hello \"world\" \\ slash"')" 'hello "world" \ slash'
  assert_eq "_shell_unquote_bash ansic" "$(_shell_unquote_bash "\$'a\\tb\\'c'")" $'a\tb\'c'
  assert_eq "_conf_get spaced home" "$(_conf_get "$tmpf" SPACED_HOME)" "/home/dev ops"
  rm -f "$tmpf"
}
_test_conf_unquote

# ─── _lib_cleanup_register preserves pre-existing EXIT traps ─────────────────
_test_prev_exit_trap() {
  local marker
  marker="$(mktemp -u)"
  (
    _PREV_TRAP_MARKER="$marker"
    trap 'printf ok > "${_PREV_TRAP_MARKER}"' EXIT
    _LIB_CLEANUP_REGISTERED=0
    _lib_cleanup_register
  )
  [[ -f "$marker" && "$(cat "$marker")" = "ok" ]] || return 1
  rm -f "$marker"
}
assert_ok "previous EXIT trap preserved by _lib_cleanup_register" _test_prev_exit_trap

# ─── Logging resilience & non-writable logs fallback ─────────────────────────
_test_log_fallback_and_deleted_dir() {
  local tmpd rc=0
  tmpd="$(mktemp -d)"
  mkdir -p "${tmpd}/logs" "${tmpd}/webhook/logs"
  chmod 500 "${tmpd}/logs"
  if [[ "$(id -u)" -ne 0 ]]; then
    (
      set -euo pipefail
      DATA_DIR="$tmpd"
      deploy_log_init "example.com"
      [[ "$LOG_FILE" == "${tmpd}/webhook/logs/example.com/"*.log ]]
    ) || rc=1
    chmod 500 "${tmpd}/webhook/logs"
    (
      set -euo pipefail
      DATA_DIR="$tmpd"
      deploy_log_init "example.com"
      [[ "$LOG_FILE" == "/tmp/lnmp-deploy-logs-$(id -u)/example.com/"*.log ]]
      deploy_log_session_start "deploy-site" "update" >/dev/null
      local tmode
      tmode="$(stat -c '%a' "$LOG_FILE" 2>/dev/null || stat -f '%Lp' "$LOG_FILE")"
      [[ "${tmode#0}" = "600" ]]
      rm -rf "/tmp/lnmp-deploy-logs-$(id -u)"
    ) || rc=1
  fi
  chmod 700 "${tmpd}/logs" "${tmpd}/webhook/logs"
  # Deleting active domain log dir must NOT abort subsequent ok/info calls under set -euo pipefail,
  # and shared DATA_DIR/logs file must keep group-writable 0660 mode for same-day root->devops handoff.
  (
    set -euo pipefail
    DATA_DIR="$tmpd"
    DEPLOY_LOG_TEE=1
    deploy_log_bind_domain "rm.example.com" >/dev/null
    local smode
    smode="$(stat -c '%a' "$LOG_FILE" 2>/dev/null || stat -f '%Lp' "$LOG_FILE")"
    [[ "${smode#0}" = "660" ]]
    rm -rf "${tmpd}/logs/rm.example.com"
    ok "部署日志已删除" >/dev/null
    info "继续清理备份" >/dev/null
  ) || rc=1
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "deploy_log_init fallback and deleted LOG_FILE resilience" _test_log_fallback_and_deleted_dir

# ─── Non-TTY EOF immediately dies instead of looping or auto-confirming 'y' ──
_test_nontty_eof() {
  assert_fail "confirm dies on non-TTY EOF even with default y" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; . "$1"; confirm "危险操作？" "y" </dev/null' bash "${ROOT}/lib/common.sh"
  assert_fail "prompt dies on non-TTY EOF" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; . "$1"; prompt "输入" "def" </dev/null' bash "${ROOT}/lib/common.sh"
  assert_fail "prompt_secret dies on non-TTY EOF" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; . "$1"; prompt_secret "密钥" </dev/null' bash "${ROOT}/lib/common.sh"
  assert_fail "menu_select dies on non-TTY EOF" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; . "$1"; menu_select "菜单" "项1" "项2" </dev/null' bash "${ROOT}/lib/common.sh"
  assert_ok "menu_select accepts valid newline choice on non-TTY stdin" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; . "$1"; printf "2\n" | { menu_select "菜单" "项1" "项2" >/dev/null; [[ "$MENU_SELECT_RESULT" -eq 1 ]]; }' bash "${ROOT}/lib/common.sh"
}
_test_nontty_eof

# ─── devops_bash_c escaping & XDG environment sanitization ───────────────────
_test_devops_bash_c() {
  local cur_user out fake_home
  cur_user="$(id -un)"
  fake_home="$(mktemp -d)"
  out="$(
    _lookup_user_home() { printf '%s' "$fake_home"; }
    DEVOPS_USER="$cur_user" \
    FNM_NODE_DIST_MIRROR="https://example.com/mirrors/node?token=abc&arch=x64" \
    XDG_RUNTIME_DIR="/run/user/0" \
    XDG_CONFIG_HOME="/root/.config" \
    XDG_CACHE_HOME="/root/.cache" \
    XDG_DATA_HOME="/root/.local/share" \
    XDG_STATE_HOME="/root/.local/state" \
    PM2_HOME="/root/.pm2" \
    devops_bash_c 'printf "%s|%s|%s|%s" "$FNM_NODE_DIST_MIRROR" "${XDG_RUNTIME_DIR:-UNSET}" "${XDG_CACHE_HOME:-UNSET}" "${PM2_HOME:-UNSET}"'
  )"
  rm -rf "$fake_home"
  assert_eq "devops_bash_c mirror & XDG clean" "$out" "https://example.com/mirrors/node?token=abc&arch=x64|UNSET|UNSET|UNSET"
}
_test_devops_bash_c

# ─── PHP container mirror script & subshell die propagation ──────────────────
_test_php_mirror() {
  assert_fail "invalid ALPINE_MIRROR dies instead of being swallowed" \
    bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; ALPINE_MIRROR="https://bad/url"; _php_container_os_mirror "lnmp-php"' bash "${ROOT}/lib/common.sh"

  local tmpapt script fakebin
  tmpapt="$(mktemp -d)"
  fakebin="$(mktemp -d)"
  mkdir -p "${tmpapt}/sources.list.d"
  cat > "${tmpapt}/sources.list" <<'EOF'
deb http://deb.debian.org/debian bookworm main
deb http://security.debian.org/debian-security bookworm-security main
EOF
  cat > "${tmpapt}/sources.list.d/debian.sources" <<'EOF'
URIs: http://deb.debian.org/debian
URIs: http://security.debian.org/debian-security
EOF
  script="$(_php_os_mirror_container_script)"

  # 1) Unreachable intranet mirror -> falls back to https://mirrors.aliyun.com with single /debian-security
  cat > "${fakebin}/curl" <<'EOF'
#!/bin/sh
exit 7
EOF
  chmod +x "${fakebin}/curl"
  PATH="${fakebin}:/usr/bin:/bin" _MIRROR="mirrors.cloud.aliyuncs.com" _OS_RELEASE_FILE="/nonexistent" _APT_ETC_DIR="$tmpapt" sh -c "$script"
  if grep -q '/debian-security/debian-security' "${tmpapt}/sources.list" "${tmpapt}/sources.list.d/debian.sources"; then
    echo "FAIL: double /debian-security/debian-security generated" >&2
    fail=1
  fi
  grep -q 'https://mirrors.aliyun.com/debian-security' "${tmpapt}/sources.list" || { echo "FAIL: fallback mirror missing" >&2; fail=1; }

  # 2) Reachable intranet mirror -> uses http://mirrors.cloud.aliyuncs.com (and heals any https://mirrors.cloud.aliyuncs.com)
  cat > "${tmpapt}/sources.list" <<'EOF'
deb http://deb.debian.org/debian bookworm main
deb http://security.debian.org/debian-security bookworm-security main
EOF
  cat > "${fakebin}/curl" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod +x "${fakebin}/curl"
  PATH="${fakebin}:/usr/bin:/bin" _MIRROR="mirrors.cloud.aliyuncs.com" _OS_RELEASE_FILE="/nonexistent" _APT_ETC_DIR="$tmpapt" sh -c "$script"
  # Run twice to verify idempotency
  PATH="${fakebin}:/usr/bin:/bin" _MIRROR="mirrors.cloud.aliyuncs.com" _OS_RELEASE_FILE="/nonexistent" _APT_ETC_DIR="$tmpapt" sh -c "$script"
  grep -q 'http://mirrors.cloud.aliyuncs.com/debian-security' "${tmpapt}/sources.list" || { echo "FAIL: intranet http mirror missing" >&2; fail=1; }
  if grep -q '/debian-security/debian-security' "${tmpapt}/sources.list"; then
    echo "FAIL: non-idempotent double /debian-security" >&2
    fail=1
  fi
  rm -rf "$tmpapt" "$fakebin"
}
_test_php_mirror

# ─── Version compare octal safety & cron migration path safety ───────────────
assert_ok "_lv_ge handles leading-zero 08/09 without octal error" _lv_ge "1.08" "1.07"
assert_ok "_lv_ge handles 09 >= 09" _lv_ge "2026.09" "2026.09"
assert_fail "_lv_ge 1.07 < 1.09" _lv_ge "1.07" "1.09"

_rewritten_cron="$(_rewrite_devops_schedule_cron_text "* * * * * /usr/local/bin/docker exec -u 1000:1000 lnmp-php php artisan schedule:run >> /tmp/c.log 2>&1")"
if [[ "$_rewritten_cron" == *"/usr/local/bin/sudo"* ]]; then
  echo "FAIL: _rewrite_devops_schedule_cron_text produced /usr/local/bin/sudo: ${_rewritten_cron}" >&2
  fail=1
fi
[[ "$_rewritten_cron" == *"sudo -n /usr/local/libexec/lnmp-docker exec"* ]] || {
  echo "FAIL: _rewrite_devops_schedule_cron_text did not rewrite docker exec: ${_rewritten_cron}" >&2
  fail=1
}

_cron_sample=$'* * * * * echo example # lnmp-site:example.com\n* * * * * echo cdn # lnmp-site:example.com.cdn.example.net\n* * * * * echo other # lnmp-site:myexample.com'
assert_ok "cron marker exact" _cron_text_has_site "$_cron_sample" "example.com"
assert_fail "cron marker does not prefix-match longer domain" _cron_line_matches_site "* * * * * echo cdn # lnmp-site:example.com.cdn.example.net" "example.com"
_cron_kept="$(_cron_text_without_site "$_cron_sample" "example.com")"
[[ "$_cron_kept" == *"example.com.cdn.example.net"* ]] || { echo "FAIL: longer domain cron line was removed" >&2; fail=1; }
[[ "$_cron_kept" == *"myexample.com"* ]] || { echo "FAIL: sibling domain cron line was removed" >&2; fail=1; }
if grep -qxF '* * * * * echo example # lnmp-site:example.com' <<< "$_cron_kept"; then
  echo "FAIL: exact domain cron line remained" >&2
  fail=1
fi

# ─── Docker helper checks ────────────────────────────────────────────────────
_tmp_lnmp_docker_conf="$(mktemp)"
: > "$_tmp_lnmp_docker_conf"
_run_lnmp_docker_check() {
  LNMP_CONF_FILE="$_tmp_lnmp_docker_conf" bash "${ROOT}/scripts/lnmp-docker" --check "$@"
}
assert_ok "docker helper accepts artisan exec" \
  _run_lnmp_docker_check exec -u 33:33 -w /tmp lnmp-php php artisan --version
assert_ok "docker helper accepts composer exec" \
  _run_lnmp_docker_check exec -u 33:33 -e COMPOSER_CACHE_DIR=/tmp/composer-cache lnmp-php composer install
assert_ok "docker helper accepts rm -f" \
  _run_lnmp_docker_check rm -f lnmp-spring-api_dot_example_dot_com
assert_ok "docker helper accepts inspect -f" \
  _run_lnmp_docker_check inspect -f '{{.State.Status}}' lnmp-php
assert_ok "docker helper ignores psql -v after container" \
  _run_lnmp_docker_check exec -e PGPASSWORD=x lnmp-postgres psql -U postgres -v ON_ERROR_STOP=1 -c 'SELECT 1'
assert_fail "docker helper rejects host net alias" \
  _run_lnmp_docker_check run --name lnmp-spring-x --net=host eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects clustered host mount" \
  _run_lnmp_docker_check run --name lnmp-spring-x -itv/:/host eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects cap-add" \
  _run_lnmp_docker_check run --name lnmp-spring-x --cap-add=SYS_ADMIN eclipse-temurin:21.0.6_7-jre
assert_ok "docker helper accepts space-separated network" \
  _run_lnmp_docker_check run --name lnmp-spring-x --network docker-lnmp_lnmp-net eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects privileged=true" \
  _run_lnmp_docker_check run --name lnmp-spring-x --privileged=true eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects volumes-from" \
  _run_lnmp_docker_check run --name lnmp-spring-x --volumes-from=lnmp-mysql eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects api socket" \
  _run_lnmp_docker_check run --name lnmp-spring-x --use-api-socket eclipse-temurin:21.0.6_7-jre
rm -f "$_tmp_lnmp_docker_conf"

# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-add.sh"
assert_fail "equals form already has a value" _parse_flag_needs_value "--webhook-public-mode=nginx"
assert_fail "equals form domain already has a value" _parse_flag_needs_value "--domain=example.com"
assert_fail "equals form proxy domain already has a value" _parse_flag_needs_value "--webhook-proxy-domain=hook.example.com"
assert_ok "space form still needs a value" _parse_flag_needs_value "--webhook-public-mode"
assert_ok "space form domain still needs a value" _parse_flag_needs_value "--domain"
assert_fail "boolean flag needs no value" _parse_flag_needs_value "--yes"
assert_fail "--event exempted from _require_opt_val so empty string is allowed" _parse_flag_needs_value "--event"
assert_fail "--github-signature exempted from _require_opt_val so empty string is allowed" _parse_flag_needs_value "--github-signature"
assert_fail "--gitee-token exempted from _require_opt_val so empty string is allowed" _parse_flag_needs_value "--gitee-token"

_test_parse_args_webhook_empty_opts() {
  (
    set -euo pipefail
    WEBHOOK_EVENT="preset"
    WEBHOOK_GH_SIG="preset-sig"
    WEBHOOK_GITEE_TOKEN="preset-tok"
    WEBHOOK_BODY_FILE=""
    parse_args --event "" --github-signature "" --gitee-token "" --body-file /tmp/body.json
    [[ -z "$WEBHOOK_EVENT" && -z "$WEBHOOK_GH_SIG" && -z "$WEBHOOK_GITEE_TOKEN" && "$WEBHOOK_BODY_FILE" = "/tmp/body.json" ]]
  )
}
assert_ok "parse_args accepts explicit empty --event/--github-signature/--gitee-token" _test_parse_args_webhook_empty_opts

_test_parse_args_webhook_nonempty_opts() {
  (
    set -euo pipefail
    parse_args --event "release" --github-signature "sha256=abc" --gitee-token "tok123"
    [[ "$WEBHOOK_EVENT" = "release" && "$WEBHOOK_GH_SIG" = "sha256=abc" && "$WEBHOOK_GITEE_TOKEN" = "tok123" ]]
  )
}
assert_ok "parse_args accepts non-empty --event/--github-signature/--gitee-token" _test_parse_args_webhook_nonempty_opts

assert_fail "parse_args rejects trailing lone --event" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --event 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"
assert_fail "parse_args rejects --event followed by --body-file" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --event --body-file /tmp/a 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"
assert_fail "parse_args rejects trailing lone --github-signature" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --github-signature 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"
assert_fail "parse_args rejects --github-signature followed by --body-file" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --github-signature --body-file /tmp/a 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"
assert_fail "parse_args rejects trailing lone --gitee-token" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --gitee-token 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"
assert_fail "parse_args rejects --gitee-token followed by --body-file" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; . "$2"; parse_args --gitee-token --body-file /tmp/a 2>/dev/null' \
  bash "${ROOT}/lib/common.sh" "${ROOT}/lib/deploy/state.sh"

# ─── lib/load.sh: git failure probe, subdir isolation, *prefix/CRLF sha256 ───
_lib_checkout_probe() {
  local fakebin checkout rc=0
  fakebin="$(mktemp -d)"
  checkout="$(mktemp -d)"
  mkdir -p "${checkout}/.git"
  cat > "${fakebin}/git" <<'EOF'
#!/bin/sh
exit 128
EOF
  chmod +x "${fakebin}/git"
  PATH="${fakebin}:${PATH}" SCRIPT_DIR="$checkout" bash -c '
    set -euo pipefail
    . "$1"
    _lib_raw_base_from_checkout
    [[ -n "$_LIB_RAW_BASE" ]]
  ' bash "${ROOT}/lib/load.sh" || rc=$?
  rm -rf "$fakebin" "$checkout"
  return "$rc"
}
assert_ok "git failure does not abort lib raw base probe and sets fallback default" _lib_checkout_probe

_test_load_sh_remote_subdirs_and_crlf() {
  local tmpd srv fakebin sha1 sha2 rc=0
  tmpd="$(mktemp -d)"
  srv="${tmpd}/srv"
  fakebin="${tmpd}/bin"
  mkdir -p "${srv}/lib/init" "${srv}/lib/deploy" "${tmpd}/app" "$fakebin"
  printf 'INIT_TOOLS_LOADED=1\n' > "${srv}/lib/init/tools.sh"
  printf 'DEPLOY_TOOLS_LOADED=1\n' > "${srv}/lib/deploy/tools.sh"
  if command -v sha256sum &>/dev/null; then
    sha1="$(sha256sum "${srv}/lib/init/tools.sh" | awk '{print toupper($1)}')"
    sha2="$(sha256sum "${srv}/lib/deploy/tools.sh" | awk '{print $1}')"
  else
    sha1="$(shasum -a 256 "${srv}/lib/init/tools.sh" | awk '{print toupper($1)}')"
    sha2="$(shasum -a 256 "${srv}/lib/deploy/tools.sh" | awk '{print $1}')"
  fi
  # Write manifest with sha256sum -b '*' prefix, './' prefix, uppercase hash, and Windows CRLF
  printf '%s *lib/init/tools.sh\r\n%s  ./lib/deploy/tools.sh\r\n' "$sha1" "$sha2" > "${tmpd}/sums.txt"
  cat > "${fakebin}/curl" <<EOF
#!/usr/bin/env bash
out=""
url=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
rel="\${url#https://gitee.com/sliiu/alibaba-cloud-ecs-deployment/raw/main/}"
cp "${srv}/\${rel}" "\$out"
EOF
  chmod +x "${fakebin}/curl"
  PATH="${fakebin}:${PATH}" SCRIPT_DIR="${tmpd}/app" ALLOW_REMOTE_LIB=1 _LIB_SHA256_FILE="${tmpd}/sums.txt" bash -c '
    set -euo pipefail
    . "$1"
    _lib_raw_base_from_checkout
    _source_lib lib/init/tools.sh
    _source_lib lib/deploy/tools.sh
    [[ "${INIT_TOOLS_LOADED:-0}" -eq 1 && "${DEPLOY_TOOLS_LOADED:-0}" -eq 1 ]]
    [[ -f "${_LIB_TMPDIR}/lib/init/tools.sh" && -f "${_LIB_TMPDIR}/lib/deploy/tools.sh" ]]
  ' bash "${ROOT}/lib/load.sh" || rc=$?
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "lib/load.sh preserves subdirs and parses *prefix/CRLF sha256 manifest" _test_load_sh_remote_subdirs_and_crlf

# ─── bootstrap.sh: pipe/process-substitution rejection, branch/commit/chmod ──
assert_fail "bootstrap rejects stdin pipe" bash -c 'cat "$1" | bash' bash "${ROOT}/bootstrap.sh"
assert_fail "bootstrap rejects process substitution /dev/fd/*" bash -c 'bash <(cat "$1")' bash "${ROOT}/bootstrap.sh"

_test_bootstrap_git_flows() {
  local tmpd work up inst1 inst2 c1 c2 upper_c2 rc=0
  tmpd="$(mktemp -d)"
  work="${tmpd}/work"
  up="${tmpd}/upstream.git"
  mkdir -p "${work}/scripts"
  git -C "$work" init -b main >/dev/null 2>&1 || { git -C "$work" init >/dev/null; git -C "$work" checkout -b main >/dev/null 2>&1; }
  git -C "$work" config user.email "test@example.com"
  git -C "$work" config user.name "Test"
  printf '#!/bin/bash\necho v1\n' > "${work}/scripts/lnmp-docker"
  chmod 755 "${work}/scripts/lnmp-docker"
  git -C "$work" add .
  git -C "$work" commit -m "c1" >/dev/null
  c1="$(git -C "$work" rev-parse HEAD)"

  git -C "$work" checkout -b dev >/dev/null 2>&1
  echo "dev" > "${work}/README.md"
  git -C "$work" add README.md
  git -C "$work" commit -m "dev1" >/dev/null

  git -C "$work" checkout main >/dev/null 2>&1
  echo "v2" > "${work}/README.md"
  git -C "$work" add README.md
  git -C "$work" commit -m "c2" >/dev/null
  c2="$(git -C "$work" rev-parse HEAD)"
  git clone --bare "$work" "$up" >/dev/null 2>&1

  # 1) Tip commit with uppercase SHA lands on tracking branch (not detached) so git pull --ff-only works
  upper_c2="$(printf '%s' "$c2" | tr '[:lower:]' '[:upper:]')"
  inst1="${tmpd}/inst1"
  git clone --depth=1 --branch main "file://${up}" "$inst1" >/dev/null 2>&1
  (
    set -euo pipefail
    _BOOTSTRAP_SOURCE_ONLY=1 . "${ROOT}/bootstrap.sh"
    REPO_URL="file://${up}"
    REPO_BRANCH="main"
    REPO_COMMIT="$upper_c2"
    _boot_require_commit
    _boot_checkout_target "$inst1"
    [[ "$(git -C "$inst1" rev-parse --abbrev-ref HEAD)" = "main" ]]
    git -C "$inst1" pull --ff-only >/dev/null 2>&1
    # Mode-only change on scripts/* is auto-restored by _boot_require_clean
    chmod 644 "${inst1}/scripts/lnmp-docker"
    _boot_require_clean "$inst1"
    [[ -x "${inst1}/scripts/lnmp-docker" ]]
  ) || rc=1

  # 2) Historical commit checks out detached, then _boot_ff_update fast-forwards back onto branch
  (
    set -euo pipefail
    _BOOTSTRAP_SOURCE_ONLY=1 . "${ROOT}/bootstrap.sh"
    REPO_URL="file://${up}"
    REPO_BRANCH="main"
    REPO_COMMIT="$c1"
    _boot_require_commit
    _boot_checkout_target "$inst1"
    [[ "$(git -C "$inst1" rev-parse HEAD)" = "$c1" ]]
    _boot_ff_update "$inst1"
    [[ "$(git -C "$inst1" rev-parse --abbrev-ref HEAD)" = "main" ]]
    [[ "$(git -C "$inst1" rev-parse HEAD)" = "$c2" ]]
  ) || rc=1

  # 3) Shallow single-branch clone switched to non-default branch updates cleanly via explicit refspec
  inst2="${tmpd}/inst2"
  git clone --depth=1 "file://${up}" "$inst2" >/dev/null 2>&1
  git -C "$inst2" checkout -B dev >/dev/null 2>&1
  # Reset dev back one commit so fast-forward to origin/dev actually exercises fetch+merge
  git -C "$inst2" fetch --depth=1 origin "$c1" >/dev/null 2>&1 || git -C "$inst2" fetch origin "$c1" >/dev/null 2>&1
  git -C "$inst2" reset --hard "$c1" >/dev/null 2>&1
  (
    set -euo pipefail
    _BOOTSTRAP_SOURCE_ONLY=1 . "${ROOT}/bootstrap.sh"
    REPO_URL="file://${up}"
    REPO_BRANCH="dev"
    _boot_ff_update "$inst2"
    [[ "$(git -C "$inst2" rev-parse --abbrev-ref HEAD)" = "dev" ]]
    [[ -f "${inst2}/README.md" && "$(cat "${inst2}/README.md")" = "dev" ]]
  ) || rc=1

  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "bootstrap git branch/commit/chmod/shallow-refspec flows" _test_bootstrap_git_flows

# ─── scripts/check-shell.sh: saferm heredoc extraction & strict checks ───────
_test_check_shell_saferm_extract() {
  local tmpd bad_saferm good_saferm rc=0
  tmpd="$(mktemp -d)"
  mkdir -p "${tmpd}/lib/init"
  bad_saferm="${tmpd}/lib/init/saferm.sh"
  cat > "$bad_saferm" <<'EOF'
# shellcheck shell=bash
install_saferm() {
  cat > /usr/local/bin/saferm <<'SAFEEOF'
#!/bin/bash
unused_var="bad"
echo "hi"
SAFEEOF
}
EOF
  if bash "${ROOT}/scripts/check-shell.sh" "$bad_saferm" >/dev/null 2>&1; then
    rc=1
  fi
  good_saferm="${tmpd}/lib/init/saferm.sh"
  cat > "$good_saferm" <<'EOF'
# shellcheck shell=bash
install_saferm() {
  cat > /usr/local/bin/saferm <<'SAFEEOF'
#!/bin/bash
echo "clean saferm"
SAFEEOF
}
EOF
  bash "${ROOT}/scripts/check-shell.sh" "$good_saferm" >/dev/null 2>&1 || rc=1
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "check-shell.sh extracts and lints embedded saferm heredoc" _test_check_shell_saferm_extract

assert_ok "secret eq same" _secret_eq "abc" "abc"
assert_fail "secret eq diff" _secret_eq "abc" "abd"
assert_fail "secret eq length" _secret_eq "abc" "ab"

# ─── _json_escape: pure Bash RFC 8259 escaping & python3 json.tool check ─────
_test_json_escape() {
  local raw esc payload
  raw=$'line1 "quoted" \\ backslash\nline2\r\ttab\b\f & \\1 \x1b[31m中文站点✓⚙\x01\x1f'
  esc="$(_json_escape "$raw")"
  payload="$(printf '{"text":"%s","empty":"%s"}' "$esc" "$(_json_escape "")")"
  printf '%s\n' "$payload" | python3 -m json.tool >/dev/null
  python3 - "$payload" "$raw" <<'PY'
import json, sys
obj = json.loads(sys.argv[1])
assert obj["text"] == sys.argv[2], (obj["text"], sys.argv[2])
assert obj["empty"] == ""
PY
}
assert_ok "_json_escape handles quotes/slashes/newlines/control-chars/UTF-8 validly" _test_json_escape

# ─── _require_opt_val: shared CLI option value check ─────────────────────────
assert_ok "_require_opt_val accepts present non-empty value" _require_opt_val "--domain" 2 "example.com"
assert_fail "_require_opt_val dies when argc < 2" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; _require_opt_val "--domain" 1 "" 2>/dev/null' bash "${ROOT}/lib/common.sh"
assert_fail "_require_opt_val dies when next_val is empty" \
  bash -c 'set -euo pipefail; LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; _require_opt_val "--note" 2 "" 2>/dev/null' bash "${ROOT}/lib/common.sh"
_opt_err="$(bash -c 'LNMP_FORCE_NO_TTY=1; _ops_notified=1; . "$1"; _require_opt_val "--lines" 1 ""' bash "${ROOT}/lib/common.sh" 2>&1 || true)"
[[ "$_opt_err" == *"--lines 需要参数"* ]] || { echo "FAIL: _require_opt_val error message mismatch: ${_opt_err}" >&2; fail=1; }

# ─── doctor_* framework: text output, JSON output, counters, and exit codes ──
_test_doctor_framework() {
  local txt_out json_out rc=0

  # 1) Text mode without failures -> exit code 0, clear symbols & fix_hint
  txt_out="$(
    DOCTOR_JSON=0
    DOCTOR_FIX=1
    doctor_reset
    doctor_record ok "disk.root" "根分区空间" "剩余 68%"
    doctor_record fixed "perms.secrets" "密钥文件权限" "已从 0644 修复为 0600"
    doctor_record warn "ssl.expiry" "证书有效期" "剩余 10 天" "执行 deploy-site ssl --force-ssl"
    doctor_emit_summary "init"
  )" || rc=1
  [[ "$txt_out" == *"✓ [disk.root] 根分区空间: 剩余 68%"* ]] || { echo "FAIL: doctor text missing ok line" >&2; rc=1; }
  [[ "$txt_out" == *"⚙ [已修复] [perms.secrets] 密钥文件权限"* ]] || { echo "FAIL: doctor text missing fixed line" >&2; rc=1; }
  [[ "$txt_out" == *"! [ssl.expiry] 证书有效期: 剩余 10 天"* ]] || { echo "FAIL: doctor text missing warn line" >&2; rc=1; }
  [[ "$txt_out" == *"建议: 执行 deploy-site ssl --force-ssl"* ]] || { echo "FAIL: doctor text missing fix_hint" >&2; rc=1; }
  [[ "$txt_out" == *"巡检汇总 (init)"* ]] || { echo "FAIL: doctor text missing summary bar" >&2; rc=1; }

  # 2) JSON mode with failure -> exit code 1, pure RFC 8259 JSON on stdout
  local emit_rc=0
  json_out="$(
    DOCTOR_JSON=1
    DOCTOR_FIX=0
    doctor_reset
    doctor_record ok "env.conf" "配置文件" "正常 \"/etc/lnmp-env.conf\""
    doctor_record warn "fnm.mode" "fnm 目录" $'权限 0700\n需 0755' "chmod 0755 /usr/local/fnm"
    doctor_record fixed "cli.links" "全局软链" "已补齐"
    doctor_record fail "port.conflict" "端口冲突" "PM2 端口 3000 重复: a.com, b.com" "修改 --pm2-port"
    doctor_emit_summary "site:a.com"
  )" || emit_rc=$?
  [[ "$emit_rc" -eq 1 ]] || { echo "FAIL: doctor_emit_summary with fail should return 1, got ${emit_rc}" >&2; rc=1; }
  printf '%s\n' "$json_out" | python3 -m json.tool >/dev/null || { echo "FAIL: doctor JSON invalid: ${json_out}" >&2; rc=1; }
  python3 - "$json_out" <<'PY' || rc=1
import json, sys
d = json.loads(sys.argv[1])
assert d["scope"] == "site:a.com"
assert (d["ok"], d["warn"], d["fail"], d["fixed"]) == (1, 1, 1, 1)
assert len(d["checks"]) == 4
assert d["checks"][0]["id"] == "env.conf" and d["checks"][0]["status"] == "ok"
assert '"/' in d["checks"][0]["detail"]
assert "\n" in d["checks"][1]["detail"]
assert d["checks"][3]["status"] == "fail" and d["checks"][3]["fix_hint"] == "修改 --pm2-port"
PY

  # 3) Empty checks in JSON mode -> valid JSON with checks: [] and return 0
  json_out="$(
    DOCTOR_JSON=1
    doctor_reset
    doctor_emit_summary "empty"
  )" || rc=1
  printf '%s\n' "$json_out" | python3 -m json.tool >/dev/null || rc=1
  return "$rc"
}
assert_ok "doctor_* text mode, JSON mode, and return codes" _test_doctor_framework

# ─── lnmp_install_cli_links & bootstrap _boot_sync_cli_links ─────────────────
_test_cli_links_and_bootstrap() {
  local tmpd repo bindir warn_out rc=0
  tmpd="$(mktemp -d)"
  repo="${tmpd}/repo"
  bindir="${tmpd}/bin"
  mkdir -p "${repo}/scripts" "${bindir}/lib"
  printf '#!/bin/bash\necho init\n' > "${repo}/init.sh"
  printf '#!/bin/bash\necho deploy\n' > "${repo}/deploy-site.sh"
  printf '#!/bin/bash\necho helper\n' > "${repo}/scripts/lnmp-docker"
  chmod 0644 "${repo}/init.sh" "${repo}/deploy-site.sh" "${repo}/scripts/lnmp-docker"
  # Simulate stale legacy copy in ${bindir}/lib
  printf '# legacy\n' > "${bindir}/lib/common.sh"

  warn_out="$(LNMP_BIN_DIR="$bindir" lnmp_install_cli_links "$repo" install)"
  [[ -L "${bindir}/lnmp-init" ]] || { echo "FAIL: lnmp-init symlink missing" >&2; rc=1; }
  [[ -L "${bindir}/deploy-site.sh" ]] || { echo "FAIL: deploy-site.sh symlink missing" >&2; rc=1; }
  [[ -L "${bindir}/deploy-site" ]] || { echo "FAIL: deploy-site symlink missing" >&2; rc=1; }
  [[ ! -e "${bindir}/init" && ! -L "${bindir}/init" ]] || { echo "FAIL: dangerous /usr/local/bin/init created!" >&2; rc=1; }
  [[ -x "${repo}/init.sh" && -x "${repo}/deploy-site.sh" && -x "${repo}/scripts/lnmp-docker" ]] || {
    echo "FAIL: scripts not chmod 0755" >&2
    rc=1
  }
  [[ "$warn_out" == *"旧版拷贝残留"* ]] || { echo "FAIL: expected stale lib warning, got: ${warn_out}" >&2; rc=1; }

  # Replace deploy-site with a regular file and lnmp-init with an unrelated symlink to verify remove safety
  rm -f "${bindir}/deploy-site" "${bindir}/lnmp-init"
  printf 'regular file\n' > "${bindir}/deploy-site"
  ln -s "/bin/sh" "${bindir}/lnmp-init"

  LNMP_BIN_DIR="$bindir" lnmp_install_cli_links "$repo" remove >/dev/null
  [[ ! -e "${bindir}/deploy-site.sh" && ! -L "${bindir}/deploy-site.sh" ]] || { echo "FAIL: deploy-site.sh symlink not removed" >&2; rc=1; }
  [[ -f "${bindir}/deploy-site" && ! -L "${bindir}/deploy-site" ]] || { echo "FAIL: regular file deploy-site was deleted!" >&2; rc=1; }
  [[ -L "${bindir}/lnmp-init" && "$(readlink "${bindir}/lnmp-init")" = "/bin/sh" ]] || { echo "FAIL: unrelated symlink lnmp-init was deleted!" >&2; rc=1; }

  # Restore repo symlinks and test normal remove of all 3
  rm -f "${bindir}/deploy-site" "${bindir}/lnmp-init"
  LNMP_BIN_DIR="$bindir" lnmp_install_cli_links "$repo" install >/dev/null
  LNMP_BIN_DIR="$bindir" lnmp_install_cli_links "$repo" remove >/dev/null
  [[ ! -L "${bindir}/lnmp-init" && ! -L "${bindir}/deploy-site" && ! -L "${bindir}/deploy-site.sh" ]] || {
    echo "FAIL: repo symlinks remained after remove" >&2
    rc=1
  }

  # Test bootstrap.sh _boot_sync_cli_links & BOOTSTRAP_NO_LINK=1 & zero stdout pollution
  local boot_stdout
  boot_stdout="$(
    _BOOTSTRAP_SOURCE_ONLY=1 . "${ROOT}/bootstrap.sh"
    LNMP_BIN_DIR="$bindir" BOOTSTRAP_NO_LINK=1 _boot_sync_cli_links "$repo"
    [[ ! -L "${bindir}/lnmp-init" ]]
    LNMP_BIN_DIR="$bindir" BOOTSTRAP_NO_LINK=0 _boot_sync_cli_links "$repo" 2>/dev/null
  )" || rc=1
  [[ -z "$boot_stdout" ]] || { echo "FAIL: _boot_sync_cli_links polluted stdout: ${boot_stdout}" >&2; rc=1; }
  [[ -L "${bindir}/lnmp-init" && -L "${bindir}/deploy-site" && -L "${bindir}/deploy-site.sh" && ! -e "${bindir}/init" ]] || {
    echo "FAIL: _boot_sync_cli_links did not create expected 3 symlinks" >&2
    rc=1
  }

  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "lnmp_install_cli_links and bootstrap _boot_sync_cli_links safety" _test_cli_links_and_bootstrap

# ─── deploy_log_bootstrap_entrypoint & lib/load.sh new module paths ──────────
_test_entrypoint_logging_and_new_libs() {
  local tmpd out rc=0
  tmpd="$(mktemp -d)"

  # 1) Normal mode writes redacted START session log
  (
    set -euo pipefail
    DATA_DIR="$tmpd"
    deploy_log_bootstrap_entrypoint normal "deploy-site.sh" add --domain=a.example.com --db-password=supersecret >/dev/null
    [[ "$DEPLOY_LOG_TEE" = "1" && -f "$LOG_FILE" ]]
    [[ "$DEPLOY_SESSION_ARGS" != *supersecret* ]]
    grep -q 'START deploy-site.sh add --domain=a.example.com --db-password=\*\*\*' "$LOG_FILE"
  ) || rc=1

  # 2) --json mode suppresses stdout banner while still logging to LOG_FILE
  out="$(
    set -euo pipefail
    DATA_DIR="$tmpd"
    deploy_log_bootstrap_entrypoint normal "deploy-site.sh" list --json
    info "should not appear on stdout"
  )" || rc=1
  [[ -z "$out" ]] || { echo "FAIL: --json mode leaked banner/info to stdout: ${out}" >&2; rc=1; }

  # 3) Non-root webhook_serve disables file tee; webhook_handle initializes log
  if [[ "$(id -u)" -ne 0 ]]; then
    (
      set -euo pipefail
      DATA_DIR="$tmpd"
      deploy_log_bootstrap_entrypoint webhook_serve "deploy-site.sh" webhook serve
      [[ "$DEPLOY_LOG_TEE" = "0" && -z "$LOG_FILE" ]]
    ) || rc=1
    chmod 500 "${tmpd}/logs"
    (
      set -euo pipefail
      DATA_DIR="$tmpd"
      deploy_log_bootstrap_entrypoint webhook_handle "deploy-site.sh" webhook handle --github-token=ghp_tok123 >/dev/null
      [[ "$DEPLOY_LOG_TEE" = "1" && "$LOG_FILE" == "${tmpd}/webhook/logs/_global/"*.log ]]
      ! grep -q 'ghp_tok123' "$LOG_FILE"
    ) || rc=1
    chmod 700 "${tmpd}/logs"
  fi

  # 4) lib/load.sh _source_lib loads new doctor & ops modules cleanly
  mkdir -p "${tmpd}/checkout/lib/init" "${tmpd}/checkout/lib/deploy"
  printf 'INIT_DOCTOR_MOD_OK=1\n' > "${tmpd}/checkout/lib/init/doctor.sh"
  printf 'DEPLOY_DOCTOR_MOD_OK=1\n' > "${tmpd}/checkout/lib/deploy/cmd-doctor.sh"
  printf 'DEPLOY_OPS_MOD_OK=1\n' > "${tmpd}/checkout/lib/deploy/cmd-ops.sh"
  (
    set -euo pipefail
    SCRIPT_DIR="${tmpd}/checkout"
    # shellcheck disable=SC1091
    . "${ROOT}/lib/load.sh"
    _source_lib lib/init/doctor.sh
    _source_lib lib/deploy/cmd-doctor.sh
    _source_lib lib/deploy/cmd-ops.sh
    [[ "${INIT_DOCTOR_MOD_OK:-0}" -eq 1 && "${DEPLOY_DOCTOR_MOD_OK:-0}" -eq 1 && "${DEPLOY_OPS_MOD_OK:-0}" -eq 1 ]]
  ) || rc=1

  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "deploy_log_bootstrap_entrypoint modes/--json silence and _source_lib new modules" _test_entrypoint_logging_and_new_libs

# ─── _ensure_lnmp_docker_helper_root writes both lnmp-docker & lnmp-horizon ──
_test_helper_root_dual_sudoers() {
  local tmpd fakebin rc=0
  tmpd="$(mktemp -d)"
  fakebin="${tmpd}/bin"
  mkdir -p "${tmpd}/libexec" "${tmpd}/sudoers.d" "$fakebin"
  cat > "${fakebin}/visudo" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod +x "${fakebin}/visudo"
  (
    set -euo pipefail
    PATH="${fakebin}:${PATH}"
    SCRIPT_DIR="$ROOT"
    DEVOPS_USER="devops"
    LNMP_LIBEXEC_DIR="${tmpd}/libexec"
    LNMP_SUDOERS_DOCKER_FILE="${tmpd}/sudoers.d/lnmp-docker"
    LNMP_TEST_ALLOW_NONROOT_HELPER_INSTALL=1
    _ensure_lnmp_docker_helper_root
    [[ -x "${tmpd}/libexec/lnmp-docker" && -x "${tmpd}/libexec/lnmp-horizon" ]]
    grep -qxF 'devops ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *' "${tmpd}/sudoers.d/lnmp-docker"
    grep -qxF 'devops ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-horizon *' "${tmpd}/sudoers.d/lnmp-docker"
  ) || rc=1
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "_ensure_lnmp_docker_helper_root writes dual lnmp-docker and lnmp-horizon sudoers lines" _test_helper_root_dual_sudoers

# ─── _php_ext_loaded: PHP 8.5 Zend OPcache & installer slug aliases ──────────
_test_php_ext_loaded_aliases() {
  local tmpd calls_file rc=0
  tmpd="$(mktemp -d)"
  calls_file="${tmpd}/docker_calls.log"
  : > "$calls_file"

  (
    set -euo pipefail
    MOCK_OPCACHE_ENABLED=1

    docker() {
      [[ "${1:-}" = "exec" && "${2:-}" = "lnmp-php" && "${3:-}" = "php" && "${4:-}" = "-r" ]] || return 2
      printf '%s\n' "${6:-}" >> "$calls_file"
      local php_code="${5:-}" ext_arg="${6:-}"
      if command -v php >/dev/null 2>&1; then
        local zend_list='["ionCube Loader"]'
        local std_list='["Core", "date", "pdo_mysql", "redis", "sodium", "http", "ddtrace", "zend-test"]'
        if [[ "$MOCK_OPCACHE_ENABLED" -eq 1 ]]; then
          zend_list='["Zend OPcache", "ionCube Loader"]'
          std_list='["Core", "date", "Zend OPcache", "pdo_mysql", "redis", "sodium", "http", "ddtrace", "zend-test"]'
        fi
        php -n -r "namespace LnmpPhp85Mock;
function get_loaded_extensions(\$z = false) {
  return \$z ? ${zend_list} : ${std_list};
}
function extension_loaded(\$n) {
  return in_array(strtolower(\$n), array_map('strtolower', get_loaded_extensions(false)), true);
}
${php_code}" -- "$ext_arg"
        return $?
      fi
      # Fallback if host has no php binary: validate code structure and evaluate with python3
      [[ "$php_code" == *"get_loaded_extensions(true)"* ]] || return 3
      python3 - "$MOCK_OPCACHE_ENABLED" "$ext_arg" <<'PY'
import sys
op_on = sys.argv[1] == "1"
e = sys.argv[2].lower()
loaded = {"core", "date", "pdo_mysql", "redis", "sodium", "http", "ddtrace", "zend-test", "ioncube loader"}
if op_on:
    loaded.add("zend opcache")
aliases = {
    "opcache": ["opcache", "zend opcache"],
    "ioncube": ["ioncube", "ioncube_loader", "ioncube loader"],
    "ioncube_loader": ["ioncube", "ioncube_loader", "ioncube loader"],
    "libsodium": ["sodium", "libsodium"],
    "sodium": ["sodium", "libsodium"],
    "pecl_http": ["http", "pecl_http"],
    "http": ["http", "pecl_http"],
    "datadog_trace": ["ddtrace", "datadog_trace"],
    "ddtrace": ["ddtrace", "datadog_trace"],
    "zend_test": ["zend-test", "zend_test"],
    "zend-test": ["zend-test", "zend_test"],
}
sys.exit(0 if any(c in loaded for c in aliases.get(e, [e])) else 1)
PY
    }

    # Invalid extension identifiers rejected before invoking docker exec
    ! _php_ext_loaded "lnmp-php" ""
    ! _php_ext_loaded "lnmp-php" "-evil"
    ! _php_ext_loaded "lnmp-php" "redis;id"
    ! _php_ext_loaded "lnmp-php" "../opcache"
    [[ ! -s "$calls_file" ]]

    # PHP 8.5 built-in Zend OPcache (get_loaded_extensions has "Zend OPcache", NOT "opcache")
    _php_ext_loaded "lnmp-php" "opcache"
    [[ "$(wc -l < "$calls_file" | tr -d '[:space:]')" -eq 1 ]]
    _php_ext_loaded "lnmp-php" "OPcache"

    # All installer slug <-> runtime module name aliases
    _php_ext_loaded "lnmp-php" "ioncube"
    _php_ext_loaded "lnmp-php" "ioncube_loader"
    _php_ext_loaded "lnmp-php" "libsodium"
    _php_ext_loaded "lnmp-php" "sodium"
    _php_ext_loaded "lnmp-php" "pecl_http"
    _php_ext_loaded "lnmp-php" "http"
    _php_ext_loaded "lnmp-php" "datadog_trace"
    _php_ext_loaded "lnmp-php" "ddtrace"
    _php_ext_loaded "lnmp-php" "zend_test"
    _php_ext_loaded "lnmp-php" "zend-test"
    _php_ext_loaded "lnmp-php" "pdo_mysql"
    _php_ext_loaded "lnmp-php" "redis"

    # Unloaded extensions must still return 1
    ! _php_ext_loaded "lnmp-php" "apcu"
    ! _php_ext_loaded "lnmp-php" "xdebug"

    # When Zend OPcache is absent from both module lists, opcache must return 1
    MOCK_OPCACHE_ENABLED=0
    ! _php_ext_loaded "lnmp-php" "opcache"
  ) || rc=1

  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "_php_ext_loaded recognizes PHP 8.5 Zend OPcache and all installer module aliases" _test_php_ext_loaded_aliases

# ─── Repo-wide ban on dead 404 Composer signature URL ─────────────────────────
_test_no_dead_composer_sig_url() {
  local dead_url="getcomposer.org""/installer.sig"
  local hits=""
  hits="$(
    find "$ROOT" \
      \( -path "${ROOT}/.git" -o -path "${ROOT}/.claude" -o -path "${ROOT}/node_modules" -o -path "${ROOT}/.pnpm-store" \) -prune -o \
      -type f -exec grep -nFH "$dead_url" {} + 2>/dev/null || true
  )"
  if [[ -n "$hits" ]]; then
    printf 'Found dead Composer signature URL (%s):\n%s\n' "$dead_url" "$hits" >&2
    return 1
  fi
  return 0
}
assert_ok "no file in repository references dead 404 Composer installer.sig URL" _test_no_dead_composer_sig_url

# ─── _install_composer_in_php_container: multi-tier SHA-256 / SHA-384 / @composer / Aliyun Phar fallback ──
_test_install_composer_in_php_container() {
  local tmpd rc=0
  tmpd="$(mktemp -d)"

  (
    set -euo pipefail
    local croot="${tmpd}/croot"
    local fakebin="${tmpd}/fakebin"
    local fixtures="${tmpd}/fixtures"
    local req_log="${tmpd}/requests.log"
    mkdir -p "${croot}/tmp" "${croot}/usr/local/bin" "$fakebin" "$fixtures"
    : > "$req_log"

    # Build deterministic mock fixtures (plus real PHP Phar when host php is available)
    python3 - "$fixtures" <<'PY'
import hashlib, json, os, sys

d = sys.argv[1]

def make_fake_phar(ver: str, valid_sig: bool = True) -> bytes:
    payload = f"COMPOSER_FAKE_PHAR_PAYLOAD:{ver}\n".encode("utf-8")
    digest = hashlib.sha256(payload).hexdigest() if valid_sig else ("0" * 64)
    meta = json.dumps({"magic": "LNMP_TEST_PHAR_V1", "version": ver, "sha256": digest}).encode("utf-8")
    return b"#!/usr/bin/env php\n#LNMP_PHAR:" + meta + b"\n" + payload

p2 = make_fake_phar("2.8.4", True)
with open(os.path.join(d, "c1_v2.phar"), "wb") as f:
    f.write(p2)
with open(os.path.join(d, "c1_v2.sha256"), "w", encoding="utf-8") as f:
    f.write(hashlib.sha256(p2).hexdigest() + "  composer.phar\n")

p1 = make_fake_phar("1.10.27", True)
with open(os.path.join(d, "c1_v1.phar"), "wb") as f:
    f.write(p1)
with open(os.path.join(d, "c1_v1.sha256"), "w", encoding="utf-8") as f:
    f.write(hashlib.sha256(p1).hexdigest().upper() + "  composer.phar\n")

with open(os.path.join(d, "c1_bad.sha256"), "w", encoding="utf-8") as f:
    f.write(("f" * 64) + "  composer.phar\n")

inst = b"<?php /* mock composer installer */ ?>\n"
with open(os.path.join(d, "installer.php"), "wb") as f:
    f.write(inst)
with open(os.path.join(d, "installer.sig"), "w", encoding="utf-8") as f:
    f.write(hashlib.sha384(inst).hexdigest() + "\n")
with open(os.path.join(d, "installer_bad.sig"), "w", encoding="utf-8") as f:
    f.write(("a" * 96) + "\n")

ali_ok = make_fake_phar("2.8.4", True)
with open(os.path.join(d, "aliyun_ok.phar"), "wb") as f:
    f.write(ali_ok)

ali_tampered = make_fake_phar("2.8.4", False)
with open(os.path.join(d, "aliyun_tampered.phar"), "wb") as f:
    f.write(ali_tampered)

with open(os.path.join(d, "aliyun_html.phar"), "wb") as f:
    f.write(b"<html><body>502 Bad Gateway</body></html>\n")
PY

    # Portable mock php inside fakebin (works identically on macOS and ubuntu-latest without php-cli)
    cat > "${fakebin}/php" <<'EOF'
#!/usr/bin/env python3
import hashlib, json, os, stat, sys

args = sys.argv[1:]
if args and args[0] == "-r":
    code = args[1]
    rest = args[2:]
    if rest and rest[0] == "--":
        rest = rest[1:]
    target = rest[0] if rest else ""
    if 'hash_file("sha256"' in code:
        with open(target, "rb") as f:
            sys.stdout.write(hashlib.sha256(f.read()).hexdigest())
        sys.exit(0)
    if 'hash_file("sha384"' in code:
        with open(target, "rb") as f:
            sys.stdout.write(hashlib.sha384(f.read()).hexdigest())
        sys.exit(0)
    if "new Phar(" in code:
        if not target.endswith(".phar") or not os.path.isfile(target):
            sys.exit(1)
        raw = open(target, "rb").read()
        lines = raw.splitlines(keepends=True)
        if len(lines) < 3 or not lines[1].startswith(b"#LNMP_PHAR:"):
            sys.exit(1)
        try:
            meta = json.loads(lines[1][len(b"#LNMP_PHAR:"):].decode("utf-8"))
        except Exception:
            sys.exit(1)
        payload = b"".join(lines[2:])
        if meta.get("magic") != "LNMP_TEST_PHAR_V1":
            sys.exit(1)
        if hashlib.sha256(payload).hexdigest() != meta.get("sha256"):
            sys.exit(1)
        sys.exit(0)
    sys.exit(2)

if not args:
    sys.exit(1)

script_path = args[0]
rest = args[1:]

if "--version" in rest:
    raw = open(script_path, "rb").read()
    lines = raw.splitlines()
    if len(lines) >= 2 and lines[1].startswith(b"#LNMP_PHAR:"):
        meta = json.loads(lines[1][len(b"#LNMP_PHAR:"):].decode("utf-8"))
        print(f"Composer version {meta['version']} 2025-01-01 00:00:00")
        sys.exit(0)
    sys.exit(1)

# Simulate composer-setup.php installer: --install-dir=... --filename=... --1|--2
inst_dir = "/tmp"
fname = "composer.phar"
major = "2"
for a in rest:
    if a.startswith("--install-dir="):
        inst_dir = a.split("=", 1)[1]
    elif a.startswith("--filename="):
        fname = a.split("=", 1)[1]
    elif a == "--1":
        major = "1"
    elif a == "--2":
        major = "2"

ver = "1.10.27" if major == "1" else "2.8.4"
payload = f"COMPOSER_FAKE_PHAR_PAYLOAD:{ver}\n".encode("utf-8")
meta = json.dumps({"magic": "LNMP_TEST_PHAR_V1", "version": ver, "sha256": hashlib.sha256(payload).hexdigest()}).encode("utf-8")
out_path = os.path.join(inst_dir, fname)
with open(out_path, "wb") as f:
    f.write(b"#!/usr/bin/env php\n#LNMP_PHAR:" + meta + b"\n" + payload)
os.chmod(out_path, 0o755)
sys.exit(0)
EOF
    chmod 0755 "${fakebin}/php"

    cat > "${fakebin}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --connect-timeout|--max-time) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
printf '%s\n' "$url" >> "${MOCK_REQ_LOG}"
mode="${MOCK_NET_MODE:-ch1_ok}"
fx="${MOCK_FIXTURES}"

serve() {
  local src="$1"
  if [[ -n "$out" ]]; then
    cp "$src" "$out"
  else
    cat "$src"
  fi
}

case "$mode" in
  ch1_ok)
    case "$url" in
      "https://getcomposer.org/download/latest-2.x/composer.phar.sha256sum") serve "${fx}/c1_v2.sha256"; exit 0 ;;
      "https://getcomposer.org/download/latest-2.x/composer.phar") serve "${fx}/c1_v2.phar"; exit 0 ;;
      "https://getcomposer.org/download/latest-1.x/composer.phar.sha256sum") serve "${fx}/c1_v1.sha256"; exit 0 ;;
      "https://getcomposer.org/download/latest-1.x/composer.phar") serve "${fx}/c1_v1.phar"; exit 0 ;;
    esac
    ;;
  ch1_tampered_fallback_ch2_ghproxy)
    case "$url" in
      "https://getcomposer.org/download/latest-2.x/composer.phar.sha256sum") serve "${fx}/c1_bad.sha256"; exit 0 ;;
      "https://getcomposer.org/download/latest-2.x/composer.phar") serve "${fx}/c1_v2.phar"; exit 0 ;;
      "https://getcomposer.org/installer") serve "${fx}/installer.php"; exit 0 ;;
      "https://composer.github.io/installer.sig") exit 22 ;;
      "https://ghfast.top/https://composer.github.io/installer.sig") serve "${fx}/installer.sig"; exit 0 ;;
    esac
    ;;
  ch1_tampered_all_fail)
    case "$url" in
      "https://getcomposer.org/download/latest-2.x/composer.phar.sha256sum") serve "${fx}/c1_bad.sha256"; exit 0 ;;
      "https://getcomposer.org/download/latest-2.x/composer.phar") serve "${fx}/c1_v2.phar"; exit 0 ;;
      "https://getcomposer.org/installer") serve "${fx}/installer.php"; exit 0 ;;
      "https://composer.github.io/installer.sig") serve "${fx}/installer_bad.sig"; exit 0 ;;
      "https://mirrors.aliyun.com/composer/composer.phar") serve "${fx}/aliyun_tampered.phar"; exit 0 ;;
    esac
    ;;
  getcomposer_down_ipe_ok)
    exit 28
    ;;
  getcomposer_down_aliyun_bad_html)
    case "$url" in
      "https://mirrors.aliyun.com/composer/composer.phar") serve "${fx}/aliyun_html.phar"; exit 0 ;;
    esac
    exit 28
    ;;
  getcomposer_down_aliyun_ok)
    case "$url" in
      "https://mirrors.aliyun.com/composer/composer.phar") serve "${fx}/aliyun_ok.phar"; exit 0 ;;
    esac
    exit 28
    ;;
esac
exit 22
EOF
    chmod 0755 "${fakebin}/curl"

    cat > "${fakebin}/install-php-extensions" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'ipe:%s\n' "${1:-}" >> "${MOCK_REQ_LOG}"
if [[ "${MOCK_IPE_MODE:-fail}" = "ok" && "${1:-}" = "@composer" ]]; then
  cp "${MOCK_FIXTURES}/c1_v2.phar" "${_LNMP_COMPOSER_BIN_DIR}/composer"
  chmod 0755 "${_LNMP_COMPOSER_BIN_DIR}/composer"
  exit 0
fi
exit 1
EOF
    chmod 0755 "${fakebin}/install-php-extensions"

    MOCK_NET_MODE="ch1_ok"
    MOCK_IPE_MODE="fail"

    docker() {
      [[ "${1:-}" = "exec" ]] || return 1
      shift
      if [[ "${1:-}" = "-u" && "${2:-}" = "root" ]]; then
        shift 2
      fi
      local ctr="${1:-}"; shift
      [[ "$ctr" = "lnmp-php" ]] || return 1
      if [[ "${1:-}" = "composer" && "${2:-}" = "--version" ]]; then
        [[ -x "${croot}/usr/local/bin/composer" ]] || return 1
        "${fakebin}/php" "${croot}/usr/local/bin/composer" --version
        return $?
      fi
      if [[ "${1:-}" = "sh" && "${2:-}" = "-c" ]]; then
        local sc="$3"; shift 3
        PATH="${fakebin}:/usr/bin:/bin" \
          MOCK_REQ_LOG="$req_log" \
          MOCK_FIXTURES="$fixtures" \
          MOCK_NET_MODE="$MOCK_NET_MODE" \
          MOCK_IPE_MODE="$MOCK_IPE_MODE" \
          _LNMP_COMPOSER_TMP_DIR="${croot}/tmp" \
          _LNMP_COMPOSER_BIN_DIR="${croot}/usr/local/bin" \
          sh -c "$sc" "$@"
        return $?
      fi
      return 1
    }

    # 1) Channel 1 SHA-256 passes -> installs Composer 2.x directly without hitting Channel 2/3, cleans up /tmp
    : > "$req_log"
    rm -f "${croot}/usr/local/bin/composer"
    MOCK_NET_MODE="ch1_ok"
    _install_composer_in_php_container "lnmp-php" 2 ""
    [[ -x "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]
    ! grep -q "installer" "$req_log"
    ! grep -q "mirrors.aliyun.com" "$req_log"
    [[ "$("${fakebin}/php" "${croot}/usr/local/bin/composer" --version)" == *"Composer version 2.8.4"* ]]

    # Also verify want_major=1 downloads latest-1.x/composer.phar
    : > "$req_log"
    rm -f "${croot}/usr/local/bin/composer"
    _install_composer_in_php_container "lnmp-php" 1 ""
    [[ -x "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]
    [[ "$("${fakebin}/php" "${croot}/usr/local/bin/composer" --version)" == *"Composer version 1.10.27"* ]]

    # 2) Channel 1 SHA-256 mismatch -> rejects tampered phar, falls back to Channel 2 via GH_PROXY when composer.github.io fails
    : > "$req_log"
    rm -f "${croot}/usr/local/bin/composer"
    MOCK_NET_MODE="ch1_tampered_fallback_ch2_ghproxy"
    _install_composer_in_php_container "lnmp-php" 2 "https://ghfast.top/" 2>/dev/null
    [[ -x "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]
    grep -qxF "https://composer.github.io/installer.sig" "$req_log"
    grep -qxF "https://ghfast.top/https://composer.github.io/installer.sig" "$req_log"
    [[ "$("${fakebin}/php" "${croot}/usr/local/bin/composer" --version)" == *"Composer version 2.8.4"* ]]

    # 3) All checksums/Phar checks fail -> MUST NOT overwrite pre-existing /usr/local/bin/composer and MUST clean up /tmp
    printf 'KEEP_EXISTING_COMPOSER\n' > "${croot}/usr/local/bin/composer"
    chmod 0755 "${croot}/usr/local/bin/composer"
    : > "$req_log"
    MOCK_NET_MODE="ch1_tampered_all_fail"
    MOCK_IPE_MODE="fail"
    ! _install_composer_in_php_container "lnmp-php" 2 "" 2>/dev/null
    [[ "$(cat "${croot}/usr/local/bin/composer")" = "KEEP_EXISTING_COMPOSER" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]

    # 4) getcomposer.org unreachable -> falls back to FrankenPHP install-php-extensions @composer (Channel 3a)
    rm -f "${croot}/usr/local/bin/composer"
    : > "$req_log"
    MOCK_NET_MODE="getcomposer_down_ipe_ok"
    MOCK_IPE_MODE="ok"
    _install_composer_in_php_container "lnmp-php" 2 "" 2>/dev/null
    [[ -x "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]
    grep -qxF "ipe:@composer" "$req_log"
    ! grep -q "mirrors.aliyun.com" "$req_log"

    # 5) getcomposer.org unreachable & install-php-extensions fails -> Aliyun mirror HTML garbage rejected, then valid Phar succeeds
    rm -f "${croot}/usr/local/bin/composer"
    : > "$req_log"
    MOCK_IPE_MODE="fail"
    MOCK_NET_MODE="getcomposer_down_aliyun_bad_html"
    ! _install_composer_in_php_container "lnmp-php" 2 "" 2>/dev/null
    [[ ! -e "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]

    : > "$req_log"
    MOCK_NET_MODE="getcomposer_down_aliyun_ok"
    _install_composer_in_php_container "lnmp-php" 2 "" 2>/dev/null
    [[ -x "${croot}/usr/local/bin/composer" ]]
    [[ -z "$(ls -A "${croot}/tmp")" ]]
    grep -qxF "https://mirrors.aliyun.com/composer/composer.phar" "$req_log"
    [[ "$("${fakebin}/php" "${croot}/usr/local/bin/composer" --version)" == *"Composer version 2.8.4"* ]]

    # 6) If real host php is available, also verify genuine PHP Phar signature validation via real php -d phar.readonly=0
    if command -v php >/dev/null 2>&1 && php -d phar.readonly=0 -r 'exit(class_exists("Phar") ? 0 : 1);' 2>/dev/null; then
      local real_fx="${tmpd}/real_fx"
      mkdir -p "$real_fx"
      php -d phar.readonly=0 -r '
        $f = $argv[1] . "/real_aliyun.phar";
        $p = new Phar($f);
        $p["index.php"] = "<?php echo \"Composer version 2.8.6 2025-02-01\\n\";";
        $p->setStub("#!/usr/bin/env php\n<?php Phar::mapPhar(); include \"phar://\" . __FILE__ . \"/index.php\"; __HALT_COMPILER();");
      ' -- "$real_fx"
      cp "$(command -v php)" "${fakebin}/php_real" 2>/dev/null || ln -sf "$(command -v php)" "${fakebin}/php_real"
      ln -sf "$(command -v php)" "${fakebin}/php"
      cp "${real_fx}/real_aliyun.phar" "${fixtures}/aliyun_ok.phar"
      rm -f "${croot}/usr/local/bin/composer"
      MOCK_NET_MODE="getcomposer_down_aliyun_ok"
      MOCK_IPE_MODE="fail"
      _install_composer_in_php_container "lnmp-php" 2 "" 2>/dev/null
      [[ -x "${croot}/usr/local/bin/composer" ]]
      [[ -z "$(ls -A "${croot}/tmp")" ]]
      [[ "$(php "${croot}/usr/local/bin/composer" --version)" == *"Composer version 2.8.6"* ]]
    fi
  ) || rc=1

  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "_install_composer_in_php_container verifies SHA-256/SHA-384/Phar, falls back cleanly, and cleans temp files" \
  _test_install_composer_in_php_container

_test_perm_audit_common_and_bootstrap() {
  local tmpd rc=0
  tmpd="$(mktemp -d)"
  (
    set -euo pipefail
    . "${ROOT}/lib/common.sh"

    # P2-13: _php_ext_clear_restart_needed / _php_ext_restart_satisfied tolerate non-writable DATA_DIR/php
    DATA_DIR="${tmpd}/ro_data"
    mkdir -p "${DATA_DIR}/php"
    : > "${DATA_DIR}/php/.ext-restart-pending"
    chmod 0555 "${DATA_DIR}/php"
    _php_ext_clear_restart_needed "lnmp-php"
    docker() {
      if [[ "${1:-}" = "inspect" ]]; then
        printf '2099-01-01T00:00:00Z\n'
        return 0
      fi
      return 1
    }
    _php_ext_restart_satisfied "lnmp-php"
    chmod 0755 "${DATA_DIR}/php"

    # P2-16: non-root deploy_log_init under umask 022 explicitly tightens newly created sub_dir to 0770/2770
    DATA_DIR="${tmpd}/log_data"
    mkdir -p "${DATA_DIR}/logs"
    chmod 2770 "${DATA_DIR}/logs" 2>/dev/null || chmod 0770 "${DATA_DIR}/logs"
    (
      umask 022
      deploy_log_init "app.example.com"
    )
    local lmode
    lmode="$(stat -c '%a' "${DATA_DIR}/logs/app.example.com" 2>/dev/null || stat -f '%Lp' "${DATA_DIR}/logs/app.example.com")"
    [[ "$lmode" = "2770" || "$lmode" = "770" ]] || { echo "bad log subdir mode: ${lmode}" >&2; exit 11; }

    # P2-18: _ensure_lnmp_docker_helper_root uses destination dir mktemp (not /tmp) and calls restorecon -F
    local libexec_d="${tmpd}/libexec" sudo_d="${tmpd}/sudoers.d" rcon_log="${tmpd}/restorecon.log"
    mkdir -p "$sudo_d"
    visudo() {
      local f="${2:-}"
      # Must reside inside sudo_d, never /tmp
      [[ "$f" == "${sudo_d}/."* ]] || { echo "sudo_tmp not in dest dir: $f" >&2; return 1; }
      return 0
    }
    restorecon() { printf '%s\n' "$*" >> "$rcon_log"; return 0; }
    SCRIPT_DIR="$ROOT" DEVOPS_USER="deploy_u" LNMP_TEST_ALLOW_NONROOT_HELPER_INSTALL=1 \
      LNMP_LIBEXEC_DIR="$libexec_d" LNMP_SUDOERS_DOCKER_FILE="${sudo_d}/lnmp-docker" \
      _ensure_lnmp_docker_helper_root
    [[ -x "${libexec_d}/lnmp-docker" && -x "${libexec_d}/lnmp-horizon" ]] || exit 12
    grep -q "^deploy_u ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker" "${sudo_d}/lnmp-docker" || exit 13
    grep -q -- "-F ${sudo_d}/lnmp-docker" "$rcon_log" || exit 14

    # P2-22: _lnmp_repo_ensure_readable / _boot_repo_readable open 0700 repo + ancestor traverse under umask 077
    local anc="${tmpd}/hardened_opt" repo="${tmpd}/hardened_opt/repo"
    (
      umask 077
      mkdir -p "${repo}/lib/init" "${repo}/scripts"
      printf '#!/usr/bin/env bash\n' > "${repo}/init.sh"
      printf '#!/usr/bin/env bash\n' > "${repo}/deploy-site.sh"
      printf '# lib\n' > "${repo}/lib/common.sh"
      printf '# init\n' > "${repo}/lib/init/lnmp.sh"
      printf '#!/usr/bin/env bash\n' > "${repo}/scripts/lnmp-docker"
    )
    chmod 0700 "$anc" "$repo" "${repo}/lib" "${repo}/scripts"
    chmod 0600 "${repo}/lib/common.sh" "${repo}/deploy-site.sh"
    LNMP_TEST_ALLOW_NONROOT_REPO_PERMS=1 LNMP_TRAVERSE_OWNER_UID="$(id -u)" \
      _lnmp_repo_ensure_readable "$repo"
    local amode rmode cmode
    amode="$(stat -c '%a' "$anc" 2>/dev/null || stat -f '%Lp' "$anc")"
    rmode="$(stat -c '%a' "$repo" 2>/dev/null || stat -f '%Lp' "$repo")"
    cmode="$(stat -c '%a' "${repo}/lib/common.sh" 2>/dev/null || stat -f '%Lp' "${repo}/lib/common.sh")"
    (( (8#$amode & 8#0001) != 0 )) || { echo "ancestor missing o+x: $amode" >&2; exit 15; }
    (( (8#$rmode & 8#0005) == 8#0005 )) || { echo "repo not a+rX: $rmode" >&2; exit 16; }
    (( (8#$cmode & 8#0004) != 0 )) || { echo "common.sh not a+r: $cmode" >&2; exit 17; }

    chmod 0700 "$anc" "$repo"
    chmod 0600 "${repo}/lib/common.sh"
    _BOOTSTRAP_SOURCE_ONLY=1 . "${ROOT}/bootstrap.sh"
    BOOTSTRAP_TEST_REPO_PERMS=1 BOOTSTRAP_TRAVERSE_OWNER_UID="$(id -u)" _boot_repo_readable "$repo"
    amode="$(stat -c '%a' "$anc" 2>/dev/null || stat -f '%Lp' "$anc")"
    cmode="$(stat -c '%a' "${repo}/lib/common.sh" 2>/dev/null || stat -f '%Lp' "${repo}/lib/common.sh")"
    (( (8#$amode & 8#0001) != 0 && (8#$cmode & 8#0004) != 0 )) || exit 18
  ) || rc=1
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "P2-13/16/18/22 common.sh & bootstrap.sh permission hardening regressions" \
  _test_perm_audit_common_and_bootstrap

# ─── ops_notify_success ──────────────────────────────────────────────────────
_test_ops_notify_success() {
  local tmpd fake_bin capture payload
  tmpd="$(mktemp -d)"
  fake_bin="${tmpd}/bin"
  capture="${tmpd}/payload.json"
  mkdir -p "$fake_bin"
  cat > "${fake_bin}/curl" <<'EOF'
#!/usr/bin/env bash
payload=""
while [[ $# -gt 0 ]]; do
  if [[ "$1" = "-d" ]]; then
    payload="$2"
    shift 2
    continue
  fi
  shift
done
printf '%s' "$payload" > "${NOTIFY_CAPTURE}"
EOF
  chmod +x "${fake_bin}/curl"

  (
    export PATH="${fake_bin}:${PATH}"
    export DATA_DIR="$tmpd"
    export CONF_FILE="${tmpd}/no-such.conf"
    export WWW_ROOT="${tmpd}/www"
    export NGINX_CONF="${tmpd}/nginx/conf.d"
    export NOTIFY_CAPTURE="$capture"
    export DOMAIN="notify.example.com"
    mkdir -p "$WWW_ROOT" "$NGINX_CONF"
    unset WEBHOOK_NOTIFY_URL || true
    rm -f "$capture"
    ops_notify_bind site="notify.example.com" repo="github:acme/notify-app" branch="main" tag="v1.2.3"
    ops_notify_success "webhook 更新成功" "站点 notify.example.com 已更新到 tag v1.2.3" "v1.2.3"
    [[ ! -f "$capture" ]] || exit 21

    local expected_host
    expected_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
    export WEBHOOK_NOTIFY_URL="https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=test"
    ops_notify_success "webhook 更新成功" "站点 notify.example.com 已更新到 tag v1.2.3" "v1.2.3"
    [[ -f "$capture" ]] || exit 22
    payload="$(cat "$capture")"
    [[ "$payload" == *'"msgtype": "markdown"'* ]] || exit 23
    [[ "$payload" == *'webhook 更新成功'* ]] || exit 24
    [[ "$payload" == *'notify.example.com'* ]] || exit 25
    [[ "$payload" == *'github:acme/notify-app'* ]] || exit 26
    [[ "$payload" == *'分支'* ]] || exit 27
    [[ "$payload" == *'main'* ]] || exit 28
    [[ "$payload" == *'v1.2.3'* ]] || exit 29
    [[ "$payload" == *'color=\"info\"'* ]] || exit 30
    [[ "$payload" == *'✅ 【正常】'* ]] || exit 50
    [[ "$payload" == *'级别: **正常 (INFO)**'* ]] || exit 54
    [[ "$payload" == *"- 主机: \`${expected_host}\`"* ]] || exit 51

    rm -f "$capture"
    export WEBHOOK_NOTIFY_URL="https://oapi.dingtalk.com/robot/send?access_token=test"
    ops_notify_success "webhook 更新成功" "站点 notify.example.com 已更新到 release v9" "v9"
    [[ -f "$capture" ]] || exit 31
    payload="$(cat "$capture")"
    [[ "$payload" == *"\"title\": \"✅ 【正常】 webhook 更新成功 · notify.example.com · ${expected_host}\""* ]] || exit 32
    [[ "$payload" == *'已更新到 release v9'* ]] || exit 33
    [[ "$payload" == *'github:acme/notify-app'* ]] || exit 34
    [[ "$payload" != *'<font'* ]] || exit 35
    [[ "$payload" == *"- 主机: \`${expected_host}\`"* ]] || exit 52

    rm -f "$capture"
    export WEBHOOK_NOTIFY_URL="https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=test"
    ops_notify_exception "webhook 处理失败" "payload 处理失败"
    [[ -f "$capture" ]] || exit 36
    payload="$(cat "$capture")"
    [[ "$payload" == *'❌ 【严重】 webhook 处理失败'* ]] || exit 37
    [[ "$payload" == *'### <font color=\"warning\">'* ]] || exit 55
    [[ "$payload" == *'级别: **严重 (P1)**'* ]] || exit 56
    [[ "$payload" == *'notify.example.com'* ]] || exit 38
    [[ "$payload" == *'github:acme/notify-app'* ]] || exit 39
    [[ "$payload" == *'main'* ]] || exit 40
    [[ "$payload" == *'v9'* ]] || exit 41
    [[ "$payload" == *'color=\"warning\"'* ]] || exit 42
    [[ "$payload" == *"- 主机: \`${expected_host}\`"* ]] || exit 53

    # Critical alert highlights prominently & honors WEBHOOK_NOTIFY_AT_ALL_CRITICAL=1 on DingTalk
    rm -f "$capture"
    export WEBHOOK_NOTIFY_URL="https://oapi.dingtalk.com/robot/send?access_token=test"
    WEBHOOK_NOTIFY_AT_ALL_CRITICAL=1 ops_notify_alert "critical" "核心容器崩溃" "lnmp-php exited"
    [[ -f "$capture" ]] || exit 57
    payload="$(cat "$capture")"
    [[ "$payload" == *"\"title\": \"🚨 【紧急】 核心容器崩溃 · notify.example.com · ${expected_host}\""* ]] || exit 58
    [[ "$payload" == *'级别: **紧急 (P0)**'* ]] || exit 59
    [[ "$payload" == *'"isAtAll": true'* ]] || exit 60

    # Direct ops_notify call without "- 主机:" must automatically append host
    rm -f "$capture"
    export WEBHOOK_NOTIFY_URL="https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=test"
    ops_notify "**直接通知**\n> raw message"
    [[ -f "$capture" ]] || exit 43
    payload="$(cat "$capture")"
    [[ "$payload" == *"- 主机: \`${expected_host}\`"* ]] || exit 44
    rm -f "$(_ops_notify_ctx_path)"
  )
  local rc=$?
  rm -rf "$tmpd"
  return "$rc"
}
assert_ok "ops_notify_success posts markdown only when notify URL is set" \
  _test_ops_notify_success

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "helpers ok"
