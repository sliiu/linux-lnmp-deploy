#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASE="${TMPDIR:-/tmp}/lnmp-deploy-regressions-$$"
rm -rf "$TEST_BASE"
mkdir -p "$TEST_BASE"
trap 'rm -rf "$TEST_BASE"' EXIT

export LNMP_FORCE_NO_TTY=1
export LNMP_WEBHOOK_SYSTEMD_UNIT="${TEST_BASE}/no-such-webhook.service"
ISOLATED_BIN="${TEST_BASE}/isolated-bin"
mkdir -p "$ISOLATED_BIN"
ISOLATED_CRONTAB_FILE="${TEST_BASE}/isolated.crontab"
: > "$ISOLATED_CRONTAB_FILE"
cat > "${ISOLATED_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "${ISOLATED_BIN}/crontab" <<EOF
#!/usr/bin/env bash
while [[ "\$#" -gt 0 ]]; do
  case "\$1" in
    -u) shift 2 ;;
    -l) cat "${ISOLATED_CRONTAB_FILE}" 2>/dev/null || true; exit 0 ;;
    -r) : > "${ISOLATED_CRONTAB_FILE}"; exit 0 ;;
    -)  cat > "${ISOLATED_CRONTAB_FILE}"; exit 0 ;;
    *)  cat "\$1" > "${ISOLATED_CRONTAB_FILE}"; exit 0 ;;
  esac
done
exit 0
EOF
cat > "${ISOLATED_BIN}/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "${ISOLATED_BIN}/journalctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "${ISOLATED_BIN}/supervisorctl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "${ISOLATED_BIN}/docker" "${ISOLATED_BIN}/crontab" "${ISOLATED_BIN}/systemctl" \
         "${ISOLATED_BIN}/journalctl" "${ISOLATED_BIN}/supervisorctl"
export PATH="${ISOLATED_BIN}:${PATH}"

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
  [[ -f "${SSL_DIR}/$1/fullchain.cer" ]] || : > "${SSL_DIR}/$1/fullchain.cer"
  [[ -f "${SSL_DIR}/$1/$1.key" ]] || : > "${SSL_DIR}/$1/$1.key"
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

# 15b. Regression: active dockerd where `docker inspect` prints '\n' to stdout before exiting 1 on missing container
sp_missing_state="$(
  docker() {
    if [[ "${1:-}" = "inspect" ]]; then
      printf '\n'
      printf 'Error: No such object: %s\n' "${*: -1}" >&2
      return 1
    fi
    return 0
  }
  spring_container_state "sp.example.com"
)"
assert_eq "missing" "$sp_missing_state" \
  "spring_container_state must strip empty newline from failed docker inspect and return clean 'missing'"

doc_sp_missing_rc=0
doc_sp_missing_json="$(
  reset_menu_deploy_state
  docker() {
    case "${1:-}" in
      info) return 0 ;;
      inspect) printf '\n'; return 1 ;;
    esac
    return 1
  }
  parse_args --domain=sp.example.com --json
  cmd_doctor
)" || doc_sp_missing_rc=$?
[[ "$doc_sp_missing_rc" -ne 0 ]] || fail_msg "doctor must fail when dockerd is up and spring container is missing"
python3 - "$doc_sp_missing_json" <<'PY' || fail_msg "spring_runtime detail must report clean 'missing' without leading newline"
import json, sys
rep = json.loads(sys.argv[1])
by_id = {c["id"]: c for c in rep["checks"]}
chk = by_id["spring_runtime:sp.example.com"]
assert chk["status"] == "fail", chk
assert chk["detail"] == "lnmp-spring-sp_dot_example_dot_com 当前状态: missing", repr(chk["detail"])
PY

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
  container_ok() { return 1; }
  ensure_pm2_runtime() { return 0; }
  _pm2_devops_bash_c() { return 0; }
  _pm2_wait_app_online() { return 0; }
  parse_args --domain=pm2env.example.com --yes
  cmd_rollback >/dev/null 2>&1
) || fail_msg "cmd_rollback pm2env.example.com failed"
assert_eq "API_SECRET=live_server_env_override" "$(cat "${WWW_ROOT}/pm2env.example.com/.env")" \
  "PM2 rollback must preserve snapshot .env without overwriting from .env.production"
if (
  reset_menu_deploy_state
  LNMP_FORCE_NO_TTY=0
  interactive_tty_ok() { return 0; }
  _webhook_restore_backup() { return 1; }
  parse_args --domain=pm2env.example.com --yes
  cmd_rollback >/dev/null 2>&1
); then
  fail_msg "CLI cmd_rollback must exit non-zero on failure even when an interactive TTY is present"
fi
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

# ─── 19. Live-site migration & P0 residual fixes (#49 / #52) ───

# 19a. [P0-2] Root frontend & Frontend Release Webhook issue_ssl / cmd_ssl must NOT fall back to /dist
mkdir -p "${WWW_ROOT}/rootfe.example.com" "${WWW_ROOT}/relfe.example.com"
printf '<h1>root-spa</h1>\n' > "${WWW_ROOT}/rootfe.example.com/index.html"
write_site_type_file "rootfe.example.com" "frontend"
gen_caddy_frontend "rootfe.example.com" ""
_caddy_backup_commit

write_site_type_file "relfe.example.com" "frontend"
cat > "$(site_webhook_file "relfe.example.com")" <<'EOF'
enabled=1
mode=release
git_repo='git@github.com:org/relfe.git'
release_name='relfe'
secret='relsecret'
incremental=0
EOF
chmod 640 "$(site_webhook_file "relfe.example.com")"
gen_caddy_frontend "relfe.example.com" ""
_caddy_backup_commit

(
  _ssl_validate_dns_ready() { return 0; }
  wait_container_running() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  issue_ssl "rootfe.example.com" "frontend" "webroot" "" "" >/dev/null
  reset_menu_deploy_state
  parse_args --domain=rootfe.example.com --dns=webroot --skip-dns-check --yes
  cmd_ssl >/dev/null
  issue_ssl "relfe.example.com" "frontend" "webroot" "" "" >/dev/null
  reset_menu_deploy_state
  parse_args --domain=relfe.example.com --dns=webroot --skip-dns-check --yes
  cmd_ssl >/dev/null
) || fail_msg "issue_ssl / cmd_ssl on root-level or release frontend failed"

grep -Fq "root * ${CONTAINER_WWW}/rootfe.example.com" "$(site_caddy_file "rootfe.example.com")" \
  || fail_msg "rootfe.example.com .caddy missing site root after issue_ssl"
if grep -Fq "/rootfe.example.com/dist" "$(site_caddy_file "rootfe.example.com")"; then
  fail_msg "issue_ssl wrongly rewrote root frontend rootfe.example.com to /dist"
fi
if grep -Fq "/relfe.example.com/dist" "$(site_caddy_file "relfe.example.com")"; then
  fail_msg "issue_ssl wrongly rewrote release webhook frontend relfe.example.com to /dist"
fi

# 19b. [P1-8] Custom --frontend-root=apps/web/dist & --frontend-root=. persistence across update/ssl/doctor/remove
mkdir -p "${WWW_ROOT}/monofe.example.com/apps/web/dist" "${WWW_ROOT}/dotfe.example.com/dist"
printf '<h1>monorepo-web</h1>\n' > "${WWW_ROOT}/monofe.example.com/apps/web/dist/index.html"
write_site_type_file "monofe.example.com" "frontend"
gen_caddy_frontend "monofe.example.com" "apps/web/dist"
_caddy_backup_commit

(
  reset_menu_deploy_state
  wait_container_running() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  parse_args --domain=monofe.example.com --frontend-root=apps/web/dist --yes
  cmd_update >/dev/null
) || fail_msg "cmd_update --frontend-root=apps/web/dist failed"

[[ -f "$(site_frontend_root_file "monofe.example.com")" ]] \
  || fail_msg "cmd_update did not persist monofe.example.com.frontend-root"
assert_eq "apps/web/dist" "$(tr -d '[:space:]' < "$(site_frontend_root_file "monofe.example.com")")" \
  "persisted .frontend-root content"
assert_eq "664" "$(_doctor_mode_octal "$(site_frontend_root_file "monofe.example.com")")" \
  "persisted .frontend-root mode should be 0664"

# Subsequent update and ssl WITHOUT --frontend-root must preserve apps/web/dist
(
  reset_menu_deploy_state
  _ssl_validate_dns_ready() { return 0; }
  wait_container_running() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  parse_args --domain=monofe.example.com --yes
  cmd_update >/dev/null
  reset_menu_deploy_state
  parse_args --domain=monofe.example.com --dns=webroot --skip-dns-check --yes
  cmd_ssl >/dev/null
) || fail_msg "subsequent update/ssl without --frontend-root failed on monofe.example.com"

assert_eq "apps/web/dist" "$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "monofe.example.com")" \
  "effective_frontend_subdir must read persisted .frontend-root"
grep -Fq "root * ${CONTAINER_WWW}/monofe.example.com/apps/web/dist" "$(site_caddy_file "monofe.example.com")" \
  || fail_msg "update/ssl without --frontend-root lost custom apps/web/dist root in .caddy"

# Explicit --frontend-root=. overrides sibling dist/ directory
printf '<h1>root-explicit</h1>\n' > "${WWW_ROOT}/dotfe.example.com/index.html"
printf '<h1>decoy-dist</h1>\n' > "${WWW_ROOT}/dotfe.example.com/dist/index.html"
write_site_type_file "dotfe.example.com" "frontend"
(
  reset_menu_deploy_state
  wait_container_running() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  parse_args --domain=dotfe.example.com --frontend-root=. --yes
  cmd_update >/dev/null
) || fail_msg "cmd_update --frontend-root=. failed"
assert_eq "." "$(tr -d '[:space:]' < "$(site_frontend_root_file "dotfe.example.com")")" \
  "explicit --frontend-root=. stored as '.'"
rm -f "${WWW_ROOT}/dotfe.example.com/index.html"
assert_eq "" "$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "dotfe.example.com")" \
  "persisted '.' must keep site root even when dist/index.html exists"

