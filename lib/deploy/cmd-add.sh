# shellcheck shell=bash

# 兼容单测直接 source lib/deploy/cmd-add.sh 的场景：按需自动加载同级拆分模块
_cmd_add_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F parse_args >/dev/null 2>&1 && [[ -f "${_cmd_add_dir}/state.sh" ]]; then
  # shellcheck source=lib/deploy/state.sh
  . "${_cmd_add_dir}/state.sh"
fi
if ! declare -F setup_laravel >/dev/null 2>&1 && [[ -f "${_cmd_add_dir}/laravel.sh" ]]; then
  # shellcheck source=lib/deploy/laravel.sh
  . "${_cmd_add_dir}/laravel.sh"
fi
if ! declare -F site_conf_sync >/dev/null 2>&1 && [[ -f "${_cmd_add_dir}/site-conf.sh" ]]; then
  # shellcheck source=lib/deploy/site-conf.sh
  . "${_cmd_add_dir}/site-conf.sh"
fi
if ! declare -F cmd_config >/dev/null 2>&1 && [[ -f "${_cmd_add_dir}/cmd-config.sh" ]]; then
  # shellcheck source=lib/deploy/cmd-config.sh
  . "${_cmd_add_dir}/cmd-config.sh"
fi
if ! declare -F cmd_update >/dev/null 2>&1 && [[ -f "${_cmd_add_dir}/cmd-update.sh" ]]; then
  # shellcheck source=lib/deploy/cmd-update.sh
  . "${_cmd_add_dir}/cmd-update.sh"
fi
unset _cmd_add_dir

# ═══════════════════════════════════════════════
#  按需自动安装缺失基础组件 (--auto-init 或交互确认)
# ═══════════════════════════════════════════════
_ensure_or_auto_install_component() {
  local comp="$1" reason="$2" init_script="${SCRIPT_DIR:-}/init.sh"
  [[ "$(id -u)" -eq 0 && -n "${SCRIPT_DIR:-}" && -f "$init_script" ]] || return 1
  if [[ "${AUTO_INIT:-0}" -eq 1 ]]; then
    info "检测到缺失组件（${reason}），--auto-init 自动安装: ${comp}"
    bash "$init_script" install "$comp" --yes || return 1
    return 0
  fi
  if [[ "${YES:-0}" -eq 0 ]] && interactive_tty_ok; then
    warn "${reason}"
    if confirm "是否立即按需安装缺失组件 (${comp})？" "y"; then
      bash "$init_script" install "$comp" || return 1
      return 0
    fi
  fi
  return 1
}

# PHP 版本菜单：基于在线 lnmp-php / lnmp-phpNN 容器
_collect_site_php_version_interactive() {
  [[ "${SITE_PHP_VERSION_CLI:-0}" -eq 1 ]] && return 0
  local -a vers=("默认（lnmp-php = ${PHP_VERSION:-未知}）")
  local cur n v dv; dv="$(_default_php_ver)"
  while IFS= read -r n; do
    [[ "$n" = "lnmp-php" ]] && continue
    v="${n#lnmp-php}"
    [[ "$v" =~ ^[0-9]+$ ]] || continue
    cur="${v:0:1}.${v:1}"
    vers+=("$cur（$n）")
  done < <(_iter_php_containers)
  if [[ ${#vers[@]} -le 1 ]]; then return 0; fi
  vers+=("自定义...")
  local _i; menu_select "选择 PHP 版本" "${vers[@]}"
  _i=$MENU_SELECT_RESULT
  if [[ "$_i" -eq 0 ]]; then
    SITE_PHP_VERSION=""; SITE_PHP_VERSION_CLI=1
  elif [[ "$_i" -eq $((${#vers[@]} - 1)) ]]; then
    prompt "PHP 主版本 (X.Y)" "$dv"
    SITE_PHP_VERSION=$PROMPT_RESULT
    SITE_PHP_VERSION_CLI=1
  else
    local pick="${vers[$_i]}"
    SITE_PHP_VERSION="${pick%%（*}"
    SITE_PHP_VERSION_CLI=1
  fi
}

# SSL 校验方式：add 先问是否用默认；ssl 命令传 full 列出全部
_collect_ssl_dns_interactive() {
  local mode="${1:-short}" _i def="${ACME_SSL_DNS_DEFAULT:-webroot}"
  [[ -n "$SSL_DNS" ]] && return 0
  if [[ "$mode" != "full" ]]; then
    menu_select "SSL 证书校验方式" \
      "${def}（默认）" \
      "其他方式（DNS API，可签泛域名）"
    _i=$MENU_SELECT_RESULT
    [[ "$_i" -eq 0 ]] && { SSL_DNS="$def"; return 0; }
  fi
  menu_select "选择 SSL 校验方式" \
    "webroot   (HTTP-01；最常见，需域名解析到本机)" \
    "dns_cf    (Cloudflare API Token)" \
    "dns_ali   (阿里云 DNS Ali_Key/Secret)" \
    "dns_dp    (DNSPod DP_Id/DP_Key)" \
    "dns_gd    (GoDaddy)" \
    "dns_aws   (Route53)" \
    "dns_tencent (腾讯云 DNSPod API)"
  _i=$MENU_SELECT_RESULT
  case "$_i" in
    0) SSL_DNS="webroot" ;;
    1) SSL_DNS="dns_cf" ;;
    2) SSL_DNS="dns_ali" ;;
    3) SSL_DNS="dns_dp" ;;
    4) SSL_DNS="dns_gd" ;;
    5) SSL_DNS="dns_aws" ;;
    6) SSL_DNS="dns_tencent" ;;
  esac
}

# 站点目录已存在且非空（且没有 .git）→ 提示是否仍 clone（默认否，避免误覆盖）
_offer_skip_git_if_code_present() {
  [[ -z "$GIT_REPO" ]] && return 0
  local d="${WWW_ROOT}/${DOMAIN}"
  [[ -d "$d/.git" ]] && return 0
  [[ -d "$d" ]] || return 0
  [[ -n "$(ls -A "$d" 2>/dev/null)" ]] || return 0
  warn "已检测到 ${d} 含代码（无 .git）；继续 clone 会失败"
  if [[ "${YES:-0}" -eq 1 ]]; then
    info "--yes 模式检测到预置代码目录（无 .git），自动跳过 Git clone 使用现有代码"
    GIT_REPO=""; GIT_BRANCH=""
    return 0
  fi
  if confirm "跳过 Git，使用现有代码？" "y"; then
    GIT_REPO=""; GIT_BRANCH=""
  fi
}

# DB 三件事（建库/迁移/seed）合并为一次决策
_collect_db_actions_interactive() {
  [[ "$NEED_DB" != "y" ]] && return 0
  if [[ -n "${CREATE_DB}${RUN_MIGRATE}${RUN_SEED}" ]]; then
    CREATE_DB="${CREATE_DB:-y}"
    RUN_MIGRATE="${RUN_MIGRATE:-y}"
    RUN_SEED="${RUN_SEED:-y}"
    return 0
  fi
  local _i; menu_select "数据库自动化（建库 / migrate / seed）" \
    "建库 + migrate + seed（全自动，推荐）" \
    "建库 + migrate（不跑 seed）" \
    "仅建库（不 migrate、不 seed）" \
    "什么都不做（仅写 .env，留待手动）" \
    "自定义（逐项询问）"
  _i=$MENU_SELECT_RESULT
  case "$_i" in
    0) CREATE_DB=y; RUN_MIGRATE=y; RUN_SEED=y ;;
    1) CREATE_DB=y; RUN_MIGRATE=y; RUN_SEED=n ;;
    2) CREATE_DB=y; RUN_MIGRATE=n; RUN_SEED=n ;;
    3) CREATE_DB=n; RUN_MIGRATE=n; RUN_SEED=n ;;
    4)
      confirm "自动创建数据库？" "y" && CREATE_DB=y || CREATE_DB=n
      confirm "执行 migrate？"   "y" && RUN_MIGRATE=y || RUN_MIGRATE=n
      if [[ "$RUN_MIGRATE" = "y" ]]; then
        confirm "执行 db:seed？" "y" && RUN_SEED=y || RUN_SEED=n
      else
        RUN_SEED=n
      fi
      ;;
  esac
}

