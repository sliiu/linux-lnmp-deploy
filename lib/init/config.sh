# shellcheck shell=bash
conf_load() {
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
  EXTRA_PHP_VERSIONS="${EXTRA_PHP_VERSIONS:-}"
  PHP_EXTENSIONS="${PHP_EXTENSIONS:-pdo_mysql,opcache,mysqli,curl,gd,xml,dom,pcntl,bcmath,sockets,mbstring,zip,exif,intl,fileinfo,redis}"
  ACME_EMAIL="${ACME_EMAIL:-}"
  SSH_PORT="${SSH_PORT:-22}"
  ROOT_LOGIN="${ROOT_LOGIN:-prohibit-password}"
  WHEEL_USER="${WHEEL_USER:-}"
  CYBER_ORDINARY="${CYBER_ORDINARY:-}"
  CYBER_AUDIT="${CYBER_AUDIT:-}"
  CYBER_SAFE="${CYBER_SAFE:-}"
  LNMP_SERVICES="${LNMP_SERVICES:-php}"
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
  if [[ -f "$CONF_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONF_FILE" || die "无法加载 ${CONF_FILE}"
  fi
  if [[ -f /etc/lnmp-secrets.conf ]]; then
    # shellcheck disable=SC1091
    source /etc/lnmp-secrets.conf || die "无法加载 /etc/lnmp-secrets.conf"
  fi
  ACME_SSL_DNS_DEFAULT="${ACME_SSL_DNS_DEFAULT:-webroot}"
  CONTAINER_WWW="${CONTAINER_WWW:-${DATA_DIR}/www}"
  CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.9.1-alpine}"
  _normalize_lnmp_web_services
}

_normalize_lnmp_web_services() {
  local s=",${LNMP_SERVICES}," had_nginx=0 had_php=0
  [[ "$s" = *",nginx,"* ]] && had_nginx=1
  [[ "$s" = *",php,"* ]] && had_php=1
  [[ $had_nginx -eq 0 ]] && return 0
  s="${s//,nginx,/,}"
  if [[ $had_php -eq 0 && "$s" != *",caddy,"* ]]; then
    s=",caddy${s}"
  fi
  s="${s//,,/,}"
  s="${s#,}"
  s="${s%,}"
  LNMP_SERVICES="$s"
}

_conf_assign() {
  printf '%s=%q\n' "$1" "$2"
}

conf_save() {
  {
    _conf_assign DEVOPS_USER "${DEVOPS_USER}"
    _conf_assign NODE_VERSION "${NODE_VERSION}"
    _conf_assign FNM_NODE_DIST_MIRROR "${FNM_NODE_DIST_MIRROR}"
    _conf_assign NPM_REGISTRY "${NPM_REGISTRY}"
    _conf_assign JAVA_IMAGE "${JAVA_IMAGE}"
    _conf_assign JAVA_JDK_IMAGE "${JAVA_JDK_IMAGE}"
    _conf_assign MAVEN_IMAGE "${MAVEN_IMAGE}"
    _conf_assign GRADLE_IMAGE "${GRADLE_IMAGE}"
    _conf_assign GH_PROXY "${GH_PROXY}"
    _conf_assign DOCKER_MIRRORS_STR "${DOCKER_MIRRORS_STR}"
    _conf_assign ALPINE_MIRROR "${ALPINE_MIRROR}"
    _conf_assign PHP_VERSION "${PHP_VERSION}"
    _conf_assign EXTRA_PHP_VERSIONS "${EXTRA_PHP_VERSIONS}"
    _conf_assign PHP_EXTENSIONS "${PHP_EXTENSIONS}"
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
  } > "$CONF_FILE"
  chmod 600 "$CONF_FILE"
  if id "${DEVOPS_USER:-devops}" &>/dev/null; then
    chown "root:${DEVOPS_USER:-devops}" "$CONF_FILE" 2>/dev/null || true
    chmod 640 "$CONF_FILE"
  fi
  secrets_save
}

secrets_save() {
  local f="/etc/lnmp-secrets.conf"
  {
    _conf_assign MYSQL_ROOT_PWD "${MYSQL_ROOT_PWD:-}"
    _conf_assign POSTGRES_PWD "${POSTGRES_PWD:-}"
    _conf_assign REDIS_PASSWORD "${REDIS_PASSWORD:-}"
  } > "$f"
  if id "${DEVOPS_USER:-devops}" &>/dev/null; then
    chown "root:${DEVOPS_USER:-devops}" "$f" 2>/dev/null || true
    chmod 640 "$f"
  else
    chmod 600 "$f"
  fi
}

