# shellcheck shell=bash
_validate_ipv4_addr() {
  local ip="${1:-}" o1 o2 o3 o4
  [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  o1="${BASH_REMATCH[1]}"; o2="${BASH_REMATCH[2]}"; o3="${BASH_REMATCH[3]}"; o4="${BASH_REMATCH[4]}"
  (( 10#$o1 <= 255 && 10#$o2 <= 255 && 10#$o3 <= 255 && 10#$o4 <= 255 ))
}

_collect_github_proxy_custom() {
  while true; do
    prompt "GitHub 代理地址 (如 https://ghfast.top；- 清空)"
    GH_PROXY="${PROMPT_RESULT%/}"
    if [[ "$GH_PROXY" = "-" || -z "$GH_PROXY" ]]; then GH_PROXY=""; return 0; fi
    if _validate_https_url "$GH_PROXY"; then
      return 0
    fi
    warn "无效 URL，请重新输入（须以 https:// 开头，或输入 - 清空）"
    interactive_tty_ok || die "无效 GitHub 代理地址: ${GH_PROXY}"
  done
}

collect_github_proxy() {
  echo ""
  info "当前: ${GH_PROXY:-<官方直连>}"
  local idx
  if [[ -n "${GH_PROXY:-}" ]]; then
    menu_select "GitHub 加速代理" \
      "保持当前不变" \
      "官方源（直连）" \
      "ghfast.top（推荐国内）" \
      "自定义"
    idx=$MENU_SELECT_RESULT
    case "$idx" in
      0) GH_PROXY="${GH_PROXY%/}"; return 0 ;;
      1) GH_PROXY="" ;;
      2) GH_PROXY="https://ghfast.top" ;;
      3) _collect_github_proxy_custom ;;
    esac
  else
    menu_select "GitHub 加速代理" \
      "ghfast.top（推荐国内）" \
      "官方源（直连）" \
      "自定义"
    idx=$MENU_SELECT_RESULT
    case "$idx" in
      0) GH_PROXY="https://ghfast.top" ;;
      1) GH_PROXY="" ;;
      2) _collect_github_proxy_custom ;;
    esac
  fi
}

collect_docker_mirrors() {
  local sel idx
  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT="1"
  menu_multi "Docker 镜像源（选「官方」或自定义输入 - 清空）" \
    "官方（直连，不写入 registry-mirrors）" \
    "DaoCloud（https://docker.m.daocloud.io，白名单，无 FrankenPHP）" \
    "腾讯云（https://ccr.ccs.tencentyun.com，仅腾讯云内网且无 FrankenPHP）" \
    "自定义（https://...，如阿里云专属加速地址）"
  sel=$MENU_MULTI_RESULT
  DOCKER_MIRRORS_STR=""
  # shellcheck disable=SC2034
  DOCKER_MIRRORS_EXPLICIT=1
  for idx in $sel; do
    case "$idx" in
      0) DOCKER_MIRRORS_STR="" ;;
      1) DOCKER_MIRRORS_STR+="${DOCKER_MIRRORS_STR:+,}https://docker.m.daocloud.io" ;;
      2) DOCKER_MIRRORS_STR+="${DOCKER_MIRRORS_STR:+,}https://ccr.ccs.tencentyun.com" ;;
      3)
        while true; do
          local m=""
          prompt "Docker 镜像源地址（https://...；- 清空）"
          m="${PROMPT_RESULT%/}"
          if [[ "$m" = "-" ]]; then
            DOCKER_MIRRORS_STR=""
            break
          fi
          if [[ -z "$m" ]]; then
            break
          fi
          if _validate_https_url "$m"; then
            DOCKER_MIRRORS_STR+="${DOCKER_MIRRORS_STR:+,}${m}"
            break
          fi
          warn "无效 Docker 镜像源: ${m}（须以 https:// 开头，或输入 - 清空）"
          interactive_tty_ok || die "无效 Docker 镜像源: ${m}"
        done
        ;;
    esac
  done
}

collect_node_mirror() {
  local idx
  menu_select "Node.js 二进制镜像源（当前: ${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}）" \
    "npmmirror（推荐国内）" \
    "官方 nodejs.org/dist" \
    "自定义"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0) FNM_NODE_DIST_MIRROR="https://npmmirror.com/mirrors/node" ;;
    1) FNM_NODE_DIST_MIRROR="https://nodejs.org/dist" ;;
    2)
      while true; do
        local nm=""
        prompt "Node 二进制镜像源（https://...；- 用官方）" "${FNM_NODE_DIST_MIRROR:-https://npmmirror.com/mirrors/node}"
        nm="${PROMPT_RESULT%/}"
        if [[ "$nm" = "-" || -z "$nm" ]]; then
          FNM_NODE_DIST_MIRROR="https://nodejs.org/dist"
          break
        fi
        if _validate_https_url "$nm"; then
          FNM_NODE_DIST_MIRROR="$nm"
          break
        fi
        warn "无效 URL，请重新输入（须以 https:// 开头，或输入 - 用官方）"
        interactive_tty_ok || die "无效 Node 镜像源: ${nm}"
      done
      ;;
  esac
}

collect_alpine_mirror() {
  local idx
  menu_select "PHP 系统源（Debian apt / Alpine apk，当前: ${ALPINE_MIRROR:-官方}）" \
    "阿里云内网 mirrors.cloud.aliyuncs.com（ECS 推荐）" \
    "阿里云 mirrors.aliyun.com" \
    "清华 mirrors.tuna.tsinghua.edu.cn" \
    "官方" \
    "自定义"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0) ALPINE_MIRROR="mirrors.cloud.aliyuncs.com" ;;
    1) ALPINE_MIRROR="mirrors.aliyun.com" ;;
    2) ALPINE_MIRROR="mirrors.tuna.tsinghua.edu.cn" ;;
    3) ALPINE_MIRROR="" ;;
    4)
      prompt "镜像主机名（如 mirrors.aliyun.com；- 用官方）" "${ALPINE_MIRROR:-mirrors.cloud.aliyuncs.com}"
      ALPINE_MIRROR=$PROMPT_RESULT
      [[ "$ALPINE_MIRROR" = "-" ]] && ALPINE_MIRROR=""
      [[ -z "$ALPINE_MIRROR" || "$ALPINE_MIRROR" =~ ^[A-Za-z0-9.-]+$ ]] || {
        warn "无效镜像主机名"
        ALPINE_MIRROR="mirrors.cloud.aliyuncs.com"
      }
      ;;
  esac
}

