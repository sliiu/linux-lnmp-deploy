#!/usr/bin/env bash
# 架构与配置体验优化全量回归测试：
# 覆盖模块化直接 source 兼容、轻量级 deploy-site config/edit、--unset-env、Caddy 自定义片段保留、
# 智能数据库默认值、前端可选服务端构建、声明式 sites/<domain>.conf 与 --from-file 防注入、
# update --all --config-only、--auto-init、init.sh config (list/get/set) 与多组件预设安装、Tab 补全及 macOS Bash 3.2 兼容。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

choose_bash() {
  local cand ver
  for cand in "${BASH:-}" /opt/homebrew/bin/bash /usr/local/bin/bash /bin/bash; do
    [[ -n "$cand" && -x "$cand" ]] || continue
    ver="$("$cand" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
    if [[ "$ver" -ge 4 ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  command -v bash
}

BASH_BIN="$(choose_bash)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  local label="$1" got="$2" want="$3"
  if [[ "$got" != "$want" ]]; then
    fail "${label}: got '${got}', want '${want}'"
  fi
}

assert_ok() {
  local label="$1"
  shift
  "$@" || fail "$label"
}

assert_fail() {
  local label="$1"
  shift
  if "$@"; then
    fail "${label} (expected non-zero exit)"
  fi
}

# ── 1. 模块化拆分后直接 source 兼容性断言 ──
direct_source_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/deploy/cmd-add.sh"
    for fn in lnmp_gen_compose _lnmp_pull_images install_lnmp update_lnmp \
      parse_args reset_menu_deploy_state setup_laravel setup_horizon remove_site_horizon \
      site_conf_sync site_conf_parse_file cmd_config cmd_edit cmd_update cmd_add; do
      declare -F "$fn" >/dev/null || { echo "MISSING:$fn"; exit 1; }
    done
    echo "DIRECT_SOURCE_OK"
  ' _ "$ROOT"
)"
assert_eq "modularized lnmp.sh and cmd-add.sh auto-source sibling modules" "$direct_source_probe" "DIRECT_SOURCE_OK"