# cmd_remove cleans up .frontend-root
(
  reset_menu_deploy_state
  _devops_crontab() { return 0; }
  parse_args --domain=monofe.example.com --yes --purge-code
  cmd_remove >/dev/null 2>&1
) || fail_msg "cmd_remove monofe.example.com failed"
[[ ! -e "$(site_frontend_root_file "monofe.example.com")" ]] \
  || fail_msg "cmd_remove must delete .frontend-root metadata file"

# 19c. [P0-3] Non-root readonly CLI (list / status / doctor --json) with existing chmod 000 lnmp-secrets.conf
if [[ "$(id -u)" -ne 0 ]]; then
  unreadable_secrets="${TEST_BASE}/real-000-lnmp-secrets.conf"
  unreadable_env="${TEST_BASE}/real-000-lnmp-env.conf"
  printf 'MYSQL_ROOT_PWD=topsecret\nREDIS_PASSWORD=topsecret\n' > "$unreadable_secrets"
  printf 'LNMP_SERVICES="php,mysql,redis"\n' > "$unreadable_env"
  chmod 000 "$unreadable_secrets" "$unreadable_env"

  nr_list_out="$(
    LNMP_FORCE_NO_TTY=1 \
    LNMP_DATA_DIR="$cli_special_dir" \
    LNMP_CONF_FILE="$unreadable_env" \
    LNMP_SECRETS_FILE="$unreadable_secrets" \
    "${ROOT}/deploy-site.sh" list --json </dev/null 2>"${TEST_BASE}/nr-list.err"
  )" || fail_msg "non-root list --json crashed on chmod 000 lnmp-secrets.conf: $(cat "${TEST_BASE}/nr-list.err" 2>/dev/null || true)"
  [[ ! -s "${TEST_BASE}/nr-list.err" ]] || fail_msg "non-root list --json emitted stderr: $(cat "${TEST_BASE}/nr-list.err")"
  printf '%s\n' "$nr_list_out" | python3 -m json.tool >/dev/null || fail_msg "non-root list --json invalid JSON"

  nr_status_out="$(
    LNMP_FORCE_NO_TTY=1 \
    LNMP_DATA_DIR="$cli_special_dir" \
    LNMP_CONF_FILE="$unreadable_env" \
    LNMP_SECRETS_FILE="$unreadable_secrets" \
    "${ROOT}/deploy-site.sh" status --all --json </dev/null 2>"${TEST_BASE}/nr-status.err"
  )" || true
  [[ ! -s "${TEST_BASE}/nr-status.err" ]] || fail_msg "non-root status --json emitted stderr: $(cat "${TEST_BASE}/nr-status.err")"
  printf '%s\n' "$nr_status_out" | python3 -m json.tool >/dev/null || fail_msg "non-root status --json invalid JSON"

  # Remove intentional port conflict from section 18 so doctor --json exits 0 cleanly
  rm -f "${cli_special_dir}/nginx/conf.d/p1.example.com.pm2-port" "${cli_special_dir}/nginx/conf.d/p2.example.com.spring-port"
  nr_doc_out="$(
    LNMP_FORCE_NO_TTY=1 \
    LNMP_DATA_DIR="$cli_special_dir" \
    LNMP_CONF_FILE="$unreadable_env" \
    LNMP_SECRETS_FILE="$unreadable_secrets" \
    "${ROOT}/deploy-site.sh" doctor --json </dev/null 2>"${TEST_BASE}/nr-doc.err"
  )" || fail_msg "non-root doctor --json crashed on chmod 000 lnmp-secrets.conf: $(cat "${TEST_BASE}/nr-doc.err" 2>/dev/null || true)"
  [[ ! -s "${TEST_BASE}/nr-doc.err" ]] || fail_msg "non-root doctor --json emitted stderr: $(cat "${TEST_BASE}/nr-doc.err")"
  printf '%s\n' "$nr_doc_out" | python3 -m json.tool >/dev/null || fail_msg "non-root doctor --json invalid JSON"

  chmod 600 "$unreadable_secrets" "$unreadable_env"
fi

# 19d. [P1-6] doctor --fix recursive logs/deploy-history/backups + ordinary meta + legacy .caddy + legacy crontab migration
mig_dir="${TEST_BASE}/mig-sandbox"
mkdir -p "${mig_dir}/www/oldfe.example.com/apps/portal/dist" \
         "${mig_dir}/www/plainfe.example.com/dist" \
         "${mig_dir}/www/lvold.example.com/public" \
         "${mig_dir}/www/lvold.example.com/storage/logs" \
         "${mig_dir}/www/lvold.example.com/bootstrap/cache" \
         "${mig_dir}/nginx/conf.d" \
         "${mig_dir}/caddy/sites" \
         "${mig_dir}/ssl/oldfe.example.com" \
         "${mig_dir}/logs/oldfe.example.com" \
         "${mig_dir}/deploy-history/oldfe.example.com/20250101000000_v1" \
         "${mig_dir}/backups/oldfe.example.com/update-20250101000000" \
         "${mig_dir}/webhook"

printf '<h1>portal</h1>\n' > "${mig_dir}/www/oldfe.example.com/apps/portal/dist/index.html"
printf '<h1>plain</h1>\n' > "${mig_dir}/www/plainfe.example.com/dist/index.html"
printf '<?php echo 1;\n' > "${mig_dir}/www/lvold.example.com/public/index.php"
printf '<?php\n' > "${mig_dir}/www/lvold.example.com/artisan"
printf 'APP_KEY=base64:dGVzdA==\n' > "${mig_dir}/www/lvold.example.com/.env"
chmod 2775 "${mig_dir}/www/lvold.example.com/storage" "${mig_dir}/www/lvold.example.com/bootstrap/cache" 2>/dev/null \
  || chmod 775 "${mig_dir}/www/lvold.example.com/storage" "${mig_dir}/www/lvold.example.com/bootstrap/cache"

openssl req -x509 -nodes -days 60 -newkey rsa:2048 \
  -keyout "${mig_dir}/ssl/oldfe.example.com/oldfe.example.com.key" \
  -out "${mig_dir}/ssl/oldfe.example.com/fullchain.cer" \
  -subj "/CN=oldfe.example.com" >/dev/null 2>&1
chmod 640 "${mig_dir}/ssl/oldfe.example.com/oldfe.example.com.key"

# Drifted historical logs subdir (0755) + .log (0644), deploy-history (0755/0644), backups (0755)
printf 'old log line\n' > "${mig_dir}/logs/oldfe.example.com/2025-01-01.log"
chmod 2770 "${mig_dir}/logs" 2>/dev/null || chmod 770 "${mig_dir}/logs"
chmod 755 "${mig_dir}/logs/oldfe.example.com"
chmod 644 "${mig_dir}/logs/oldfe.example.com/2025-01-01.log"

printf '123\n' > "${mig_dir}/deploy-history/oldfe.example.com/.deploy.lock"
: > "${mig_dir}/deploy-history/oldfe.example.com/.deploy.flock"
printf '20250101000000|v1|release|%s/deploy-history/oldfe.example.com/20250101000000_v1\n' "$mig_dir" \
  > "${mig_dir}/deploy-history/oldfe.example.com/history.tsv"
chmod 700 "${mig_dir}/deploy-history" "${mig_dir}/backups"
chmod 755 "${mig_dir}/deploy-history/oldfe.example.com" \
          "${mig_dir}/deploy-history/oldfe.example.com/20250101000000_v1" \
          "${mig_dir}/backups/oldfe.example.com" \
          "${mig_dir}/backups/oldfe.example.com/update-20250101000000"
chmod 644 "${mig_dir}/deploy-history/oldfe.example.com/.deploy.lock" \
          "${mig_dir}/deploy-history/oldfe.example.com/.deploy.flock" \
          "${mig_dir}/deploy-history/oldfe.example.com/history.tsv"

# Ordinary metadata at 0644 WHILE .webhook is already 0640 and .caddy is already 0664 (previously skipped!)
chmod 2775 "${mig_dir}/nginx/conf.d" "${mig_dir}/caddy/sites" 2>/dev/null \
  || chmod 775 "${mig_dir}/nginx/conf.d" "${mig_dir}/caddy/sites"
printf 'frontend\n' > "${mig_dir}/nginx/conf.d/oldfe.example.com.site-type"
printf 'frontend\n' > "${mig_dir}/nginx/conf.d/plainfe.example.com.site-type"
printf 'laravel\n' > "${mig_dir}/nginx/conf.d/lvold.example.com.site-type"
printf 'enabled_at=2025-01-01\n' > "${mig_dir}/nginx/conf.d/oldfe.example.com.maintenance"
chmod 644 "${mig_dir}/nginx/conf.d/oldfe.example.com.site-type" \
          "${mig_dir}/nginx/conf.d/plainfe.example.com.site-type" \
          "${mig_dir}/nginx/conf.d/lvold.example.com.site-type" \
          "${mig_dir}/nginx/conf.d/oldfe.example.com.maintenance"
printf 'enabled=1\nmode=tag\ngit_repo=git@github.com:org/lv.git\nsecret=s\n' > "${mig_dir}/nginx/conf.d/lvold.example.com.webhook"
chmod 640 "${mig_dir}/nginx/conf.d/lvold.example.com.webhook"

printf 'WEBHOOK_PORT=9080\nWEBHOOK_PATH=/hooks\nWEBHOOK_PUBLIC_MODE=local\n' > "${mig_dir}/webhook/listener.env"
chmod 640 "${mig_dir}/webhook/listener.env"