collect_php_version() {
  local idx
  menu_select "PHP 版本（当前: ${PHP_VERSION:-8.3}，FrankenPHP 仅 8.2–8.5）" \
    "8.3 (推荐)" "8.4" "8.5" "8.2" \
    "自定义主版本（如 8.3）"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0) PHP_VERSION="8.3" ;;
    1) PHP_VERSION="8.4" ;;
    2) PHP_VERSION="8.5" ;;
    3) PHP_VERSION="8.2" ;;
    4)
      while true; do
        prompt "主版本号 (X.Y)" "${PHP_VERSION:-8.3}"
        PHP_VERSION=$PROMPT_RESULT
        [[ -z "$PHP_VERSION" ]] && PHP_VERSION="8.3"
        if [[ "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] && _php_franken_ok "$PHP_VERSION"; then break; fi
        warn "无效版本：${PHP_VERSION}（FrankenPHP 仅支持 8.2–8.5）"
        interactive_tty_ok || die "无效 PHP 版本: ${PHP_VERSION}"
      done
      ;;
  esac
}

collect_extra_php_versions() {
  if [[ -z "${EXTRA_PHP_VERSIONS:-}" ]]; then
    confirm "启用额外 PHP 版本（与默认 ${PHP_VERSION} 共存）？" "n" || return 0
  fi
  echo ""
  info "额外 PHP 版本（与默认 ${PHP_VERSION} 共存，每版本独立 FrankenPHP 容器：lnmp-phpNN）"
  info "当前: ${EXTRA_PHP_VERSIONS:-<无>}"
  local -a _cands=(8.2 8.3 8.4 8.5)
  local -a _items=() _idx_ver=()
  local _c
  for _c in "${_cands[@]}"; do
    [[ "$_c" = "$PHP_VERSION" ]] && continue
    _items+=("$_c")
    _idx_ver+=("$_c")
  done
  _items+=("不启用 / 清空" "保持当前不变" "手动输入 CSV...")

  local sel
  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT=keep
  menu_multi "勾选要启用的额外 PHP 版本（同时选「保持当前」会忽略其他勾选）" "${_items[@]}"
  sel=$MENU_MULTI_RESULT

  if [[ -z "$sel" ]]; then
    info "保持原值不变: ${EXTRA_PHP_VERSIONS:-<无>}"
    return 0
  fi

  local _last1=$(( ${#_items[@]} - 1 ))
  local _last2=$(( ${#_items[@]} - 2 ))
  local _last3=$(( ${#_items[@]} - 3 ))

  for _i in $sel; do
    if [[ "$_i" -eq "$_last2" ]]; then
      info "保持原值不变: ${EXTRA_PHP_VERSIONS:-<无>}"
      return 0
    fi
  done
  for _i in $sel; do
    if [[ "$_i" -eq "$_last3" ]]; then
      EXTRA_PHP_VERSIONS=""
      info "已清空"
      return 0
    fi
  done
  for _i in $sel; do
    if [[ "$_i" -eq "$_last1" ]]; then
      while true; do
        local v
        prompt "EXTRA_PHP_VERSIONS（CSV，例 8.2,8.4；- 清空）" "${EXTRA_PHP_VERSIONS:-}"
        v=$PROMPT_RESULT
        if [[ "$v" = "-" ]]; then EXTRA_PHP_VERSIONS=""; return 0; fi
        v="${v//[[:space:]]/}"
        local out="" one bad=0
        local -a _vs=()
        IFS=',' read -ra _vs <<< "$v"
        for one in ${_vs[@]+"${_vs[@]}"}; do
          [[ -z "$one" ]] && continue
          if ! [[ "$one" =~ ^[0-9]+\.[0-9]+$ ]] || ! _php_franken_ok "$one"; then
            warn "无效 PHP 版本: $one（FrankenPHP 仅 8.2–8.5），请重新输入整行"
            interactive_tty_ok || die "无效额外 PHP 版本: $one"
            bad=1; break
          fi
          [[ "$one" = "$PHP_VERSION" ]] && { warn "已是默认 PHP 版本，跳过: $one"; continue; }
          case ",$out," in *",$one,"*) continue ;; esac
          out+="${out:+,}${one}"
        done
        [[ $bad -eq 1 ]] && continue
        EXTRA_PHP_VERSIONS="$out"
        return 0
      done
    fi
  done
  local out=""
  for _i in $sel; do
    [[ "$_i" -ge "${#_idx_ver[@]}" ]] && continue
    local v="${_idx_ver[$_i]}"
    case ",$out," in *",$v,"*) continue ;; esac
    out+="${out:+,}${v}"
  done
  EXTRA_PHP_VERSIONS="$out"
  info "已启用: ${EXTRA_PHP_VERSIONS:-<无>}"
}

collect_php_extensions() {
  local -a all_exts=(pdo_mysql pdo_pgsql opcache mysqli curl gd xml dom pcntl bcmath sockets mbstring zip exif intl fileinfo redis)
  echo ""
  info "当前已选: ${PHP_EXTENSIONS:-<空，默认全选>}"
  local sel
  if [[ -n "${PHP_EXTENSIONS:-}" ]]; then
    # shellcheck disable=SC2034
    MENU_MULTI_DEFAULT=keep
  fi
  menu_multi "PHP 扩展" "${all_exts[@]}"
  sel=$MENU_MULTI_RESULT
  local out=""
  for idx in $sel; do
    out+="${out:+,}${all_exts[$idx]}"
  done
  if [[ -z "$out" ]]; then
    if [[ -n "$PHP_EXTENSIONS" ]]; then
      info "保持当前不变"
      return 0
    fi
    out="pdo_mysql,opcache,mysqli,curl,gd,xml,dom,pcntl,bcmath,sockets,mbstring,zip,exif,intl,fileinfo,redis"
  fi
  PHP_EXTENSIONS="$out"
}

collect_mysql_password() {
  prompt_secret_confirm_into "MySQL root 密码" MYSQL_ROOT_PWD
}

collect_postgres_password() {
  prompt_secret_confirm_into "PostgreSQL 超级用户密码" POSTGRES_PWD
}

collect_redis_password() {
  prompt_secret_confirm_into "Redis 密码" REDIS_PASSWORD
}

collect_acme_email() {
  while true; do
    prompt "ACME 证书邮箱（用于 Let's Encrypt 注册）" "${ACME_EMAIL:-}"
    ACME_EMAIL=$PROMPT_RESULT
    [[ "$ACME_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] && break
    warn "邮箱格式无效：${ACME_EMAIL:-<空>}，请重新输入"
    interactive_tty_ok || die "无效 ACME 证书邮箱: ${ACME_EMAIL:-<空>}"
  done
}

collect_acme_ssl_dns_default() {
  info "deploy-site.sh 交互时未指定 --dns 的默认值（仅模式名，不含各云密钥）"
  local _i
  menu_select "默认 SSL 校验方式" \
    "webroot   (HTTP-01；最常见)" \
    "dns_cf    (Cloudflare API Token)" \
    "dns_ali   (阿里云 DNS Ali_Key/Secret)" \
    "dns_dp    (DNSPod DP_Id/DP_Key)" \
    "dns_gd    (GoDaddy)" \
    "dns_aws   (Route53)" \
    "dns_tencent (腾讯云 DNSPod API)"
  _i=$MENU_SELECT_RESULT
  case "$_i" in
    0) ACME_SSL_DNS_DEFAULT="webroot" ;;
    1) ACME_SSL_DNS_DEFAULT="dns_cf" ;;
    2) ACME_SSL_DNS_DEFAULT="dns_ali" ;;
    3) ACME_SSL_DNS_DEFAULT="dns_dp" ;;
    4) ACME_SSL_DNS_DEFAULT="dns_gd" ;;
    5) ACME_SSL_DNS_DEFAULT="dns_aws" ;;
    6) ACME_SSL_DNS_DEFAULT="dns_tencent" ;;
  esac
}

_ensure_root_pubkey_interactive() {
  _ssh_user_has_key root && return 0
  local src="" pk=""
  src="$(_ssh_src_authorized_keys)" || src=""
  mkdir -p /root/.ssh
  chmod 700 /root/.ssh
  if [[ -n "$src" && "$src" != "/root/.ssh/authorized_keys" ]] && confirm "检测到 /root/.ssh/authorized_keys 为空，是否从 ${src} 复制公钥到 root？" "y"; then
    cp "$src" /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/authorized_keys
    ok "已将公钥写入 /root/.ssh/authorized_keys"
    return 0
  fi
  while ! _ssh_user_has_key root; do
    prompt "root 尚无 SSH 公钥，请粘贴公钥整行（root 仅密钥登录必需）"
    pk="$PROMPT_RESULT"
    if [[ "$pk" =~ ^(ssh-(rsa|ed25519|dss)|ecdsa-sha2-[^[:space:]]+|sk-(ssh|ecdsa)-[^[:space:]]+)[[:space:]]+[A-Za-z0-9+/=]+ ]]; then
      printf '%s\n' "$pk" >> /root/.ssh/authorized_keys
      chmod 600 /root/.ssh/authorized_keys
      ok "已写入 /root/.ssh/authorized_keys"
      return 0
    fi
    warn "公钥格式无效（应以 ssh-ed25519 / ssh-rsa / ecdsa-* 开头），请重新输入"
    interactive_tty_ok || die "root 仅密钥登录需要有效的 /root/.ssh/authorized_keys"
  done
}

collect_ssh_config() {
  local idx
  menu_select "SSH root 登录策略" "root 仅密钥登录" "禁止 root 登录"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0)
      ROOT_LOGIN="prohibit-password"
      if [[ "$(_ssh_current_operator)" = "root" ]] && ! _ssh_user_has_key root; then
        _ensure_root_pubkey_interactive
      fi
      ;;
    1)
      ROOT_LOGIN="no"
      ;;
  esac

  menu_select "SSH 端口" "默认 22" "自定义"
  idx=$MENU_SELECT_RESULT
  if [[ "$idx" = "1" ]]; then
    local _def_port="${SSH_PORT:-22022}"
    [[ "$_def_port" = "22" ]] && _def_port="22022"
    while true; do
      prompt "SSH 端口 (1024-65535)" "$_def_port"
      SSH_PORT=$PROMPT_RESULT
      if [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1024 && SSH_PORT <= 65535 )); then
        break
      fi
      warn "端口范围 1024-65535，请重新输入"
      interactive_tty_ok || die "无效 SSH 端口: ${SSH_PORT}"
    done
  else
    SSH_PORT=22
  fi
}

