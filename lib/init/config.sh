# shellcheck shell=bash
conf_load() {
  local _caller_dd="${_CALLER_LNMP_DATA_DIR-${LNMP_DATA_DIR:-}}"
  local _conf="${CONF_FILE:-/etc/lnmp-env.conf}"
  local _sec="${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
  local _prev_conf_dd=""

  DEVOPS_USER="${DEVOPS_USER:-devops}"
  GH_PROXY="${GH_PROXY:-}"
  DOCKER_MIRRORS_STR="${DOCKER_MIRRORS_STR:-}"
  ALPINE_MIRROR="${ALPINE_MIRROR:-mirrors.cloud.aliyuncs.com}"
  NODE_VERSION="${NODE_VERSION:-22}"
  FNM_NODE_DIST_MIRROR="${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}"
  JAVA_IMAGE="${JAVA_IMAGE:-${JAVA_IMAGE_DEFAULT:-eclipse-temurin:21.0.6_7-jre}}"
  JAVA_JDK_IMAGE="${JAVA_JDK_IMAGE:-${JAVA_JDK_IMAGE_DEFAULT:-eclipse-temurin:21.0.6_7-jdk}}"
  MAVEN_IMAGE="${MAVEN_IMAGE:-${MAVEN_IMAGE_DEFAULT:-maven:3.9.11-eclipse-temurin-21}}"
  GRADLE_IMAGE="${GRADLE_IMAGE:-${GRADLE_IMAGE_DEFAULT:-gradle:8.14.3-jdk21}}"
  if [[ -z "${NPM_REGISTRY+x}" ]]; then
    if [[ -z "${NPM_REGISTRY_DEFAULT+x}" ]]; then
      NPM_REGISTRY="https://registry.npmmirror.com"
    else
      NPM_REGISTRY="$NPM_REGISTRY_DEFAULT"
    fi
  fi
  PHP_VERSION="${PHP_VERSION:-8.3}"
  PHP_IMAGE="${PHP_IMAGE:-}"
  EXTRA_PHP_VERSIONS="${EXTRA_PHP_VERSIONS:-}"
  PHP_EXTENSIONS="${PHP_EXTENSIONS:-pdo_mysql,opcache,mysqli,curl,gd,xml,dom,pcntl,bcmath,sockets,mbstring,zip,exif,intl,fileinfo,redis}"
  PHP_MEM_LIMIT_MB="${PHP_MEM_LIMIT_MB:-}"
  CADDY_ENABLE_FULL_DUPLEX="${CADDY_ENABLE_FULL_DUPLEX:-}"
  FRANKENPHP_NUM_THREADS="${FRANKENPHP_NUM_THREADS:-}"
  FRANKENPHP_MAX_THREADS="${FRANKENPHP_MAX_THREADS:-}"
  ACME_EMAIL="${ACME_EMAIL:-}"
  SSH_PORT="${SSH_PORT:-22}"
  ROOT_LOGIN="${ROOT_LOGIN:-prohibit-password}"
  WHEEL_USER="${WHEEL_USER:-}"
  CYBER_ORDINARY="${CYBER_ORDINARY:-}"
  CYBER_AUDIT="${CYBER_AUDIT:-}"
  CYBER_SAFE="${CYBER_SAFE:-}"
  # 未生成配置前默认置空，避免单装 docker/caddy/postgres 时误触发默认 php 栈
  LNMP_SERVICES="${LNMP_SERVICES:-}"
  CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.9.1-alpine}"
  NGINX_IMAGE="${NGINX_IMAGE:-nginx:1.27.4-alpine}"
  MYSQL_IMAGE="${MYSQL_IMAGE:-mysql:8.0.40}"
  POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16.6-alpine}"
  REDIS_IMAGE="${REDIS_IMAGE:-redis:7.4.2-alpine}"
  ACME_IMAGE="${ACME_IMAGE:-neilpang/acme.sh:3.1.1}"
  PHPMYADMIN_IMAGE="${PHPMYADMIN_IMAGE:-phpmyadmin:5.2.2}"
  PHPMYADMIN_BIND="${PHPMYADMIN_BIND:-127.0.0.1}"
  PHPMYADMIN_PORT="${PHPMYADMIN_PORT:-8080}"
  MYSQL_ROOT_PWD="${MYSQL_ROOT_PWD:-}"
  POSTGRES_PWD="${POSTGRES_PWD:-}"
  REDIS_PASSWORD="${REDIS_PASSWORD:-}"
  MERCURE_PUBLISHER_JWT_KEY="${MERCURE_PUBLISHER_JWT_KEY:-}"
  MERCURE_SUBSCRIBER_JWT_KEY="${MERCURE_SUBSCRIBER_JWT_KEY:-}"
  if [[ -f "$_conf" ]]; then
    if [[ -r "$_conf" ]]; then
      # shellcheck disable=SC1090
      source "$_conf" || die "无法加载 ${_conf}"
      _prev_conf_dd="${LNMP_DATA_DIR:-}"
    elif [[ "$(id -u)" -ne 0 ]]; then
      # P2-20：非 root 只读命令（status/doctor/config get）在 0640 root:<devops组> 不可读时以出厂默认值降级
      # shellcheck disable=SC2034
      LNMP_CONF_UNREADABLE=1
      warn "当前用户无权读取 ${_conf}，以默认配置降级显示（完整信息请用 sudo 或 root 执行）" >&2
    else
      die "无法读取 ${_conf}"
    fi
  fi
  if [[ -f "$_sec" && -r "$_sec" ]]; then
    # shellcheck disable=SC1090
    source "$_sec" || die "无法加载 ${_sec}"
  fi
  if [[ -n "$_caller_dd" ]]; then
    if [[ -n "$_prev_conf_dd" && "${CONTAINER_WWW:-}" = "${_prev_conf_dd}/www" ]]; then
      CONTAINER_WWW="${_caller_dd}/www"
    fi
    LNMP_DATA_DIR="$_caller_dd"
    DATA_DIR="$_caller_dd"
  else
    DATA_DIR="${LNMP_DATA_DIR:-${DATA_DIR:-/data/docker-lnmp}}"
  fi
  GH_PROXY="${GH_PROXY%/}"
  ACME_SSL_DNS_DEFAULT="${ACME_SSL_DNS_DEFAULT:-webroot}"
  CONTAINER_WWW="${CONTAINER_WWW:-${DATA_DIR}/www}"
  CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.9.1-alpine}"
  if [[ -n "${PHP_IMAGE:-}" ]] && ! _validate_image_ref "$PHP_IMAGE"; then
    die "无效 PHP_IMAGE: ${PHP_IMAGE}"
  fi
  _normalize_lnmp_web_services
}