# 1) Legacy standalone webhook .caddy WITHOUT # lnmp-standalone-webhook-proxy header and WITHOUT www/oldhook.example.com
cat > "${mig_dir}/caddy/sites/oldhook.example.com.caddy" <<'EOF'
oldhook.example.com {
	@deploy_site_webhook path /hooks /hooks/*
	handle @deploy_site_webhook {
		reverse_proxy 172.17.0.1:9080
	}
	respond 404
}
EOF
chmod 664 "${mig_dir}/caddy/sites/oldhook.example.com.caddy"

# 2) Legacy frontend .caddy WITH top-level try_files + @deploy_site_webhook + maintenance + local tls (no .tls-mode file!) + custom subdir
cat > "${mig_dir}/caddy/sites/oldfe.example.com.caddy" <<EOF
oldfe.example.com {
	# deploy-site webhook-proxy BEGIN
	@deploy_site_webhook path /hooks /hooks/*
	handle @deploy_site_webhook {
		reverse_proxy 172.17.0.1:9080
	}
	# deploy-site webhook-proxy END
	# deploy-site maintenance BEGIN
	@lnmp_maintenance {
		not path /.well-known/acme-challenge/*
		not path /hooks /hooks/*
	}
	handle @lnmp_maintenance {
		respond "maint" 503
	}
	# deploy-site maintenance END
	tls /ssl/oldfe.example.com/fullchain.cer /ssl/oldfe.example.com/oldfe.example.com.key
	header X-Frame-Options SAMEORIGIN
	root * ${mig_dir}/www/oldfe.example.com/apps/portal/dist
	encode zstd gzip
	try_files {path} {path}.html {path}/index.html /index.html
	file_server
}
EOF
chmod 664 "${mig_dir}/caddy/sites/oldfe.example.com.caddy"

# 3) Legacy frontend .caddy WITH top-level try_files WITHOUT @deploy_site_webhook (should be warn, not fail)
cat > "${mig_dir}/caddy/sites/plainfe.example.com.caddy" <<EOF
plainfe.example.com {
	header X-Frame-Options SAMEORIGIN
	root * ${mig_dir}/www/plainfe.example.com/dist
	try_files {path} /index.html
	file_server
}
EOF
chmod 664 "${mig_dir}/caddy/sites/plainfe.example.com.caddy"

cat > "${mig_dir}/caddy/sites/lvold.example.com.caddy" <<EOF
lvold.example.com {
	handle {
		root * ${mig_dir}/www/lvold.example.com/public
		php_server
	}
}
EOF
chmod 664 "${mig_dir}/caddy/sites/lvold.example.com.caddy"

mock_cron_file="${TEST_BASE}/mock-devops.crontab"
cat > "$mock_cron_file" <<EOF
* * * * * docker exec -u 1000:1000 lnmp-php php ${mig_dir}/www/lvold.example.com/artisan schedule:run >> ${mig_dir}/www/lvold.example.com/storage/logs/cron.log 2>&1
EOF

mig_detect_rc=0
mig_detect_json="$(
  DATA_DIR="$mig_dir"
  CONTAINER_WWW="${mig_dir}/www"
  WWW_ROOT="${mig_dir}/www"
  NGINX_CONF="${mig_dir}/nginx/conf.d"
  CADDY_SITES="${mig_dir}/caddy/sites"
  SSL_DIR="${mig_dir}/ssl"
  WEBHOOK_DIR="${mig_dir}/webhook"
  WEBHOOK_HISTORY_DIR="${mig_dir}/deploy-history"
  WEBHOOK_LISTENER_ENV="${mig_dir}/webhook/listener.env"
  container_ok() { return 1; }
  _devops_crontab() {
    if [[ "${1:-}" = "-l" ]]; then cat "$mock_cron_file"; else cat > "$mock_cron_file"; fi
  }
  reset_menu_deploy_state
  parse_args --json
  cmd_doctor
)" || mig_detect_rc=$?
[[ "$mig_detect_rc" -ne 0 ]] || fail_msg "doctor must fail when legacy top-level try_files coexists with @deploy_site_webhook"

python3 - "$mig_detect_json" <<'PY' || fail_msg "doctor migration detection assertions failed"
import json, sys
rep = json.loads(sys.argv[1])
by_id = {c["id"]: c for c in rep["checks"]}
assert by_id["perms_logs_tree"]["status"] == "warn", by_id.get("perms_logs_tree")
assert by_id["perms_history_backups_tree"]["status"] == "warn", by_id.get("perms_history_backups_tree")
assert by_id["perms_site_meta"]["status"] == "warn", by_id.get("perms_site_meta")
assert by_id["legacy_webhook_caddy:oldhook.example.com"]["status"] == "warn", by_id.get("legacy_webhook_caddy:oldhook.example.com")
assert "frontend_index:oldhook.example.com" not in by_id, by_id
assert "orphan_caddy:oldhook.example.com" not in by_id, by_id
assert by_id["caddy_legacy_try_files:oldfe.example.com"]["status"] == "fail", by_id.get("caddy_legacy_try_files:oldfe.example.com")
assert by_id["caddy_legacy_try_files:plainfe.example.com"]["status"] == "warn", by_id.get("caddy_legacy_try_files:plainfe.example.com")
assert by_id["laravel_legacy_crontab"]["status"] == "warn", by_id.get("laravel_legacy_crontab")
PY

# Verify rollback protection when caddy_validate fails during legacy frontend .caddy migration
snap_oldfe_before="$(cat "${mig_dir}/caddy/sites/oldfe.example.com.caddy")"
(
  DATA_DIR="$mig_dir"
  CONTAINER_WWW="${mig_dir}/www"
  WWW_ROOT="${mig_dir}/www"
  NGINX_CONF="${mig_dir}/nginx/conf.d"
  CADDY_SITES="${mig_dir}/caddy/sites"
  SSL_DIR="${mig_dir}/ssl"
  WEBHOOK_DIR="${mig_dir}/webhook"
  WEBHOOK_HISTORY_DIR="${mig_dir}/deploy-history"
  WEBHOOK_LISTENER_ENV="${mig_dir}/webhook/listener.env"
  container_ok() { return 0; }
  caddy_validate() { return 1; }
  _devops_crontab() {
    if [[ "${1:-}" = "-l" ]]; then cat "$mock_cron_file"; else cat > "$mock_cron_file"; fi
  }
  reset_menu_deploy_state
  parse_args --domain=oldfe.example.com --fix --json
  cmd_doctor >/dev/null || true
)
assert_eq "$snap_oldfe_before" "$(cat "${mig_dir}/caddy/sites/oldfe.example.com.caddy")" \
  "failed caddy_validate during doctor --fix must roll back oldfe.example.com.caddy"
[[ ! -e "${mig_dir}/nginx/conf.d/oldfe.example.com.tls-mode" ]] \
  || fail_msg "failed caddy_validate rollback must clean up newly created .tls-mode"

# Re-seed permission drift after the single-domain rollback check so full doctor --fix exercises all 7 self-heals
chmod 755 "${mig_dir}/logs/oldfe.example.com" \
          "${mig_dir}/deploy-history/oldfe.example.com" \
          "${mig_dir}/backups/oldfe.example.com"
chmod 644 "${mig_dir}/logs/oldfe.example.com/2025-01-01.log" \
          "${mig_dir}/deploy-history/oldfe.example.com/.deploy.flock" \
          "${mig_dir}/deploy-history/oldfe.example.com/history.tsv" \
          "${mig_dir}/nginx/conf.d/oldfe.example.com.site-type"

# Now run full doctor --fix --json and verify complete migration + idempotency
mig_fix_json="$(
  DATA_DIR="$mig_dir"
  CONTAINER_WWW="${mig_dir}/www"
  WWW_ROOT="${mig_dir}/www"
  NGINX_CONF="${mig_dir}/nginx/conf.d"
  CADDY_SITES="${mig_dir}/caddy/sites"
  SSL_DIR="${mig_dir}/ssl"
  WEBHOOK_DIR="${mig_dir}/webhook"
  WEBHOOK_HISTORY_DIR="${mig_dir}/deploy-history"
  WEBHOOK_LISTENER_ENV="${mig_dir}/webhook/listener.env"
  container_ok() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  _devops_crontab() {
    if [[ "${1:-}" = "-l" ]]; then cat "$mock_cron_file"; else cat > "$mock_cron_file"; fi
  }
  reset_menu_deploy_state
  parse_args --fix --json
  cmd_doctor
)" || fail_msg "doctor --fix --json on legacy migration sandbox failed"

mig_recheck_json="$(
  DATA_DIR="$mig_dir"
  CONTAINER_WWW="${mig_dir}/www"
  WWW_ROOT="${mig_dir}/www"
  NGINX_CONF="${mig_dir}/nginx/conf.d"
  CADDY_SITES="${mig_dir}/caddy/sites"
  SSL_DIR="${mig_dir}/ssl"
  WEBHOOK_DIR="${mig_dir}/webhook"
  WEBHOOK_HISTORY_DIR="${mig_dir}/deploy-history"
  WEBHOOK_LISTENER_ENV="${mig_dir}/webhook/listener.env"
  container_ok() { return 0; }
  caddy_validate() { return 0; }
  _devops_crontab() {
    if [[ "${1:-}" = "-l" ]]; then cat "$mock_cron_file"; else cat > "$mock_cron_file"; fi
  }
  reset_menu_deploy_state
  parse_args --json
  cmd_doctor
)" || fail_msg "doctor --json recheck on legacy migration sandbox failed"

python3 - "$mig_fix_json" "$mig_recheck_json" <<'PY' || fail_msg "doctor --fix migration & idempotency assertions failed"
import json, sys
fixed_rep = json.loads(sys.argv[1])
recheck_rep = json.loads(sys.argv[2])
assert fixed_rep["fail"] == 0 and fixed_rep["fixed"] >= 6, fixed_rep
assert recheck_rep["fail"] == 0 and recheck_rep["fixed"] == 0 and recheck_rep["warn"] == 0, recheck_rep
PY

# Verify migrated artifacts in detail
assert_eq "664" "$(_doctor_mode_octal "${mig_dir}/nginx/conf.d/oldfe.example.com.site-type")" "ordinary .site-type migrated to 0664"
assert_eq "660" "$(_doctor_mode_octal "${mig_dir}/logs/oldfe.example.com/2025-01-01.log")" "historical .log migrated to 0660"
assert_eq "700" "$(_doctor_mode_octal "${mig_dir}/deploy-history/oldfe.example.com")" "deploy-history/<dom> migrated to 0700"
assert_eq "600" "$(_doctor_mode_octal "${mig_dir}/deploy-history/oldfe.example.com/.deploy.flock")" ".deploy.flock migrated to 0600"
assert_eq "600" "$(_doctor_mode_octal "${mig_dir}/deploy-history/oldfe.example.com/history.tsv")" "history.tsv migrated to 0600"
assert_eq "700" "$(_doctor_mode_octal "${mig_dir}/backups/oldfe.example.com/update-20250101000000")" "backups snapshot dir migrated to 0700"

grep -q '^# lnmp-standalone-webhook-proxy$' "${mig_dir}/caddy/sites/oldhook.example.com.caddy" \
  || fail_msg "oldhook.example.com.caddy missing # lnmp-standalone-webhook-proxy header after doctor --fix"

migrated_oldfe_cf="${mig_dir}/caddy/sites/oldfe.example.com.caddy"
! _doctor_caddy_has_toplevel_try_files "$migrated_oldfe_cf" \
  || fail_msg "migrated oldfe.example.com.caddy still has top-level try_files"
grep -Eq '^[[:space:]]*tls[[:space:]]+/ssl/oldfe\.example\.com/fullchain\.cer[[:space:]]+' "$migrated_oldfe_cf" \
  || fail_msg "migrated oldfe.example.com.caddy lost local tls /ssl/ directive"
grep -Fq "root * ${mig_dir}/www/oldfe.example.com/apps/portal/dist" "$migrated_oldfe_cf" \
  || fail_msg "migrated oldfe.example.com.caddy lost custom apps/portal/dist root"
assert_eq "apps/portal/dist" "$(tr -d '[:space:]' < "${mig_dir}/nginx/conf.d/oldfe.example.com.frontend-root")" \
  "migrated oldfe.example.com persisted custom .frontend-root"
grep -Fq "# deploy-site webhook-proxy BEGIN" "$migrated_oldfe_cf" \
  || fail_msg "migrated oldfe.example.com.caddy lost webhook-proxy block"
grep -Fq "# deploy-site maintenance BEGIN" "$migrated_oldfe_cf" \
  || fail_msg "migrated oldfe.example.com.caddy lost maintenance block"

migrated_cron="$(cat "$mock_cron_file")"
[[ "$migrated_cron" == *"sudo -n /usr/local/libexec/lnmp-docker exec -u 33:33 "* ]] \
  || fail_msg "migrated Laravel crontab must use runtime -u 33:33 via lnmp-docker exec: ${migrated_cron}"
[[ "$migrated_cron" == *"umask 0002; php artisan schedule:run"* ]] \
  || fail_msg "migrated Laravel crontab missing umask 0002"
[[ "$migrated_cron" == *">> \"${mig_dir}/www/lvold.example.com/storage/logs/cron.log\" 2>&1 # lnmp-site:lvold.example.com"* ]] \
  || fail_msg "migrated Laravel crontab missing quoted log path or # lnmp-site marker: ${migrated_cron}"

# 19e. [P1-7] Legacy PM2 process name (lnmp-oldpm2-example-com) smooth transition on cmd_restart without EADDRINUSE
mkdir -p "${WWW_ROOT}/oldpm2.example.com"
printf '{"name":"oldpm2","scripts":{"start":"node server.js"}}\n' > "${WWW_ROOT}/oldpm2.example.com/package.json"
write_site_type_file "oldpm2.example.com" "pm2"
printf '3095\n' > "$(site_pm2_port_file "oldpm2.example.com")"
gen_caddy_pm2 "oldpm2.example.com" "3095"
_caddy_backup_commit

pm2_order_log="${TEST_BASE}/pm2-restart-order.log"
: > "$pm2_order_log"
(
  reset_menu_deploy_state
  container_ok() { return 0; }
  caddy_validate() { return 0; }
  caddy_reload() { return 0; }
  _pm2_wait_app_online() { return 0; }
  _pm2_devops_bash_c() {
    local c="$1"
    if [[ "$c" == *"pm2 jlist"* ]]; then
      printf '[{"name":"lnmp-oldpm2-example-com","pm2_env":{"status":"online","pm_cwd":"%s"}}]\n' "${WWW_ROOT}/oldpm2.example.com"
      return 0
    fi
    if [[ "$c" == *"pm2 describe"* && "$c" == *"lnmp-oldpm2-example-com"* ]]; then
      return 0
    fi
    if [[ "$c" == *"pm2 describe"* && "$c" == *"lnmp-oldpm2_dot_example_dot_com"* ]]; then
      return 1
    fi
    if [[ "$c" == *"pm2 delete"* && "$c" == *"lnmp-oldpm2-example-com"* ]]; then
      echo "DELETE_LEGACY" >> "$pm2_order_log"
      return 0
    fi
    if [[ "$c" == *"pm2 start npm --name lnmp-oldpm2_dot_example_dot_com"* ]]; then
      echo "START_NEW" >> "$pm2_order_log"
      return 0
    fi
    if [[ "$c" == "pm2 save" ]]; then
      echo "SAVE" >> "$pm2_order_log"
      return 0
    fi
    return 0
  }
  parse_args --domain=oldpm2.example.com
  cmd_restart >/dev/null
) || fail_msg "cmd_restart on legacy-named PM2 site failed"

assert_eq $'DELETE_LEGACY\nSTART_NEW\nSAVE' "$(cat "$pm2_order_log")" \
  "cmd_restart must delete legacy PM2 process BEFORE starting new process name, then pm2 save"

# 19f. [P2] Horizon supervisor direct-write config alignment (stopasgroup/killasgroup) & two-line sudoers
grep -Fq "/usr/local/libexec/lnmp-docker *" "${ROOT}/lib/deploy/tools.sh" \
  && grep -Fq "/usr/local/libexec/lnmp-horizon *" "${ROOT}/lib/deploy/tools.sh" \
  || fail_msg "_install_lnmp_docker_helper must write both lnmp-docker and lnmp-horizon sudoers lines"

hz_check_conf="${TEST_BASE}/horizon-env.conf"
printf 'LNMP_DATA_DIR=%s\nCONTAINER_WWW=%s\nDEVOPS_USER=%s\n' "$DATA_DIR" "$CONTAINER_WWW" "$DEVOPS_USER" > "$hz_check_conf"
hz_written="${TEST_BASE}/lv.example.com-horizon.conf"
(
  horizon_supervisor_conf_path() { return 1; }
  horizon_supervisor_conf_write_path() { printf '%s' "$hz_written"; }
  supervisord_ready() { return 1; }
  if [[ "$(id -u)" -ne 0 ]]; then
    sudo() {
      # Capture stdin sent to lnmp-horizon write and also validate via lnmp-horizon --check
      cat > "$hz_written"
    }
  fi
  setup_horizon "lv.example.com" >/dev/null 2>&1
) || fail_msg "setup_horizon test invocation failed"

grep -Fq "command=docker exec -u 33:33 -w " "$hz_written" \
  || fail_msg "setup_horizon body must run Horizon worker as -u 33:33"
grep -Fq "stopasgroup=true" "$hz_written" || fail_msg "setup_horizon body missing stopasgroup=true"
grep -Fq "killasgroup=true" "$hz_written" || fail_msg "setup_horizon body missing killasgroup=true"
LNMP_CONF_FILE="$hz_check_conf" LNMP_HORIZON_TEST_UID="$(id -u "$DEVOPS_USER")" LNMP_HORIZON_TEST_GID="$(id -g "$DEVOPS_USER")" \
  "$BASH" "${ROOT}/scripts/lnmp-horizon" --check write "lv.example.com" < "$hz_written" \
  || fail_msg "setup_horizon generated config rejected by scripts/lnmp-horizon --check"

# 19g. Webhook systemd unit User=root legacy detection vs User=${DEVOPS_USER}
wh_legacy_unit="${TEST_BASE}/lnmp-deploy-webhook-legacy.service"
cat > "$wh_legacy_unit" <<EOF
[Service]
User=root
ExecStart=${ROOT}/deploy-site.sh webhook serve
EOF
wh_unit_doc_legacy="$(
  LNMP_WEBHOOK_SYSTEMD_UNIT="$wh_legacy_unit" OUTPUT_JSON=1 DOCTOR_JSON=1 DOCTOR_FIX=0 \
    cmd_doctor --json 2>/dev/null || true
)"
python3 - "$wh_unit_doc_legacy" <<'PY' || fail_msg "doctor must warn when legacy webhook systemd unit still uses User=root"
import json, sys
d = json.loads(sys.argv[1])
by_id = {c["id"]: c["status"] for c in d["checks"]}
assert by_id.get("webhook_systemd_user") == "warn", by_id
PY

# 19h. ensure_composer_in_lnmp_php delegates to _install_composer_in_php_container (no 404 sig URL, version matching & non-root guard)
dead_composer_sig="getcomposer.org""/installer.sig"
! grep -Fq "$dead_composer_sig" "${ROOT}/lib/deploy/tools.sh" \
  || fail_msg "lib/deploy/tools.sh still references dead 404 Composer signature URL"
! grep -Fq "$dead_composer_sig" "${ROOT}/lib/init/lnmp.sh" \
  || fail_msg "lib/init/lnmp.sh still references dead 404 Composer signature URL"

comp_reg_log="${TEST_BASE}/ensure-composer.log"
: > "$comp_reg_log"
(
  container_ok() { [[ "$1" = "lnmp-php" ]]; }
  MOCK_PHP_VER="8.5"
  MOCK_CUR_COMP_MAJOR="2"
  MOCK_HAS_COMP=1
  MOCK_AS_ROOT=0
  GH_PROXY="https://ghfast.top"

  id() {
    if [[ "$MOCK_AS_ROOT" -eq 1 && "${1:-}" = "-u" && $# -eq 1 ]]; then
      printf '0\n'
      return 0
    fi
    command id "$@"
  }
  _php_runtime_ver_in_container() { printf '%s' "$MOCK_PHP_VER"; }
  docker() {
    if [[ "${1:-}" = "exec" && "${2:-}" = "lnmp-php" ]]; then
      if [[ "${3:-}" = "sh" && "${4:-}" = "-c" && "${5:-}" == *"command -v composer"* ]]; then
        [[ "$MOCK_HAS_COMP" -eq 1 ]]
        return $?
      fi
      if [[ "${3:-}" = "composer" && "${4:-}" = "--version" ]]; then
        [[ "$MOCK_HAS_COMP" -eq 1 ]] || return 1
        printf 'Composer version %s.8.4 2025-01-01\n' "$MOCK_CUR_COMP_MAJOR"
        return 0
      fi
    fi
    return 1
  }
  _install_composer_in_php_container() {
    printf 'install:%s:%s:%s\n' "$1" "$2" "$3" >> "$comp_reg_log"
    MOCK_HAS_COMP=1
    MOCK_CUR_COMP_MAJOR="$2"
    return 0
  }

  # 1) Already has matching Composer 2.x -> no reinstall even when non-root
  ensure_composer_in_lnmp_php "lnmp-php"
  [[ ! -s "$comp_reg_log" ]] || exit 11

  # 2) Missing composer while non-root (webhook context) -> fails cleanly asking for root deploy-site.sh update
  MOCK_HAS_COMP=0
  if [[ "$(command id -u)" -ne 0 ]]; then
    if ( ensure_composer_in_lnmp_php "lnmp-php" ) >/dev/null 2>&1; then
      exit 12
    fi
  fi

  # 3) Missing composer as root -> delegates to _install_composer_in_php_container with want_major=2 and GH_PROXY
  MOCK_AS_ROOT=1
  ensure_composer_in_lnmp_php "lnmp-php" >/dev/null
  grep -qxF "install:lnmp-php:2:https://ghfast.top" "$comp_reg_log" || exit 13

  # 4) Legacy PHP < 7.2 with Composer 2.x -> reinstalls Composer 1.x via _install_composer_in_php_container
  MOCK_PHP_VER="7.1"
  MOCK_HAS_COMP=1
  MOCK_CUR_COMP_MAJOR="2"
  ensure_composer_in_lnmp_php "lnmp-php" >/dev/null
  grep -qxF "install:lnmp-php:1:https://ghfast.top" "$comp_reg_log" || exit 14
) || fail_msg "ensure_composer_in_lnmp_php regression check failed (rc=$?)"

# ─── 20. Permission audit regressions (P0-1, P1-2/3/4/5, P2-1/3/6/7/8/10/11/13/14/15) ───

# 20a. P1-2 + P2-3: runtime artisan/crontab use -u 33:33; key:generate/storage:link/composer use devops + COMPOSER_HOME
p20_exec_log="${TEST_BASE}/p20-docker-exec.log"
: > "$p20_exec_log"
(
  docker() {
    printf '%s\n' "$*" >> "$p20_exec_log"
    return 0
  }
  _install_lnmp_docker_helper() { return 0; }
  ensure_crontab() { return 0; }
  docker_php_artisan "lv.example.com" migrate --force
  docker_php_artisan_devops "lv.example.com" key:generate --force
  docker_composer_install_devops "lv.example.com" "lnmp-php"
  setup_crontab "lv.example.com" >/dev/null
) || fail_msg "P1-2/P2-3 helper invocation failed"

du_pair="$(id -u "$DEVOPS_USER"):$(id -g "$DEVOPS_USER")"
grep -Fq "exec -u 33:33 -w ${CONTAINER_WWW}/lv.example.com lnmp-php /bin/sh -c umask 0002; exec php artisan \"\$@\" artisan migrate --force" "$p20_exec_log" \
  || fail_msg "docker_php_artisan must execute runtime commands as -u 33:33"
grep -Fq "exec -u ${du_pair} -w ${CONTAINER_WWW}/lv.example.com lnmp-php /bin/sh -c umask 0002; exec php artisan \"\$@\" artisan key:generate --force" "$p20_exec_log" \
  || fail_msg "docker_php_artisan_devops must execute code-tree commands as devops UID:GID"
grep -Fq "exec -u ${du_pair} -e COMPOSER_HOME=/tmp/composer-cache -e COMPOSER_CACHE_DIR=/tmp/composer-cache lnmp-php" "$p20_exec_log" \
  || fail_msg "docker_composer_install_devops must run as devops with COMPOSER_HOME=/tmp/composer-cache"
grep -Fq "lnmp-docker exec -u 33:33 -w \"${CONTAINER_WWW}/lv.example.com\"" "$ISOLATED_CRONTAB_FILE" \
  || fail_msg "setup_crontab must emit -u 33:33 for schedule:run"

# Also verify doctor migrates an already-wrapped crontab that still uses -u <devops_uid> to -u 33:33
cat > "$ISOLATED_CRONTAB_FILE" <<EOF
* * * * * sudo -n /usr/local/libexec/lnmp-docker exec -u 1000:1000 -w "${CONTAINER_WWW}/lv.example.com" lnmp-php /bin/sh -c 'umask 0002; php artisan schedule:run' >> "${WWW_ROOT}/lv.example.com/storage/logs/cron.log" 2>&1 # lnmp-site:lv.example.com
EOF
(
  reset_menu_deploy_state
  _install_lnmp_docker_helper() { return 0; }
  DOCTOR_FIX=1
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_legacy_laravel_crontab "lv.example.com"
) || fail_msg "doctor legacy crontab 1000:1000 -> 33:33 migration failed"
grep -Fq "exec -u 33:33 -w \"${CONTAINER_WWW}/lv.example.com\"" "$ISOLATED_CRONTAB_FILE" \
  || fail_msg "doctor --fix must upgrade -u 1000:1000 wrapped crontab to -u 33:33"

# 20b. P1-4 + P2-7: PM2 & Frontend .env* never widened to 0644; frontend Caddy blocks /.git & /.env* while allowing /.well-known/*
mkdir -p "${WWW_ROOT}/pm2sec.example.com" "${WWW_ROOT}/fesec.example.com/.git" "${WWW_ROOT}/fesec.example.com/.well-known/acme-challenge"
write_site_type_file "pm2sec.example.com" "pm2"
write_site_type_file "fesec.example.com" "frontend"
printf 'JWT_SECRET=topsecret\n' > "${WWW_ROOT}/pm2sec.example.com/.env"
printf 'NODE_SECRET=prodsecret\n' > "${WWW_ROOT}/pm2sec.example.com/.env.production"
chmod 640 "${WWW_ROOT}/pm2sec.example.com/.env" "${WWW_ROOT}/pm2sec.example.com/.env.production"

printf '<h1>fe</h1>\n' > "${WWW_ROOT}/fesec.example.com/index.html"
printf 'VITE_PRIV=secret\n' > "${WWW_ROOT}/fesec.example.com/.env"
printf 'VITE_LOCAL=secret\n' > "${WWW_ROOT}/fesec.example.com/.env.local"
printf '[remote "origin"]\nurl = https://tok@github.com/org/repo.git\n' > "${WWW_ROOT}/fesec.example.com/.git/config"
printf 'acme-token\n' > "${WWW_ROOT}/fesec.example.com/.well-known/acme-challenge/tok1"
chmod 640 "${WWW_ROOT}/fesec.example.com/.env" "${WWW_ROOT}/fesec.example.com/.env.local"
chmod 600 "${WWW_ROOT}/fesec.example.com/.git/config" "${WWW_ROOT}/fesec.example.com/index.html" "${WWW_ROOT}/fesec.example.com/.well-known/acme-challenge/tok1"

fix_site_readable_for_nginx "pm2sec.example.com" "pm2" "" >/dev/null
fix_site_readable_for_nginx "fesec.example.com" "frontend" "" >/dev/null

assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/pm2sec.example.com/.env")" "PM2 .env must remain 0640 after fix_site_readable_for_nginx"
assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/pm2sec.example.com/.env.production")" "PM2 .env.production must remain 0640 after fix_site_readable_for_nginx"
assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/fesec.example.com/.env")" "Frontend .env must remain 0640 after fix_site_readable_for_nginx"
assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/fesec.example.com/.env.local")" "Frontend .env.local must remain 0640 after fix_site_readable_for_nginx"
assert_eq "600" "$(_doctor_mode_octal "${WWW_ROOT}/fesec.example.com/.git/config")" "Frontend .git/config must remain 0600"
assert_eq "644" "$(_doctor_mode_octal "${WWW_ROOT}/fesec.example.com/index.html")" "Frontend index.html made world-readable (0644)"
assert_eq "644" "$(_doctor_mode_octal "${WWW_ROOT}/fesec.example.com/.well-known/acme-challenge/tok1")" "Frontend .well-known challenge file made readable"

gen_caddy_frontend "fesec.example.com" ""
_caddy_backup_commit
fesec_cf="$(site_caddy_file "fesec.example.com")"
grep -Fq "@lnmp_hidden" "$fesec_cf" || fail_msg "gen_caddy_frontend missing @lnmp_hidden matcher"
grep -Fq "path /.git /.git/* /.env /.env.* */.*" "$fesec_cf" || fail_msg "gen_caddy_frontend missing hidden path patterns"
grep -Fq "not path /.well-known/*" "$fesec_cf" || fail_msg "gen_caddy_frontend must exempt /.well-known/* for ACME HTTP-01"
grep -Fq "respond @lnmp_hidden 404" "$fesec_cf" || fail_msg "gen_caddy_frontend missing respond @lnmp_hidden 404"
hid_line="$(grep -n "respond @lnmp_hidden 404" "$fesec_cf" | head -n1 | cut -d: -f1)"
try_line="$(grep -n "try_files " "$fesec_cf" | head -n1 | cut -d: -f1)"
[[ -n "$hid_line" && -n "$try_line" && "$hid_line" -lt "$try_line" ]] \
  || fail_msg "respond @lnmp_hidden 404 must appear before try_files so SPA fallback never serves index.html or raw .env"

# Doctor detects widened 0644 PM2 .env and tightens it back to 0640 on --fix (while ignoring .env.example)
printf 'EXAMPLE=1\n' > "${WWW_ROOT}/pm2sec.example.com/.env.example"
chmod 644 "${WWW_ROOT}/pm2sec.example.com/.env" "${WWW_ROOT}/pm2sec.example.com/.env.example"
pm2_env_doc="$(
  reset_menu_deploy_state
  _pm2_devops_bash_c() { return 0; }
  _pm2_get_app_status() { printf 'online'; }
  parse_args --domain=pm2sec.example.com --json
  cmd_doctor 2>/dev/null || true
)"
python3 - "$pm2_env_doc" <<'PY' || fail_msg "doctor must fail when PM2 .env is 0644"
import json, sys
by_id = {c["id"]: c["status"] for c in json.loads(sys.argv[1])["checks"]}
assert by_id.get("site_env_perms:pm2sec.example.com") == "fail", by_id
PY
(
  reset_menu_deploy_state
  _pm2_devops_bash_c() { return 0; }
  _pm2_get_app_status() { printf 'online'; }
  parse_args --domain=pm2sec.example.com --fix --json
  cmd_doctor >/dev/null
) || fail_msg "doctor --fix on PM2 .env drift failed"
assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/pm2sec.example.com/.env")" "doctor --fix tightened PM2 .env to 0640"
assert_eq "644" "$(_doctor_mode_octal "${WWW_ROOT}/pm2sec.example.com/.env.example")" "doctor --fix left .env.example at 0644"

