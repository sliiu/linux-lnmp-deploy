#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASE="${TMPDIR:-/tmp}/lnmp-deploy-regressions-$$"
rm -rf "$TEST_BASE"
mkdir -p "$TEST_BASE"
trap 'rm -rf "$TEST_BASE"' EXIT

export DATA_DIR="${TEST_BASE}/data"
export CONTAINER_WWW="${DATA_DIR}/www"
export WWW_ROOT="${DATA_DIR}/www"
export NGINX_CONF="${DATA_DIR}/nginx/conf.d"
export CADDY_SITES="${DATA_DIR}/caddy/sites"
export SSL_DIR="${DATA_DIR}/ssl"
export CONF_FILE="${TEST_BASE}/lnmp-env.conf"
export DEVOPS_USER
DEVOPS_USER="$(id -un)"
export DEPLOY_HELP_ONLY=1
export NGINX_C_UID=33
export NGINX_C_GID=33
export PHP_C_UID=33
export PHP_C_GID=33
export ACME_SSL_DNS_DEFAULT="webroot"
export LARAVEL_SSE_PREFIXES="wave"
export SCRIPT_DIR="$ROOT"

mkdir -p "$WWW_ROOT" "$NGINX_CONF" "$CADDY_SITES" "$SSL_DIR" "${DATA_DIR}/logs"
: > "$CONF_FILE"

# shellcheck disable=SC1091
. "${ROOT}/lib/common.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/tools.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/db.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/perms.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/nginx.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/pm2.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/spring.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/ssl.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/git.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/webhook.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-add.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-remove.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-list.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-ssl.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-webhook.sh"

fail=0
fail_msg() {
  echo "FAIL: $*" >&2
  fail=1
}
assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "$expected" != "$actual" ]]; then
    fail_msg "${msg} (expected='${expected}', actual='${actual}')"
  fi
}
assert_ok() {
  local msg="$1"; shift
  if ! "$@"; then
    fail_msg "$msg"
  fi
}
assert_fail() {
  local msg="$1"; shift
  if "$@"; then
    fail_msg "$msg"
  fi
}

# ─── 1. Symlinked deploy-site.sh resolution & --help (P2-9) ───
mkdir -p "${TEST_BASE}/bin"
ln -s "${ROOT}/deploy-site.sh" "${TEST_BASE}/bin/deploy-site.sh"
help_out="$("$BASH" "${TEST_BASE}/bin/deploy-site.sh" --help)"
[[ "$help_out" == *"--skip-dns-check"* && "$help_out" == *"--drop-db"* && "$help_out" == *"--purge-code"* ]] \
  || fail_msg "symlinked deploy-site.sh --help missing expected flags"
"$BASH" "${TEST_BASE}/bin/deploy-site.sh" remove --help >/dev/null \
  || fail_msg "deploy-site.sh <subcmd> --help should succeed without root"

# ─── 2. CLI parse_args regressions (P1-15) ───
(
  DOMAIN=""; SITE_SSE_PREFIXES_CLI=0; SITE_SSE_PREFIXES="old"; YES=0
  parse_args --sse-prefixes --domain=api.example.com --yes >/dev/null 2>&1 \
    && [[ "$SITE_SSE_PREFIXES_CLI" -eq 1 && -z "$SITE_SSE_PREFIXES" && "$DOMAIN" == "api.example.com" && "$YES" -eq 1 ]]
) || fail_msg "--sse-prefixes without value swallowed --domain"

(
  DOMAIN=""; SITE_SSE_PREFIXES_CLI=0; SITE_SSE_PREFIXES="old"
  parse_args --domain=api.example.com --sse-prefixes >/dev/null 2>&1 \
    && [[ "$SITE_SSE_PREFIXES_CLI" -eq 1 && -z "$SITE_SSE_PREFIXES" && "$DOMAIN" == "api.example.com" ]]
) || fail_msg "trailing --sse-prefixes failed under set -e"

(
  SITE_SPRING_JAVA_OPTS_CLI=0; SITE_SPRING_JAVA_OPTS=""
  parse_args --domain=sp.example.com --type=spring --spring-java-opts "--add-opens=java.base/java.lang=ALL-UNNAMED" >/dev/null 2>&1 \
    && [[ "$SITE_SPRING_JAVA_OPTS_CLI" -eq 1 && "$SITE_SPRING_JAVA_OPTS" == "--add-opens=java.base/java.lang=ALL-UNNAMED" ]]
) || fail_msg "--spring-java-opts failed on --add-opens value"