collect_lnmp_services() {
  local sel
  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT="2"
  WANT_PM2=0
  menu_multi "LNMP 组件（Laravel 选 php；PM2 网关选 caddy + PM2；库/缓存可第三方；DNS-01 再加 acme.sh）" "caddy（无 PHP 时的 Web，自带 HTTPS）" "php（FrankenPHP，含 Caddy）" "mysql" "postgresql" "redis" "acme.sh（仅 DNS-01）" "phpMyAdmin" "PM2（宿主机 Node，deploy-site --type=pm2）"
  sel=$MENU_MULTI_RESULT
  LNMP_SERVICES=""
  local -a names=(caddy php mysql postgres redis acme phpmyadmin)
  local idx
  for idx in $sel; do
    if [[ "$idx" -eq 7 ]]; then WANT_PM2=1; continue; fi
    _append_service "${names[$idx]}"
  done
  if has_service "php"; then
    _lnmp_service_remove "caddy"
    info "已选 php：对外 Web 为 FrankenPHP（Caddy），无需再选 caddy"
  fi
  if ! has_service "php" && ! has_service "caddy"; then
    LNMP_SERVICES="caddy${LNMP_SERVICES:+,${LNMP_SERVICES}}"
    info "未选 php：已自动加入 caddy 作为 Web 入口"
  fi
  if has_service "phpmyadmin" && ! has_service "mysql"; then
    _append_service "mysql"
    info "已自动补充 mysql（phpMyAdmin 后端必需）"
  fi
  [[ "$WANT_PM2" = "1" ]] && info "已选 PM2（将安装 fnm + Node.js + pm2）"
}

_collect_image() {
  local _varname="$1" _title="$2" _default="$3"; shift 3
  local _cur="${!_varname:-$_default}"
  local -a _options=("保持当前不变（${_cur}）" "$@" "自定义（完整 镜像:TAG）")
  local _last=$(( ${#_options[@]} - 1 ))
  local _idx _val
  menu_select "${_title}（当前: ${_cur}）" "${_options[@]}"
  _idx=$MENU_SELECT_RESULT
  if [[ "$_idx" -eq 0 ]]; then
    return 0
  elif [[ "$_idx" -eq "$_last" ]]; then
    while true; do
      prompt "镜像:TAG" "$_cur"
      _val=$PROMPT_RESULT
      [[ -n "$_val" ]] || _val="$_default"
      if _validate_image_ref "$_val"; then
        printf -v "$_varname" '%s' "$_val"
        break
      fi
      warn "无效镜像引用: ${_val}"
      interactive_tty_ok || die "无效镜像引用: ${_val}"
    done
  else
    _val="${_options[$_idx]}"
    _val="${_val%% (*}"
    _val="${_val%% }"
    printf -v "$_varname" '%s' "$_val"
  fi
}

collect_caddy_image() {
  _collect_image CADDY_IMAGE "Caddy 镜像（无 PHP 时使用）" "${CADDY_IMAGE:-caddy:2.9.1-alpine}" \
    "caddy:2.9.1-alpine (推荐)"
}

collect_mysql_image() {
  _collect_image MYSQL_IMAGE "MySQL / MariaDB 镜像" "${MYSQL_IMAGE:-mysql:8.0.40}" \
    "mysql:8.0.40 (推荐)"
}

collect_postgres_image() {
  _collect_image POSTGRES_IMAGE "PostgreSQL 镜像" "${POSTGRES_IMAGE:-postgres:16.6-alpine}" \
    "postgres:16.6-alpine (推荐)"
}

collect_redis_image() {
  _collect_image REDIS_IMAGE "Redis 镜像" "${REDIS_IMAGE:-redis:7.4.2-alpine}" \
    "redis:7.4.2-alpine (推荐)"
}

collect_acme_image() {
  _collect_image ACME_IMAGE "acme.sh 镜像" "${ACME_IMAGE:-neilpang/acme.sh:3.1.1}" \
    "neilpang/acme.sh:3.1.1 (推荐)" "neilpang/acme.sh:3.0.7" "neilpang/acme.sh:3.0.6"
}

collect_phpmyadmin_image() {
  _collect_image PHPMYADMIN_IMAGE "phpMyAdmin 镜像" "${PHPMYADMIN_IMAGE:-phpmyadmin:5.2.2}" \
    "phpmyadmin:5.2.2 (推荐)"
}

collect_phpmyadmin_listen() {
  echo ""
  info "当前: ${PHPMYADMIN_BIND:-127.0.0.1}:${PHPMYADMIN_PORT:-8080}"
  local _i
  menu_select "phpMyAdmin 监听地址（建议仅本机+SSH 隧道，避免直接暴露公网）" \
    "保持当前（${PHPMYADMIN_BIND:-127.0.0.1}:${PHPMYADMIN_PORT:-8080}）" \
    "127.0.0.1:8080（仅本机/SSH 隧道，推荐）" \
    "0.0.0.0:8080（公网可达；务必用防火墙限制源 IP）" \
    "自定义"
  _i=$MENU_SELECT_RESULT
  case "$_i" in
    0) return 0 ;;
    1) PHPMYADMIN_BIND="127.0.0.1"; PHPMYADMIN_PORT="8080" ;;
    2) PHPMYADMIN_BIND="0.0.0.0";   PHPMYADMIN_PORT="8080" ;;
    3)
      while true; do
        prompt "监听地址 (IPv4)" "${PHPMYADMIN_BIND:-127.0.0.1}"
        PHPMYADMIN_BIND=$PROMPT_RESULT
        if _validate_ipv4_addr "$PHPMYADMIN_BIND"; then break; fi
        warn "无效 IPv4 监听地址: ${PHPMYADMIN_BIND}"
        interactive_tty_ok || die "无效 phpMyAdmin 监听地址: ${PHPMYADMIN_BIND}"
      done
      while true; do
        prompt "监听端口 (1-65535)" "${PHPMYADMIN_PORT:-8080}"
        PHPMYADMIN_PORT=$PROMPT_RESULT
        if _validate_port "$PHPMYADMIN_PORT"; then break; fi
        warn "无效端口"
        interactive_tty_ok || die "无效 phpMyAdmin 监听端口: ${PHPMYADMIN_PORT}"
      done
      ;;
  esac
}

collect_lnmp_stack_images() {
  has_service "caddy" && ! has_service "php" && collect_caddy_image
  has_service "mysql" && collect_mysql_image
  has_service "postgres" && collect_postgres_image
  has_service "redis" && collect_redis_image
  has_service "acme" && collect_acme_image
  if has_service "phpmyadmin"; then collect_phpmyadmin_image; collect_phpmyadmin_listen; fi
}

# PM2 网关：Caddy 反代 + 宿主机 PM2；postgres/redis 可选（可用第三方）
collect_lnmp_services_pm2_gateway() {
  LNMP_SERVICES="caddy"
  local sel idx
  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT=keep
  menu_multi "本机再装（回车=不装；Postgres/Redis 可用第三方）" "postgresql" "redis"
  sel=$MENU_MULTI_RESULT
  for idx in $sel; do
    case "$idx" in
      0) _append_service "postgres" ;;
      1) _append_service "redis" ;;
    esac
  done
  info "PM2 网关栈：${LNMP_SERVICES}"
}