# 20c. P1-5: setfacl binary present but failing with EOPNOTSUPP automatically falls back to _laravel_storage_group_write
acl_box="${TEST_BASE}/noacl-fs"
mkdir -p "${acl_box}/bin" "${acl_box}/site/storage/logs" "${acl_box}/site/bootstrap/cache" "${acl_box}/site/public"
printf 'APP_KEY=base64:dGVzdA==\n' > "${acl_box}/site/.env"
printf '<?php echo 1;\n' > "${acl_box}/site/public/index.php"
chmod 700 "${acl_box}/site/storage" "${acl_box}/site/bootstrap/cache"
cat > "${acl_box}/bin/setfacl" <<'EOF'
#!/usr/bin/env bash
echo "setfacl: Operation not supported" >&2
exit 1
EOF
chmod +x "${acl_box}/bin/setfacl"
fallback_called="${TEST_BASE}/noacl-fallback.called"
(
  PATH="${acl_box}/bin:${PATH}"
  _laravel_storage_group_write() {
    printf 'FALLBACK:%s\n' "$1" > "$fallback_called"
    chmod 2770 "${1}/storage" "${1}/bootstrap/cache" 2>/dev/null || chmod 770 "${1}/storage" "${1}/bootstrap/cache"
  }
  fix_laravel_readable_for_web "${acl_box}/site" >/dev/null
) || fail_msg "fix_laravel_readable_for_web failed under EOPNOTSUPP setfacl"
[[ -f "$fallback_called" ]] || fail_msg "EOPNOTSUPP setfacl must trigger _laravel_storage_group_write fallback instead of being swallowed by || true"
assert_eq "640" "$(_doctor_mode_octal "${acl_box}/site/.env")" "fallback branch keeps .env at 0640"
assert_eq "644" "$(_doctor_mode_octal "${acl_box}/site/public/index.php")" "fallback branch makes public/index.php readable (0644)"

