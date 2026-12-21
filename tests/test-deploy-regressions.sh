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
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-doctor.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/deploy/cmd-ops.sh"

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

# ─── 12. New CLI flags validation (--json, --fix, --note, --source, --lines, -f/--follow) ───
(
  reset_menu_deploy_state
  parse_args --domain=fe.example.com --json --fix --note "pre-upgrade v2" --source=app --lines=25 -f
  [[ "$OUTPUT_JSON" -eq 1 && "$DOCTOR_JSON" -eq 1 && "$DOCTOR_FIX" -eq 1 \
     && "$BACKUP_NOTE" == "pre-upgrade v2" && "$LOG_SOURCE" == "app" \
     && "$LOG_LINES" == "25" && "$LOG_FOLLOW" -eq 1 ]]
) || fail_msg "new CLI flags (--json/--fix/--note/--source/--lines/-f) parsed incorrectly"

assert_fail "--lines=0 rejected" bash -c '
  . "'"${ROOT}"'/lib/common.sh"
  . "'"${ROOT}"'/lib/deploy/tools.sh"
  . "'"${ROOT}"'/lib/deploy/pm2.sh"
  . "'"${ROOT}"'/lib/deploy/webhook.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-add.sh"
  parse_args --lines=0
' >/dev/null 2>&1

assert_fail "--lines command injection rejected" bash -c '
  . "'"${ROOT}"'/lib/common.sh"
  . "'"${ROOT}"'/lib/deploy/tools.sh"
  . "'"${ROOT}"'/lib/deploy/pm2.sh"
  . "'"${ROOT}"'/lib/deploy/webhook.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-add.sh"
  parse_args "--lines=10;id"
' >/dev/null 2>&1

assert_fail "--source invalid value rejected" bash -c '
  . "'"${ROOT}"'/lib/common.sh"
  . "'"${ROOT}"'/lib/deploy/tools.sh"
  . "'"${ROOT}"'/lib/deploy/pm2.sh"
  . "'"${ROOT}"'/lib/deploy/webhook.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-add.sh"
  parse_args --source=system
' >/dev/null 2>&1

assert_fail "--note containing pipe rejected" bash -c '
  . "'"${ROOT}"'/lib/common.sh"
  . "'"${ROOT}"'/lib/deploy/tools.sh"
  . "'"${ROOT}"'/lib/deploy/pm2.sh"
  . "'"${ROOT}"'/lib/deploy/webhook.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-add.sh"
  parse_args "--note=bad|pipe"
' >/dev/null 2>&1

# ─── 13. maintenance on/status/off, webhook passthrough, .caddy regen persistence & atomic rollback ───
maint_dom="fe.example.com"
maint_cf="$(site_caddy_file "$maint_dom")"
WEBHOOK_PUBLIC_MODE="nginx"
WEBHOOK_PROXY_DOMAIN="$maint_dom"
WEBHOOK_PATH="/hooks"
WEBHOOK_PORT="9080"
gen_caddy_frontend "$maint_dom" ""
_caddy_backup_commit

(
  reset_menu_deploy_state
  cmd_maintenance --domain="$maint_dom" on >/dev/null
) || fail_msg "maintenance on failed"

[[ -f "$(site_maintenance_file "$maint_dom")" ]] || fail_msg "maintenance file was not created"
grep -Fq "# deploy-site maintenance BEGIN" "$maint_cf" || fail_msg "maintenance BEGIN marker missing in .caddy"
grep -Fq "# deploy-site webhook-proxy BEGIN" "$maint_cf" || fail_msg "webhook-proxy block lost during maintenance on"
grep -Fq 'not path /hooks /hooks/*' "$maint_cf" || fail_msg "maintenance matcher must exclude @deploy_site_webhook path"
grep -Fq '{"error":"Service Temporarily Unavailable","maintenance":true}' "$maint_cf" || fail_msg "503 JSON body missing"
grep -Fq 'header Retry-After "60"' "$maint_cf" || fail_msg "Retry-After 60 header missing"
grep -Fq "handle @lnmp_maint_json" "$maint_cf" || fail_msg "maintenance must use handle @lnmp_maint_json (not route)"
grep -Fq "handle @lnmp_maintenance" "$maint_cf" || fail_msg "maintenance must use handle @lnmp_maintenance (not route)"
if grep -Eq 'route[[:space:]]+@lnmp_maint' "$maint_cf"; then
  fail_msg "maintenance must not use route directive (ordered after handle in Caddy v2)"
fi