(
  printf 'npm run old\n' > "${NGINX_CONF}/node.example.com.pm2-cmd"
  SITE_PM2_CMD_CLI=0; SITE_PM2_CMD="old"
  parse_args --domain=node.example.com --pm2-cmd="" >/dev/null 2>&1 \
    && [[ "$SITE_PM2_CMD_CLI" -eq 1 && -z "$SITE_PM2_CMD" ]] \
    && apply_site_pm2_cmd_cli "node.example.com" >/dev/null 2>&1 \
    && [[ ! -f "${NGINX_CONF}/node.example.com.pm2-cmd" ]]
) || fail_msg "--pm2-cmd=\"\" did not clear persisted .pm2-cmd"

(
  YES=0; DROP_DB=0; PURGE_CODE=0; SKIP_DNS_CHECK=0
  parse_args --domain=rm.example.com --yes >/dev/null 2>&1 \
    && [[ "$YES" -eq 1 && "$DROP_DB" -eq 0 && "$PURGE_CODE" -eq 0 ]] \
    && parse_args --domain=rm.example.com --yes --drop-db --purge-code --skip-dns-check >/dev/null 2>&1 \
    && [[ "$DROP_DB" -eq 1 && "$PURGE_CODE" -eq 1 && "$SKIP_DNS_CHECK" -eq 1 ]]
) || fail_msg "remove/ssl new safety flags parsed incorrectly"

# ─── 3. VPC/CDN SSL DNS precheck downgrade & --skip-dns-check (P0-2) ───
(
  _dns_lookup_addrs() { printf '47.96.10.20\n'; }
  _host_local_addrs() { printf '172.16.0.15\n'; }
  SSL_PUBLIC_EGRESS_IP="198.51.100.9"
  SKIP_DNS_CHECK=0
  _ssl_validate_dns_ready "vpc.example.com" "webroot" >/dev/null 2>&1
) || fail_msg "VPC/CDN public A record not on local NIC should warn and return 0, not die"

if (
  _dns_lookup_addrs() { printf '127.0.0.1\n'; }
  _host_local_addrs() { printf '172.16.0.15\n'; }
  SSL_PUBLIC_EGRESS_IP=""
  SKIP_DNS_CHECK=0
  _ssl_validate_dns_ready "loopback.example.com" "webroot" >/dev/null 2>&1
); then
  fail_msg "reserved/loopback DNS record must still fail SSL precheck"
fi

(
  _dns_lookup_addrs() { return 0; }
  SKIP_DNS_CHECK=1
  _ssl_validate_dns_ready "skip.example.com" "webroot" >/dev/null 2>&1
) || fail_msg "--skip-dns-check should bypass DNS precheck"

# ─── 4. Caddy frontend try_files isolation, webhook merge & atomic rollback (P0-9, P1-12, P2-1) ───
wait_container_running() { return 0; }
caddy_validate() { return 0; }
caddy_reload() { return 0; }

mkdir -p "${WWW_ROOT}/spa.example.com/dist" "${SSL_DIR}/spa.example.com"
printf 'ok\n' > "${WWW_ROOT}/spa.example.com/dist/index.html"
printf 'file\n' > "${NGINX_CONF}/spa.example.com.tls-mode"
ensure_placeholder_cert() {
  mkdir -p "${SSL_DIR}/$1"
  : > "${SSL_DIR}/$1/fullchain.cer"
  : > "${SSL_DIR}/$1/$1.key"
}

gen_caddy_frontend "spa.example.com" "dist"
spa_cf="$(site_caddy_file "spa.example.com")"
grep -Eq '^[[:space:]]*handle[[:space:]]*\{' "$spa_cf" \
  || fail_msg "gen_caddy_frontend must wrap static try_files/file_server in fallback handle { ... }"