_csv_list_remove() {
  local csv="${1:-}" target="${2:-}" out="" item
  local -a _items=()
  IFS=',' read -ra _items <<< "$csv"
  for item in ${_items[@]+"${_items[@]}"}; do
    item="${item//[[:space:]]/}"
    [[ -z "$item" || "$item" = "$target" ]] && continue
    case ",${out}," in *,"${item}",*) continue ;; esac
    out+="${out:+,}${item}"
  done
  printf '%s' "$out"
}

_lnmp_service_remove() {
  LNMP_SERVICES="$(_csv_list_remove "${LNMP_SERVICES:-}" "${1:-}")"
}

_append_service() {
  local svc="${1:-}" cur=""
  [[ -n "$svc" ]] || return 0
  [[ "$svc" = "nginx" ]] && svc="caddy"
  if [[ "$svc" = "php" ]]; then
    _lnmp_service_remove "caddy"
  fi
  _lnmp_service_remove "nginx"
  cur="${LNMP_SERVICES:-}"
  case ",${cur}," in
    *,"${svc}",*) ;;
    *) LNMP_SERVICES="${cur:+${cur},}${svc}" ;;
  esac
}

_normalize_lnmp_web_services() {
  local item out="" had_nginx=0 had_php=0 had_caddy=0
  local -a _items=()
  IFS=',' read -ra _items <<< "${LNMP_SERVICES:-}"
  for item in ${_items[@]+"${_items[@]}"}; do
    item="${item//[[:space:]]/}"
    [[ -n "$item" ]] || continue
    [[ "$item" = "nginx" ]] && { had_nginx=1; continue; }
    [[ "$item" = "php" ]] && had_php=1
    [[ "$item" = "caddy" ]] && had_caddy=1
    case ",${out}," in *,"${item}",*) continue ;; esac
    out+="${out:+,}${item}"
  done
  if [[ $had_nginx -eq 1 && $had_php -eq 0 && $had_caddy -eq 0 ]]; then
    out="caddy${out:+,${out}}"
  fi
  LNMP_SERVICES="$out"
  if [[ $had_php -eq 1 && $had_caddy -eq 1 ]]; then
    _lnmp_service_remove "caddy"
  fi
}

_conf_assign() {
  printf '%s=%q\n' "$1" "$2"
}