# Verify webhook-proxy handle appears BEFORE maintenance handle, and maintenance handle BEFORE app handle in .caddy
wh_end_line="$(grep -n "# deploy-site webhook-proxy END" "$maint_cf" | head -n1 | cut -d: -f1)"
mt_beg_line="$(grep -n "# deploy-site maintenance BEGIN" "$maint_cf" | head -n1 | cut -d: -f1)"
mt_end_line="$(grep -n "# deploy-site maintenance END" "$maint_cf" | head -n1 | cut -d: -f1)"
fe_hdl_line="$(grep -n $'^\thandle {' "$maint_cf" | head -n1 | cut -d: -f1)"
[[ -n "$wh_end_line" && -n "$mt_beg_line" && "$wh_end_line" -lt "$mt_beg_line" ]] \
  || fail_msg "webhook-proxy block must precede maintenance block so @deploy_site_webhook stays reachable"
[[ -n "$mt_end_line" && -n "$fe_hdl_line" && "$mt_end_line" -lt "$fe_hdl_line" ]] \
  || fail_msg "maintenance handle block must precede frontend handle { file_server } block"

# Regenerating .caddy (as during update/ssl) must preserve maintenance block while .maintenance exists
gen_caddy_frontend "$maint_dom" ""
_caddy_backup_commit
grep -Fq "# deploy-site maintenance BEGIN" "$maint_cf" \
  || fail_msg "regenerating .caddy lost active maintenance block"
grep -Fq "# deploy-site webhook-proxy BEGIN" "$maint_cf" \
  || fail_msg "regenerating .caddy lost active webhook-proxy block"

maint_status_out="$(reset_menu_deploy_state; cmd_maintenance --domain="$maint_dom" status)"
[[ "$maint_status_out" == *"[维护中]"* ]] || fail_msg "maintenance status did not show [维护中]"

list_text_out="$(reset_menu_deploy_state; _devops_crontab() { return 0; }; cmd_list)"
[[ "$list_text_out" == *"[维护中]"* ]] || fail_msg "cmd_list terminal output did not display [维护中]"

# Atomic rollback if caddy_validate fails during maintenance off
snap_maint_caddy="$(cat "$maint_cf")"
if (
  reset_menu_deploy_state
  caddy_validate() { return 1; }
  cmd_maintenance --domain="$maint_dom" off >/dev/null 2>&1
); then
  fail_msg "maintenance off should fail when caddy_validate fails"
fi
[[ -f "$(site_maintenance_file "$maint_dom")" ]] \
  || fail_msg "failed maintenance off must atomically restore .maintenance file"
assert_eq "$snap_maint_caddy" "$(cat "$maint_cf")" \
  "failed maintenance off must atomically restore .caddy file"

# Normal maintenance off restores traffic
(
  reset_menu_deploy_state
  cmd_maintenance --domain="$maint_dom" off >/dev/null
) || fail_msg "maintenance off failed"
[[ ! -e "$(site_maintenance_file "$maint_dom")" ]] || fail_msg ".maintenance marker remained after off"
if grep -Fq "# deploy-site maintenance" "$maint_cf"; then
  fail_msg "maintenance block remained in .caddy after off"
fi
grep -Fq "# deploy-site webhook-proxy BEGIN" "$maint_cf" \
  || fail_msg "maintenance off must preserve webhook-proxy block"

# Atomic rollback if caddy_validate fails during maintenance on
snap_normal_caddy="$(cat "$maint_cf")"
if (
  reset_menu_deploy_state
  caddy_validate() { return 1; }
  cmd_maintenance --domain="$maint_dom" on >/dev/null 2>&1
); then
  fail_msg "maintenance on should fail when caddy_validate fails"
fi
[[ ! -e "$(site_maintenance_file "$maint_dom")" ]] \
  || fail_msg "failed maintenance on must remove newly created .maintenance file"
assert_eq "$snap_normal_caddy" "$(cat "$maint_cf")" \
  "failed maintenance on must restore pre-maintenance .caddy"

WEBHOOK_PUBLIC_MODE="local"
WEBHOOK_PROXY_DOMAIN=""

# ─── 14. list --json & status --all --json (pure JSON + accurate fields) ───
# Replace section-4 0-byte stub cert on spa.example.com with a realistic CN=placeholder cert
openssl req -x509 -nodes -days 1 -newkey rsa:2048 \
  -keyout "${SSL_DIR}/spa.example.com/spa.example.com.key" \
  -out "${SSL_DIR}/spa.example.com/fullchain.cer" \
  -subj "/CN=placeholder" >/dev/null 2>&1
chmod 640 "${SSL_DIR}/spa.example.com/spa.example.com.key"