# 本机没有 lnmp-redis 且未在命令行指定地址时，问一句要不要接第三方
_collect_redis_interactive() {
  if container_ok "lnmp-redis"; then
    [[ -n "${REDIS_PASSWORD:-}" ]] || REDIS_PASSWORD="${_DEPLOY_REDIS_PASSWORD:-}"
    return 0
  fi
  if _redis_is_external; then
    return 0
  fi
  local _i
  menu_select "本机没有 lnmp-redis" \
    "不用 Redis（队列 sync，不启用 Horizon）" \
    "使用第三方 Redis"
  _i=$MENU_SELECT_RESULT
  [[ "$_i" -eq 1 ]] || return 0
  while true; do
    prompt_required "第三方 REDIS_HOST（PHP 容器须能访问，如 172.17.0.1 或公网地址）"
    REDIS_HOST=$PROMPT_RESULT
    [[ "$REDIS_HOST" != "redis" ]] && break
    menu_fail "第三方地址不能是 redis（那是本机容器名，而 lnmp-redis 未运行）" || return 1
  done
  REDIS_HOST_FROM_CLI=1
  if [[ -z "$REDIS_PORT" ]]; then
    prompt "REDIS_PORT" "6379"
    REDIS_PORT=$PROMPT_RESULT
  fi
  if [[ "${REDIS_PASSWORD_FROM_CLI:-0}" -ne 1 ]]; then
    prompt_secret "REDIS_PASSWORD（回车=无密码）"
    REDIS_PASSWORD=$PROMPT_RESULT
    REDIS_PASSWORD_FROM_CLI=1
  fi
}

# 队列后台（cron / Horizon）合并为一次决策；据 PHP 版本作可行性提示
_collect_queue_supervisor_interactive() {
  if [[ -n "${ADD_CRONTAB}${NEED_HORIZON}" ]]; then
    ADD_CRONTAB="${ADD_CRONTAB:-y}"
    NEED_HORIZON="${NEED_HORIZON:-y}"
    return 0
  fi
  local _phpv _hint=""
  _phpv="${SITE_PHP_VERSION:-$(_default_php_ver)}"
  if [[ -n "$_phpv" ]] && ! _lv_ge "$_phpv" "7.2"; then
    _hint="（注：当前 PHP ${_phpv} < 7.2，Horizon 不可用，将自动禁用）"
  fi
  local _i; menu_select "队列后台 / 定时任务${_hint}" \
    "cron + Horizon（推荐：调度 + Redis 队列守护）" \
    "仅 cron（无队列守护，sync/database 队列）" \
    "仅 Horizon（无 schedule:run）" \
    "都不要"
  _i=$MENU_SELECT_RESULT
  case "$_i" in
    0) ADD_CRONTAB=y; NEED_HORIZON=y ;;
    1) ADD_CRONTAB=y; NEED_HORIZON=n ;;
    2) ADD_CRONTAB=n; NEED_HORIZON=y ;;
    3) ADD_CRONTAB=n; NEED_HORIZON=n ;;
  esac
}

# 前端：Git clone 构建产物 vs Webhook Release 直部署
_collect_frontend_source_interactive() {
  [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]] && return 0
  local _i
  menu_select "前端部署方式" \
    "Git 仓库（clone 后使用 dist 等构建目录，可选服务端构建）" \
    "Webhook Release（监听 Release 下载，不 clone 仓库）"
  _i=$MENU_SELECT_RESULT
  if [[ "$_i" -eq 1 ]]; then
    WEBHOOK_ENABLE=1
    WEBHOOK_MODE=release
    FRONTEND_ROOT=""
    GIT_BRANCH=""
  fi
}

# PM2：Git clone vs Webhook Gateway Release（CI 推送产物，不 clone）
_collect_pm2_source_interactive() {
  [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]] && return 0
  local _i
  menu_select "PM2 部署方式" \
    "Git 仓库（clone 后在服务器 build + PM2 启动）" \
    "Webhook Gateway Release（CI 推送产物，不 clone 仓库）"
  _i=$MENU_SELECT_RESULT
  if [[ "$_i" -eq 1 ]]; then
    WEBHOOK_ENABLE=1
    WEBHOOK_MODE=release
    GIT_BRANCH=""
  fi
}

# PM2 站点目录尚无可启动产物时跳过 setup_pm2（Webhook / 待首次推送场景）
_pm2_site_has_launchable_code() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}"
  [[ -f "${site_dir}/package.json" || -f "${site_dir}/ecosystem.config.js" || -f "${site_dir}/ecosystem.config.cjs" ]]
}

_nginx_reload_or_die() {
  _caddy_validate_and_reload_or_die "$DOMAIN"
}

# Webhook Release 首次部署：无代码也应完整注册站点（.webhook / 类型 / 端口），打破「无代码→无法 webhook」死循环
_cmd_add_webhook_release_site() {
  local domain="$DOMAIN" port=""
  WEBHOOK_RELEASE_ADD_DONE=1

  write_site_type_file "$domain" "$SITE_TYPE"

  if [[ "$SITE_TYPE" = "pm2" ]]; then
    mkdir -p "${WWW_ROOT}/${domain}/.well-known/acme-challenge"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${domain}/.well-known" 2>/dev/null || true
    apply_site_pm2_port_cli "$domain"
    apply_site_pm2_cmd_cli "$domain"
    apply_site_pm2_build_cli "$domain"
    port="$(allocate_pm2_port "$domain" "${SITE_PM2_PORT:-3000}")"
    _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$port" 664
    if _pm2_site_has_launchable_code "$domain"; then
      setup_pm2 "$domain"
    else
      warn "待 gateway-release webhook 推送产物后再启动 PM2（端口已预留: ${port}）"
      warn "可先配置 ${WWW_ROOT}/${domain}/.env.production 与 .env.production.local"
    fi
  else
    rm -f "$(site_frontend_root_file "$domain")" 2>/dev/null || true
    fix_site_readable_for_nginx "$domain" "frontend" ""
  fi

  _webhook_save_on_add
  WEBHOOK_SAVED_ON_ADD=1
  ok "Webhook 站点已注册: $(site_webhook_file "$domain")"

  echo ""
  hr; info "[1/6] Caddy 配置（Webhook Release）"; echo ""
  if [[ "$SITE_TYPE" = "pm2" ]]; then
    gen_nginx_pm2 "$domain"
    _nginx_reload_or_die
    ok "Caddy 反代已生成（→ $(_docker_host_gateway):$(pm2_port_for_site "$domain" || echo '?')）"
  else
    gen_nginx_frontend "$domain" ""
    _nginx_reload_or_die
    ok "Caddy 配置已生成（站点根待 Release 写入）"
  fi

  echo ""
  hr; info "[3/6] SSL 证书"; echo ""
  if _is_dns_mode "${SSL_DNS:-webroot}"; then
    if container_ok "lnmp-acme"; then
      # shellcheck disable=SC2034
      SSL_SOFT_FAIL=1
      issue_ssl "$domain" "$SITE_TYPE" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "" || true
      unset SSL_SOFT_FAIL
    else
      warn "lnmp-acme 未运行，跳过 DNS-01 签发"
    fi
  else
    # shellcheck disable=SC2034
    SSL_SOFT_FAIL=1
    issue_ssl "$domain" "$SITE_TYPE" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "" || true
    unset SSL_SOFT_FAIL
  fi

  echo ""
  hr; info "[4/6] 跳过（Webhook Release 无数据库）"
  hr; info "[5/6] 跳过（Webhook Release 无 PHP）"
  hr; info "[6/6] 跳过（Webhook Release 无 crontab）"
  echo ""
  hr
  if [[ "$SITE_TYPE" = "pm2" ]]; then
    ok "PM2 Webhook Release 站点已注册"
    info "目录: ${WWW_ROOT}/${domain}"
    info "PM2 端口: $(pm2_port_for_site "$domain" || echo '?')（待 webhook 推送后启动）"
    info "下一步: 配置 .env.production → $0 webhook setup → CI 推送 gateway-release"
  else
    ok "前端 Webhook Release 站点已注册"
    info "目录: ${WWW_ROOT}/${domain}"
    info "下一步: $0 webhook setup → 发布匹配的 Release 触发部署"
  fi
  info "回调: $(_webhook_public_callback_url)"
  hr
}