_apply_quiet_network_defaults() {
  [[ -n "${GH_PROXY:-}" ]] || GH_PROXY="https://ghfast.top"
  GH_PROXY="${GH_PROXY%/}"
}

_collect_secret_or_auto() {
  local label="$1" var_name="$2" cur="${!2:-}"
  if [[ -n "$cur" ]]; then
    if confirm "${label} 已有已保存密码，是否沿用现有密码？" "y"; then
      return 0
    fi
  fi
  prompt_secret "${label}（回车 = 自动生成 24 位随机强密码并存入 /etc/lnmp-secrets.conf）"
  if [[ -n "$PROMPT_RESULT" ]]; then
    printf -v "$var_name" '%s' "$PROMPT_RESULT"
  else
    local gen=""
    if declare -F _init_generate_random_secret >/dev/null 2>&1; then
      gen="$(_init_generate_random_secret 24)"
    else
      gen="$(openssl rand -base64 36 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-24 || printf 'LnmpAuto%s%s' "$$" "${RANDOM:-1234}")"
    fi
    printf -v "$var_name" '%s' "$gen"
    ok "${label} 已自动生成（保存于 0600 密钥文件 ${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}）"
  fi
}

_collect_optional_acme_email_express() {
  while true; do
    prompt "ACME 证书邮箱（回车跳过，仅 DNS-01 acme.sh 注册必需）" "${ACME_EMAIL:-}"
    if [[ -z "$PROMPT_RESULT" ]]; then
      return 0
    fi
    if [[ "$PROMPT_RESULT" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
      ACME_EMAIL="$PROMPT_RESULT"
      return 0
    fi
    warn "邮箱格式无效：${PROMPT_RESULT}，请重输或直接回车跳过"
    interactive_tty_ok || die "无效 ACME 证书邮箱: ${PROMPT_RESULT}"
  done
}

_interactive_laravel_preset_install() {
  echo ""
  hr; info "Laravel 全栈预设（Docker + FrankenPHP + MySQL + Redis）"; hr; echo ""
  _apply_quiet_network_defaults
  DEVOPS_USER="${DEVOPS_USER:-devops}"
  PHP_VERSION="${PHP_VERSION:-8.3}"
  LNMP_SERVICES="php,mysql,redis"

  local mode_idx
  menu_select "选择配置模式" \
    "极速推荐默认（推荐：PHP ${PHP_VERSION} + MySQL 8.0 + Redis 7.4，密码支持回车自动生成）" \
    "自定义高级选项（自选 PHP 多版本、镜像源、扩展与账户登录项）"
  mode_idx=$MENU_SELECT_RESULT

  if [[ "$mode_idx" -eq 0 ]]; then
    # shellcheck disable=SC2034
    _DEVOPS_SKIP_PASSWD=1
    # shellcheck disable=SC2034
    DEVOPS_SSH_MODE="skip"
    _collect_secret_or_auto "MySQL root 密码" MYSQL_ROOT_PWD
    _collect_secret_or_auto "Redis 密码" REDIS_PASSWORD
    _collect_optional_acme_email_express
  else
    prompt "devops 用户名" "${DEVOPS_USER:-devops}"
    DEVOPS_USER=$PROMPT_RESULT
    collect_account_password_into "$DEVOPS_USER" DEVOPS_PWD _DEVOPS_SKIP_PASSWD
    collect_user_ssh_access_into "$DEVOPS_USER" DEVOPS_SSH_MODE DEVOPS_SSH_LINE
    collect_github_proxy
    collect_docker_mirrors
    collect_php_version
    collect_extra_php_versions
    collect_php_extensions
    collect_alpine_mirror
    collect_lnmp_stack_images
    _collect_secret_or_auto "MySQL root 密码" MYSQL_ROOT_PWD
    _collect_secret_or_auto "Redis 密码" REDIS_PASSWORD
    _collect_optional_acme_email_express
  fi

  echo ""
  hr; info "配置确认"; hr
  printf "  %-20s %s\n" "Devops 用户" "$DEVOPS_USER"
  printf "  %-20s %s\n" "LNMP 组件" "$LNMP_SERVICES"
  printf "  %-20s %s\n" "PHP 默认/额外版本" "${PHP_VERSION} / ${EXTRA_PHP_VERSIONS:-无}"
  printf "  %-20s %s\n" "MySQL / Redis" "${MYSQL_IMAGE} / ${REDIS_IMAGE}（密钥已就绪）"
  printf "  %-20s %s\n" "ACME 邮箱" "${ACME_EMAIL:-未设置（Caddy 自动签发无需）}"
  echo ""
  confirm "确认执行安装？" "y" || { warn "已取消"; return; }

  install_base_packages
  ensure_supervisor_service
  setup_devops_user
  if ! is_docker_ok; then install_docker; fi
  install_lnmp
  conf_save
  echo ""
  hr; ok "Laravel 全栈预设安装完成"; hr
  show_status
  info "下一步: deploy-site add --domain=app.example.com --git=..."
}

_interactive_spring_preset_install() {
  echo ""
  hr; info "Spring 容器栈预设（Docker + Caddy + Java 容器构建/运行时）"; hr; echo ""
  _apply_quiet_network_defaults
  DEVOPS_USER="${DEVOPS_USER:-devops}"
  LNMP_SERVICES="caddy"

  local mode_idx sel idx
  menu_select "选择配置模式" \
    "极速推荐默认（推荐：Caddy + Temurin 21 / Maven / Gradle 容器镜像）" \
    "自定义高级选项（自选镜像源与账户登录项）"
  mode_idx=$MENU_SELECT_RESULT

  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT=keep
  menu_multi "本机再装数据库/缓存容器（回车=不装，使用 RDS / 第三方库）" "mysql" "postgresql" "redis"
  sel=$MENU_MULTI_RESULT
  for idx in $sel; do
    case "$idx" in
      0) _append_service "mysql" ;;
      1) _append_service "postgres" ;;
      2) _append_service "redis" ;;
    esac
  done

  if [[ "$mode_idx" -eq 0 ]]; then
    # shellcheck disable=SC2034
    _DEVOPS_SKIP_PASSWD=1
    # shellcheck disable=SC2034
    DEVOPS_SSH_MODE="skip"
  else
    prompt "devops 用户名" "${DEVOPS_USER:-devops}"
    DEVOPS_USER=$PROMPT_RESULT
    collect_account_password_into "$DEVOPS_USER" DEVOPS_PWD _DEVOPS_SKIP_PASSWD
    collect_user_ssh_access_into "$DEVOPS_USER" DEVOPS_SSH_MODE DEVOPS_SSH_LINE
    collect_github_proxy
    collect_docker_mirrors
    collect_lnmp_stack_images
  fi
  has_service "mysql" && _collect_secret_or_auto "MySQL root 密码" MYSQL_ROOT_PWD
  has_service "postgres" && _collect_secret_or_auto "PostgreSQL 密码" POSTGRES_PWD
  has_service "redis" && _collect_secret_or_auto "Redis 密码" REDIS_PASSWORD
  _collect_optional_acme_email_express

  echo ""
  hr; info "配置确认"; hr
  printf "  %-20s %s\n" "Devops 用户" "$DEVOPS_USER"
  printf "  %-20s %s\n" "LNMP 组件" "$LNMP_SERVICES"
  printf "  %-20s %s\n" "Java 运行镜像" "$JAVA_IMAGE"
  printf "  %-20s %s\n" "ACME 邮箱" "${ACME_EMAIL:-未设置}"
  echo ""
  confirm "确认执行安装？" "y" || { warn "已取消"; return; }

  install_base_packages
  ensure_supervisor_service
  setup_devops_user
  if ! is_docker_ok; then install_docker; fi
  install_lnmp
  install_java
  conf_save
  echo ""
  hr; ok "Spring 容器栈预设安装完成"; hr
  show_status
  info "下一步: deploy-site add --type=spring --domain=api.example.com --git=..."
}