mkdir -p "${WWW_ROOT}/lv.example.com/public" "${WWW_ROOT}/lv.example.com/storage/logs" "${WWW_ROOT}/lv.example.com/bootstrap/cache"
printf '<?php echo "ok";\n' > "${WWW_ROOT}/lv.example.com/public/index.php"
printf '<?php\n' > "${WWW_ROOT}/lv.example.com/artisan"
printf 'APP_NAME="Demo \"Quote\" App"\nAPP_KEY=base64:dGVzdA==\n' > "${WWW_ROOT}/lv.example.com/.env"
write_site_type_file "lv.example.com" "laravel"
_write_site_meta_atomic "${NGINX_CONF}/lv.example.com.tls-mode" "file" 664
gen_caddy_laravel "lv.example.com"
_caddy_backup_commit
mkdir -p "${SSL_DIR}/lv.example.com"
openssl req -x509 -nodes -days 45 -newkey rsa:2048 \
  -keyout "${SSL_DIR}/lv.example.com/lv.example.com.key" \
  -out "${SSL_DIR}/lv.example.com/fullchain.cer" \
  -subj "/CN=lv.example.com" >/dev/null 2>&1
chmod 640 "${SSL_DIR}/lv.example.com/lv.example.com.key"

git -C "${WWW_ROOT}/lv.example.com" init -q -b main 2>/dev/null || {
  git -C "${WWW_ROOT}/lv.example.com" init -q
  git -C "${WWW_ROOT}/lv.example.com" checkout -q -b main
}
git -C "${WWW_ROOT}/lv.example.com" config user.email "ci@example.com"
git -C "${WWW_ROOT}/lv.example.com" config user.name "CI"
git -C "${WWW_ROOT}/lv.example.com" add public/index.php
git -C "${WWW_ROOT}/lv.example.com" commit -q -m "initial commit"
lv_expected_sha="$(git -C "${WWW_ROOT}/lv.example.com" rev-parse --short=7 HEAD)"

cat > "$(site_webhook_file "lv.example.com")" <<'EOF'
enabled=1
mode=tag
git_repo=git@github.com:org/lv-app.git
secret=supersecret
EOF
chmod 640 "$(site_webhook_file "lv.example.com")"

# Put fe.example.com in maintenance for JSON assertion
cmd_maintenance --domain="fe.example.com" on >/dev/null

list_json_out="$(
  export DEPLOY_LOG_TEE=1
  reset_menu_deploy_state
  _devops_crontab() { return 0; }
  container_ok() { [[ "$1" == "lnmp-php" ]]; }
  parse_args --json
  cmd_list
)"
printf '%s\n' "$list_json_out" | python3 -m json.tool >/dev/null \
  || fail_msg "list --json did not produce valid JSON"

python3 - "$list_json_out" "$lv_expected_sha" <<'PY' || fail_msg "list --json field assertions failed"
import json, sys
data = json.loads(sys.argv[1])
want_sha = sys.argv[2]
assert data["count"] >= 2, data
by_dom = {s["domain"]: s for s in data["sites"]}
assert "lv.example.com" in by_dom, by_dom.keys()
lv = by_dom["lv.example.com"]
assert lv["type"] == "laravel", lv
assert lv["ssl_mode"] == "file", lv
assert isinstance(lv["ssl_days_left"], int) and 40 <= lv["ssl_days_left"] <= 46, lv
assert lv["git_branch"] == "main", lv
assert lv["git_sha"] == want_sha, lv
assert lv["webhook_enabled"] is True and lv["webhook_mode"] == "tag", lv
assert lv["maintenance"] is False, lv
assert lv["healthy"] is True, lv

fe = by_dom["fe.example.com"]
assert fe["type"] == "frontend", fe
assert fe["maintenance"] is True, fe
assert fe["health"] == "maintenance", fe
PY

status_json_out="$(
  export DEPLOY_LOG_TEE=1
  reset_menu_deploy_state
  _devops_crontab() { return 0; }
  container_ok() { [[ "$1" == "lnmp-php" || "$1" == "lnmp-redis" ]]; }
  docker() {
    if [[ "${1:-}" == "inspect" ]]; then
      echo "running"
      return 0
    fi
    return 0
  }
  _status_http_code() {
    local host="$1" use_https="$2"
    if [[ "$host" == "fe.example.com" && "$use_https" == "1" ]]; then
      printf '503'
    elif [[ "$use_https" == "1" ]]; then
      printf '200'
    else
      printf '301'
    fi
  }
  parse_args --all --json
  cmd_status
)"
printf '%s\n' "$status_json_out" | python3 -m json.tool >/dev/null \
  || fail_msg "status --all --json did not produce valid JSON"