_resolve_existing_or_random_db_pwd() {
  local domain="$1" existing=""
  if [[ -f "${WWW_ROOT}/${domain}/.env" && -r "${WWW_ROOT}/${domain}/.env" ]]; then
    existing="$(_env_get_key "${WWW_ROOT}/${domain}/.env" "DB_PASSWORD")"
  fi
  if [[ -n "$existing" ]]; then
    printf '%s' "$existing"
  else
    _generate_random_secret 24
  fi
}

# shellcheck disable=SC2034
collect_non_interactive_defaults() {
  [[ -n "$DOMAIN" ]] || die "--yes 非交互模式必须指定 --domain="
  _validate_domain "$DOMAIN" || die "无效域名: ${DOMAIN}"
  deploy_log_bind_domain "$DOMAIN"

  SITE_TYPE="${SITE_TYPE:-laravel}"
  case "$SITE_TYPE" in
    laravel|frontend|pm2|spring|proxy) ;;
    *) die "无效站点类型: ${SITE_TYPE}（laravel|frontend|pm2|spring|proxy）" ;;
  esac

  if [[ "$SITE_TYPE" = "proxy" ]]; then
    GIT_REPO=""
    GIT_BRANCH=""
    SITE_PROXY_PASS="$(_normalize_proxy_pass "${SITE_PROXY_PASS:-}")" \
      || die "--yes 模式下 proxy 站点必须指定合法的 --proxy-pass="
    SITE_PROXY_PASS_CLI=1
  elif [[ "${WEBHOOK_MODE:-}" = "release" ]]; then
    [[ "$SITE_TYPE" = "frontend" || "$SITE_TYPE" = "pm2" ]] \
      || die "仅 frontend / pm2 站点支持 webhook release；当前类型 ${SITE_TYPE} 请使用 --webhook=tag"
    [[ -n "$GIT_REPO" ]] || die "--yes 模式下 webhook release 必须指定 --git="
    [[ -n "$WEBHOOK_RELEASE_NAME" ]] || die "--yes 模式下 webhook release 必须指定 --webhook-release-name="
    [[ -n "$WEBHOOK_SECRET" ]] || die "--yes 模式下启用 webhook 必须指定 --webhook-secret="
    WEBHOOK_INCREMENTAL="$(_webhook_normalize_incremental "${WEBHOOK_INCREMENTAL:-0}")"
    GIT_BRANCH=""
    [[ "$SITE_TYPE" = "frontend" ]] && FRONTEND_ROOT=""
  else
    _offer_skip_git_if_code_present
    [[ -n "$GIT_REPO" ]] || GIT_BRANCH=""
    if [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]]; then
      [[ -n "$GIT_REPO" ]] || die "--yes 模式下启用 webhook 必须指定 --git="
      [[ -n "$WEBHOOK_SECRET" ]] || die "--yes 模式下启用 webhook 必须指定 --webhook-secret="
    fi
  fi

  if [[ "$SITE_TYPE" = "laravel" ]]; then
    NEED_DB="${NEED_DB:-y}"
    if [[ "$NEED_DB" = "y" ]]; then
      DB_CONNECTION="${DB_CONNECTION:-$(_default_db_connection)}"
      DB_CONNECTION="$(_normalize_db_connection "$DB_CONNECTION")"
      DB_HOST="${DB_HOST:-$(_default_db_host "$DB_CONNECTION")}"
      if [[ -z "$DB_NAME" ]]; then
        DB_NAME="$(_default_db_name_for_domain "$DOMAIN")"
        info "未指定 --db-name，已按域名自动生成库名: ${DB_NAME}"
      fi
      if [[ "${DB_PWD_FROM_CLI:-0}" -eq 1 && -z "$DB_PWD" ]]; then
        die "站点数据库密码不能为空"
      fi
      if [[ -z "$DB_PWD" ]]; then
        DB_PWD="$(_resolve_existing_or_random_db_pwd "$DOMAIN")"
        info "未指定 --db-password，已自动生成随机强密码（将写入站点 .env）"
      fi
      CREATE_DB="${CREATE_DB:-y}"
      RUN_MIGRATE="${RUN_MIGRATE:-y}"
      RUN_SEED="${RUN_SEED:-y}"
    fi
    REDIS_HOST="${REDIS_HOST:-redis}"
    REDIS_PORT="${REDIS_PORT:-6379}"
    ADD_CRONTAB="${ADD_CRONTAB:-y}"
    NEED_HORIZON="${NEED_HORIZON:-y}"
    APP_NAME="${APP_NAME:-Laravel}"
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    [[ "$SITE_PM2_PORT" = "auto" || "$SITE_PM2_PORT" = "-" ]] && SITE_PM2_PORT=""
    [[ -n "$SITE_PM2_PORT" ]] && SITE_PM2_PORT_CLI=1
    PM2_BUILD="${PM2_BUILD:-y}"
  elif [[ "$SITE_TYPE" = "spring" ]]; then
    [[ "$SITE_SPRING_PORT" = "auto" || "$SITE_SPRING_PORT" = "-" ]] && SITE_SPRING_PORT=""
    [[ -n "$SITE_SPRING_PORT" ]] && SITE_SPRING_PORT_CLI=1
    [[ -n "$SITE_SPRING_JAR" ]] && SITE_SPRING_JAR_CLI=1
  elif [[ "$SITE_TYPE" = "frontend" && "${WEBHOOK_MODE:-}" != "release" ]]; then
    [[ -z "$FRONTEND_ROOT" || "$FRONTEND_ROOT" = "." || "$FRONTEND_ROOT" = "-" ]] || _validate_rel_subdir "$FRONTEND_ROOT" || die "无效前端子目录: ${FRONTEND_ROOT}"
    FRONTEND_BUILD="${FRONTEND_BUILD:-n}"
  fi

  SSL_DNS="${SSL_DNS:-${ACME_SSL_DNS_DEFAULT:-webroot}}"
  case "$SSL_DNS" in
    webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent) ;;
    *) die "无效 SSL 模式: ${SSL_DNS}" ;;
  esac
  if _is_dns_mode "$SSL_DNS"; then
    _acme_ssl_validate_dns_creds "$SSL_DNS"
  fi
}