_interactive_pm2_gateway_install() {
  echo ""
  hr; info "PM2 网关栈（最小安装）"; hr; echo ""
  info "将安装：Docker → devops 用户 → caddy → PM2"
  info "不含 PHP / MySQL / acme.sh；Postgres/Redis 回车跳过（可用第三方）"
  echo ""

  _apply_quiet_network_defaults
  DEVOPS_USER="${DEVOPS_USER:-devops}"
  NODE_VERSION="${NODE_VERSION:-22}"

  prompt "devops 用户名" "${DEVOPS_USER:-devops}"
  DEVOPS_USER=$PROMPT_RESULT
  collect_account_password_into "$DEVOPS_USER" DEVOPS_PWD _DEVOPS_SKIP_PASSWD
  collect_user_ssh_access_into "$DEVOPS_USER" DEVOPS_SSH_MODE DEVOPS_SSH_LINE
  collect_github_proxy
  collect_docker_mirrors
  collect_node_version
  collect_npm_registry
  collect_lnmp_services_pm2_gateway
  collect_lnmp_stack_images
  has_service "postgres" && collect_postgres_password
  has_service "redis" && collect_redis_password
  collect_acme_email

  echo ""
  hr; info "配置确认"; hr
  printf "  %-20s %s\n" "GitHub 代理" "${GH_PROXY:-无}"
  printf "  %-20s %s\n" "Devops 用户" "$DEVOPS_USER"
  printf "  %-20s %s\n" "Docker 镜像源" "${DOCKER_MIRRORS_STR:-官方}"
  printf "  %-20s %s\n" "LNMP 组件" "$LNMP_SERVICES"
  printf "  %-20s %s\n" "Caddy 镜像" "$CADDY_IMAGE"
  has_service "postgres" && printf "  %-20s %s\n" "PostgreSQL 镜像" "$POSTGRES_IMAGE"
  has_service "redis" && printf "  %-20s %s\n" "Redis 镜像" "$REDIS_IMAGE"
  printf "  %-20s %s\n" "Node.js" "${NODE_VERSION:-22}"
  printf "  %-20s %s\n" "npm registry" "${NPM_REGISTRY:-官方}"
  printf "  %-20s %s\n" "ACME 邮箱" "$ACME_EMAIL"
  echo ""
  confirm "确认执行？" "y" || { warn "已取消"; return; }

  install_base_packages
  ensure_supervisor_service

  setup_devops_user
  if ! is_docker_ok; then install_docker; fi
  install_lnmp
  install_pm2

  conf_save
  echo ""
  hr; ok "PM2 网关栈安装完成"; hr
  show_status
  info "下一步: deploy-site.sh add --type=pm2 --domain=api.example.com ..."
}

_interactive_doctor() {
  DOCTOR_FIX=0 DOCTOR_JSON=0 run_init_doctor || true
  if (( DOCTOR_WARN_COUNT + DOCTOR_FAIL_COUNT > 0 )); then
    echo ""
    if confirm "检测到待修复/告警项，是否立即执行安全自愈 (doctor --fix)？" "y"; then
      DOCTOR_FIX=1 DOCTOR_JSON=0 run_init_doctor || true
    fi
  fi
}

_interactive_cli_links() {
  local idx bin_dir="${LNMP_BIN_DIR:-/usr/local/bin}"
  menu_select "全局命令软链 (${bin_dir})" \
    "注册/更新全局软链 (lnmp-init / deploy-site.sh / deploy-site)" \
    "移除全局命令软链 (--remove)" \
    "返回主菜单"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0)
      ( lnmp_install_cli_links "${SCRIPT_DIR}" install ) || warn "注册全局命令软链失败"
      ;;
    1)
      ( lnmp_install_cli_links "${SCRIPT_DIR}" remove ) || warn "移除全局命令软链失败"
      ;;
    *) return 0 ;;
  esac
}

# ═══════════════════════════════════════════════
#  交互模式
# ═══════════════════════════════════════════════
interactive_setup() {
  interactive_tty_ok || die "交互模式需要终端（TTY），非交互环境请传入子命令（见 $0 --help）"

  while true; do
    clear 2>/dev/null || true
    hr
    info "环境部署管理 v${VERSION}"
    hr
    local _i
    menu_select "请选择操作" \
      "查看状态" \
      "巡检与自愈 (Doctor)" \
      "Laravel 全栈预设（Docker + FrankenPHP + MySQL + Redis）" \
      "PM2 网关栈预设（Docker + Caddy + PM2；库/缓存可选）" \
      "Spring 容器栈预设（Docker + Caddy + Java 运行时；库/缓存可选）" \
      "全新安装（完整自定义向导）" \
      "一键重装 LNMP（沿用上次配置，跳过所有问询）" \
      "更新配置（含 PHP 多版本、镜像源、SSH 等）" \
      "安装单个组件" \
      "账户管理（用户/组/密码/SSH 公钥/AllowUsers）" \
      "注册全局命令软链" \
      "卸载单个组件" \
      "退出"
    _i=$MENU_SELECT_RESULT
    echo ""
    case "$_i" in
      0) show_status ;;
      1) _interactive_doctor ;;
      2) _interactive_laravel_preset_install ;;
      3) _interactive_pm2_gateway_install ;;
      4) _interactive_spring_preset_install ;;
      5) _interactive_full_install ;;
      6) _interactive_oneclick_reinstall ;;
      7) _interactive_config ;;
      8) _interactive_install_one ;;
      9) _interactive_account_mgmt ;;
      10) _interactive_cli_links ;;
      11) _interactive_uninstall_one ;;
      12) echo ""; ok "退出"; exit 0 ;;
    esac
    echo ""
    _ui_wait_enter
  done
}

_interactive_oneclick_reinstall() {
  echo ""
  hr; info "一键重装 LNMP（沿用上次配置）"; hr; echo ""
  if [[ -z "${LNMP_SERVICES:-}" ]]; then
    warn "未检测到上次 LNMP 配置（${CONF_FILE}），请先走「全新安装」或「安装单个组件」"
    return
  fi
  printf "  %-20s %s\n" "Devops 用户" "$DEVOPS_USER"
  printf "  %-20s %s\n" "LNMP 组件" "$LNMP_SERVICES"
  if has_service "caddy" && ! has_service "php"; then printf "  %-20s %s\n" "Caddy 镜像" "$CADDY_IMAGE"; fi
  if has_service "mysql"; then printf "  %-20s %s\n" "MySQL 镜像" "$MYSQL_IMAGE"; fi
  if has_service "postgres"; then printf "  %-20s %s\n" "PostgreSQL 镜像" "$POSTGRES_IMAGE"; fi
  if has_service "redis"; then printf "  %-20s %s\n" "Redis 镜像" "$REDIS_IMAGE"; fi
  if has_service "acme"; then printf "  %-20s %s\n" "ACME 镜像" "$ACME_IMAGE"
                              printf "  %-20s %s\n" "ACME 邮箱" "${ACME_EMAIL:-<未设置>}"; fi
  if has_service "phpmyadmin"; then printf "  %-20s %s\n" "phpMyAdmin 镜像" "$PHPMYADMIN_IMAGE"
                                    printf "  %-20s %s\n" "phpMyAdmin 监听" "${PHPMYADMIN_BIND}:${PHPMYADMIN_PORT}"; fi
  if has_service "php"; then
    printf "  %-20s %s\n" "PHP 默认版本" "${PHP_VERSION:-<未设置>}"
    printf "  %-20s %s\n" "PHP 额外版本" "${EXTRA_PHP_VERSIONS:-<无>}"
    printf "  %-20s %s\n" "PHP 扩展" "${PHP_EXTENSIONS:-<未设置>}"
    printf "  %-20s %s\n" "PHP 系统源" "${ALPINE_MIRROR:-官方}"
  fi
  echo ""
  confirm "确认按上述配置执行 install_lnmp？" "y" || { warn "已取消"; return; }
  install_lnmp
  ok "一键重装完成"
}