python3 - "$status_json_out" <<'PY' || fail_msg "status --all --json field assertions failed"
import json, sys
data = json.loads(sys.argv[1])
assert data["web_running"] is True, data
assert data["containers"]["lnmp-php"] == "running", data["containers"]
by_dom = {s["domain"]: s for s in data["sites"]}
assert by_dom["lv.example.com"]["https_code"] == "200", by_dom["lv.example.com"]
assert by_dom["fe.example.com"]["https_code"] == "503", by_dom["fe.example.com"]
assert by_dom["fe.example.com"]["maintenance"] is True, by_dom["fe.example.com"]
assert by_dom["fe.example.com"]["healthy"] is True, by_dom["fe.example.com"]
PY

cmd_maintenance --domain="fe.example.com" off >/dev/null

# Verify Laravel maintenance ordering: handle @lnmp_maint_* precedes handle @lnmp_sse0 and fallback handle {
cmd_maintenance --domain="lv.example.com" on >/dev/null
lv_cf="$(site_caddy_file "lv.example.com")"
lv_mt_line="$(grep -n "handle @lnmp_maintenance" "$lv_cf" | head -n1 | cut -d: -f1)"
lv_sse_line="$(grep -n "handle @lnmp_sse0" "$lv_cf" | head -n1 | cut -d: -f1)"
lv_app_line="$(grep -n $'^\thandle {' "$lv_cf" | head -n1 | cut -d: -f1)"
[[ -n "$lv_mt_line" && -n "$lv_sse_line" && "$lv_mt_line" -lt "$lv_sse_line" ]] \
  || fail_msg "Laravel maintenance handle must precede handle @lnmp_sse0"
[[ -n "$lv_mt_line" && -n "$lv_app_line" && "$lv_mt_line" -lt "$lv_app_line" ]] \
  || fail_msg "Laravel maintenance handle must precede fallback handle {"
cmd_maintenance --domain="lv.example.com" off >/dev/null

# ─── 15. doctor --json detection (port conflict, expiring cert, .spring-env drift) & doctor --fix self-healing ───
# Clean up earlier partial test artifacts so full-server doctor scan focuses on realistic state
rm -f "${NGINX_CONF}/other.example.com.pm2-port" "${NGINX_CONF}/node.example.com.pm2-cmd"

# Site sp.example.com (Spring) + pm2c.example.com (PM2) with conflicting port 3088
write_site_type_file "sp.example.com" "spring"
printf '3088\n' > "$(site_spring_port_file "sp.example.com")"
printf 'JWT_SECRET=drift_test\nSERVER_PORT=3088\n' > "$(site_spring_env_file "sp.example.com")"
chmod 664 "$(site_spring_env_file "sp.example.com")"
gen_caddy_spring "sp.example.com" "3088"
_caddy_backup_commit

mkdir -p "${WWW_ROOT}/pm2c.example.com"
printf '{"name":"pm2c","scripts":{"start":"node app.js"}}\n' > "${WWW_ROOT}/pm2c.example.com/package.json"
write_site_type_file "pm2c.example.com" "pm2"
printf '3088\n' > "$(site_pm2_port_file "pm2c.example.com")"
gen_caddy_pm2 "pm2c.example.com" "3088"
_caddy_backup_commit

# Expiring self-signed cert (< 14 days) + drifted .key (0666) on fe.example.com
mkdir -p "${SSL_DIR}/fe.example.com"
_write_site_meta_atomic "${NGINX_CONF}/fe.example.com.tls-mode" "file" 664
openssl req -x509 -nodes -days 5 -newkey rsa:2048 \
  -keyout "${SSL_DIR}/fe.example.com/fe.example.com.key" \
  -out "${SSL_DIR}/fe.example.com/fullchain.pem" \
  -subj "/CN=fe.example.com" >/dev/null 2>&1
chmod 666 "${SSL_DIR}/fe.example.com/fe.example.com.key"

# Drift Laravel storage permissions to 0755 (non-group-writable)
chmod 755 "${WWW_ROOT}/lv.example.com/storage" "${WWW_ROOT}/lv.example.com/bootstrap/cache"

doc_rc=0
doc_json_1="$(
  reset_menu_deploy_state
  parse_args --json
  cmd_doctor
)" || doc_rc=$?
[[ "$doc_rc" -ne 0 ]] || fail_msg "doctor --json must return non-zero when port conflicts & secret perm drift exist"
printf '%s\n' "$doc_json_1" | python3 -m json.tool >/dev/null \
  || fail_msg "doctor --json output is not valid JSON"

python3 - "$doc_json_1" <<'PY' || fail_msg "doctor --json did not detect expected issues"
import json, sys
rep = json.loads(sys.argv[1])
assert rep["fail"] >= 3, rep
by_id = {c["id"]: c for c in rep["checks"]}
assert "port_conflict:3088" in by_id and by_id["port_conflict:3088"]["status"] == "fail", by_id
assert "perms_secret_meta" in by_id and by_id["perms_secret_meta"]["status"] == "fail", by_id
assert "ssl_expiry:fe.example.com" in by_id and by_id["ssl_expiry:fe.example.com"]["status"] == "warn", by_id
assert "ssl_key_perms:fe.example.com" in by_id and by_id["ssl_key_perms:fe.example.com"]["status"] == "fail", by_id
PY