WEBHOOK_PATH="/hooks"
WEBHOOK_PORT="9080"
_caddy_merge_webhook_proxy "$spa_cf" "/hooks" "9080"
grep -Fq "# deploy-site webhook-proxy BEGIN" "$spa_cf" || fail_msg "webhook proxy block missing BEGIN marker"
grep -Eq '^[[:space:]]*tls[[:space:]]+/ssl/spa\.example\.com/fullchain\.cer[[:space:]]+' "$spa_cf" \
  || fail_msg "tls directive was corrupted or commented out after webhook proxy END marker"
if grep -Fq "# deploy-site webhook-proxy END  tls" "$spa_cf" || grep -Fq "# deploy-site webhook-proxy ENDtls" "$spa_cf"; then
  fail_msg "missing trailing newline merged tls onto webhook-proxy END comment line"
fi
_caddy_strip_webhook_proxy "$spa_cf"
if grep -Fq "deploy-site webhook-proxy" "$spa_cf"; then
  fail_msg "_caddy_strip_webhook_proxy left residual markers"
fi
grep -Eq '^[[:space:]]*tls[[:space:]]+/ssl/spa\.example\.com/fullchain\.cer[[:space:]]+' "$spa_cf" \
  || fail_msg "tls directive lost after _caddy_strip_webhook_proxy"

# Atomic rollback when caddy_validate fails on existing site
_caddy_backup_commit
orig_caddy_snapshot="$(cat "$spa_cf")"
(
  caddy_validate() { return 1; }
  _caddy_backup_begin "spa.example.com"
  printf 'broken {\n  bad_directive\n' > "$spa_cf"
  _caddy_validate_and_reload_or_die "spa.example.com" >/dev/null 2>&1
) && fail_msg "invalid caddy config should cause _caddy_validate_and_reload_or_die to exit non-zero"
assert_eq "$orig_caddy_snapshot" "$(cat "$spa_cf")" "failed caddy_validate must restore previous .caddy file"

# Atomic cleanup when caddy_validate fails on brand-new site
_caddy_backup_commit
new_bad_cf="$(site_caddy_file "newbad.example.com")"
rm -f "$new_bad_cf"
(
  caddy_validate() { return 1; }
  _caddy_write_site "newbad.example.com" "  invalid_directive {"
  _caddy_validate_and_reload_or_die "newbad.example.com" >/dev/null 2>&1
) && fail_msg "invalid new site caddy config should exit non-zero"
[[ ! -e "$new_bad_cf" ]] || fail_msg "failed caddy_validate on new site must delete broken .caddy file"

# Standalone --webhook-proxy-domain lifecycle (P2-1)
_caddy_backup_commit
WEBHOOK_PUBLIC_MODE="nginx"
WEBHOOK_PROXY_DOMAIN="hook.example.com"
WEBHOOK_PATH="/hooks"
WEBHOOK_PORT="9080"
_webhook_apply_nginx_proxy "hook.example.com" >/dev/null 2>&1
hook_cf="$(site_caddy_file "hook.example.com")"
[[ -f "$hook_cf" ]] || fail_msg "standalone webhook proxy .caddy was not created"
grep -Fq "# lnmp-standalone-webhook-proxy" "$hook_cf" || fail_msg "standalone webhook marker missing"
assert_eq "webhook" "$(_site_type_for_domain "hook.example.com")" "standalone webhook domain type detection"
assert_eq "/hooks" "$(_status_probe_path_for_site "hook.example.com" "webhook")" "standalone webhook status probe path"
WEBHOOK_PROXY_DOMAIN="hook.example.com" _webhook_remove_nginx_proxy >/dev/null 2>&1
[[ ! -e "$hook_cf" ]] || fail_msg "disabling standalone webhook proxy should delete empty shell .caddy"

# Input validation for proxy_pass & webhook_path
assert_fail "malicious proxy_pass rejected" _normalize_proxy_pass "http://127.0.0.1:8080;import"
assert_fail "malicious webhook_path rejected" _webhook_validate_path "/hooks}"
assert_ok "valid webhook_path accepted" _webhook_validate_path "/hooks/github_v1"