# 20d. P0-1: caddy_data_traverse detects 0700 on caddy/data & nested mount-stub ancestor (docker-lnmp), heals to 0711 while keeping caddy/ 0700
trav_dir="${TEST_BASE}/trav-data"
mkdir -p "${trav_dir}/caddy/data/docker-lnmp" "${trav_dir}/caddy/data/caddy/certificates" \
         "${trav_dir}/php-82/caddy-data/docker-lnmp" "${trav_dir}/php-82/caddy-data/caddy"
chmod 700 "${trav_dir}/caddy/data" "${trav_dir}/caddy/data/docker-lnmp" "${trav_dir}/caddy/data/caddy" \
          "${trav_dir}/php-82/caddy-data" "${trav_dir}/php-82/caddy-data/docker-lnmp" "${trav_dir}/php-82/caddy-data/caddy"

trav_fail_st="$(
  DATA_DIR="$trav_dir"
  CONTAINER_WWW="/data/docker-lnmp/www"
  DOCTOR_FIX=0
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_caddy_data_traverse
  printf '%s' "${DOCTOR_FAIL_COUNT}"
)"
assert_eq "1" "$trav_fail_st" "caddy_data_traverse must record fail when caddy/data or nested docker-lnmp stub is 0700"

trav_fix_st="$(
  DATA_DIR="$trav_dir"
  CONTAINER_WWW="/data/docker-lnmp/www"
  DOCTOR_FIX=1
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_caddy_data_traverse
  printf '%s:%s' "${DOCTOR_FAIL_COUNT}" "${DOCTOR_FIXED_COUNT}"
)"
assert_eq "0:1" "$trav_fix_st" "caddy_data_traverse --fix must record fixed with 0 failures"
assert_eq "711" "$(_doctor_mode_octal "${trav_dir}/caddy/data")" "caddy/data healed to 0711"
assert_eq "711" "$(_doctor_mode_octal "${trav_dir}/caddy/data/docker-lnmp")" "nested caddy/data/docker-lnmp stub healed to 0711"
assert_eq "700" "$(_doctor_mode_octal "${trav_dir}/caddy/data/caddy")" "internal caddy/ ACME state kept at 0700"
assert_eq "711" "$(_doctor_mode_octal "${trav_dir}/php-82/caddy-data")" "php-82/caddy-data healed to 0711"
assert_eq "711" "$(_doctor_mode_octal "${trav_dir}/php-82/caddy-data/docker-lnmp")" "php-82/caddy-data/docker-lnmp healed to 0711"
assert_eq "700" "$(_doctor_mode_octal "${trav_dir}/php-82/caddy-data/caddy")" "php-82 internal caddy/ kept at 0700"