# Resolve cross-site port conflict, run doctor --fix, then re-verify doctor --json passes cleanly & idempotently
printf '8088\n' > "$(site_spring_port_file "sp.example.com")"
gen_caddy_spring "sp.example.com" "8088"
_caddy_backup_commit

doc_fix_json="$(
  reset_menu_deploy_state
  _pm2_devops_bash_c() { return 0; }
  _pm2_get_app_status() { printf 'online'; }
  parse_args --fix --json
  cmd_doctor
)" || fail_msg "doctor --fix --json should return 0 once unfixable port conflict is resolved"
printf '%s\n' "$doc_fix_json" | python3 -m json.tool >/dev/null \
  || fail_msg "doctor --fix --json output is not valid JSON"

doc_recheck_json="$(
  reset_menu_deploy_state
  _pm2_devops_bash_c() { return 0; }
  _pm2_get_app_status() { printf 'online'; }
  parse_args --json
  cmd_doctor
)" || fail_msg "doctor --json recheck after --fix failed"
printf '%s\n' "$doc_recheck_json" | python3 -m json.tool >/dev/null \
  || fail_msg "doctor --json recheck output is not valid JSON"

python3 - "$doc_fix_json" "$doc_recheck_json" <<'PY' || fail_msg "doctor --fix self-healing & idempotency assertions failed"
import json, sys
fixed_rep = json.loads(sys.argv[1])
recheck_rep = json.loads(sys.argv[2])
assert fixed_rep["fixed"] >= 2 and fixed_rep["fail"] == 0, fixed_rep
assert recheck_rep["fail"] == 0 and recheck_rep["fixed"] == 0, recheck_rep
by_id = {c["id"]: c for c in recheck_rep["checks"]}
assert by_id["perms_secret_meta"]["status"] == "ok", by_id["perms_secret_meta"]
assert by_id["ssl_key_perms:fe.example.com"]["status"] == "ok", by_id["ssl_key_perms:fe.example.com"]
assert by_id["port_conflicts"]["status"] == "ok", by_id["port_conflicts"]
assert by_id["laravel_perms:lv.example.com"]["status"] == "ok", by_id["laravel_perms:lv.example.com"]
PY

assert_eq "640" "$(_doctor_mode_octal "$(site_spring_env_file "sp.example.com")")" ".spring-env repaired to 0640"
assert_eq "640" "$(_doctor_mode_octal "${SSL_DIR}/fe.example.com/fe.example.com.key")" ".key repaired to 0640"

# ─── 16. backup --domain=... --note=pre-upgrade + rollback round-trip ───
printf 'before-manual-upgrade\n' > "${WWW_ROOT}/fe.example.com/index.html"
backup_out="$(
  reset_menu_deploy_state
  parse_args --domain=fe.example.com --note=pre-upgrade --yes
  cmd_backup
)" || fail_msg "cmd_backup --note=pre-upgrade failed"
[[ "$backup_out" == *"pre-upgrade"* ]] || fail_msg "cmd_backup output missing backup note"
grep -Fq "|manual|pre-upgrade|" "$(_webhook_history_file "fe.example.com")" \
  || fail_msg "manual backup note not recorded in history.tsv"

printf 'corrupted-after-upgrade\n' > "${WWW_ROOT}/fe.example.com/index.html"
(
  reset_menu_deploy_state
  parse_args --domain=fe.example.com --yes
  cmd_rollback >/dev/null 2>&1
) || fail_msg "cmd_rollback to manual pre-upgrade backup failed"
assert_eq "before-manual-upgrade" "$(cat "${WWW_ROOT}/fe.example.com/index.html")" \
  "rollback should restore manual backup snapshot"

# 16b. Git-backed frontend with dist/ subdir: backup -> tamper -> rollback must NOT flatten dist/
mkdir -p "${WWW_ROOT}/distfe.example.com/dist"
printf 'dist-v1-ok\n' > "${WWW_ROOT}/distfe.example.com/dist/index.html"
git -C "${WWW_ROOT}/distfe.example.com" init -q
write_site_type_file "distfe.example.com" "frontend"
gen_caddy_frontend "distfe.example.com" "dist"
_caddy_backup_commit
(
  reset_menu_deploy_state
  parse_args --domain=distfe.example.com --note=dist-snap --yes
  cmd_backup >/dev/null
) || fail_msg "cmd_backup distfe.example.com failed"
printf 'dist-corrupted\n' > "${WWW_ROOT}/distfe.example.com/dist/index.html"
(
  reset_menu_deploy_state
  parse_args --domain=distfe.example.com --yes
  cmd_rollback >/dev/null 2>&1
) || fail_msg "cmd_rollback distfe.example.com failed"
[[ -f "${WWW_ROOT}/distfe.example.com/dist/index.html" && -d "${WWW_ROOT}/distfe.example.com/.git" ]] \
  || fail_msg "rollback of git-backed frontend must preserve dist/ subdir and .git (must not flatten)"