# ─── 5. env_set $ literal preservation, >28 char DB user hash & non-root DB dump (P1-11, P0-10, P2-3) ───
env_test_file="${TEST_BASE}/laravel.env"
cat > "$env_test_file" <<'EOF'
APP_NAME=Demo
DB_PASSWORD=old
# CUSTOM_KEY=commented
EOF
env_set "DB_PASSWORD" 'MyP$ss$123$VAR' "$env_test_file"
grep -Fq "DB_PASSWORD='MyP\$ss\$123\$VAR'" "$env_test_file" \
  || fail_msg "env_set should single-quote values containing \$ without single quotes"
assert_eq 'MyP$ss$123$VAR' "$(_env_get_key "$env_test_file" "DB_PASSWORD")" "_env_get_key single-quoted \$ password"

tricky_secret='p$ss'\''with"quotes\1'
env_set "CUSTOM_KEY" "$tricky_secret" "$env_test_file"
assert_eq "$tricky_secret" "$(_env_get_key "$env_test_file" "CUSTOM_KEY")" "_env_get_key mixed \$ + single/double quote + backslash round-trip"

u1="$(_db_user_for_connection "tenant_production_application_alpha" "mysql")"
u2="$(_db_user_for_connection "tenant_production_application_beta" "mysql")"
[[ "$u1" != "$u2" && ${#u1} -le 32 && ${#u2} -le 32 ]] \
  || fail_msg ">28 char DB names with shared prefix collided: u1=${u1}, u2=${u2}"

mkdir -p "${WWW_ROOT}/db.example.com"
cat > "${WWW_ROOT}/db.example.com/.env" <<'EOF'
DB_CONNECTION=mysql
DB_HOST=mysql
DB_PORT=3306
DB_DATABASE=app_prod
DB_USERNAME=app_prod_user
DB_PASSWORD='S$cret$DB!9'
EOF
docker_log="${TEST_BASE}/docker-dump.log"
(
  unset MYSQL_ROOT_PWD POSTGRES_PWD
  container_ok() { [[ "$1" == "lnmp-mysql" ]]; }
  docker() {
    printf '%s\n' "$*" > "$docker_log"
    printf -- '-- mock sql dump\n'
  }
  dump_site_database "db.example.com" "${TEST_BASE}/backup-db/database.sql" \
    && [[ -s "${TEST_BASE}/backup-db/database.sql" ]] \
    && grep -Fq -- "-u app_prod_user" "$docker_log" \
    && grep -Fq -- "--no-tablespaces" "$docker_log" \
    && grep -Fq -- 'MYSQL_PWD=S$cret$DB!9' "$docker_log"
) || fail_msg "non-root dump_site_database fallback from site .env failed"

# ─── 6. .spring-env fail-closed protection & persisted .spring-jar resolution (P0-10, P1-10) ───
if [[ "$(id -u)" -ne 0 ]]; then
  spring_env_f="$(site_spring_env_file "sp.example.com")"
  printf 'JWT_SECRET=must-not-be-wiped\n' > "$spring_env_f"
  chmod 000 "$spring_env_f"
  if ( CUSTOM_ENV=("ADDED=1"); _spring_write_env_file "sp.example.com" >/dev/null 2>&1 ); then
    chmod 600 "$spring_env_f"
    fail_msg "_spring_write_env_file must fail when existing .spring-env is unreadable"
  else
    chmod 600 "$spring_env_f"
    grep -Fq "JWT_SECRET=must-not-be-wiped" "$spring_env_f" \
      || fail_msg "unreadable .spring-env was overwritten/wiped"
  fi
fi

mkdir -p "${WWW_ROOT}/sp.example.com/target" \
         "${WWW_ROOT}/sp.example.com/mod-a/target" \
         "${WWW_ROOT}/sp.example.com/mod-b/target"
: > "${WWW_ROOT}/sp.example.com/target/original-root.jar"
: > "${WWW_ROOT}/sp.example.com/mod-a/target/service-a-1.0.jar"
: > "${WWW_ROOT}/sp.example.com/mod-b/target/service-b-1.0.jar"
printf 'mod-a/target/service-a-1.0.jar\n' > "$(site_spring_jar_file "sp.example.com")"
SITE_SPRING_JAR=""
SITE_SPRING_JAR_CLI=0
resolved_jar="$(_spring_resolve_jar "sp.example.com")"
assert_eq "mod-a/target/service-a-1.0.jar" "$resolved_jar" \
  "_spring_resolve_jar should prefer persisted .spring-jar and ignore original-*.jar"

# ─── 7. _run_errexit_tx set -e preservation & webhook rollback backup order (P0-11, P0-12) ───
_tx_leaf_fail() {
  false
  : > "${TEST_BASE}/errexit_leaked"
}
_tx_mid_call() {
  _tx_leaf_fail
}
_run_errexit_tx _tx_mid_call
[[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]] || fail_msg "_run_errexit_tx must capture non-zero exit code"
[[ ! -e "${TEST_BASE}/errexit_leaked" ]] || fail_msg "_run_errexit_tx lost set -e inside nested function call"

# Simulate v1.0 -> webhook deploy v2.0 -> rollback to v1.0 without double-backup inversion
mkdir -p "${WWW_ROOT}/fe.example.com"
printf 'v1.0-stable\n' > "${WWW_ROOT}/fe.example.com/index.html"
printf 'frontend\n' > "${NGINX_CONF}/fe.example.com.site-type"
printf '.\n' > "${NGINX_CONF}/fe.example.com.frontend-root"
gen_caddy_frontend "fe.example.com" ""
_caddy_backup_commit

_webhook_backup_site "fe.example.com" "v1.0.0" "release" >/dev/null
printf 'v2.0-broken\n' > "${WWW_ROOT}/fe.example.com/index.html"
# Webhook update runs with SKIP_PRE_UPDATE_BACKUP=1
_webhook_apply_site_update "fe.example.com" >/dev/null 2>&1
assert_eq "1" "$(_webhook_history_count "fe.example.com")" \
  "SKIP_PRE_UPDATE_BACKUP=1 must prevent cmd_update from recording faulty v2.0 over history"

# Now run cmd_rollback --yes to restore newest history entry (#1 -> v1.0-stable)
(
  DOMAIN="fe.example.com"
  ROLLBACK_TO=""
  ROLLBACK_INDEX=0
  YES=1
  cmd_rollback >/dev/null 2>&1
) || fail_msg "cmd_rollback --yes failed"
assert_eq "v1.0-stable" "$(cat "${WWW_ROOT}/fe.example.com/index.html")" \
  "cmd_rollback should restore v1.0-stable instead of faulty v2.0-broken"
assert_eq "1" "$(_webhook_history_count "fe.example.com")" \
  "cmd_rollback must not append extra pre-update backups"

# Trim update-* backups
for idx in 1 2 3 4 5 6; do
  mkdir -p "${DATA_DIR}/backups/fe.example.com/update-20260101-00000${idx}"
done
_trim_site_update_backups "fe.example.com" 3
rem_cnt="$(find "${DATA_DIR}/backups/fe.example.com" -mindepth 1 -maxdepth 1 -type d -name 'update-*' | wc -l | tr -d '[:space:]')"
assert_eq "3" "$rem_cnt" "_trim_site_update_backups should keep only requested newest directories"

# ─── 8. cmd_remove --yes safety, P0-8 active log dir removal & shared DB guard (P0-8, P1-15) ───
mkdir -p "${WWW_ROOT}/a.example.com" "${WWW_ROOT}/b.example.com" "${DATA_DIR}/logs/a.example.com"
printf 'frontend\n' > "${NGINX_CONF}/a.example.com.site-type"
printf 'frontend\n' > "${NGINX_CONF}/b.example.com.site-type"
printf 'keep-a\n' > "${WWW_ROOT}/a.example.com/index.html"
printf 'purge-b\n' > "${WWW_ROOT}/b.example.com/index.html"
cat > "${WWW_ROOT}/a.example.com/.env" <<'EOF'
DB_CONNECTION=mysql
DB_DATABASE=shared_db
DB_USERNAME=shared_user
EOF
cat > "${WWW_ROOT}/b.example.com/.env" <<'EOF'
DB_CONNECTION=mysql
DB_DATABASE=shared_db
DB_USERNAME=shared_user
EOF
gen_caddy_frontend "a.example.com" ""
_caddy_backup_commit
gen_caddy_frontend "b.example.com" ""
_caddy_backup_commit

assert_eq "db:b.example.com" \
  "$(_db_shared_by_other_site "a.example.com" "mysql" "shared_db" "shared_user")" \
  "shared DB detected across sibling site .env"

(
  _devops_crontab() { return 0; }
  export DEPLOY_LOG_TEE=1
  deploy_log_init "a.example.com"
  DOMAIN="a.example.com"
  YES=1
  DROP_DB=0
  PURGE_CODE=0
  cmd_remove >/dev/null 2>&1
  [[ "$LOG_FILE" == *"/_global/"* ]]
) || fail_msg "cmd_remove --yes crashed or failed to switch log back to _global before deleting site log dir"

[[ ! -d "${DATA_DIR}/logs/a.example.com" ]] || fail_msg "cmd_remove should delete site log directory"
[[ -f "${WWW_ROOT}/a.example.com/index.html" ]] || fail_msg "cmd_remove --yes must preserve site code directory by default"

# Verify shared DB is NOT dropped even when DROP_DB=1 while b.example.com still references shared_db
mkdir -p "${WWW_ROOT}/a2.example.com"
printf 'frontend\n' > "${NGINX_CONF}/a2.example.com.site-type"
cp "${WWW_ROOT}/a.example.com/.env" "${WWW_ROOT}/a2.example.com/.env"
gen_caddy_frontend "a2.example.com" ""
_caddy_backup_commit
(
  _devops_crontab() { return 0; }
  container_ok() { return 0; }
  docker() {
    if [[ "$*" == *"DROP DATABASE"* || "$*" == *"DROP USER"* || "$*" == *"DROP ROLE"* ]]; then
      echo "UNEXPECTED_DOCKER_DROP: $*" > "${TEST_BASE}/unexpected-drop"
      return 1
    fi
    return 0
  }
  DOMAIN="a2.example.com"
  YES=1
  DROP_DB=1
  PURGE_CODE=1
  MYSQL_ROOT_PWD="rootpwd"
  cmd_remove >/dev/null 2>&1
) || fail_msg "cmd_remove --yes --drop-db --purge-code failed"
[[ ! -e "${TEST_BASE}/unexpected-drop" ]] || fail_msg "shared database must not be dropped while another site uses it"
[[ ! -d "${WWW_ROOT}/a2.example.com" ]] || fail_msg "cmd_remove --yes --purge-code must delete site code directory"

# ─── 9. PM2 port validation & conflict detection (P1-7) ───
printf '3005\n' > "${NGINX_CONF}/other.example.com.pm2-port"
if ( SITE_PM2_PORT_CLI=1; SITE_PM2_PORT="not-a-port"; apply_site_pm2_port_cli "pm2a.example.com" >/dev/null 2>&1 ); then
  fail_msg "apply_site_pm2_port_cli must reject non-numeric PM2 port"
fi
if ( SITE_PM2_PORT_CLI=1; SITE_PM2_PORT="3005"; apply_site_pm2_port_cli "pm2a.example.com" >/dev/null 2>&1 ); then
  fail_msg "apply_site_pm2_port_cli must reject conflicting PM2 port"
fi

# ─── 10. compose_cmd rejects docker-compose v1 and accepts v2 (P1-3) ───
if (
  docker() { return 1; }
  docker-compose() {
    if [[ "${1:-}" = "version" ]]; then
      echo "1.29.2"
      return 0
    fi
    return 0
  }
  compose_cmd ps >/dev/null 2>&1
); then
  fail_msg "deploy compose_cmd must reject docker-compose v1"
fi

(
  docker() { return 1; }
  docker-compose() {
    if [[ "${1:-}" = "version" ]]; then
      echo "2.24.6"
      return 0
    fi
    [[ "${1:-}" = "ps" ]]
  }
  compose_cmd ps >/dev/null 2>&1
) || fail_msg "deploy compose_cmd must accept standalone docker-compose v2"

# ─── 11. _run_errexit_tx isolates parent _LIB_EXIT_PREV trap ───
tx_trap_marker="${TEST_BASE}/parent-trap-fired"
(
  _LIB_EXIT_PREV="trap -- 'echo fired > \"${tx_trap_marker}\"' EXIT"
  _run_errexit_tx true
)
[[ ! -e "$tx_trap_marker" ]] || fail_msg "_run_errexit_tx subshell must not prematurely fire parent _LIB_EXIT_PREV trap"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "deploy regressions ok"