# shellcheck disable=SC2034
collect_interactive() {
  if [[ "${YES:-0}" -eq 1 ]]; then
    collect_non_interactive_defaults
    return 0
  fi
  if [[ -z "$DOMAIN" ]]; then
    prompt_required "站点域名 (如 app.com)"
    DOMAIN=$PROMPT_RESULT
  fi
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 1; }
  _validate_domain "$DOMAIN" || { menu_fail "无效域名: ${DOMAIN}" || return 1; }
  deploy_log_bind_domain "$DOMAIN"

  if [[ "${SITE_TYPE_CLI:-0}" -ne 1 ]]; then
    SITE_TYPE=""
    local _st_i
    menu_select "站点类型" \
      "laravel (PHP 后端)" \
      "frontend (静态/SPA)" \
      "pm2 (Node.js 应用)" \
      "spring (Spring Boot)" \
      "proxy (Caddy 反代)"
    _st_i=$MENU_SELECT_RESULT
    case "$_st_i" in
      0) SITE_TYPE="laravel" ;;
      1) SITE_TYPE="frontend" ;;
      2) SITE_TYPE="pm2" ;;
      3) SITE_TYPE="spring" ;;
      4) SITE_TYPE="proxy" ;;
      *) menu_fail "无效站点类型选项" || return 1 ;;
    esac
  fi
  SITE_TYPE=${SITE_TYPE:-laravel}
  case "$SITE_TYPE" in
    laravel|frontend|pm2|spring|proxy) ;;
    *) menu_fail "无效站点类型: ${SITE_TYPE}（laravel|frontend|pm2|spring|proxy）" || return 1 ;;
  esac

  if [[ "$SITE_TYPE" = "frontend" ]]; then
    _collect_frontend_source_interactive
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    _collect_pm2_source_interactive
  fi

  if [[ "$SITE_TYPE" = "proxy" ]]; then
    GIT_REPO=""
    GIT_BRANCH=""
  elif [[ "$SITE_TYPE" = "frontend" && "${WEBHOOK_MODE:-}" = "release" ]]; then
    if [[ -z "$GIT_REPO" ]]; then
      prompt_required "Git 仓库地址（仅 Webhook 匹配用，不会在服务器 clone）"
      GIT_REPO=$PROMPT_RESULT
    fi
    [[ -n "$GIT_REPO" ]] || { menu_fail "Webhook Release 需填写仓库地址（用于匹配推送来源）" || return 1; }
    [[ -z "$WEBHOOK_RELEASE_NAME" ]] && {
      prompt_required "Release 名称（前缀匹配 CI 的 release/app/tag，如 admin 或 slimppt）"
      WEBHOOK_RELEASE_NAME=$PROMPT_RESULT
    }
    [[ -n "$WEBHOOK_RELEASE_NAME" ]] || { menu_fail "Release 名称不能为空" || return 1; }
    _webhook_collect_site_release_opts ""
    _webhook_collect_secret ""
    GIT_BRANCH=""
    FRONTEND_ROOT=""
  elif [[ "$SITE_TYPE" = "pm2" && "${WEBHOOK_MODE:-}" = "release" ]]; then
    if [[ -z "$GIT_REPO" ]]; then
      prompt_required "Git 仓库地址（仅 Webhook 匹配用，不会在服务器 clone）"
      GIT_REPO=$PROMPT_RESULT
    fi
    [[ -n "$GIT_REPO" ]] || { menu_fail "Webhook Gateway Release 需填写仓库地址（用于匹配 CI 推送来源）" || return 1; }
    [[ -z "$WEBHOOK_RELEASE_NAME" ]] && {
      prompt_required "Release 名称（前缀匹配 CI 的 release/app/tag，如 gateway 匹配 gateway-v1.0.0）"
      WEBHOOK_RELEASE_NAME=$PROMPT_RESULT
    }
    [[ -n "$WEBHOOK_RELEASE_NAME" ]] || { menu_fail "Release 名称不能为空" || return 1; }
    _webhook_collect_site_release_opts ""
    _webhook_collect_secret ""
    GIT_BRANCH=""
  else
    if [[ -z "$GIT_REPO" ]]; then
      prompt "Git 仓库地址（留空=跳过 clone，使用 ${WWW_ROOT}/${DOMAIN} 现有代码）" ""
      GIT_REPO=$PROMPT_RESULT
    fi
    _offer_skip_git_if_code_present
    if [[ -n "$GIT_REPO" && -z "$GIT_BRANCH" ]]; then
      prompt "Git 分支（回车=仓库默认分支）" ""
      GIT_BRANCH=$PROMPT_RESULT
    fi
    [[ -n "$GIT_REPO" ]] || GIT_BRANCH=""
  fi

  if [[ "$SITE_TYPE" = "laravel" ]]; then
    _collect_site_php_version_interactive

    if [[ -z "$NEED_DB" ]]; then
      confirm "配置数据库？" "y" && NEED_DB=y || NEED_DB=n
    fi
    if [[ "$NEED_DB" = "y" ]]; then
      _collect_db_connection_interactive
      DB_HOST="${DB_HOST:-$(_default_db_host "${DB_CONNECTION:-mysql}")}"
      if [[ -z "$DB_NAME" ]]; then
        local _def_db
        _def_db="$(_default_db_name_for_domain "$DOMAIN")"
        prompt "DB_DATABASE（业务库名，勿填数据库服务名）" "$_def_db"
        DB_NAME=$PROMPT_RESULT
      fi
      [[ -n "$DB_NAME" ]] || { menu_fail "DB_DATABASE 不能为空" || return 1; }
      if [[ "$DB_PWD_FROM_CLI" != "1" && -z "$DB_PWD" ]]; then
        prompt_secret "DB_PASSWORD（回车=自动生成 24 位随机强密码）"
        if [[ -n "$PROMPT_RESULT" ]]; then
          DB_PWD="$PROMPT_RESULT"
        else
          DB_PWD="$(_resolve_existing_or_random_db_pwd "$DOMAIN")"
          ok "已自动生成 24 位随机数据库密码（将写入站点 .env）"
        fi
      fi
      [[ -n "$DB_PWD" ]] || { menu_fail "DB_PASSWORD 不能为空" || return 1; }
      _collect_db_actions_interactive
    fi

    _collect_redis_interactive
    REDIS_HOST="${REDIS_HOST:-redis}"
    REDIS_PORT="${REDIS_PORT:-6379}"
    _collect_queue_supervisor_interactive
    if [[ -z "$APP_NAME" ]]; then
      prompt "APP_NAME" "Laravel"
      APP_NAME=$PROMPT_RESULT
    fi
  elif [[ "$SITE_TYPE" = "proxy" ]]; then
    if [[ -z "$SITE_PROXY_PASS" ]]; then
      while true; do
        prompt_required "反代上游（如 http://127.0.0.1:8080）"
        SITE_PROXY_PASS="$(_normalize_proxy_pass "${PROMPT_RESULT}")" && break
        warn "反代上游不能为空（如 http://127.0.0.1:8080）"
        interactive_tty_ok || die "反代上游不能为空（如 http://127.0.0.1:8080）"
      done
    else
      SITE_PROXY_PASS="$(_normalize_proxy_pass "${SITE_PROXY_PASS}")" \
        || { menu_fail "反代上游不能为空（如 http://127.0.0.1:8080）" || return 1; }
    fi
    SITE_PROXY_PASS_CLI=1
  else
    if [[ "$SITE_TYPE" = "pm2" ]]; then
      [[ "$SITE_PM2_PORT" = "auto" || "$SITE_PM2_PORT" = "-" ]] && SITE_PM2_PORT=""
      if [[ -z "$SITE_PM2_PORT" ]]; then
        prompt "PM2 端口（回车=自动分配）" ""
        SITE_PM2_PORT=$PROMPT_RESULT
      fi
      [[ -n "$SITE_PM2_PORT" ]] && SITE_PM2_PORT_CLI=1
      if [[ -z "$SITE_PM2_CMD" ]]; then
        prompt "PM2 启动命令（回车=自动检测）" ""
        SITE_PM2_CMD=$PROMPT_RESULT
      fi
      if [[ -n "$SITE_PM2_CMD" ]]; then
        _pm2_cmd_ok "$SITE_PM2_CMD" || { menu_fail "无效 PM2 启动命令" || return 0; SITE_PM2_CMD=""; }
        [[ -n "$SITE_PM2_CMD" ]] && SITE_PM2_CMD_CLI=1
      fi
      if [[ -z "$PM2_BUILD" ]]; then
        confirm "部署时执行构建（npm/pnpm/yarn build）？" "y" && PM2_BUILD=y || PM2_BUILD=n
      fi
    elif [[ "$SITE_TYPE" = "spring" ]]; then
      [[ "$SITE_SPRING_PORT" = "auto" || "$SITE_SPRING_PORT" = "-" ]] && SITE_SPRING_PORT=""
      if [[ "${SITE_SPRING_PORT_CLI:-0}" -ne 1 && -z "$SITE_SPRING_PORT" ]]; then
        prompt "容器内端口 SERVER_PORT（回车=8080，不映射到宿主机）" "8080"
        SITE_SPRING_PORT=$PROMPT_RESULT
        [[ -n "$SITE_SPRING_PORT" ]] && SITE_SPRING_PORT_CLI=1
      fi
      if [[ "${SITE_SPRING_JAR_CLI:-0}" -ne 1 && -z "$SITE_SPRING_JAR" ]]; then
        prompt "Jar 路径（相对站点目录，回车=自动）" ""
        SITE_SPRING_JAR=$PROMPT_RESULT
        [[ -n "$SITE_SPRING_JAR" ]] && SITE_SPRING_JAR_CLI=1
      fi
      if [[ -z "$SPRING_BUILD" ]]; then
        local _sb_def="y"
        if [[ -d "${WWW_ROOT}/${DOMAIN}" ]] && ! _spring_has_build_file "$DOMAIN"; then
          _sb_def="n"
        fi
        confirm "部署时构建 jar（有 pom.xml / build.gradle 时）？" "$_sb_def" && SPRING_BUILD=y || SPRING_BUILD=n
      fi
      if [[ "${SITE_SPRING_PROFILES_CLI:-0}" -ne 1 ]]; then
        prompt "SPRING_PROFILES_ACTIVE（- = 不设置）" "prod"
        SITE_SPRING_PROFILES=$PROMPT_RESULT
        SITE_SPRING_PROFILES_CLI=1
      fi
    elif [[ "$SITE_TYPE" = "frontend" && "${WEBHOOK_MODE:-}" != "release" ]]; then
      if [[ "${FRONTEND_BUILD_CLI:-0}" -ne 1 && -z "$FRONTEND_BUILD" ]]; then
        confirm "部署时在服务器执行前端构建（npm/pnpm/yarn build）？" "n" && FRONTEND_BUILD=y || FRONTEND_BUILD=n
        FRONTEND_BUILD_CLI=1
      fi
      if [[ "${FRONTEND_BUILD:-n}" = "y" && "${FRONTEND_BUILD_CMD_CLI:-0}" -ne 1 && -z "$FRONTEND_BUILD_CMD" ]]; then
        prompt "自定义前端构建命令（回车=按 package.json 自动执行 build）" ""
        FRONTEND_BUILD_CMD=$PROMPT_RESULT
        if [[ -n "$FRONTEND_BUILD_CMD" ]]; then
          _pm2_cmd_ok "$FRONTEND_BUILD_CMD" || { menu_fail "无效前端构建命令" || return 1; }
          FRONTEND_BUILD_CMD_CLI=1
        fi
      fi
      if [[ "${FRONTEND_ROOT_CLI:-0}" -ne 1 && -z "$FRONTEND_ROOT" ]]; then
        prompt "前端子目录（回车=自动 dist 优先）" ""
        FRONTEND_ROOT=$PROMPT_RESULT
        [[ -z "$FRONTEND_ROOT" || "$FRONTEND_ROOT" = "." || "$FRONTEND_ROOT" = "-" ]] || _validate_rel_subdir "$FRONTEND_ROOT" || die "无效前端子目录: ${FRONTEND_ROOT}"
        [[ -n "$FRONTEND_ROOT" ]] && FRONTEND_ROOT_CLI=1
      fi
    fi
  fi

  _collect_ssl_dns_interactive
  SSL_DNS="${SSL_DNS:-${ACME_SSL_DNS_DEFAULT:-webroot}}"
  case "$SSL_DNS" in
    webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent) ;;
    *) menu_fail "无效 SSL 模式: ${SSL_DNS}（webroot / dns_cf / dns_ali / dns_dp / dns_gd / dns_aws / dns_tencent）" || return 1 ;;
  esac
  _collect_ssl_dns_creds_interactive
  if _is_dns_mode "$SSL_DNS"; then
    _acme_ssl_validate_dns_creds "$SSL_DNS"
  fi
}