[[ ! -f "${WWW_ROOT}/distfe.example.com/index.html" ]] \
  || fail_msg "rollback of git-backed frontend wrongly flattened dist/index.html into site root"
assert_eq "dist-v1-ok" "$(cat "${WWW_ROOT}/distfe.example.com/dist/index.html")" \
  "rollback restored dist/index.html content"

# 16c. PM2 site with both .env.production and server .env: backup -> tamper -> rollback must preserve server .env
mkdir -p "${WWW_ROOT}/pm2env.example.com"
printf '{"name":"pm2env","scripts":{"start":"node index.js"}}\n' > "${WWW_ROOT}/pm2env.example.com/package.json"
printf 'API_SECRET=from_repo_env_production\n' > "${WWW_ROOT}/pm2env.example.com/.env.production"
printf 'API_SECRET=live_server_env_override\n' > "${WWW_ROOT}/pm2env.example.com/.env"
write_site_type_file "pm2env.example.com" "pm2"
printf '3091\n' > "$(site_pm2_port_file "pm2env.example.com")"
gen_caddy_pm2 "pm2env.example.com" "3091"
_caddy_backup_commit
(
  reset_menu_deploy_state
  parse_args --domain=pm2env.example.com --note=pm2-env-snap --yes
  cmd_backup >/dev/null
) || fail_msg "cmd_backup pm2env.example.com failed"
printf 'API_SECRET=tampered_env\n' > "${WWW_ROOT}/pm2env.example.com/.env"
(
  reset_menu_deploy_state
  _pm2_devops_bash_c() { return 0; }
  _pm2_wait_app_online() { return 0; }
  pm2_deploy_site() { return 0; }
  parse_args --domain=pm2env.example.com --yes
  cmd_rollback >/dev/null 2>&1
) || fail_msg "cmd_rollback pm2env.example.com failed"
assert_eq "API_SECRET=live_server_env_override" "$(cat "${WWW_ROOT}/pm2env.example.com/.env")" \
  "PM2 rollback must preserve snapshot .env without overwriting from .env.production"
rm -f "$(site_pm2_port_file "pm2env.example.com")"

# ─── 17. logs --domain=... --source=all --lines=15 & restart --domain=... ───
mkdir -p "${DATA_DIR}/logs/lv.example.com" "${DATA_DIR}/logs/caddy"
printf '[2026-12-21 12:00:00] deploy_marker_line_lv\n' > "${DATA_DIR}/logs/lv.example.com/2026-12-21.log"
printf '[2026-12-21 12:01:00] production.ERROR: laravel_app_marker_line\n' > "${WWW_ROOT}/lv.example.com/storage/logs/laravel-2026-12-21.log"
printf '[2026-12-21 12:02:00] horizon_worker_marker_line\n' > "${WWW_ROOT}/lv.example.com/storage/logs/horizon.log"
printf '2026/12/21 12:03:00 caddy_access_marker_line lv.example.com\n' > "${DATA_DIR}/logs/caddy/lv.example.com.log"

logs_out="$(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=lv.example.com --source=all --lines=15
  cmd_logs
)" || fail_msg "cmd_logs --source=all --lines=15 failed"
[[ "$logs_out" == *"deploy_marker_line_lv"* ]] || fail_msg "cmd_logs missing deploy log content"
[[ "$logs_out" == *"laravel_app_marker_line"* ]] || fail_msg "cmd_logs missing laravel app log content"
[[ "$logs_out" == *"horizon_worker_marker_line"* ]] || fail_msg "cmd_logs missing horizon log content"
[[ "$logs_out" == *"caddy_access_marker_line"* ]] || fail_msg "cmd_logs missing caddy log content"