conf_save() {
  local conf="${CONF_FILE:-/etc/lnmp-env.conf}" dir tmp grp
  dir="$(dirname "$conf")"
  mkdir -p "$dir"
  tmp="$(umask 077 && mktemp "${dir}/.lnmp-env.conf.XXXXXX")"
  (
    umask 077
    {
      _conf_assign DEVOPS_USER "${DEVOPS_USER}"
      _conf_assign NODE_VERSION "${NODE_VERSION}"
      _conf_assign FNM_NODE_DIST_MIRROR "${FNM_NODE_DIST_MIRROR}"
      _conf_assign NPM_REGISTRY "${NPM_REGISTRY}"
      _conf_assign JAVA_IMAGE "${JAVA_IMAGE}"
      _conf_assign JAVA_JDK_IMAGE "${JAVA_JDK_IMAGE}"
      _conf_assign MAVEN_IMAGE "${MAVEN_IMAGE}"
      _conf_assign GRADLE_IMAGE "${GRADLE_IMAGE}"
      _conf_assign GH_PROXY "${GH_PROXY%/}"
      _conf_assign DOCKER_MIRRORS_STR "${DOCKER_MIRRORS_STR}"
      _conf_assign ALPINE_MIRROR "${ALPINE_MIRROR}"
      _conf_assign PHP_VERSION "${PHP_VERSION}"
      _conf_assign PHP_IMAGE "${PHP_IMAGE:-}"
      _conf_assign EXTRA_PHP_VERSIONS "${EXTRA_PHP_VERSIONS}"
      _conf_assign PHP_EXTENSIONS "${PHP_EXTENSIONS}"
      _conf_assign PHP_MEM_LIMIT_MB "${PHP_MEM_LIMIT_MB:-}"
      _conf_assign CADDY_ENABLE_FULL_DUPLEX "${CADDY_ENABLE_FULL_DUPLEX:-}"
      _conf_assign FRANKENPHP_NUM_THREADS "${FRANKENPHP_NUM_THREADS:-}"
      _conf_assign FRANKENPHP_MAX_THREADS "${FRANKENPHP_MAX_THREADS:-}"
      _conf_assign ACME_EMAIL "${ACME_EMAIL}"
      _conf_assign ACME_SSL_DNS_DEFAULT "${ACME_SSL_DNS_DEFAULT}"
      _conf_assign SSH_PORT "${SSH_PORT}"
      _conf_assign ROOT_LOGIN "${ROOT_LOGIN}"
      _conf_assign WHEEL_USER "${WHEEL_USER}"
      _conf_assign CYBER_ORDINARY "${CYBER_ORDINARY}"
      _conf_assign CYBER_AUDIT "${CYBER_AUDIT}"
      _conf_assign CYBER_SAFE "${CYBER_SAFE}"
      _conf_assign LNMP_SERVICES "${LNMP_SERVICES}"
      _conf_assign CADDY_IMAGE "${CADDY_IMAGE}"
      _conf_assign NGINX_IMAGE "${NGINX_IMAGE}"
      _conf_assign MYSQL_IMAGE "${MYSQL_IMAGE}"
      _conf_assign POSTGRES_IMAGE "${POSTGRES_IMAGE}"
      _conf_assign REDIS_IMAGE "${REDIS_IMAGE}"
      _conf_assign ACME_IMAGE "${ACME_IMAGE}"
      _conf_assign PHPMYADMIN_IMAGE "${PHPMYADMIN_IMAGE}"
      _conf_assign PHPMYADMIN_BIND "${PHPMYADMIN_BIND}"
      _conf_assign PHPMYADMIN_PORT "${PHPMYADMIN_PORT}"
      _conf_assign CONTAINER_WWW "${CONTAINER_WWW}"
      _conf_assign LNMP_DATA_DIR "${DATA_DIR:-/data/docker-lnmp}"
    } > "$tmp"
  )
  chmod 600 "$tmp"
  if id "${DEVOPS_USER:-devops}" &>/dev/null; then
    grp="$(id -gn "${DEVOPS_USER:-devops}" 2>/dev/null || printf '%s' "${DEVOPS_USER:-devops}")"
    if chown "root:${grp}" "$tmp" 2>/dev/null; then
      chmod 640 "$tmp"
    fi
  fi
  mv -f "$tmp" "$conf"
  secrets_save
}

secrets_save() {
  local f="${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}" dir tmp
  dir="$(dirname "$f")"
  mkdir -p "$dir"
  tmp="$(umask 077 && mktemp "${dir}/.lnmp-secrets.conf.XXXXXX")"
  (
    umask 077
    {
      _conf_assign MYSQL_ROOT_PWD "${MYSQL_ROOT_PWD:-}"
      _conf_assign POSTGRES_PWD "${POSTGRES_PWD:-}"
      _conf_assign REDIS_PASSWORD "${REDIS_PASSWORD:-}"
      _conf_assign MERCURE_PUBLISHER_JWT_KEY "${MERCURE_PUBLISHER_JWT_KEY:-}"
      _conf_assign MERCURE_SUBSCRIBER_JWT_KEY "${MERCURE_SUBSCRIBER_JWT_KEY:-}"
    } > "$tmp"
  )
  chown root:root "$tmp" 2>/dev/null || true
  chmod 600 "$tmp"
  mv -f "$tmp" "$f"
}