_require_deploy_containers() {
  local site_type="${1:-${SITE_TYPE:-laravel}}"
  if ! container_ok "$(_web_container)"; then
    local _need_web_comp="caddy"
    [[ "$site_type" = "laravel" ]] && _need_web_comp="php"
    _ensure_or_auto_install_component "devops,${_need_web_comp}" "Web 容器 $(_web_container) 未运行" || true
  fi
  container_ok "$(_web_container)" || menu_fail "Web 容器 $(_web_container) 未运行，请先执行: init.sh install php 或 init.sh install caddy" || return 1
  if [[ "$site_type" = "laravel" ]]; then
    if ! container_ok "lnmp-php"; then
      _ensure_or_auto_install_component "devops,php" "容器 lnmp-php 未运行" || true
    fi
    container_ok "lnmp-php" || menu_fail "容器 lnmp-php 未运行，请先执行: init.sh install php" || return 1
    ensure_php_fpm_slowlog_host_artifacts
    warn_php_fpm_slowlog_compose_missing
    ensure_php_fpm_wave_pool_host_artifacts
    warn_php_fpm_wave_pool_compose_missing
    ensure_mysql_low_memory_host_artifacts
    warn_mysql_low_memory_compose_missing
  fi
  if _is_dns_mode "${SSL_DNS:-${ACME_SSL_DNS_DEFAULT:-webroot}}"; then
    if ! container_ok "lnmp-acme"; then
      _ensure_or_auto_install_component "acme" "lnmp-acme 未运行（DNS-01 签发所需）" || true
    fi
    container_ok "lnmp-acme" || warn "lnmp-acme 未运行，DNS-01 签发将失败"
  fi
}