assert_fail "cmd_logs rejects path traversal domain" bash -c '
  export DEPLOY_HELP_ONLY=1 DATA_DIR="'"${DATA_DIR}"'" WWW_ROOT="'"${WWW_ROOT}"'" NGINX_CONF="'"${NGINX_CONF}"'" CADDY_SITES="'"${CADDY_SITES}"'" SSL_DIR="'"${SSL_DIR}"'"
  . "'"${ROOT}"'/lib/common.sh"
  . "'"${ROOT}"'/lib/deploy/tools.sh"
  . "'"${ROOT}"'/lib/deploy/nginx.sh"
  . "'"${ROOT}"'/lib/deploy/pm2.sh"
  . "'"${ROOT}"'/lib/deploy/spring.sh"
  . "'"${ROOT}"'/lib/deploy/webhook.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-add.sh"
  . "'"${ROOT}"'/lib/deploy/cmd-ops.sh"
  parse_args --domain=../etc/passwd --lines=10
  cmd_logs
' >/dev/null 2>&1

# Test cmd_restart on frontend, laravel, spring, and error code propagation
(
  reset_menu_deploy_state
  container_ok() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { echo "reloaded-fe" > "${TEST_BASE}/restart-fe.marker"; return 0; }
  parse_args --domain=fe.example.com
  cmd_restart >/dev/null
) || fail_msg "cmd_restart frontend failed"
[[ -f "${TEST_BASE}/restart-fe.marker" ]] || fail_msg "cmd_restart frontend did not reload Caddy"

(
  reset_menu_deploy_state
  container_ok() { [[ "$1" == "lnmp-php" ]]; }
  caddy_validate() { return 0; }
  caddy_reload() { echo "reloaded-$1" > "${TEST_BASE}/restart-lv.marker"; return 0; }
  parse_args --domain=lv.example.com
  cmd_restart >/dev/null
) || fail_msg "cmd_restart laravel failed"
assert_eq "reloaded-lnmp-php" "$(cat "${TEST_BASE}/restart-lv.marker")" "cmd_restart laravel reloaded FrankenPHP"

(
  reset_menu_deploy_state
  container_ok() { return 0; }
  docker() {
    case "${1:-}" in
      inspect)
        if [[ "$*" == *"lnmp.site"* ]]; then echo "sp.example.com"; else echo "running"; fi
        return 0
        ;;
      restart)
        echo "restarted-$2" > "${TEST_BASE}/restart-sp.marker"
        return 0
        ;;
    esac
    return 0
  }
  _spring_wait_ready() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  parse_args --domain=sp.example.com
  cmd_restart >/dev/null
) || fail_msg "cmd_restart spring failed"
assert_eq "restarted-lnmp-spring-sp_dot_example_dot_com" "$(cat "${TEST_BASE}/restart-sp.marker")" \
  "cmd_restart spring restarted container"

(
  reset_menu_deploy_state
  container_ok() { return 0; }
  _pm2_devops_bash_c() {
    if [[ "$1" == *"pm2 describe"* ]]; then
      return 0
    fi
    if [[ "$1" == *"pm2 reload"* ]]; then
      echo "reloaded-pm2" > "${TEST_BASE}/restart-pm2.marker"
      return 0
    fi
    return 0
  }
  _pm2_wait_app_online() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  parse_args --domain=pm2c.example.com
  cmd_restart >/dev/null
) || fail_msg "cmd_restart pm2 failed"
assert_eq "reloaded-pm2" "$(cat "${TEST_BASE}/restart-pm2.marker")" \
  "cmd_restart pm2 reloaded process"

if (
  reset_menu_deploy_state
  container_ok() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 1; }
  parse_args --domain=fe.example.com
  cmd_restart >/dev/null 2>&1
); then
  fail_msg "cmd_restart must propagate non-zero exit code when caddy_reload fails"
fi
[[ ! -f "$(_webhook_lock_file "fe.example.com")" ]] \
  || fail_msg "cmd_restart must release site lock even when restart fails"

# ─── 18. Direct CLI subprocess --json purity (special-char DATA_DIR, non-TTY) & non-root guard ───
cli_special_dir="${TEST_BASE}/cli \"quote\" \\dir"
mkdir -p "${cli_special_dir}/caddy/sites" "${cli_special_dir}/nginx/conf.d" "${cli_special_dir}/www/cli.example.com"
printf '<h1>ok</h1>\n' > "${cli_special_dir}/www/cli.example.com/index.html"
printf 'frontend\n' > "${cli_special_dir}/nginx/conf.d/cli.example.com.site-type"
printf 'cli.example.com {\n\trespond "ok" 200\n}\n' > "${cli_special_dir}/caddy/sites/cli.example.com.caddy"
chmod 600 "${cli_special_dir}/caddy/sites/cli.example.com.caddy"