# 20e. P1-3 + P2-6: normalize_nginx_ssl_trees skips *_ecc & ca internal dirs and locks ssl/account.conf to 0600; doctor --fix heals 0644 account.conf
mkdir -p "${SSL_DIR}/fe.example.com_ecc" "${SSL_DIR}/ca/acme-v02"
printf 'SAVED_CF_Token=secret_dns_token\n' > "${SSL_DIR}/account.conf"
printf 'INTERNAL_ECC_KEY\n' > "${SSL_DIR}/fe.example.com_ecc/fe.example.com.cer"
printf 'CA_ACCOUNT_KEY\n' > "${SSL_DIR}/ca/acme-v02/account.key"
chmod 644 "${SSL_DIR}/account.conf"
chmod 600 "${SSL_DIR}/fe.example.com_ecc/fe.example.com.cer" "${SSL_DIR}/ca/acme-v02/account.key"

acc_fail="$(
  DOCTOR_FIX=0
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_caddy_and_ssl ""
  printf '%s' "${DOCTOR_FAIL_COUNT}"
)"
[[ "$acc_fail" -ge 1 ]] || fail_msg "doctor must fail when ssl/account.conf is 0644"

normalize_nginx_ssl_trees
assert_eq "600" "$(_doctor_mode_octal "${SSL_DIR}/account.conf")" "normalize_nginx_ssl_trees locks ssl/account.conf to 0600"
assert_eq "600" "$(_doctor_mode_octal "${SSL_DIR}/fe.example.com_ecc/fe.example.com.cer")" "normalize_nginx_ssl_trees must skip *_ecc internal directory"
assert_eq "600" "$(_doctor_mode_octal "${SSL_DIR}/ca/acme-v02/account.key")" "normalize_nginx_ssl_trees must skip ca internal directory"

chmod 644 "${SSL_DIR}/account.conf"
(
  DOCTOR_FIX=1
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_caddy_and_ssl ""
) || fail_msg "doctor --fix ssl_account_conf failed"
assert_eq "600" "$(_doctor_mode_octal "${SSL_DIR}/account.conf")" "doctor --fix tightened ssl/account.conf to 0600"

# 20f. P2-1 + P2-10 + P2-11 + P2-14 + P2-15:
# - _cmd_update_restore_backup invokes fix_site_readable_for_nginx
# - _doctor_laravel_dir_web_writable rejects 2770 non-33 owner/group in real server mode (CONF_FILE=/etc/lnmp-env.conf)
# - _doctor_shared_owner_ok accepts both 0:dg and du:dg
# - _spring_prepare_data_dirs pre-creates logs/storage/uploads under site_dir and _spring_start_container passes -e HOME=/data
rst_bak="${TEST_BASE}/upd-bak"
mkdir -p "${rst_bak}/site/public" "${WWW_ROOT}/rstfe.example.com"
write_site_type_file "rstfe.example.com" "frontend"
printf '<h1>restored</h1>\n' > "${rst_bak}/site/index.html"
printf 'SECRET=keep640\n' > "${rst_bak}/site/.env"
chmod 600 "${rst_bak}/site/index.html"
chmod 640 "${rst_bak}/site/.env"
(
  _CMD_UPDATE_BAK="$rst_bak"
  _CMD_UPDATE_SITE="${WWW_ROOT}/rstfe.example.com"
  _cmd_update_restore_backup >/dev/null
) || fail_msg "_cmd_update_restore_backup failed"
assert_eq "644" "$(_doctor_mode_octal "${WWW_ROOT}/rstfe.example.com/index.html")" "restore backup re-ran fix_site_readable_for_nginx on index.html"
assert_eq "640" "$(_doctor_mode_octal "${WWW_ROOT}/rstfe.example.com/.env")" "restore backup preserved .env 0640"

p210_dir="${TEST_BASE}/p210-storage"
mkdir -p "$p210_dir"
chmod 2770 "$p210_dir" 2>/dev/null || chmod 770 "$p210_dir"
if (
  CONF_FILE="/etc/lnmp-env.conf"
  getfacl() { return 1; }
  _doctor_uid() { printf '1000'; }
  _doctor_gid() { printf '1000'; }
  _doctor_laravel_dir_web_writable "$p210_dir"
); then
  fail_msg "_doctor_laravel_dir_web_writable must reject 2770 1000:1000 when no ACL gives uid 33 write access (P2-10)"
fi
(
  CONF_FILE="/etc/lnmp-env.conf"
  getfacl() { return 1; }
  _doctor_uid() { printf '33'; }
  _doctor_gid() { printf '1000'; }
  _doctor_laravel_dir_web_writable "$p210_dir"
) || fail_msg "_doctor_laravel_dir_web_writable must accept 2770 33:devops_gid"

_doctor_shared_owner_ok "0:1001" "1001" "1001" || fail_msg "_doctor_shared_owner_ok must accept root:devops_gid"
_doctor_shared_owner_ok "1001:1001" "1001" "1001" || fail_msg "_doctor_shared_owner_ok must accept devops_uid:devops_gid (P2-11)"
if _doctor_shared_owner_ok "999:1001" "1001" "1001"; then
  fail_msg "_doctor_shared_owner_ok must reject unrelated uid"
fi