cmd_add() {
  collect_interactive || return 0
  require_domain "$DOMAIN"

  if [[ "${WEBHOOK_MODE:-}" = "release" && "$SITE_TYPE" != "frontend" && "$SITE_TYPE" != "pm2" ]]; then
    die "仅 frontend / pm2 站点支持 webhook release；当前类型 ${SITE_TYPE} 请使用 --webhook=tag"
  fi
  if [[ "$SITE_TYPE" = "spring" ]]; then
    if [[ ! -f "${JAVA_MARKER:-/etc/java-init.done}" ]]; then
      _ensure_or_auto_install_component "devops,java" "尚未安装 Java 容器构建与运行时" || true
    fi
    ensure_java_runtime
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    if ! devops_bash_c 'command -v node >/dev/null 2>&1 && command -v pm2 >/dev/null 2>&1' 2>/dev/null; then
      _ensure_or_auto_install_component "devops,pm2" "尚未安装 Node.js / PM2 运行时" || true
    fi
  fi

  local _has_caddy_or_conf=0 _has_site_type=0
  if [[ -f "$(site_caddy_file "$DOMAIN" 2>/dev/null || true)" || -f "${NGINX_CONF}/${DOMAIN}.conf" ]] && ! _is_standalone_webhook_caddy "$DOMAIN"; then
    _has_caddy_or_conf=1
  fi
  [[ -f "$(site_type_file "$DOMAIN")" ]] && _has_site_type=1
  if [[ "$_has_caddy_or_conf" -eq 1 && "$_has_site_type" -eq 1 ]]; then
    if [[ "${YES:-0}" -eq 1 ]]; then
      die "站点 ${DOMAIN} 已存在，拒绝重复 add。请使用 update"
    fi
    confirm "站点 ${DOMAIN} 已存在，继续 add 可能覆盖配置。仍要继续？" "n" || { info "已取消"; return 0; }
  elif [[ "$_has_caddy_or_conf" -eq 1 || "$_has_site_type" -eq 1 || -d "${WWW_ROOT}/${DOMAIN}/.git" || -f "${WWW_ROOT}/${DOMAIN}/artisan" ]]; then
    warn "检测到站点 ${DOMAIN} 存在半成品状态或预置代码（缺完整 .caddy/.site-type），继续执行 add 续装..."
  fi

  _require_deploy_containers "$SITE_TYPE" || return 0

  if [[ "$SITE_TYPE" = "laravel" && "${NEED_DB:-y}" = "y" ]]; then
    [[ -z "${DB_CONNECTION:-}" ]] && DB_CONNECTION="$(_default_db_connection)"
    DB_CONNECTION="$(_normalize_db_connection "$DB_CONNECTION")"
    [[ -z "${DB_NAME:-}" ]] && { menu_fail "Laravel 默认启用数据库，请指定 --db-name 或在交互中填写 DB_DATABASE" || return 0; }
    _validate_db_name "$DB_NAME"
    _validate_laravel_db_config || return 0
  fi

  if [[ "${YES:-0}" -ne 1 ]]; then
    echo ""
    hr; info "配置确认"; hr
    printf "  %-18s %s\n" "域名"   "$DOMAIN"
    printf "  %-18s %s\n" "类型"   "$SITE_TYPE"
    if [[ "$SITE_TYPE" = "proxy" ]]; then
      printf "  %-18s %s\n" "部署" "Caddy 反代（不 clone）"
      printf "  %-18s %s\n" "反代上游" "${SITE_PROXY_PASS}"
    elif [[ "$SITE_TYPE" = "frontend" && "${WEBHOOK_MODE:-}" = "release" ]]; then
      printf "  %-18s %s\n" "部署"   "Webhook Release（不 clone）"
      printf "  %-18s %s\n" "仓库(匹配)" "${GIT_REPO}"
      printf "  %-18s %s\n" "Release" "${WEBHOOK_RELEASE_NAME}"
      printf "  %-18s %s\n" "附件关键字" "${WEBHOOK_ASSET_NAME:-不限制}"
      printf "  %-18s %s\n" "增量部署" \
        "$([[ "$(_webhook_normalize_incremental "${WEBHOOK_INCREMENTAL:-0}")" = 1 ]] && echo 是 || echo 否)"
    elif [[ "$SITE_TYPE" = "pm2" && "${WEBHOOK_MODE:-}" = "release" ]]; then
      printf "  %-18s %s\n" "部署"   "Webhook Gateway Release（不 clone）"
      printf "  %-18s %s\n" "仓库(匹配)" "${GIT_REPO}"
      printf "  %-18s %s\n" "Release" "${WEBHOOK_RELEASE_NAME}"
      printf "  %-18s %s\n" "附件关键字" "${WEBHOOK_ASSET_NAME:-不限制}"
    elif [[ -n "$GIT_REPO" ]]; then
      printf "  %-18s %s\n" "Git" "${GIT_REPO}${GIT_BRANCH:+ (${GIT_BRANCH})}"
    else
      printf "  %-18s %s\n" "Git" "跳过（使用 ${WWW_ROOT}/${DOMAIN} 现有代码）"
    fi
    if [[ "$SITE_TYPE" = "laravel" ]]; then
      printf "  %-18s %s\n" "PHP 容器" "$(_php_container_for_site "$DOMAIN")"
      if [[ "${NEED_DB:-y}" = "y" ]]; then
        printf "  %-18s %s\n" "数据库" "${DB_CONNECTION:-$(_default_db_connection)} @ ${DB_HOST:-$(_default_db_host "${DB_CONNECTION:-mysql}")} / ${DB_NAME:-?}"
        printf "  %-18s %s\n" "建库 / migrate / seed" "${CREATE_DB:-y} / ${RUN_MIGRATE:-y} / ${RUN_SEED:-y}"
      else
        printf "  %-18s %s\n" "数据库" "不配置（n）"
      fi
      printf "  %-18s %s\n" "Redis"   "${REDIS_HOST:-redis}:${REDIS_PORT:-6379}${REDIS_PASSWORD:+ (有密码)}"
      printf "  %-18s %s\n" "cron / Horizon" "${ADD_CRONTAB:-y} / ${NEED_HORIZON:-y}"
      printf "  %-18s %s\n" "APP_NAME" "${APP_NAME:-Laravel}"
      [[ "${SITE_MERCURE:-n}" = "y" ]] && printf "  %-18s %s\n" "Mercure" "已启用 (compat=${SITE_MERCURE_COMPAT:-8}${SITE_MERCURE_CORS:+, cors=${SITE_MERCURE_CORS}})"
      [[ ${#CUSTOM_ENV[@]} -gt 0 ]] && printf "  %-18s %s\n" "自定义 ENV" "${#CUSTOM_ENV[@]} 项"
    elif [[ "$SITE_TYPE" = "pm2" ]]; then
      printf "  %-18s %s\n" "PM2 端口" "${SITE_PM2_PORT:-自动分配}"
      printf "  %-18s %s\n" "PM2 命令" "${SITE_PM2_CMD:-自动检测}"
      printf "  %-18s %s\n" "构建" "${PM2_BUILD:-y}"
    elif [[ "$SITE_TYPE" = "spring" ]]; then
      printf "  %-18s %s\n" "端口" "${SITE_SPRING_PORT:-8080}（容器内）"
      printf "  %-18s %s\n" "Jar" "${SITE_SPRING_JAR:-自动}"
      printf "  %-18s %s\n" "构建" "${SPRING_BUILD:-有构建文件则构建}"
      if [[ "${SITE_SPRING_PROFILES_CLI:-0}" -eq 1 && ( -z "${SITE_SPRING_PROFILES}" || "${SITE_SPRING_PROFILES}" = "-" ) ]]; then
        printf "  %-18s %s\n" "Profile" "不设置"
      else
        printf "  %-18s %s\n" "Profile" "${SITE_SPRING_PROFILES:-prod}"
      fi
      [[ ${#CUSTOM_ENV[@]} -gt 0 ]] && printf "  %-18s %s\n" "自定义 ENV" "${#CUSTOM_ENV[@]} 项"
    elif [[ "$SITE_TYPE" = "proxy" ]]; then
      :
    else
      if [[ "${WEBHOOK_MODE:-}" = "release" ]]; then
        printf "  %-18s %s\n" "静态根" "${WWW_ROOT}/${DOMAIN}/（Release 产物直出）"
      else
        printf "  %-18s %s\n" "服务端构建" "${FRONTEND_BUILD:-n}${FRONTEND_BUILD_CMD:+ (${FRONTEND_BUILD_CMD})}"
        printf "  %-18s %s\n" "前端子目录" "${FRONTEND_ROOT:-自动 (dist 优先)}"
      fi
    fi
    printf "  %-18s %s\n" "SSL" "${SSL_DNS:-webroot}${SSL_STAGING:+ (staging)}${FORCE_SSL:+ +force}"
    echo ""
    confirm "确认执行？" "y" || { warn "已取消"; return 0; }
  fi

  ensure_placeholder_cert "$DOMAIN"
  normalize_nginx_cache_dir
  fix_nginx_main_pid_path
  normalize_nginx_conf_d
  normalize_nginx_ssl_trees

  echo ""
  hr; info "[1/6] Caddy 配置"; echo ""
  if [[ "$SITE_TYPE" = "laravel" ]]; then
    apply_site_php_version_cli "$DOMAIN"
    ensure_site_php_container "$DOMAIN"
    apply_site_sse_prefixes_cli "$DOMAIN"
    persist_site_mercure_config "$DOMAIN"
    info "Laravel 站点：Caddy 配置在代码、数据库与 .env 就绪后生成"
    write_site_type_file "$DOMAIN" "laravel"
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    info "PM2 站点：Caddy 反代在代码部署与 PM2 启动后生成"
    write_site_type_file "$DOMAIN" "pm2"
  elif [[ "$SITE_TYPE" = "spring" ]]; then
    info "Spring 站点：Caddy 反代在代码部署与 JVM 启动后生成"
    write_site_type_file "$DOMAIN" "spring"
  elif [[ "$SITE_TYPE" = "proxy" ]]; then
    mkdir -p "${WWW_ROOT}/${DOMAIN}/.well-known/acme-challenge"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${DOMAIN}" 2>/dev/null || true
    chmod a+rx "${WWW_ROOT}/${DOMAIN}" 2>/dev/null || true
    apply_site_proxy_pass_cli "$DOMAIN"
    [[ -n "$(proxy_pass_for_site "$DOMAIN")" ]] || {
      SITE_PROXY_PASS="$(_normalize_proxy_pass "${SITE_PROXY_PASS}")" \
        || { menu_fail "反代上游不能为空" || return 0; }
      write_site_proxy_pass "$DOMAIN" "$SITE_PROXY_PASS"
    }
    gen_nginx_proxy "$DOMAIN"
    _nginx_reload_or_die
    ok "Caddy 反代已生成（→ $(proxy_pass_for_site "$DOMAIN")）"
    write_site_type_file "$DOMAIN" "proxy"
  else
    if _adding_frontend_release_webhook; then
      info "前端站点：Webhook Release，Caddy 根目录 = 站点目录（待 Release 推送后写入产物）"
    else
      info "前端站点：Caddy 在代码部署后生成（未指定子目录时：有 dist 用 dist，否则站点根）"
    fi
  fi

  echo ""
  hr; info "[2/6] 部署代码"; echo ""
  local _fe_sub="" _release_wh=0
  if [[ "$SITE_TYPE" = "proxy" ]]; then
    info "反代站点：跳过代码部署"
  elif _adding_frontend_release_webhook; then
    _release_wh=1
    _fe_sub=""
    mkdir -p "${WWW_ROOT}/${DOMAIN}"
    chown "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${DOMAIN}" 2>/dev/null || true
    chmod a+rx "${WWW_ROOT}/${DOMAIN}" 2>/dev/null || true
    fix_site_readable_for_nginx "$DOMAIN" "frontend" ""
    info "Webhook Release：跳过 git clone"
    warn "请发布匹配的 Release 触发 webhook，或手动上传静态文件到 ${WWW_ROOT}/${DOMAIN}/"
  elif _adding_pm2_release_webhook; then
    mkdir -p "${WWW_ROOT}/${DOMAIN}/.well-known/acme-challenge" "${WWW_ROOT}/${DOMAIN}/logs" "${WWW_ROOT}/${DOMAIN}/data"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${DOMAIN}" 2>/dev/null || true
    info "Webhook Gateway Release：跳过 git clone"
    warn "请先在 ${WWW_ROOT}/${DOMAIN}/ 配置 .env.production 与 .env.production.local，再推送 gateway tag 触发 CI"
  else
    deploy_code "$DOMAIN" "$GIT_REPO" "$GIT_BRANCH"
    if [[ -n "${GIT_REF:-}" ]]; then
      _validate_git_ref "$GIT_REF" || die "无效 git ref: ${GIT_REF}"
      _git_fetch_checkout "${WWW_ROOT}/${DOMAIN}" "$GIT_REF"
    fi
    ok "代码部署完成"
  fi

  if _adding_webhook_release_site; then
    _cmd_add_webhook_release_site
  elif [[ "$SITE_TYPE" = "frontend" ]]; then
    if [[ "$_release_wh" -eq 0 ]]; then
      apply_site_frontend_build_cli "$DOMAIN"
      run_frontend_build_if_enabled "$DOMAIN"
      apply_site_frontend_root_cli "$DOMAIN"
      _fe_sub=$(effective_frontend_subdir "$DOMAIN")
      fix_site_readable_for_nginx "$DOMAIN" "frontend" "$_fe_sub"
    fi
    gen_nginx_frontend "$DOMAIN" "$_fe_sub"
    _nginx_reload_or_die
    ok "Caddy 配置已生成"
    write_site_type_file "$DOMAIN" "frontend"
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    mkdir -p "${WWW_ROOT}/${DOMAIN}/.well-known/acme-challenge"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${DOMAIN}/.well-known" 2>/dev/null || true
    apply_site_pm2_port_cli "$DOMAIN"
    apply_site_pm2_cmd_cli "$DOMAIN"
    apply_site_pm2_build_cli "$DOMAIN"
    local port
    port="$(allocate_pm2_port "$DOMAIN" "${SITE_PM2_PORT:-3000}")"
    _write_site_meta_atomic "$(site_pm2_port_file "$DOMAIN")" "$port" 664
    if ! _pm2_site_has_launchable_code "$DOMAIN"; then
      warn "站点目录尚无 package.json / ecosystem 配置，跳过 PM2 启动"
      warn "代码就绪后执行: deploy-site.sh update --domain=${DOMAIN}"
    else
      setup_pm2 "$DOMAIN"
    fi
    gen_nginx_pm2 "$DOMAIN"
    _nginx_reload_or_die
    ok "Caddy 反代已生成（→ $(_docker_host_gateway):$(pm2_port_for_site "$DOMAIN" || echo '?')）"
  elif [[ "$SITE_TYPE" = "spring" ]]; then
    mkdir -p "${WWW_ROOT}/${DOMAIN}/.well-known/acme-challenge"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${DOMAIN}/.well-known" 2>/dev/null || true
    setup_spring "$DOMAIN"
    gen_nginx_spring "$DOMAIN"
    _nginx_reload_or_die
    ok "Caddy 反代已生成（→ $(spring_container_name "$DOMAIN"):$(spring_listen_port "$DOMAIN")）"
  fi

  if [[ "${WEBHOOK_SAVED_ON_ADD:-0}" -ne 1 && "$SITE_TYPE" != "proxy" ]]; then
    _webhook_save_on_add
    WEBHOOK_SAVED_ON_ADD=1
  fi

  if [[ "${WEBHOOK_RELEASE_ADD_DONE:-0}" -ne 1 && "$SITE_TYPE" != "laravel" ]]; then
    echo ""
    hr; info "[3/6] SSL 证书"; echo ""
    local _ssl_fe=""
    [[ "$SITE_TYPE" = "frontend" ]] && _ssl_fe="${_fe_sub}"
    if _is_dns_mode "${SSL_DNS:-webroot}"; then
      if container_ok "lnmp-acme"; then
        issue_ssl "$DOMAIN" "$SITE_TYPE" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "$_ssl_fe"
      else
        warn "lnmp-acme 未运行，跳过 DNS-01 签发"
      fi
    else
      issue_ssl "$DOMAIN" "$SITE_TYPE" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "$_ssl_fe"
    fi
  fi

  if [[ "${WEBHOOK_RELEASE_ADD_DONE:-0}" -eq 1 ]]; then
    :
  elif [[ "$SITE_TYPE" = "laravel" ]]; then
    echo ""
    hr; info "[4/6] 数据库"; echo ""
    if [[ "${NEED_DB:-y}" = "y" && "${CREATE_DB:-y}" = "y" && -n "${DB_NAME:-}" ]]; then
      create_database "$DB_NAME" "$DB_PWD" "${DB_HOST:-}" "${DB_CONNECTION:-$(_default_db_connection)}"
    else
      info "跳过"
    fi

    echo ""
    hr; info "[5/6] Laravel 配置"; echo ""
    _QUEUE_CONN=""
    setup_laravel "$DOMAIN"
    local queue_conn="${_QUEUE_CONN:-sync}"

    if [[ "${NEED_DB:-y}" = "y" && "${RUN_MIGRATE:-y}" = "y" ]]; then
      run_migrations "$DOMAIN"
      [[ "${RUN_SEED:-y}" = "y" ]] && run_seed "$DOMAIN"
    fi

    echo ""
    hr; info "[6/6] 定时任务与 Horizon"; echo ""
    [[ "${ADD_CRONTAB:-y}" = "y" ]] && setup_crontab "$DOMAIN"
    [[ "${NEED_HORIZON:-y}" = "y" && "$queue_conn" = "redis" ]] && setup_horizon "$DOMAIN"
    [[ "${NEED_HORIZON:-y}" = "y" && "$queue_conn" != "redis" ]] && warn "Horizon 需要 Redis，当前: ${queue_conn}"

    echo ""
    hr; info "Caddy 配置"; echo ""
    gen_nginx_laravel "$DOMAIN"
    _nginx_reload_or_die
    ok "Caddy 配置已生成"

    if [[ "${WEBHOOK_RELEASE_ADD_DONE:-0}" -ne 1 ]]; then
      echo ""
      hr; info "SSL 证书"; echo ""
      if _is_dns_mode "${SSL_DNS:-webroot}"; then
        if container_ok "lnmp-acme"; then
          issue_ssl "$DOMAIN" "laravel" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "dist"
        else
          warn "lnmp-acme 未运行，跳过 DNS-01 签发"
        fi
      else
        issue_ssl "$DOMAIN" "laravel" "${SSL_DNS:-webroot}" "${FORCE_SSL:-}" "dist"
      fi
    fi

    echo ""
    hr
    ok "Laravel 部署完成"
    info "访问: https://${DOMAIN}"
    info "目录: ${WWW_ROOT}/${DOMAIN}"
    hr
  elif [[ "$SITE_TYPE" = "pm2" ]]; then
    echo ""
    hr; info "[4/6] 跳过（PM2 无数据库）"
    hr; info "[5/6] 跳过（PM2 无 PHP）"
    hr; info "[6/6] 跳过（PM2 无 crontab）"
    echo ""
    hr
    ok "PM2 站点部署完成"
    info "访问: https://${DOMAIN}"
    info "目录: ${WWW_ROOT}/${DOMAIN}"
    info "PM2: $(pm2_app_name "$DOMAIN")  端口: $(pm2_port_for_site "$DOMAIN" || echo '?')"
    info "日志: su - ${DEVOPS_USER} -c 'pm2 logs $(pm2_app_name "$DOMAIN")'"
    if [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]]; then
      info "请执行: $0 webhook setup（若尚未安装监听）"
    fi
    hr
  elif [[ "$SITE_TYPE" = "spring" ]]; then
    echo ""
    hr; info "[4/6] 跳过（Spring 不建库、不改应用配置）"
    hr; info "[5/6] 跳过（Spring 无 PHP）"
    hr; info "[6/6] 跳过（Spring 无 crontab）"
    echo ""
    hr
    ok "Spring 站点部署完成"
    info "访问: https://${DOMAIN}"
    info "目录: ${WWW_ROOT}/${DOMAIN}"
    info "容器: $(spring_container_name "$DOMAIN")  端口: $(spring_listen_port "$DOMAIN")（容器内，不映射到宿主机）"
    info "日志: docker logs $(spring_container_name "$DOMAIN")"
    info "容器与 Caddy 在同一 Docker 网络。应用若已配置主机名 mysql / postgres / redis，可以连到这些容器。脚本不建库，也不改 application.yml / application.properties"
    if [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]]; then
      info "请执行: $0 webhook setup（若尚未安装监听）"
    fi
    hr
  elif [[ "$SITE_TYPE" = "proxy" ]]; then
    echo ""
    hr; info "[4/6] 跳过（反代无数据库）"
    hr; info "[5/6] 跳过（反代无 PHP）"
    hr; info "[6/6] 跳过（反代无 crontab）"
    echo ""
    hr
    ok "反代站点部署完成"
    info "访问: https://${DOMAIN}"
    info "上游: $(proxy_pass_for_site "$DOMAIN")"
    hr
  else
    echo ""
    hr; info "[4/6] 跳过（前端无数据库）"
    hr; info "[5/6] 跳过（前端无 PHP）"
    hr; info "[6/6] 跳过（前端无 crontab）"
    echo ""

    local _fe_add _dist_add="${WWW_ROOT}/${DOMAIN}"
    if _adding_frontend_release_webhook || frontend_release_webhook_site "$DOMAIN" 2>/dev/null; then
      warn "静态文件待 Release 推送后由 Webhook 写入 ${WWW_ROOT}/${DOMAIN}/"
      info "请执行: $0 webhook setup（若尚未安装监听）"
    else
      _fe_add=$(effective_frontend_subdir "$DOMAIN")
      [[ -n "$_fe_add" ]] && _dist_add="${_dist_add}/${_fe_add}"
      if [[ ! -d "$_dist_add" ]] || [[ -z "$(ls -A "$_dist_add" 2>/dev/null)" ]]; then
        warn "构建目录 ${_dist_add} 不存在或为空"
        info "请本地构建后推送或使用 --frontend-build=y 在服务器构建"
      else
        ok "构建产物已就绪"
      fi
    fi

    echo ""
    hr
    ok "前端站点部署完成"
    info "访问: https://${DOMAIN}"
    info "目录: ${WWW_ROOT}/${DOMAIN}"
    hr
  fi

  [[ "${WEBHOOK_SAVED_ON_ADD:-0}" -eq 1 || "$SITE_TYPE" = "proxy" ]] || _webhook_save_on_add
  site_conf_sync "$DOMAIN"
}