cli_list_json="$(
  LNMP_FORCE_NO_TTY=1 \
  LNMP_DATA_DIR="$cli_special_dir" \
  LNMP_CONF_FILE="${TEST_BASE}/no-such-env.conf" \
  LNMP_SECRETS_FILE="${TEST_BASE}/no-such-secrets.conf" \
  "$BASH" "${ROOT}/deploy-site.sh" list --json </dev/null
)" || fail_msg "direct CLI deploy-site.sh list --json failed"
printf '%s\n' "$cli_list_json" | python3 -m json.tool >/dev/null \
  || fail_msg "direct CLI deploy-site.sh list --json produced invalid JSON"

cli_status_json="$(
  LNMP_FORCE_NO_TTY=1 \
  LNMP_DATA_DIR="$cli_special_dir" \
  LNMP_CONF_FILE="${TEST_BASE}/no-such-env.conf" \
  LNMP_SECRETS_FILE="${TEST_BASE}/no-such-secrets.conf" \
  "$BASH" "${ROOT}/deploy-site.sh" status --all --json </dev/null
)" || true
printf '%s\n' "$cli_status_json" | python3 -m json.tool >/dev/null \
  || fail_msg "direct CLI deploy-site.sh status --all --json produced invalid JSON"

cli_doc_fix_json="$(
  LNMP_FORCE_NO_TTY=1 \
  LNMP_DATA_DIR="$cli_special_dir" \
  LNMP_CONF_FILE="${TEST_BASE}/no-such-env.conf" \
  LNMP_SECRETS_FILE="${TEST_BASE}/no-such-secrets.conf" \
  "${ROOT}/deploy-site.sh" doctor --fix --json </dev/null 2>"${TEST_BASE}/cli-doc-fix.err"
)" || fail_msg "direct shebang ./deploy-site.sh doctor --fix --json failed"
[[ ! -s "${TEST_BASE}/cli-doc-fix.err" ]] \
  || fail_msg "direct shebang ./deploy-site.sh doctor --fix --json emitted stderr: $(cat "${TEST_BASE}/cli-doc-fix.err")"
printf '%s\n' "$cli_doc_fix_json" | python3 -m json.tool >/dev/null \
  || fail_msg "direct CLI deploy-site.sh doctor --fix --json produced invalid JSON"

# Verify BSD/GNU setgid octal detection & direct shebang port-conflict scan under #!/bin/bash (Bash 3.2 on macOS)
sgid_probe_dir="${TEST_BASE}/sgid_probe"
mkdir -p "$sgid_probe_dir"
if chmod 2775 "$sgid_probe_dir" 2>/dev/null; then
  sgid_got="$(_doctor_mode_octal "$sgid_probe_dir")"
  [[ "$sgid_got" = "2775" || "$sgid_got" = "775" ]] \
    || fail_msg "_doctor_mode_octal returned unexpected mode '${sgid_got}'"
  if [[ "$(stat -c '%a' "$sgid_probe_dir" 2>/dev/null || stat -f '%Mp%Lp' "$sgid_probe_dir" 2>/dev/null)" == *2775 ]]; then
    assert_eq "2775" "$sgid_got" "_doctor_mode_octal must preserve high setgid bit 2 on BSD/macOS and Linux"
  fi
fi

printf '3199\n' > "${cli_special_dir}/nginx/conf.d/p1.example.com.pm2-port"
printf '3199\n' > "${cli_special_dir}/nginx/conf.d/p2.example.com.spring-port"
cli_conflict_rc=0
cli_conflict_json="$(
  LNMP_FORCE_NO_TTY=1 \
  LNMP_DATA_DIR="$cli_special_dir" \
  LNMP_CONF_FILE="${TEST_BASE}/no-such-env.conf" \
  LNMP_SECRETS_FILE="${TEST_BASE}/no-such-secrets.conf" \
  "${ROOT}/deploy-site.sh" doctor --json </dev/null 2>"${TEST_BASE}/cli-conflict.err"
)" || cli_conflict_rc=$?
[[ "$cli_conflict_rc" -ne 0 ]] || fail_msg "direct shebang ./deploy-site.sh doctor --json must exit non-zero on port conflict"
[[ ! -s "${TEST_BASE}/cli-conflict.err" ]] \
  || fail_msg "direct shebang ./deploy-site.sh doctor --json emitted stderr: $(cat "${TEST_BASE}/cli-conflict.err")"
python3 - "$cli_conflict_json" <<'PY' || fail_msg "direct shebang port_conflict:3199 check failed"
import json, sys
d = json.loads(sys.argv[1])
assert any(c["id"] == "port_conflict:3199" and c["status"] == "fail" for c in d["checks"]), d
PY

if [[ "$(id -u)" -ne 0 ]]; then
  assert_fail "mutating deploy-site.sh add still rejects non-root" \
    "$BASH" "${ROOT}/deploy-site.sh" add --domain=cli.example.com --yes
fi

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "deploy regressions ok"