_interactive_full_install() {
  _ui_tty ""
  _ui_tty "══════════════════════════════════════════════"
  _ui_tty "  完整安装向导"
  _ui_tty "══════════════════════════════════════════════"
  _ui_tty ""

  local sel
  # shellcheck disable=SC2034
  MENU_MULTI_DEFAULT="2,3"
  menu_multi "选择要安装的模块（回车=Docker + FrankenPHP 栈）" \
    "等保加固 (cyber 三权用户)" \
    "Docker (FrankenPHP 栈前置)" \
    "FrankenPHP 栈 (php，含 Caddy；库/缓存可选)" \
    "Node.js (fnm)" \
    "PM2 (依赖 Node.js，deploy-site 用)" \
    "Java 运行时（容器镜像，deploy-site --type=spring）" \
    "SSH 安全策略 (改端口/禁 root)" \
    "Firewalld (防火墙)" \
    "BBR (TCP 拥塞)" \
    "Oh-My-Zsh" \
    "Wheel 管理员" \
    "saferm 安全删除"
  sel=$MENU_MULTI_RESULT
  if [[ -z "$sel" ]]; then
    warn "未选择任何模块"
    return
  fi

  local sel_ssh=0 sel_cyber=0 sel_bbr=0 sel_zsh=0 sel_fire=0 sel_docker=0 sel_lnmp=0 sel_node=0 sel_pm2=0 sel_java=0 sel_wheel=0 sel_saferm=0
  for idx in $sel; do
    case "$idx" in
      0) sel_cyber=1 ;; 1) sel_docker=1 ;; 2) sel_lnmp=1 ;; 3) sel_node=1 ;;
      4) sel_pm2=1 ;; 5) sel_java=1 ;; 6) sel_ssh=1 ;;  7) sel_fire=1 ;;  8) sel_bbr=1 ;;
      9) sel_zsh=1 ;; 10) sel_wheel=1 ;; 11) sel_saferm=1 ;;
    esac
  done

  if [[ $sel_lnmp -eq 1 && $sel_docker -eq 0 ]] && ! is_docker_ok; then
    info "已自动补充 Docker（FrankenPHP 栈依赖）"
    sel_docker=1
  fi
  if [[ $sel_pm2 -eq 1 && $sel_node -eq 0 ]] && ! is_node_ok; then
    info "已自动补充 Node.js（PM2 依赖）"
    sel_node=1
  fi
  if [[ $sel_java -eq 1 && $sel_docker -eq 0 ]] && ! is_docker_ok; then
    info "已自动补充 Docker（Java 运行时是容器镜像）"
    sel_docker=1
  fi

  _apply_quiet_network_defaults
  DEVOPS_USER="${DEVOPS_USER:-devops}"
  PHP_VERSION="${PHP_VERSION:-8.3}"
  NODE_VERSION="${NODE_VERSION:-22}"

  local _express_mode=0 _mode_i
  menu_select "参数配置方式" \
    "极速推荐默认（推荐：采用推荐版本/镜像源，数据库密码支持回车自动生成）" \
    "自定义高级选项（逐项选择版本、镜像、扩展与网络源）"
  _mode_i=$MENU_SELECT_RESULT
  [[ "$_mode_i" -eq 0 ]] && _express_mode=1

  if [[ $sel_cyber -eq 0 && $_express_mode -eq 0 ]]; then
    prompt "devops 用户名" "${DEVOPS_USER:-devops}"
    DEVOPS_USER=$PROMPT_RESULT
  fi

  if [[ $sel_wheel -eq 1 ]]; then
    prompt "wheel 管理员用户名" "${WHEEL_USER:-admin}"
    WHEEL_USER=$PROMPT_RESULT
  fi

  if [[ $sel_cyber -eq 0 ]]; then
    if [[ $_express_mode -eq 1 ]]; then
      # shellcheck disable=SC2034
      _DEVOPS_SKIP_PASSWD=1
      # shellcheck disable=SC2034
      DEVOPS_SSH_MODE="skip"
    else
      collect_account_password_into "$DEVOPS_USER" DEVOPS_PWD _DEVOPS_SKIP_PASSWD
      collect_user_ssh_access_into "$DEVOPS_USER" DEVOPS_SSH_MODE DEVOPS_SSH_LINE
    fi
  fi
  if [[ $sel_wheel -eq 1 ]]; then
    collect_account_password_into "$WHEEL_USER" WHEEL_PWD WHEEL_SKIP_PASSWD_PROMPT
    if [[ "$WHEEL_USER" = "$DEVOPS_USER" ]]; then
      # shellcheck disable=SC2034
      WHEEL_SSH_MODE="${DEVOPS_SSH_MODE:-skip}"
      # shellcheck disable=SC2034
      WHEEL_SSH_LINE="${DEVOPS_SSH_LINE:-}"
    else
      collect_user_ssh_access_into "$WHEEL_USER" WHEEL_SSH_MODE WHEEL_SSH_LINE
    fi
    # shellcheck disable=SC2034
    WHEEL_SKIP_PASSWD_PROMPT=1
  fi

  local _asked_proxy=0
  if [[ $_express_mode -eq 0 ]]; then
    if [[ $sel_docker -eq 1 || $sel_node -eq 1 || $sel_pm2 -eq 1 || $sel_zsh -eq 1 ]]; then
      collect_github_proxy
      _asked_proxy=1
    fi
    if [[ $sel_docker -eq 1 ]]; then collect_docker_mirrors; fi
  fi

  if [[ $sel_lnmp -eq 1 ]]; then
    collect_lnmp_services
    if [[ "${WANT_PM2:-0}" = "1" ]]; then
      sel_pm2=1
      if [[ $sel_node -eq 0 ]] && ! is_node_ok; then
        info "已自动补充 Node.js（PM2 依赖）"
        sel_node=1
      fi
    fi
    if [[ $_express_mode -eq 0 ]]; then
      if [[ $_asked_proxy -eq 0 && ( $sel_node -eq 1 || $sel_pm2 -eq 1 ) ]]; then
        collect_github_proxy
      fi
      if has_service "php"; then
        collect_php_version
        collect_extra_php_versions
        collect_php_extensions
        collect_alpine_mirror
      fi
      collect_lnmp_stack_images
      if has_service "mysql"; then collect_mysql_password; fi
      if has_service "postgres"; then collect_postgres_password; fi
      if has_service "redis"; then collect_redis_password; fi
      if has_service "php" || has_service "caddy" || has_service "acme"; then
        collect_acme_email
      fi
      if has_service "acme"; then
        collect_acme_ssl_dns_default
      fi
    else
      has_service "mysql" && _collect_secret_or_auto "MySQL root 密码" MYSQL_ROOT_PWD
      has_service "postgres" && _collect_secret_or_auto "PostgreSQL 密码" POSTGRES_PWD
      has_service "redis" && _collect_secret_or_auto "Redis 密码" REDIS_PASSWORD
      if has_service "acme"; then
        collect_acme_email
        collect_acme_ssl_dns_default
      else
        _collect_optional_acme_email_express
      fi
    fi
  fi

  if [[ $sel_node -eq 1 && $_express_mode -eq 0 ]]; then collect_node_version; collect_npm_registry; fi

  if [[ $sel_ssh -eq 1 ]]; then
    collect_ssh_config
    if [[ "$ROOT_LOGIN" = "no" && $sel_wheel -eq 0 && "$(_ssh_current_operator)" = "root" ]]; then
      if confirm "已选禁止 root 登录但未勾选 Wheel 管理员，是否一并配置 Wheel 管理员以免无 sudo 权限？" "y"; then
        sel_wheel=1
        prompt "wheel 管理员用户名" "${WHEEL_USER:-admin}"
        WHEEL_USER=$PROMPT_RESULT
        collect_account_password_into "$WHEEL_USER" WHEEL_PWD WHEEL_SKIP_PASSWD_PROMPT
        collect_user_ssh_access_into "$WHEEL_USER" WHEEL_SSH_MODE WHEEL_SSH_LINE
        # shellcheck disable=SC2034
        WHEEL_SKIP_PASSWD_PROMPT=1
      fi
    fi
  fi

  echo ""
  hr; info "配置确认"; hr
  printf "  %-20s %s\n" "GitHub 代理" "${GH_PROXY:-无}"
  printf "  %-20s %s\n" "Devops 用户" "$DEVOPS_USER"
  if [[ $sel_docker -eq 1 ]]; then printf "  %-20s %s\n" "Docker 镜像源" "${DOCKER_MIRRORS_STR:-官方}"; fi
  if [[ $sel_lnmp -eq 1 ]]; then
    printf "  %-20s %s\n" "LNMP 组件" "$LNMP_SERVICES"
    if has_service "caddy" && ! has_service "php"; then printf "  %-20s %s\n" "Caddy 镜像" "$CADDY_IMAGE"; fi
    if has_service "mysql"; then printf "  %-20s %s\n" "MySQL 镜像" "$MYSQL_IMAGE"; fi
    if has_service "postgres"; then printf "  %-20s %s\n" "PostgreSQL 镜像" "$POSTGRES_IMAGE"; fi
    if has_service "redis"; then printf "  %-20s %s\n" "Redis 镜像" "$REDIS_IMAGE"; fi
    if has_service "acme"; then printf "  %-20s %s\n" "ACME 镜像" "$ACME_IMAGE"; fi
    if has_service "phpmyadmin"; then
      printf "  %-20s %s\n" "phpMyAdmin 镜像" "$PHPMYADMIN_IMAGE"
      printf "  %-20s %s\n" "phpMyAdmin 监听" "${PHPMYADMIN_BIND}:${PHPMYADMIN_PORT}"
    fi
    if has_service "php"; then
      printf "  %-20s %s\n" "PHP 版本（默认）" "$PHP_VERSION"
      printf "  %-20s %s\n" "PHP 版本（额外）" "${EXTRA_PHP_VERSIONS:-无}"
      printf "  %-20s %s\n" "PHP 扩展" "$PHP_EXTENSIONS"
      printf "  %-20s %s\n" "PHP 系统源" "${ALPINE_MIRROR:-官方}"
    fi
    if has_service "mysql"; then printf "  %-20s %s\n" "MySQL" "已设置"; fi
    if has_service "postgres"; then printf "  %-20s %s\n" "PostgreSQL" "已设置"; fi
    if has_service "php" || has_service "caddy" || has_service "acme"; then
      printf "  %-20s %s\n" "ACME 邮箱" "$ACME_EMAIL"
    fi
    if has_service "acme"; then
      printf "  %-20s %s\n" "ACME SSL 默认" "${ACME_SSL_DNS_DEFAULT:-webroot}"
    fi
  fi
  if [[ $sel_ssh -eq 1 ]]; then printf "  %-20s %s\n" "SSH" "root=${ROOT_LOGIN}, 端口=${SSH_PORT}"; fi
  if [[ $sel_wheel -eq 1 ]]; then printf "  %-20s %s\n" "Wheel 管理员" "$WHEEL_USER"; fi
  if [[ $sel_node -eq 1 ]]; then
    printf "  %-20s %s\n" "Node.js" "${NODE_VERSION:-22}"
    printf "  %-20s %s\n" "npm registry" "${NPM_REGISTRY:-官方}"
  fi
  if [[ $sel_pm2 -eq 1 ]]; then printf "  %-20s %s\n" "PM2" "安装"; fi
  if [[ $sel_java -eq 1 ]]; then printf "  %-20s %s\n" "Java 运行时" "容器镜像"; fi
  if [[ $sel_saferm -eq 1 ]]; then printf "  %-20s %s\n" "saferm" "安装"; fi
  echo ""

  confirm "确认执行？" "y" || { warn "已取消"; return; }

  install_base_packages
  ensure_supervisor_service

  if [[ $sel_bbr -eq 1 ]]; then install_bbr; fi
  if [[ $sel_fire -eq 1 ]]; then install_firewall; fi

  if [[ $sel_cyber -eq 1 ]]; then setup_cyber_users skip-devops; fi
  setup_devops_user
  if [[ $sel_wheel -eq 1 ]]; then setup_wheel_user; fi

  if [[ $sel_docker -eq 1 ]]; then install_docker; fi
  if [[ $sel_lnmp -eq 1 ]]; then install_lnmp; fi
  if [[ $sel_node -eq 1 ]]; then install_node; fi
  if [[ $sel_pm2 -eq 1 ]]; then install_pm2; fi
  if [[ $sel_java -eq 1 ]]; then install_java; fi
  if [[ $sel_zsh -eq 1 ]]; then install_zsh; fi
  if [[ $sel_ssh -eq 1 ]]; then install_ssh; fi
  if [[ $sel_saferm -eq 1 ]]; then install_saferm; fi

  conf_save

  echo ""
  hr; ok "全部安装完成"; hr
  show_status
}