mkdir -p "${WWW_ROOT}/spmount.example.com"
sp_data_ret="$(_spring_prepare_data_dirs "spmount.example.com")"
assert_eq "${WWW_ROOT}/spmount.example.com/.lnmp-spring-data" "$sp_data_ret" "_spring_prepare_data_dirs stdout clean"
for sp_sub in logs storage uploads; do
  [[ -d "${WWW_ROOT}/spmount.example.com/${sp_sub}" ]] \
    || fail_msg "_spring_prepare_data_dirs must pre-create ${sp_sub} mount point in site_dir (P2-14)"
done
grep -Fq -- "-e HOME=/data" "${ROOT}/lib/deploy/spring.sh" \
  || fail_msg "_spring_start_container must inject -e HOME=/data (P2-15)"

# perms_logs_tree must ignore init.sh's 0600 root audit log (${DATA_DIR}/logs/init.log)
init_log_box="${TEST_BASE}/init-log-box"
mkdir -p "${init_log_box}/logs/_global" "${init_log_box}/nginx/conf.d" "${init_log_box}/caddy/sites" "${init_log_box}/deploy-history" "${init_log_box}/backups" "${init_log_box}/www"
chmod 2775 "${init_log_box}/caddy/sites" "${init_log_box}/nginx/conf.d" 2>/dev/null || chmod 775 "${init_log_box}/caddy/sites" "${init_log_box}/nginx/conf.d"
chmod 770 "${init_log_box}/logs" "${init_log_box}/logs/_global"
chmod 700 "${init_log_box}/deploy-history" "${init_log_box}/backups" 2>/dev/null || true
printf 'init\n' > "${init_log_box}/logs/init.log"
chmod 600 "${init_log_box}/logs/init.log"
printf 'ok\n' > "${init_log_box}/logs/_global/2026-12-22.log"
chmod 660 "${init_log_box}/logs/_global/2026-12-22.log"
init_log_status="$(
  DATA_DIR="$init_log_box"
  NGINX_CONF="${init_log_box}/nginx/conf.d"
  CADDY_SITES="${init_log_box}/caddy/sites"
  WWW_ROOT="${init_log_box}/www"
  DOCTOR_FIX=1
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_dirs_and_conf_perms ""
  for idx in "${!_DOCTOR_IDS[@]}"; do
    if [[ "${_DOCTOR_IDS[$idx]}" = "perms_logs_tree" ]]; then
      printf '%s' "${_DOCTOR_STATUSES[$idx]}"
      break
    fi
  done
)"
assert_eq "ok" "$init_log_status" "perms_logs_tree must ignore init.sh 0600 logs/init.log"
assert_eq "600" "$(_doctor_mode_octal "${init_log_box}/logs/init.log")" "init.log must remain 0600 after doctor --fix"

# External DB_HOST (e.g. cloud RDS PostgreSQL) must skip local container dump instead of failing on missing lnmp-postgres
mkdir -p "${WWW_ROOT}/extdb.example.com"
cat > "${WWW_ROOT}/extdb.example.com/.env" <<'EOF'
DB_CONNECTION=pgsql
DB_HOST=pgm-uf6xxxx.pg.rds.aliyuncs.com
DB_PORT=5432
DB_DATABASE=pay_prod
DB_USERNAME=pay_user
DB_PASSWORD=secret
EOF
ext_dump_out="${TEST_BASE}/extdb-backup/db.sql"
(
  container_ok() { return 1; }
  dump_site_database "extdb.example.com" "$ext_dump_out" >/dev/null
) || fail_msg "dump_site_database must skip local container check when DB_HOST is external"
[[ ! -e "$ext_dump_out" ]] || fail_msg "external DB skip must not create empty db.sql"

mkdir -p "${WWW_ROOT}/locdb.example.com"
cat > "${WWW_ROOT}/locdb.example.com/.env" <<'EOF'
DB_CONNECTION=pgsql
DB_HOST=postgres
DB_PORT=5432
DB_DATABASE=pay_local
DB_USERNAME=pay_user
DB_PASSWORD=secret
EOF
if (
  container_ok() { return 1; }
  dump_site_database "locdb.example.com" "${TEST_BASE}/locdb-backup/db.sql" >/dev/null 2>&1
); then
  fail_msg "dump_site_database must still fail when local postgres container is not running"
fi

# --sse-prefixes=- / none / off must disable SSE matcher blocks completely (no @lnmp_sse0, no fallback to /wave*)
SITE_SSE_PREFIXES="-" SITE_SSE_PREFIXES_CLI=1 apply_site_sse_prefixes_cli "nosse.example.com"
nosse_resolved="$(_laravel_sse_prefixes_resolve "nosse.example.com")"
assert_eq "" "$nosse_resolved" "--sse-prefixes=- must resolve to empty without falling back to wave"
nosse_handles="$(_caddy_laravel_sse_handles "nosse.example.com" "php")"
assert_eq "" "$nosse_handles" "--sse-prefixes=- must emit no @lnmp_sse blocks"
rm -f "${NGINX_CONF}/nosse.example.com.sse-prefixes"

# ─── 21. FrankenPHP native Mercure support (Caddy, CORS injection, .env sync, config, site-conf, doctor, remove) ───
mkdir -p "${WWW_ROOT}/merc.example.com/public" "${WWW_ROOT}/merc.example.com/storage/logs" "${WWW_ROOT}/merc.example.com/bootstrap/cache"
printf '<?php\n' > "${WWW_ROOT}/merc.example.com/artisan"
printf 'APP_NAME=MercApp\nAPP_KEY=base64:testkey\n' > "${WWW_ROOT}/merc.example.com/.env"
chmod 640 "${WWW_ROOT}/merc.example.com/.env"
write_site_type_file "merc.example.com" "laravel"

# 21a. CORS injection & invalid flag rejection
_validate_mercure_cors_origins "https://console.pay.sliiu.cn,http://localhost:5173" \
  || fail_msg "_validate_mercure_cors_origins rejected valid origins"
if _validate_mercure_cors_origins "https://evil.com; respond 200"; then
  fail_msg "_validate_mercure_cors_origins must reject semicolon injection"
fi
if _validate_mercure_cors_origins "https://evil.com { respond 200 }"; then
  fail_msg "_validate_mercure_cors_origins must reject brace injection"
fi
if _validate_mercure_cors_origins "https://evil.com/subpath"; then
  fail_msg "_validate_mercure_cors_origins must reject path in origin"
fi
if _validate_mercure_cors_origins "https://evil.com:70000"; then
  fail_msg "_validate_mercure_cors_origins must reject out-of-range port"
fi
if ( reset_menu_deploy_state; parse_args --domain=merc.example.com --mercure=yes >/dev/null 2>&1 ); then
  fail_msg "parse_args must reject --mercure=yes"
fi
if ( reset_menu_deploy_state; parse_args --domain=merc.example.com --mercure-compat=0 >/dev/null 2>&1 ); then
  fail_msg "parse_args must reject --mercure-compat=0"
fi
if ( reset_menu_deploy_state; parse_args --domain=merc.example.com --mercure-compat=100 >/dev/null 2>&1 ); then
  fail_msg "parse_args must reject --mercure-compat=100"
fi
if ( reset_menu_deploy_state; parse_args --domain=merc.example.com --mercure-cors='https://a.com { }' >/dev/null 2>&1 ); then
  fail_msg "parse_args must reject malicious --mercure-cors"
fi

# 21b. deploy-site config --mercure=y + mercure.env sync + Caddy rendering order
cat > "${DATA_DIR}/mercure.env" <<'EOF'
MERCURE_PUBLISHER_JWT_KEY=pub_secret_from_mercure_env_123456
MERCURE_SUBSCRIBER_JWT_KEY=sub_secret_from_mercure_env_654321
EOF
chmod 600 "${DATA_DIR}/mercure.env"

(
  reset_menu_deploy_state
  MERCURE_PUBLISHER_JWT_KEY=""
  MERCURE_SUBSCRIBER_JWT_KEY=""
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --mercure=y --mercure-cors=https://console.pay.sliiu.cn,https://admin.pay.sliiu.cn:8443 --mercure-compat=10 --no-restart
  _apply_site_config_tx "merc.example.com" >/dev/null
) || fail_msg "_apply_site_config_tx --mercure=y failed"

merc_meta="$(site_mercure_file "merc.example.com")"
[[ -f "$merc_meta" ]] || fail_msg "mercure metadata file not created"
assert_eq "664" "$(_doctor_mode_octal "$merc_meta")" "mercure metadata file must be 0664"
if grep -Fq "pub_secret_from_mercure_env_123456" "$merc_meta"; then
  fail_msg "mercure metadata file must NEVER store JWT secrets"
fi

merc_caddy="$(site_caddy_file "merc.example.com")"
grep -Fq "handle /.well-known/mercure {" "$merc_caddy" || fail_msg "Caddy config missing handle /.well-known/mercure"
grep -Fq "transport local" "$merc_caddy" || fail_msg "Caddy config missing transport local (avoids boltdb lock during validate/reload)"
grep -Fq "protocol_version_compatibility 10" "$merc_caddy" || fail_msg "Caddy config missing protocol_version_compatibility 10"
grep -Fq "publisher_jwt {env.MERCURE_PUBLISHER_JWT_KEY} HS256" "$merc_caddy" || fail_msg "Caddy config missing publisher_jwt"
grep -Fq "subscriber_jwt {env.MERCURE_SUBSCRIBER_JWT_KEY} HS256" "$merc_caddy" || fail_msg "Caddy config missing subscriber_jwt"
grep -Fq "cors_origins https://console.pay.sliiu.cn https://admin.pay.sliiu.cn:8443" "$merc_caddy" || fail_msg "Caddy config missing normalized cors_origins"

merc_line="$(grep -n 'handle /.well-known/mercure {' "$merc_caddy" | head -n1 | cut -d: -f1)"
fallback_line="$(grep -n '^[[:space:]]*handle {$' "$merc_caddy" | head -n1 | cut -d: -f1)"
[[ -n "$merc_line" && -n "$fallback_line" && "$merc_line" -lt "$fallback_line" ]] \
  || fail_msg "handle /.well-known/mercure (line ${merc_line}) must appear BEFORE fallback handle { (line ${fallback_line})"

assert_eq "https://merc.example.com/.well-known/mercure" "$(_env_get_key "${WWW_ROOT}/merc.example.com/.env" "MERCURE_URL")" \
  "Laravel .env MERCURE_URL synced"