# ── 2. 智能数据库默认值与 env_set / env_unset 权限与原子性测试 ──
db_env_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    DATA_DIR="${TMP}/db_box"
    WWW_ROOT="${DATA_DIR}/www"
    NGINX_CONF="${DATA_DIR}/nginx/conf.d"
    CADDY_SITES="${DATA_DIR}/caddy/sites"
    mkdir -p "$WWW_ROOT" "$NGINX_CONF" "$CADDY_SITES"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/deploy/tools.sh"
    . "${ROOT}/lib/deploy/db.sh"
    . "${ROOT}/lib/deploy/nginx.sh"
    . "${ROOT}/lib/deploy/pm2.sh"
    . "${ROOT}/lib/deploy/spring.sh"
    . "${ROOT}/lib/deploy/ssl.sh"
    . "${ROOT}/lib/deploy/webhook.sh"
    . "${ROOT}/lib/deploy/cmd-add.sh"
    docker() { return 1; }

    n1="$(_default_db_name_for_domain "api.my-shop.example.com")"
    n2="$(_default_db_name_for_domain "123.example.io")"
    sec="$(_generate_random_secret 24)"
    [[ ${#sec} -eq 24 && "$sec" =~ ^[A-Za-z0-9]+$ ]] || { echo "BAD_SECRET:$sec"; exit 1; }

    reset_menu_deploy_state
    parse_args --domain=shop.example.com --type=laravel --yes >/dev/null
    collect_non_interactive_defaults >/dev/null
    [[ "$DB_NAME" = "shop_example_com" ]] || { echo "BAD_AUTO_DB:$DB_NAME"; exit 1; }
    [[ ${#DB_PWD} -eq 24 ]] || { echo "BAD_AUTO_PWD:${#DB_PWD}"; exit 1; }

    ef="${TMP}/sample.env"
    ( umask 077; printf "KEEP_A=1\nOLD_KEY=\"secret\"\nKEEP_B=2\n" > "$ef" )
    chmod 640 "$ef"
    env_set "NEW_KEY" "val\$with_dollar" "$ef"
    env_unset "OLD_KEY" "$ef"
    grep -q "^OLD_KEY=" "$ef" && { echo "OLD_KEY_STILL_THERE"; exit 1; }
    [[ "$(_env_get_key "$ef" "NEW_KEY")" = "val\$with_dollar" ]] || { echo "NEW_KEY_MISMATCH"; exit 1; }
    [[ "$(_env_get_key "$ef" "KEEP_A")" = "1" && "$(_env_get_key "$ef" "KEEP_B")" = "2" ]] || { echo "KEEP_BROKEN"; exit 1; }
    mode="$(stat -c "%a" "$ef" 2>/dev/null || stat -f "%Lp" "$ef")"
    printf "%s|%s|%s" "$n1" "$n2" "$mode"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "smart Laravel DB defaults and env_unset preserve 0640" "$db_env_probe" "api_my_shop_example_com|db_123_example_io|640"

# ── 3. Caddy 自定义片段（custom/<domain>.caddy + 内联 # USER CUSTOM BEGIN/END）持久化测试 ──
caddy_custom_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    DATA_DIR="${TMP}/caddy_box"
    CONTAINER_WWW="${DATA_DIR}/www"
    WWW_ROOT="${DATA_DIR}/www"
    NGINX_CONF="${DATA_DIR}/nginx/conf.d"
    CADDY_SITES="${DATA_DIR}/caddy/sites"
    SSL_DIR="${DATA_DIR}/ssl"
    DEVOPS_USER="$(id -un)"
    readonly NGINX_C_UID=33 NGINX_C_GID=33 PHP_C_UID=33 PHP_C_GID=33
    mkdir -p "${WWW_ROOT}/app.example.com/public" "$NGINX_CONF" "${CADDY_SITES}/custom" "$SSL_DIR"
    id() { if [[ "${1:-}" = "-u" && $# -eq 1 ]]; then echo 0; else command id "$@"; fi; }
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/deploy/tools.sh"
    . "${ROOT}/lib/deploy/db.sh"
    . "${ROOT}/lib/deploy/perms.sh"
    . "${ROOT}/lib/deploy/nginx.sh"
    . "${ROOT}/lib/deploy/pm2.sh"
    . "${ROOT}/lib/deploy/spring.sh"
    . "${ROOT}/lib/deploy/ssl.sh"
    . "${ROOT}/lib/deploy/webhook.sh"
    . "${ROOT}/lib/deploy/cmd-add.sh"
    . "${ROOT}/lib/deploy/cmd-ops.sh"
    docker() { return 0; }
    _docker_name_running() { return 0; }
    wait_container_running() { return 0; }
    caddy_validate() { return 0; }
    caddy_reload() { return 0; }

    dom="app.example.com"
    write_site_type_file "$dom" "laravel"
    printf "\theader X-Custom-Ext \"enabled\"\n" > "$(site_custom_caddy_file "$dom")"
    gen_caddy_laravel "$dom" >/dev/null
    cf="$(site_caddy_file "$dom")"
    grep -q "import /etc/caddy/sites/custom/${dom}.caddy" "$cf" || { echo "NO_EXT_IMPORT_1"; exit 1; }

    # 注入内联 # USER CUSTOM BEGIN ... END + 一段未闭合坏注释验证防损坏能力
    awk -v blk="\t# USER CUSTOM BEGIN\n\theader X-Inline-Custom \"yes\"\n\t# USER CUSTOM END\n\t# USER CUSTOM BEGIN\n\tbroken_unclosed_directive" "
      /^}/ { print blk }
      { print }
    " "$cf" > "${cf}.new"
    mv "${cf}.new" "$cf"

    # 重生成 + 开启维护模式 + 关闭维护模式后，两个自定义扩展均应完整保留，且未闭合块被安全丢弃
    gen_caddy_laravel "$dom" >/dev/null
    grep -q "import /etc/caddy/sites/custom/${dom}.caddy" "$cf" || { echo "NO_EXT_IMPORT_2"; exit 1; }
    grep -q "X-Inline-Custom" "$cf" || { echo "NO_INLINE_2"; exit 1; }
    grep -q "broken_unclosed_directive" "$cf" && { echo "UNCLOSED_LEAKED"; exit 1; }

    cmd_maintenance on "--domain=${dom}" >/dev/null
    grep -q "# deploy-site maintenance BEGIN" "$cf" || { echo "NO_MAINT"; exit 1; }
    grep -q "import /etc/caddy/sites/custom/${dom}.caddy" "$cf" || { echo "NO_EXT_DURING_MAINT"; exit 1; }
    grep -q "X-Inline-Custom" "$cf" || { echo "NO_INLINE_DURING_MAINT"; exit 1; }

    cmd_maintenance off "--domain=${dom}" >/dev/null
    gen_caddy_laravel "$dom" >/dev/null
    grep -q "import /etc/caddy/sites/custom/${dom}.caddy" "$cf" || { echo "NO_EXT_AFTER_MAINT"; exit 1; }
    grep -q "X-Inline-Custom" "$cf" || { echo "NO_INLINE_AFTER_MAINT"; exit 1; }
    echo "CADDY_CUSTOM_OK"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "external custom/<domain>.caddy and inline # USER CUSTOM block preserved across regen & maintenance" \
  "$caddy_custom_probe" "CADDY_CUSTOM_OK"

# ── 4. 非 root /bin/bash (Bash 3.2) 执行 deploy-site.sh config --json / --export 纯净输出与脱敏测试 ──
CFG_BOX="${TMP_ROOT}/cfg_cli_box"
mkdir -p "${CFG_BOX}/www/api.example.com/public" "${CFG_BOX}/nginx/conf.d" "${CFG_BOX}/caddy/sites/custom" "${CFG_BOX}/logs"
printf 'laravel\n' > "${CFG_BOX}/nginx/conf.d/api.example.com.site-type"
printf 'api.example.com {\n\trespond "ok" 200\n}\n' > "${CFG_BOX}/caddy/sites/api.example.com.caddy"
printf '\theader X-From-Custom "1"\n' > "${CFG_BOX}/caddy/sites/custom/api.example.com.caddy"
cat > "${CFG_BOX}/www/api.example.com/.env" <<'EOF'
APP_NAME="DemoAPI"
APP_ENV="production"
DB_CONNECTION="mysql"
DB_DATABASE="demo_api"
DB_USERNAME="u_demo_api"
DB_PASSWORD="SuperSecretDbPassword123"
REDIS_HOST="redis"
REDIS_PASSWORD="RedisSecretPassword456"
API_SECRET_TOKEN="tok_live_999"
EOF
chmod 0640 "${CFG_BOX}/www/api.example.com/.env"

cfg_json_err="${TMP_ROOT}/cfg_json.err"
cfg_json_out="$(
  LNMP_DATA_DIR="$CFG_BOX" LNMP_CONF_FILE="${CFG_BOX}/missing.conf" LNMP_SECRETS_FILE="${CFG_BOX}/missing.sec" \
    /bin/bash "${ROOT}/deploy-site.sh" config --domain=api.example.com --json 2>"$cfg_json_err"
)"
assert_eq "Bash 3.2 deploy-site.sh config --json zero stderr" "$(cat "$cfg_json_err")" ""
cfg_json_verify="$(
  python3 - "$cfg_json_out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["domain"] == "api.example.com"
assert d["type"] == "laravel"
assert d["custom_caddy_active"] is True
env = d["env"]
assert env["APP_NAME"] == "DemoAPI"
assert env["DB_DATABASE"] == "demo_api"
assert env["DB_PASSWORD"] == "***", env
assert env["REDIS_PASSWORD"] == "***", env
assert env["API_SECRET_TOKEN"] == "***", env
assert "SuperSecretDbPassword123" not in sys.argv[1]
assert "tok_live_999" not in sys.argv[1]
print("CFG_JSON_OK")
PY
)"
assert_eq "deploy-site config --json structure & secret redaction" "$cfg_json_verify" "CFG_JSON_OK"

cfg_exp_err="${TMP_ROOT}/cfg_exp.err"
cfg_exp_out="${TMP_ROOT}/exported-api.conf"
LNMP_DATA_DIR="$CFG_BOX" LNMP_CONF_FILE="${CFG_BOX}/missing.conf" LNMP_SECRETS_FILE="${CFG_BOX}/missing.sec" \
  /bin/bash "${ROOT}/deploy-site.sh" config --domain=api.example.com --export >"$cfg_exp_out" 2>"$cfg_exp_err"
assert_eq "Bash 3.2 deploy-site.sh config --export zero stderr" "$(cat "$cfg_exp_err")" ""
if grep -qE 'SuperSecretDbPassword123|RedisSecretPassword456|tok_live_999|DB_PASSWORD' "$cfg_exp_out"; then
  fail "config --export leaked secret field!"
fi

# 非 root 调用带修改参数的 config 或 edit 必须被立即拦截
assert_fail "non-root deploy-site config --env=A=B rejected" \
  env LNMP_DATA_DIR="$CFG_BOX" /bin/bash "${ROOT}/deploy-site.sh" config --domain=api.example.com --env=A=B 2>/dev/null
assert_fail "non-root deploy-site edit rejected" \
  env LNMP_DATA_DIR="$CFG_BOX" /bin/bash "${ROOT}/deploy-site.sh" edit --domain=api.example.com 2>/dev/null

# ── 5. 轻量级 config 改配、edit 编辑器流程、--from-file 防注入与 update --all --config-only ──
config_edit_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2" EXP_FILE="$3"
    DATA_DIR="${TMP}/mut_box"
    CONTAINER_WWW="${DATA_DIR}/www"
    WWW_ROOT="${DATA_DIR}/www"
    NGINX_CONF="${DATA_DIR}/nginx/conf.d"
    CADDY_SITES="${DATA_DIR}/caddy/sites"
    SITES_META_DIR="${DATA_DIR}/sites"
    SSL_DIR="${DATA_DIR}/ssl"
    DEVOPS_USER="$(id -un)"
    SCRIPT_DIR="$ROOT"
    readonly NGINX_C_UID=33 NGINX_C_GID=33 PHP_C_UID=33 PHP_C_GID=33
    mkdir -p "${WWW_ROOT}/lv.example.com/public" "${WWW_ROOT}/lv.example.com/bootstrap/cache" \
      "${WWW_ROOT}/fe.example.com/build" "${WWW_ROOT}/sp.example.com/target" \
      "$NGINX_CONF" "$CADDY_SITES" "$SITES_META_DIR" "$SSL_DIR"
    printf "<h1>build</h1>\n" > "${WWW_ROOT}/fe.example.com/build/index.html"
    printf "fakejar" > "${WWW_ROOT}/sp.example.com/target/demo.jar"
    printf "APP_NAME=OldApp\nLEGACY_FLAG=1\n" > "${WWW_ROOT}/lv.example.com/.env"
    printf "stale_cache" > "${WWW_ROOT}/lv.example.com/bootstrap/cache/config.php"

    id() { if [[ "${1:-}" = "-u" && $# -eq 1 ]]; then echo 0; else command id "$@"; fi; }
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/deploy/tools.sh"
    . "${ROOT}/lib/deploy/db.sh"
    . "${ROOT}/lib/deploy/perms.sh"
    . "${ROOT}/lib/deploy/nginx.sh"
    . "${ROOT}/lib/deploy/pm2.sh"
    . "${ROOT}/lib/deploy/spring.sh"
    . "${ROOT}/lib/deploy/ssl.sh"
    . "${ROOT}/lib/deploy/git.sh"
    . "${ROOT}/lib/deploy/webhook.sh"
    . "${ROOT}/lib/deploy/cmd-add.sh"
    . "${ROOT}/lib/deploy/cmd-doctor.sh"
    . "${ROOT}/lib/deploy/cmd-ops.sh"

    chown() { return 0; }
    chgrp() { return 0; }
    docker() { return 1; }
    _docker_name_running() { return 1; }
    ensure_crontab() { return 0; }
    _install_lnmp_docker_helper() { return 0; }
    FAKE_CRON_FILE="${TMP}/fake-cron.txt"
    : > "$FAKE_CRON_FILE"
    _devops_crontab() {
      if [[ "${1:-}" = "-l" ]]; then
        cat "$FAKE_CRON_FILE"
      elif [[ "${1:-}" = "-" ]]; then
        cat > "$FAKE_CRON_FILE"
      fi
    }

    # 校验导出的声明式配置可无损通过 site_conf_parse_file，且恶意注入与密钥字段被拦截
    site_conf_parse_file "$EXP_FILE" >/dev/null || { echo "EXPORT_PARSE_FAIL:${_SITE_CONF_PARSE_ERR}"; exit 1; }

    bad_inj="${TMP}/bad-inj.conf"
    printf "DOMAIN=ok.example.com\nSITE_TYPE=frontend\nFRONTEND_BUILD_CMD=\"\$(whoami)\"\n" > "$bad_inj"
    if site_conf_parse_file "$bad_inj" >/dev/null 2>&1; then echo "INJ_NOT_BLOCKED"; exit 1; fi

    bad_sec="${TMP}/bad-sec.conf"
    printf "DOMAIN=ok.example.com\nSITE_TYPE=laravel\nDB_PASSWORD=leaked\n" > "$bad_sec"
    if site_conf_parse_file "$bad_sec" >/dev/null 2>&1; then echo "SEC_NOT_BLOCKED"; exit 1; fi

    # --from-file 加载默认值，且显式 CLI 参数优先级更高
    ff="${TMP}/from.conf"
    cat > "$ff" <<EOF
DOMAIN=pm.example.com
SITE_TYPE=pm2
PM2_PORT=3100
PM2_BUILD=n
EOF
    reset_menu_deploy_state
    parse_args --from-file="$ff" --pm2-port=3200 >/dev/null
    [[ "$DOMAIN" = "pm.example.com" && "$SITE_TYPE" = "pm2" && "$SITE_PM2_PORT" = "3200" && "$PM2_BUILD" = "n" ]] \
      || { echo "FROM_FILE_PRECEDENCE_FAIL:${DOMAIN}:${SITE_PM2_PORT}:${PM2_BUILD}"; exit 1; }

    # 部署 3 个不同类型的模拟站点并测试 cmd_config 轻量改配（不触发 git/backup/composer/maven）
    write_site_type_file "lv.example.com" "laravel"
    gen_caddy_laravel "lv.example.com" >/dev/null
    write_site_type_file "fe.example.com" "frontend"
    gen_caddy_frontend "fe.example.com" "" >/dev/null
    write_site_type_file "sp.example.com" "spring"
    gen_caddy_spring "sp.example.com" "8080" >/dev/null

    reset_menu_deploy_state
    parse_args --domain=lv.example.com --app-name="FastLaravel" --env=FEATURE_NEW=enabled \
      --unset-env=LEGACY_FLAG --add-crontab=y --sse-prefixes="stream,events" --no-restart >/dev/null
    cmd_config >/dev/null
    [[ "$(_env_get_key "${WWW_ROOT}/lv.example.com/.env" "APP_NAME")" = "FastLaravel" ]] || { echo "LV_APP_NAME_FAIL"; exit 1; }
    [[ "$(_env_get_key "${WWW_ROOT}/lv.example.com/.env" "FEATURE_NEW")" = "enabled" ]] || { echo "LV_ENV_SET_FAIL"; exit 1; }
    grep -q "^LEGACY_FLAG=" "${WWW_ROOT}/lv.example.com/.env" && { echo "LV_UNSET_FAIL"; exit 1; }
    [[ ! -e "${WWW_ROOT}/lv.example.com/bootstrap/cache/config.php" ]] || { echo "STALE_CACHE_NOT_CLEARED"; exit 1; }
    grep -q "lnmp-site:lv.example.com" "$FAKE_CRON_FILE" || { echo "CRON_ADD_FAIL"; exit 1; }
    [[ ! -d "${DATA_DIR}/backups/lv.example.com" ]] || { echo "UNEXPECTED_BACKUP_ON_CONFIG"; exit 1; }

    # 动态关闭 crontab
    reset_menu_deploy_state
    parse_args --domain=lv.example.com --add-crontab=n --no-restart >/dev/null
    cmd_config >/dev/null
    grep -q "lnmp-site:lv.example.com" "$FAKE_CRON_FILE" && { echo "CRON_REMOVE_FAIL"; exit 1; }

    # Spring 轻量改配（端口、Profile、JVM 参数、env 与 unset-env）
    reset_menu_deploy_state
    parse_args --domain=sp.example.com --spring-port=8091 --spring-profiles=staging \
      --spring-java-opts="-Xms128m -Xmx256m" --env=A_KEY=v1 --env=B_KEY=v2 --no-restart >/dev/null
    cmd_config >/dev/null
    reset_menu_deploy_state
    parse_args --domain=sp.example.com --unset-env=A_KEY --no-restart >/dev/null
    cmd_config >/dev/null
    sp_env="$(site_spring_env_file "sp.example.com")"
    grep -q "^A_KEY=" "$sp_env" && { echo "SP_UNSET_FAIL"; exit 1; }
    grep -q "^B_KEY=v2$" "$sp_env" || { echo "SP_KEEP_B_FAIL"; exit 1; }
    grep -q "^SERVER_PORT=8091$" "$sp_env" || { echo "SP_PORT_ENV_FAIL"; exit 1; }
    grep -q "^SPRING_PROFILES_ACTIVE=staging$" "$sp_env" || { echo "SP_PROF_FAIL"; exit 1; }
    grep -q "lnmp-spring-sp_dot_example_dot_com:8091" "$(site_caddy_file "sp.example.com")" || { echo "SP_CADDY_PORT_FAIL"; exit 1; }

    # 测试 cmd_edit（通过 mock LNMP_EDITOR_CMD 修改 FRONTEND_ROOT=build）
    mock_ed="${TMP}/mock-editor.sh"
    cat > "$mock_ed" <<\ED
#!/usr/bin/env bash
sed -E "s|^FRONTEND_ROOT=.*|FRONTEND_ROOT=build|" "$1" > "${1}.tmp"
mv "${1}.tmp" "$1"
ED
    chmod +x "$mock_ed"
    reset_menu_deploy_state
    parse_args --domain=fe.example.com --no-restart --yes >/dev/null
    LNMP_EDITOR_CMD="$mock_ed" cmd_edit >/dev/null
    grep -q "${CONTAINER_WWW}/fe.example.com/build" "$(site_caddy_file "fe.example.com")" || { echo "EDIT_FE_CADDY_FAIL"; exit 1; }
    grep -q "^FRONTEND_ROOT=build$" "$(site_conf_file "fe.example.com")" || { echo "EDIT_FE_CONF_FAIL"; exit 1; }

    # 测试 cmd_edit 篡改 DOMAIN 被安全拦截且不破坏现有配置
    bad_ed="${TMP}/bad-editor.sh"
    cat > "$bad_ed" <<\ED
#!/usr/bin/env bash
sed -E "s|^DOMAIN=.*|DOMAIN=other.example.com|" "$1" > "${1}.tmp"
mv "${1}.tmp" "$1"
ED
    chmod +x "$bad_ed"
    if ( reset_menu_deploy_state; parse_args --domain=fe.example.com --yes; LNMP_EDITOR_CMD="$bad_ed" cmd_edit >/dev/null 2>&1 ); then
      echo "EDIT_DOMAIN_CHANGE_NOT_BLOCKED"
      exit 1
    fi

    # 测试 update --all --config-only --yes 批量刷新全部站点并同步 sites/*.conf
    rm -f "$(site_conf_file "lv.example.com")" "$(site_conf_file "sp.example.com")"
    reset_menu_deploy_state
    parse_args --all --config-only --no-restart --yes >/dev/null
    cmd_update >/dev/null
    [[ -f "$(site_conf_file "lv.example.com")" && -f "$(site_conf_file "fe.example.com")" && -f "$(site_conf_file "sp.example.com")" ]] \
      || { echo "BATCH_UPDATE_SYNC_FAIL"; exit 1; }

    echo "CONFIG_EDIT_BATCH_OK"
  ' _ "$ROOT" "$TMP_ROOT" "$cfg_exp_out"
)"
assert_eq "cmd_config, cmd_edit, --from-file validation, and update --all --config-only" \
  "$config_edit_probe" "CONFIG_EDIT_BATCH_OK"

# ── 6. 前端可选服务端构建 (--frontend-build=y) 测试 ──
fe_build_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    DATA_DIR="${TMP}/feb_box"
    WWW_ROOT="${DATA_DIR}/www"
    NGINX_CONF="${DATA_DIR}/nginx/conf.d"
    CADDY_SITES="${DATA_DIR}/caddy/sites"
    DEVOPS_USER="$(id -un)"
    mkdir -p "${WWW_ROOT}/spa.example.com" "$NGINX_CONF" "$CADDY_SITES"
    cat > "${WWW_ROOT}/spa.example.com/package.json" <<\JSON
{"name":"spa","scripts":{"build":"mkdir -p dist && echo built > dist/index.html"}}
JSON
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/deploy/tools.sh"
    . "${ROOT}/lib/deploy/nginx.sh"
    . "${ROOT}/lib/deploy/pm2.sh"
    . "${ROOT}/lib/deploy/state.sh"

    devops_bash_c() {
      if [[ "$1" = "node -v" ]]; then echo "v22.0.0"; return 0; fi
      local sdir="${WWW_ROOT}/spa.example.com"
      if [[ "$1" == *"npm run build"* ]]; then
        mkdir -p "${sdir}/dist"
        printf "<h1>SPA Built</h1>\n" > "${sdir}/dist/index.html"
      fi
      return 0
    }

    reset_menu_deploy_state
    parse_args --domain=spa.example.com --type=frontend --frontend-build=y >/dev/null
    apply_site_frontend_build_cli "spa.example.com"
    run_frontend_build_if_enabled "spa.example.com" >/dev/null
    sub="$(effective_frontend_subdir "spa.example.com")"
    [[ -f "${WWW_ROOT}/spa.example.com/dist/index.html" ]] || { echo "DIST_MISSING"; exit 1; }
    printf "%s|%s" "$(effective_frontend_build "spa.example.com")" "$sub"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "optional frontend server-side build produces dist and auto-detects subdir" "$fe_build_probe" "y|dist"

# ── 7. init.sh config (list --json / get / set --no-apply) 与多组件/预设拓扑安装测试 ──
INIT_CFG_ENV="${TMP_ROOT}/init-env.conf"
INIT_CFG_SEC="${TMP_ROOT}/init-secrets.conf"
INIT_CFG_DATA="${TMP_ROOT}/init-data"
mkdir -p "$INIT_CFG_DATA"

init_set_err="${TMP_ROOT}/init_set.err"
LNMP_CONF_FILE="$INIT_CFG_ENV" LNMP_SECRETS_FILE="$INIT_CFG_SEC" LNMP_DATA_DIR="$INIT_CFG_DATA" \
  /bin/bash "${ROOT}/init.sh" config set \
  PHP_VERSION=8.4 EXTRA_PHP_VERSIONS=8.2,8.4,8.5 ACME_SSL_DNS_DEFAULT=dns_ali MYSQL_ROOT_PWD=TopSecretRoot99 \
  --no-apply >/dev/null 2>"$init_set_err"
assert_eq "Bash 3.2 init.sh config set zero stderr" "$(cat "$init_set_err")" ""

init_get_err="${TMP_ROOT}/init_get.err"
got_extra_php="$(
  LNMP_CONF_FILE="$INIT_CFG_ENV" LNMP_SECRETS_FILE="$INIT_CFG_SEC" LNMP_DATA_DIR="$INIT_CFG_DATA" \
    /bin/bash "${ROOT}/init.sh" config get EXTRA_PHP_VERSIONS 2>"$init_get_err"
)"
assert_eq "init.sh config get EXTRA_PHP_VERSIONS deduplicates default 8.4" "$got_extra_php" "8.2,8.5"
assert_eq "Bash 3.2 init.sh config get zero stderr" "$(cat "$init_get_err")" ""

# config get 严禁读取敏感密钥
assert_fail "init.sh config get MYSQL_ROOT_PWD refused" \
  env LNMP_CONF_FILE="$INIT_CFG_ENV" LNMP_SECRETS_FILE="$INIT_CFG_SEC" LNMP_DATA_DIR="$INIT_CFG_DATA" \
  /bin/bash "${ROOT}/init.sh" config get MYSQL_ROOT_PWD 2>/dev/null

init_list_err="${TMP_ROOT}/init_list.err"
init_list_json="$(
  LNMP_CONF_FILE="$INIT_CFG_ENV" LNMP_SECRETS_FILE="$INIT_CFG_SEC" LNMP_DATA_DIR="$INIT_CFG_DATA" \
    /bin/bash "${ROOT}/init.sh" config list --json 2>"$init_list_err"
)"
assert_eq "Bash 3.2 init.sh config list --json zero stderr" "$(cat "$init_list_err")" ""
init_list_verify="$(
  python3 - "$init_list_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
cfg = d["config"]
assert cfg["PHP_VERSION"] == "8.4", cfg
assert cfg["EXTRA_PHP_VERSIONS"] == "8.2,8.5", cfg
assert cfg["ACME_SSL_DNS_DEFAULT"] == "dns_ali", cfg
assert d["secrets_configured"]["MYSQL_ROOT_PWD"] is True
assert d["secrets_configured"]["REDIS_PASSWORD"] is False
assert "TopSecretRoot99" not in sys.argv[1]
print("INIT_CONFIG_JSON_OK")
PY
)"
assert_eq "init.sh config list --json output & secret isolation" "$init_list_verify" "INIT_CONFIG_JSON_OK"

# 测试多组件拓扑排序与 preset:laravel 合并单次 install_lnmp 调用
multi_install_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    CONF_FILE="${TMP}/mi-env.conf"
    LNMP_SECRETS_FILE="${TMP}/mi-sec.conf"
    DATA_DIR="${TMP}/mi-data"
    mkdir -p "$DATA_DIR"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    . "${ROOT}/lib/init/cmd-config.sh"

    ORDER=()
    install_bbr() { ORDER+=("bbr"); }
    setup_devops_user() { ORDER+=("devops"); }
    install_docker() { ORDER+=("docker"); }
    install_lnmp() { ORDER+=("lnmp:${1:-all}:${LNMP_SERVICES}"); }
    install_pm2() { ORDER+=("pm2"); }
    install_ssh() { ORDER+=("ssh"); }

    conf_load
    YES=1
    # 故意乱序传入且缺 REDIS_PASSWORD，验证预检 fail-fast
    if ( install_components_dispatch "ssh,pm2,redis,php,docker,devops,bbr" >/dev/null 2>&1 ); then
      echo "MISSING_REDIS_PWD_NOT_BLOCKED"
      exit 1
    fi
    REDIS_PASSWORD="r_pwd"
    ORDER=()
    LNMP_SERVICES=""
    install_components_dispatch "ssh,pm2,redis,php,docker,devops,bbr" >/dev/null
    o1="$(IFS=">"; echo "${ORDER[*]}")"

    # 测试 preset:laravel --yes 自动生成密码并单次拉起 php,mysql,redis
    ORDER=()
    LNMP_SERVICES=""
    MYSQL_ROOT_PWD=""
    REDIS_PASSWORD=""
    YES=1
    install_components_dispatch "preset:laravel" >/dev/null
    o2="$(IFS=">"; echo "${ORDER[*]}")"
    [[ ${#MYSQL_ROOT_PWD} -eq 24 && ${#REDIS_PASSWORD} -eq 24 ]] || { echo "PRESET_PWD_FAIL"; exit 1; }
    printf "%s|%s" "$o1" "$o2"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "multi-component topological ordering & preset:laravel batching" "$multi_install_probe" \
  "bbr>devops>docker>lnmp:all:php,redis>pm2>ssh|devops>docker>lnmp:all:php,mysql,redis"

# ── 8. Tab 自动补全脚本 (scripts/lnmp-completion.sh) 与 lnmp_install_cli_links 联动测试 ──
comp_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    CBOX="${TMP}/comp_box"
    mkdir -p "${CBOX}/data/caddy/sites" "${CBOX}/data/sites" "${CBOX}/bin" "${CBOX}/bash_comp"
    touch "${CBOX}/data/caddy/sites/alpha.example.com.caddy"
    touch "${CBOX}/data/sites/beta.example.com.conf"
    touch "${CBOX}/data/caddy/sites/000-placeholder.caddy"

    . "${ROOT}/lib/common.sh"
    LNMP_BIN_DIR="${CBOX}/bin" LNMP_BASH_COMPLETION_DIR="${CBOX}/bash_comp" \
      lnmp_install_cli_links "$ROOT" install >/dev/null
    [[ -L "${CBOX}/bash_comp/lnmp-cli" ]] || { echo "COMP_LINK_MISSING"; exit 1; }

    export LNMP_DATA_DIR="${CBOX}/data"
    . "${ROOT}/scripts/lnmp-completion.sh"

    COMP_WORDS=(deploy-site "con")
    COMP_CWORD=1
    _deploy_site_completions
    [[ " ${COMPREPLY[*]} " == *" config "* ]] || { echo "SUB_COMP_FAIL:${COMPREPLY[*]}"; exit 1; }

    COMP_WORDS=(deploy-site config "--domain=a")
    COMP_CWORD=2
    _deploy_site_completions
    [[ "${COMPREPLY[*]}" = "--domain=alpha.example.com" ]] || { echo "DOM_COMP_FAIL:${COMPREPLY[*]}"; exit 1; }

    COMP_WORDS=(deploy-site config "--mercure=")
    COMP_CWORD=2
    _deploy_site_completions
    [[ " ${COMPREPLY[*]} " == *" --mercure=y "* && " ${COMPREPLY[*]} " == *" --mercure=n "* ]] || { echo "MERC_COMP_FAIL:${COMPREPLY[*]}"; exit 1; }

    COMP_WORDS=(deploy-site config "--mercure-c")
    COMP_CWORD=2
    _deploy_site_completions
    [[ " ${COMPREPLY[*]} " == *" --mercure-cors= "* && " ${COMPREPLY[*]} " == *" --mercure-compat= "* ]] || { echo "MERC_FLAG_COMP_FAIL:${COMPREPLY[*]}"; exit 1; }

    COMP_WORDS=(lnmp-init install "docker,devops,pr")
    COMP_CWORD=2
    _lnmp_init_completions

    COMP_WORDS=(lnmp-init install "docker,devops,pm")
    COMP_CWORD=2
    _lnmp_init_completions
    [[ "${COMPREPLY[*]}" = "docker,devops,pm2" ]] || { echo "MULTI_COMP_FAIL:${COMPREPLY[*]}"; exit 1; }

    LNMP_BIN_DIR="${CBOX}/bin" LNMP_BASH_COMPLETION_DIR="${CBOX}/bash_comp" \
      lnmp_install_cli_links "$ROOT" remove >/dev/null
    [[ ! -e "${CBOX}/bash_comp/lnmp-cli" ]] || { echo "COMP_REMOVE_FAIL"; exit 1; }
    echo "COMPLETION_OK"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "Bash/Zsh tab completion & CLI link lifecycle" "$comp_probe" "COMPLETION_OK"

# ── 9. P2-8: 初建 Laravel .env 全程保持 0640，无 0644 明文窗口 ──
env_umask_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    EBOX="${TMP}/env_umask_box"
    mkdir -p "${EBOX}/www/umasklv.example.com/public" "${EBOX}/nginx/conf.d" "${EBOX}/caddy/sites"
    printf "APP_NAME=Demo\nDB_PASSWORD=\n" > "${EBOX}/www/umasklv.example.com/.env.example"
    chmod 644 "${EBOX}/www/umasklv.example.com/.env.example"
    printf "<?php\n" > "${EBOX}/www/umasklv.example.com/artisan"

    export DATA_DIR="$EBOX" WWW_ROOT="${EBOX}/www" CONTAINER_WWW="${EBOX}/www"
    export NGINX_CONF="${EBOX}/nginx/conf.d" CADDY_SITES="${EBOX}/caddy/sites" SSL_DIR="${EBOX}/ssl"
    export CONF_FILE="${EBOX}/lnmp-env.conf" DEVOPS_USER="$(id -un)" PHP_C_UID=33 PHP_C_GID=33 NGINX_C_UID=33 NGINX_C_GID=33
    : > "$CONF_FILE"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/deploy/tools.sh"
    . "${ROOT}/lib/deploy/db.sh"
    . "${ROOT}/lib/deploy/git.sh"
    . "${ROOT}/lib/deploy/nginx.sh"
    . "${ROOT}/lib/deploy/pm2.sh"
    . "${ROOT}/lib/deploy/spring.sh"
    . "${ROOT}/lib/deploy/webhook.sh"
    . "${ROOT}/lib/deploy/site-conf.sh"
    . "${ROOT}/lib/deploy/laravel.sh"
    . "${ROOT}/lib/deploy/cmd-config.sh"

    write_site_type_file "umasklv.example.com" "laravel"
    observed=""
    orig_env_set="$(declare -f env_set)"
    eval "${orig_env_set/env_set/orig_env_set}"
    env_set() {
      local m
      m="$(stat -c "%a" "$3" 2>/dev/null || stat -f "%Lp" "$3" 2>/dev/null || true)"
      [[ -z "$observed" ]] && observed="$m"
      orig_env_set "$@"
    }
    CUSTOM_ENV=()
    UNSET_ENV=()
    NO_RESTART=1 DB_PWD="s3cr3t!" DB_PWD_FROM_CLI=1 \
      _apply_site_config_tx "umasklv.example.com" >/dev/null
    final_m="$(stat -c "%a" "${EBOX}/www/umasklv.example.com/.env" 2>/dev/null || stat -f "%Lp" "${EBOX}/www/umasklv.example.com/.env")"
    printf "%s:%s" "$observed" "$final_m"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "Laravel .env created at 0640 before writing DB_PASSWORD (no 0644 window)" "$env_umask_probe" "640:640"

echo "opt features ok"
