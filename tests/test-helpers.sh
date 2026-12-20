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

assert_ok "plain domain" _validate_domain "example.com"
assert_ok "wildcard domain" _validate_domain "*.example.com"
assert_fail "path domain" _validate_domain "../etc/passwd"
assert_fail "slash domain" _validate_domain "example.com/evil"
assert_fail "empty domain" _validate_domain ""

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

redacted="$(_redact_cli_args "--mysql-pwd=secret --domain=example.com --redis-pwd hunter2 --env=DB_PASSWORD=s3cret")"
[[ "$redacted" == *secret* ]] && { echo "FAIL: mysql password leaked in redact" >&2; fail=1; }
[[ "$redacted" == *hunter2* ]] && { echo "FAIL: redis password leaked in redact" >&2; fail=1; }
[[ "$redacted" == *s3cret* ]] && { echo "FAIL: --env secret leaked in redact" >&2; fail=1; }
[[ "$redacted" == *example.com* ]] || { echo "FAIL: domain missing after redact" >&2; fail=1; }
redacted="$(_redact_cli_argv --mysql-pwd "secret with space" --domain=example.com --env "DB_PASSWORD=s3cret value")"
[[ "$redacted" == *secret* ]] && { echo "FAIL: spaced mysql password leaked in argv redact" >&2; fail=1; }
[[ "$redacted" == *s3cret* ]] && { echo "FAIL: spaced --env secret leaked in argv redact" >&2; fail=1; }
[[ "$redacted" == *example.com* ]] || { echo "FAIL: domain missing after argv redact" >&2; fail=1; }

_cron_sample=$'* * * * * echo example # lnmp-site:example.com\n* * * * * echo cdn # lnmp-site:example.com.cdn.example.net\n* * * * * echo other # lnmp-site:myexample.com'
assert_ok "cron marker exact" _cron_text_has_site "$_cron_sample" "example.com"
assert_fail "cron marker does not prefix-match longer domain" _cron_line_matches_site "* * * * * echo cdn # lnmp-site:example.com.cdn.example.net" "example.com"
_cron_kept="$(_cron_text_without_site "$_cron_sample" "example.com")"
[[ "$_cron_kept" == *"example.com.cdn.example.net"* ]] || { echo "FAIL: longer domain cron line was removed" >&2; fail=1; }
[[ "$_cron_kept" == *"myexample.com"* ]] || { echo "FAIL: sibling domain cron line was removed" >&2; fail=1; }
if printf '%s\n' "$_cron_kept" | grep -qxF '* * * * * echo example # lnmp-site:example.com'; then
  echo "FAIL: exact domain cron line remained" >&2
  fail=1
fi

assert_ok "docker helper accepts artisan exec" \
  bash "${ROOT}/scripts/lnmp-docker" --check exec -u 33:33 -w /tmp lnmp-php php artisan --version
assert_ok "docker helper accepts composer exec" \
  bash "${ROOT}/scripts/lnmp-docker" --check exec -u 33:33 -e COMPOSER_CACHE_DIR=/tmp/composer-cache lnmp-php composer install
assert_ok "docker helper accepts rm -f" \
  bash "${ROOT}/scripts/lnmp-docker" --check rm -f lnmp-spring-api_dot_example_dot_com
assert_ok "docker helper accepts inspect -f" \
  bash "${ROOT}/scripts/lnmp-docker" --check inspect -f '{{.State.Status}}' lnmp-php
assert_ok "docker helper ignores psql -v after container" \
  bash "${ROOT}/scripts/lnmp-docker" --check exec -e PGPASSWORD=x lnmp-postgres psql -U postgres -v ON_ERROR_STOP=1 -c 'SELECT 1'
assert_fail "docker helper rejects host net alias" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --net=host eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects clustered host mount" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x -itv/:/host eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects cap-add" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --cap-add=SYS_ADMIN eclipse-temurin:21.0.6_7-jre
assert_ok "docker helper accepts space-separated network" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --network docker-lnmp_lnmp-net eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects privileged=true" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --privileged=true eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects volumes-from" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --volumes-from=lnmp-mysql eclipse-temurin:21.0.6_7-jre
assert_fail "docker helper rejects api socket" \
  bash "${ROOT}/scripts/lnmp-docker" --check run --name lnmp-spring-x --use-api-socket eclipse-temurin:21.0.6_7-jre

# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-add.sh"
assert_fail "equals form already has a value" _parse_flag_needs_value "--webhook-public-mode=nginx"
assert_fail "equals form domain already has a value" _parse_flag_needs_value "--domain=example.com"
assert_fail "equals form proxy domain already has a value" _parse_flag_needs_value "--webhook-proxy-domain=hook.example.com"
assert_ok "space form still needs a value" _parse_flag_needs_value "--webhook-public-mode"
assert_ok "space form domain still needs a value" _parse_flag_needs_value "--domain"
assert_fail "boolean flag needs no value" _parse_flag_needs_value "--yes"

# webhook serve 以 devops 启动时，root 仓库会触发 git dubious ownership。
# 旧实现最后一行 `[[ -n "$_lib_branch" ]] && ...` 在 set -e 下让函数返回 1，进程无日志退出。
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
  ' bash "${ROOT}/lib/load.sh" || rc=$?
  rm -rf "$fakebin" "$checkout"
  return "$rc"
}
assert_ok "git failure does not abort lib raw base probe" _lib_checkout_probe

assert_ok "secret eq same" _secret_eq "abc" "abc"
assert_fail "secret eq diff" _secret_eq "abc" "abd"
assert_fail "secret eq length" _secret_eq "abc" "ab"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "helpers ok"