assert_eq "https://merc.example.com/.well-known/mercure" "$(_env_get_key "${WWW_ROOT}/merc.example.com/.env" "MERCURE_PUBLIC_URL")" \
  "Laravel .env MERCURE_PUBLIC_URL synced"
assert_eq "pub_secret_from_mercure_env_123456" "$(_env_get_key "${WWW_ROOT}/merc.example.com/.env" "MERCURE_PUBLISHER_JWT_KEY")" \
  "Laravel .env MERCURE_PUBLISHER_JWT_KEY synced from mercure.env"
assert_eq "sub_secret_from_mercure_env_654321" "$(_env_get_key "${WWW_ROOT}/merc.example.com/.env" "MERCURE_SUBSCRIBER_JWT_KEY")" \
  "Laravel .env MERCURE_SUBSCRIBER_JWT_KEY synced from mercure.env"

# 21c. Partial update (--mercure-cors=- clears cors_origins while preserving enabled=1)
(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --mercure-cors=- --no-restart
  _apply_site_config_tx "merc.example.com" >/dev/null
) || fail_msg "_apply_site_config_tx --mercure-cors=- failed"
_site_mercure_enabled "merc.example.com" || fail_msg "partial --mercure-cors=- must preserve enabled=1"
if grep -Fq "cors_origins" "$merc_caddy"; then
  fail_msg "cors_origins must be omitted from Caddy when cleared"
fi

# 21d. site-conf export & import round-trip + invalid site-conf rejection
(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --mercure-cors=https://console.pay.sliiu.cn --mercure-compat=9 --no-restart
  _apply_site_config_tx "merc.example.com" >/dev/null
) || fail_msg "re-setting mercure cors/compat failed"
merc_export="$(site_conf_export "merc.example.com")"
[[ "$merc_export" == *"MERCURE=y"* ]] || fail_msg "site_conf_export missing MERCURE=y"
[[ "$merc_export" == *"MERCURE_CORS=https://console.pay.sliiu.cn"* ]] || fail_msg "site_conf_export missing MERCURE_CORS"
[[ "$merc_export" == *"MERCURE_COMPAT=9"* ]] || fail_msg "site_conf_export missing MERCURE_COMPAT=9"

printf '%s\n' "$merc_export" > "${TEST_BASE}/merc.conf"
merc_loaded="$(
  reset_menu_deploy_state
  site_conf_load_into_cli_defaults "${TEST_BASE}/merc.conf"
  printf '%s|%s|%s' "$SITE_MERCURE" "$SITE_MERCURE_CORS" "$SITE_MERCURE_COMPAT"
)"
assert_eq "y|https://console.pay.sliiu.cn|9" "$merc_loaded" "site_conf_load_into_cli_defaults round-trip for Mercure"

printf 'DOMAIN=merc.example.com\nSITE_TYPE=laravel\nMERCURE=y\nMERCURE_CORS="https://evil.com {}"\n' > "${TEST_BASE}/merc-bad.conf"
if site_conf_parse_file "${TEST_BASE}/merc-bad.conf" >/dev/null 2>&1; then
  fail_msg "site_conf_parse_file must reject invalid MERCURE_CORS"
fi

# 21e. doctor laravel_mercure check & --fix auto-fill
env_unset "MERCURE_PUBLISHER_JWT_KEY" "${WWW_ROOT}/merc.example.com/.env"
merc_doc_warn="$(
  MERCURE_PUBLISHER_JWT_KEY=""
  MERCURE_SUBSCRIBER_JWT_KEY=""
  DOCTOR_FIX=0
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_laravel_mercure "merc.example.com"
  printf '%s' "${_DOCTOR_STATUSES[0]:-}"
)"
assert_eq "warn" "$merc_doc_warn" "doctor laravel_mercure must warn when site .env lacks MERCURE_PUBLISHER_JWT_KEY"

merc_doc_fix="$(
  MERCURE_PUBLISHER_JWT_KEY=""
  MERCURE_SUBSCRIBER_JWT_KEY=""
  DOCTOR_FIX=1
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_laravel_mercure "merc.example.com"
  printf '%s' "${_DOCTOR_STATUSES[0]:-}"
)"
assert_eq "fixed" "$merc_doc_fix" "doctor --fix laravel_mercure must auto-fill site .env from host mercure.env"
assert_eq "pub_secret_from_mercure_env_123456" "$(_env_get_key "${WWW_ROOT}/merc.example.com/.env" "MERCURE_PUBLISHER_JWT_KEY")" \
  "doctor --fix restored MERCURE_PUBLISHER_JWT_KEY in site .env"

merc_doc_ok="$(
  MERCURE_PUBLISHER_JWT_KEY=""
  MERCURE_SUBSCRIBER_JWT_KEY=""
  DOCTOR_FIX=0
  DOCTOR_JSON=1
  doctor_reset
  _doctor_check_laravel_mercure "merc.example.com"
  printf '%s' "${_DOCTOR_STATUSES[0]:-}"
)"
assert_eq "ok" "$merc_doc_ok" "doctor laravel_mercure must pass after fix"

# 21f. Host keys missing warns without failing
merc_warn_out="$(
  rm -f "${DATA_DIR}/mercure.env"
  MERCURE_PUBLISHER_JWT_KEY=""
  MERCURE_SUBSCRIBER_JWT_KEY=""
  _laravel_sync_mercure_env "merc.example.com" 2>&1
)" || fail_msg "_laravel_sync_mercure_env must not fail when host keys are missing"
[[ "$merc_warn_out" == *"lnmp-init config set MERCURE_PUBLISHER_JWT_KEY=auto"* ]] \
  || fail_msg "_laravel_sync_mercure_env must guide user to configure host Mercure keys"

# 21g. --mercure=n disables Mercure & cmd_remove cleans .mercure
(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --mercure=n --no-restart
  _apply_site_config_tx "merc.example.com" >/dev/null
) || fail_msg "_apply_site_config_tx --mercure=n failed"
[[ ! -f "$merc_meta" ]] || fail_msg "--mercure=n must delete .mercure metadata file"
if grep -Fq "handle /.well-known/mercure" "$merc_caddy"; then
  fail_msg "--mercure=n must remove handle /.well-known/mercure from Caddy config"
fi

# Re-create .mercure and verify cmd_remove cleans it up
(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --mercure=y --no-restart
  _apply_site_config_tx "merc.example.com" >/dev/null
) || fail_msg "re-enable mercure before remove failed"
[[ -f "$merc_meta" ]] || fail_msg ".mercure should exist before cmd_remove"
(
  reset_menu_deploy_state
  container_ok() { return 1; }
  parse_args --domain=merc.example.com --yes
  cmd_remove >/dev/null
) || fail_msg "cmd_remove merc.example.com failed"
[[ ! -f "$merc_meta" ]] || fail_msg "cmd_remove must delete .mercure metadata file"

# ─── 22. cmd_remove & issue_ssl cleanup of acme.sh *_ecc state ───
# 22a. cmd_remove cleans both ssl/<domain> and ssl/<domain>_ecc (including leftover _ecc-only dir) and calls acme.sh --remove
acme_rm_log="${TEST_BASE}/acme-rm.log"
: > "$acme_rm_log"
mkdir -p "${SSL_DIR}/orphan.example.com_ecc"
printf 'Le_Domain=orphan.example.com\n' > "${SSL_DIR}/orphan.example.com_ecc/orphan.example.com.conf"
(
  _devops_crontab() { return 0; }
  container_ok() { [[ "$1" = "lnmp-acme" ]]; }
  docker() {
    printf '%s\n' "$*" >> "$acme_rm_log"
    return 0
  }
  DOMAIN="orphan.example.com"
  YES=1
  DROP_DB=0
  PURGE_CODE=0
  cmd_remove >/dev/null 2>&1
) || fail_msg "cmd_remove orphan.example.com failed"
[[ ! -d "${SSL_DIR}/orphan.example.com_ecc" ]] || fail_msg "cmd_remove must delete leftover ssl/<domain>_ecc directory"
grep -Fq "exec lnmp-acme acme.sh --remove -d orphan.example.com --ecc --config-home /acme.sh" "$acme_rm_log" \
  || fail_msg "cmd_remove must invoke acme.sh --remove --ecc when lnmp-acme is running"

# 22b. issue_ssl cleans up newly created unissued *_ecc dir on first-time failure
(
  SSL_SOFT_FAIL=1
  ALI_KEY="k"
  ALI_SECRET="s"
  _ssl_validate_dns_ready() { return 0; }
  ops_notify_exception() { return 0; }
  _acme_issue_with_dns_env() {
    mkdir -p "${SSL_DIR}/failnew.example.com_ecc"
    printf 'Le_Domain=failnew.example.com\n' > "${SSL_DIR}/failnew.example.com_ecc/failnew.example.com.conf"
    echo "Error add txt for domain:_acme-challenge.failnew.example.com"
    return 1
  }
  issue_ssl "failnew.example.com" "pm2" "dns_ali" "" >/dev/null 2>&1 || true
)
[[ ! -d "${SSL_DIR}/failnew.example.com_ecc" ]] || fail_msg "issue_ssl must remove unissued *_ecc dir after first-time failure"
[[ ! -d "${SSL_DIR}/failnew.example.com" ]] || fail_msg "issue_ssl must remove empty ssl/<domain> dir after first-time failure"

# 22c. issue_ssl preserves existing issued *_ecc dir if a forced re-issue fails
mkdir -p "${SSL_DIR}/keepold.example.com_ecc"
printf 'EXISTING_CERT\n' > "${SSL_DIR}/keepold.example.com_ecc/fullchain.cer"
(
  SSL_SOFT_FAIL=1
  ALI_KEY="k"
  ALI_SECRET="s"
  _ssl_validate_dns_ready() { return 0; }
  ops_notify_exception() { return 0; }
  _acme_issue_with_dns_env() {
    echo "Error add txt for domain:_acme-challenge.keepold.example.com"
    return 1
  }
  issue_ssl "keepold.example.com" "pm2" "dns_ali" "--force" >/dev/null 2>&1 || true
)
[[ -f "${SSL_DIR}/keepold.example.com_ecc/fullchain.cer" ]] || fail_msg "issue_ssl must preserve existing issued *_ecc dir on re-issue failure"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "deploy regressions ok"