_interactive_install_one() {
  while true; do
    local idx
    menu_select "选择要安装的组件（按高频排序）" \
      "LNMP (全部，推荐)" \
      "LNMP - php" \
      "LNMP - mysql" \
      "LNMP - postgresql" \
      "LNMP - redis" \
      "LNMP - caddy" \
      "LNMP - acme" \
      "LNMP - phpMyAdmin" \
      "Docker" \
      "Node.js (fnm)" \
      "PM2 (联动 Node.js)" \
      "Java 运行时（容器镜像）" \
      "Devops 用户" \
      "Wheel 管理员" \
      "SSH 安全策略" \
      "Firewalld" \
      "BBR" \
      "Oh-My-Zsh" \
      "saferm 安全删除" \
      "等保加固" \
      "返回主菜单"
    idx=$MENU_SELECT_RESULT

    case "$idx" in
      0)
        DEVOPS_USER="${DEVOPS_USER:-devops}"
        collect_lnmp_services
        PHP_VERSION="${PHP_VERSION:-8.3}"
        if has_service "php"; then
          collect_php_version
          collect_extra_php_versions
          collect_php_extensions
          collect_alpine_mirror
        fi
        collect_lnmp_stack_images
        if has_service "mysql"; then collect_mysql_password; fi
        if has_service "postgres"; then collect_postgres_password; fi
        if has_service "redis"; then collect_redis_password; fi
        if has_service "php" || has_service "caddy" || has_service "acme"; then
          collect_acme_email
        fi
        if has_service "acme"; then
          collect_acme_ssl_dns_default
        fi
        install_lnmp
        if [[ "${WANT_PM2:-0}" = "1" ]]; then
          if ! is_node_ok; then collect_github_proxy; collect_node_version; collect_npm_registry; install_node; fi
          install_pm2
        fi
        ;;
      1)  collect_php_version; collect_extra_php_versions; collect_php_extensions; collect_alpine_mirror
          collect_acme_email
          _append_service "php"; install_lnmp "php" ;;
      2)  collect_mysql_image; collect_mysql_password; _append_service "mysql"; install_lnmp "mysql" ;;
      3)  collect_postgres_image; collect_postgres_password; _append_service "postgres"; install_lnmp "postgres" ;;
      4)  collect_redis_image; collect_redis_password; _append_service "redis"; install_lnmp "redis" ;;
      5)
          if _php_service_deployed; then
            warn "已部署 php（FrankenPHP 内含 Caddy），无需再安装独立 caddy 容器；如需切换请先卸载 php"
            echo ""
            continue
          fi
          collect_caddy_image; collect_acme_email
          _lnmp_service_remove "php"
          _append_service "caddy"
          install_lnmp "caddy"
          ;;
      6)  collect_acme_image; collect_acme_email; collect_acme_ssl_dns_default; _append_service "acme"; install_lnmp "acme" ;;
      7)  collect_phpmyadmin_image; collect_phpmyadmin_listen
          if ! has_service "mysql"; then collect_mysql_image; collect_mysql_password; _append_service "mysql"; fi
          _append_service "phpmyadmin"; install_lnmp "phpmyadmin" ;;
      8)  collect_github_proxy; collect_docker_mirrors; install_docker ;;
      9)  prompt "devops 用户名" "${DEVOPS_USER:-devops}"; DEVOPS_USER=$PROMPT_RESULT; collect_github_proxy; collect_node_version; collect_npm_registry; install_node ;;
      10) prompt "devops 用户名" "${DEVOPS_USER:-devops}"; DEVOPS_USER=$PROMPT_RESULT
          if ! is_node_ok; then collect_github_proxy; collect_node_version; collect_npm_registry; fi
          install_pm2 ;;
      11) install_java ;;
      12) prompt "devops 用户名" "${DEVOPS_USER:-devops}"; DEVOPS_USER=$PROMPT_RESULT; setup_devops_user ;;
      13) prompt "wheel 管理员用户名" "${WHEEL_USER:-admin}"; WHEEL_USER=$PROMPT_RESULT; setup_wheel_user ;;
      14) collect_ssh_config; install_ssh ;;
      15) install_firewall ;;
      16) install_bbr ;;
      17) collect_github_proxy; install_zsh ;;
      18) install_saferm ;;
      19) setup_cyber_users ;;
      20) return 0 ;;
    esac
    conf_save
    echo ""
  done
}

_interactive_uninstall_one() {
  while true; do
    local -a _labels=() _actions=()
    local _ev idx component _danger_msg=""

    _labels+=("LNMP - php（默认 lnmp-php；会一并停止所有额外 PHP）")
    _actions+=(php)
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _labels+=("LNMP - php ${_ev}（仅 lnmp-php$(_php_ver_no_dot "$_ev")）")
      _actions+=("php-${_ev}")
    done < <(_php_extra_list)

    _labels+=(
      "LNMP - mysql" "LNMP - postgresql" "LNMP - redis" "LNMP - caddy" "LNMP - acme" "LNMP - phpMyAdmin"
      "LNMP (全部)" "Docker" "PM2" "Node.js (fnm)" "Java 运行时（容器镜像）" "SSH (恢复默认)" "Firewalld" "BBR" "Oh-My-Zsh" "saferm"
      "返回主菜单"
    )
    _actions+=(mysql postgres redis caddy acme phpmyadmin all docker pm2 node java ssh firewall bbr zsh saferm back)

    menu_select "选择要卸载的组件（高危操作前会二次确认）" "${_labels[@]}"
    idx=$MENU_SELECT_RESULT
    component="${_actions[$idx]}"
    [[ "$component" = "back" ]] && return 0

    case "$component" in
      php) _danger_msg="将停止 lnmp-php 与所有 lnmp-phpNN 额外容器，并清空 EXTRA_PHP_VERSIONS" ;;
      php-*)
        _ev="${component#php-}"
        _danger_msg="将停止 lnmp-php$(_php_ver_no_dot "$_ev")，从 EXTRA_PHP_VERSIONS 移除 ${_ev}，并重建 compose"
        ;;
      mysql)      _danger_msg="将停止并移除 lnmp-mysql 容器（数据卷可保留）；若已装 phpMyAdmin 会一并卸载" ;;
      postgres)   _danger_msg="将停止并移除 lnmp-postgres 容器（数据卷可保留）" ;;
      redis)      _danger_msg="将停止并移除 lnmp-redis 容器" ;;
      caddy)      _danger_msg="将停止并移除 lnmp-caddy 容器" ;;
      acme)       _danger_msg="将停止并移除 lnmp-acme 容器" ;;
      phpmyadmin) _danger_msg="将停止并移除 lnmp-phpmyadmin 容器" ;;
      all)        _danger_msg="将停止 LNMP 全部容器、删除 compose 文件、可选删除 ${DATA_DIR}" ;;
      docker)     _danger_msg="将卸载 Docker（不删除 /var/lib/docker）；若已装 LNMP 会一并卸载" ;;
      pm2)        _danger_msg="将卸载 PM2（保留 Node.js / fnm）" ;;
      node)       _danger_msg="将卸载 Node.js / fnm（若已装 PM2 会一并卸载）" ;;
      java)       _danger_msg="将删除 Spring 容器（不删除镜像，不删除站点代码）" ;;
      ssh)        _danger_msg="将恢复首次加固前保存的 sshd 配置" ;;
      firewall)   _danger_msg="将停止并禁用 firewalld" ;;
      bbr)        _danger_msg="将关闭 BBR" ;;
      zsh)        _danger_msg="将卸载 Oh-My-Zsh" ;;
      saferm)     _danger_msg="将卸载 saferm" ;;
    esac
    if [[ -n "$_danger_msg" ]]; then
      warn "$_danger_msg"
      confirm "确认继续？" "n" || { info "已取消"; echo ""; continue; }
    fi

    case "$component" in
      php|php-*|mysql|postgres|redis|caddy|acme|phpmyadmin|all) uninstall_lnmp "$component" ;;
      docker)   uninstall_docker ;;
      pm2)      uninstall_pm2 ;;
      node)     uninstall_node ;;
      java)     uninstall_java ;;
      ssh)      uninstall_ssh ;;
      firewall) uninstall_firewall ;;
      bbr)      uninstall_bbr ;;
      zsh)      uninstall_zsh ;;
      saferm)   uninstall_saferm ;;
    esac
    conf_save
    echo ""
  done
}

_interactive_config() {
  while true; do
    local idx
    menu_select "选择要更新的配置（按高频排序）" \
      "PHP 版本（额外，多版本共存）" \
      "PHP 扩展" \
      "PHP 版本（默认）" \
      "LNMP 组件镜像" \
      "Docker 镜像源" \
      "PHP 系统源" \
      "GitHub 代理" \
      "SSH 配置" \
      "ACME 邮箱" \
      "ACME SSL 默认 (deploy-site)" \
      "Node.js 版本" \
      "Node.js 二进制镜像源" \
      "npm registry" \
      "Devops 用户" \
      "返回主菜单"
    idx=$MENU_SELECT_RESULT

    case "$idx" in
      0) collect_extra_php_versions
         if [[ -f "$COMPOSE_FILE" ]] && is_docker_ok && has_service "php"; then
           update_lnmp
         else
           ok "已写入配置（安装 LNMP 后生效；可在主菜单 → 安装单个组件 → LNMP - php 重建）"
         fi
         ;;
      1) collect_php_extensions
         if has_service "php" && container_ok "php"; then
           _install_php_extensions
         else
           ok "已写入配置（lnmp-php 未运行，下次启动后通过此菜单或 LNMP - php 重建生效）"
         fi
         ;;
      2) collect_php_version
         if [[ -f "$COMPOSE_FILE" ]] && is_docker_ok && has_service "php"; then
           warn "默认 PHP 版本变更需重建 lnmp-php 容器（用同一菜单 → LNMP - php 单组件安装）"
         fi
         ;;
      3) collect_lnmp_stack_images; if [[ -f "$COMPOSE_FILE" ]] && is_docker_ok; then update_lnmp; else ok "已写入配置，安装 LNMP 后生效"; fi ;;
      4) collect_docker_mirrors
         if is_docker_ok; then _configure_docker_daemon; else ok "已写入配置（Docker 未安装，安装后自动应用）"; fi
         ;;
      5) collect_alpine_mirror; ok "已写入配置（PHP 扩展安装时生效）" ;;
      6) collect_github_proxy ;;
      7) collect_ssh_config; install_ssh ;;
      8) collect_acme_email
         if container_ok "acme"; then
           info "更新 acme.sh 注册账户邮箱..."
           docker exec lnmp-acme acme.sh --register-account -m "$ACME_EMAIL" 2>/dev/null \
             && ok "邮箱已更新" || warn "更新失败（首次签证书时也会自动注册）"
         fi
         ;;
      9) collect_acme_ssl_dns_default ;;
      10) collect_node_version; if is_node_ok; then install_node; else ok "已写入配置（执行「安装单个组件 → Node.js」后生效）"; fi ;;
      11) collect_node_mirror
         if is_node_ok && declare -F _node_write_devops_shell &>/dev/null; then _node_write_devops_shell; fi
         ;;
      12) collect_npm_registry
         if is_node_ok; then apply_npm_registry; else ok "已写入配置（执行「安装单个组件 → Node.js」后生效）"; fi
         ;;
      13) prompt "devops 用户名" "${DEVOPS_USER:-devops}"; DEVOPS_USER=$PROMPT_RESULT; setup_devops_user ;;
      14) return 0 ;;
    esac
    conf_save
    ok "配置已更新"
    echo ""
  done
}
