# shellcheck shell=bash
_php_ver_no_dot() { printf '%s' "${1//./}"; }

# 输出去重、跳过空与主版本（PHP_VERSION）的额外版本列表（一行一个）
_php_extra_list() {
  local seen=" ${PHP_VERSION} "
  local v
  IFS=',' read -ra _vs <<< "${EXTRA_PHP_VERSIONS:-}"
  for v in "${_vs[@]}"; do
    v="${v//[[:space:]]/}"
    [[ -z "$v" ]] && continue
    case "$seen" in *" $v "*) continue ;; esac
    seen+="$v "
    printf '%s\n' "$v"
  done
}

# 默认 PHP（lnmp-php）的数据子目录是 "php"；额外版本是 "php-XX"
_php_data_subdir() {
  local ver="${1:-${PHP_VERSION}}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php'; else printf 'php-%s' "$(_php_ver_no_dot "$ver")"; fi
}
_php_service_name() {
  local ver="${1:-${PHP_VERSION}}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php'; else printf 'php%s' "$(_php_ver_no_dot "$ver")"; fi
}
_php_container_name() { printf 'lnmp-%s' "$(_php_service_name "$1")"; }

_write_php_laravel_conf() {
  local sub="${1:-php}"
  mkdir -p "${DATA_DIR}/${sub}/conf.d"
  cat > "${DATA_DIR}/${sub}/conf.d/99-laravel.ini" <<'PHPINI'
output_buffering = 4096
auto_prepend_file = /usr/local/etc/php/lnmp-umask.php

opcache.enable = 1
opcache.memory_consumption = 96
opcache.interned_strings_buffer = 8
opcache.max_accelerated_files = 10000
opcache.validate_timestamps = 0
opcache.fast_shutdown = 1
PHPINI
  cat > "${DATA_DIR}/${sub}/conf.d/lnmp-umask.php" <<'PHPUMASK'
<?php
umask(0002);
PHPUMASK
}

_write_caddy_global() {
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  local _email=""
  [[ -n "${ACME_EMAIL:-}" ]] && _email="	email ${ACME_EMAIL}
"
  if has_service "php"; then
    cat > "${DATA_DIR}/caddy/Caddyfile" <<CADDY
{
${_email}	frankenphp
}

import /etc/caddy/sites/*.caddy
CADDY
  else
    cat > "${DATA_DIR}/caddy/Caddyfile" <<CADDY
{
${_email}}

import /etc/caddy/sites/*.caddy
CADDY
  fi
  cat > "${DATA_DIR}/caddy/Caddyfile.internal" <<CADDY
{
	auto_https off
	admin off
	frankenphp
}

:8080 {
	root * ${CONTAINER_WWW}/{host}/public
	encode zstd gzip
	php_server {
		try_files {path} index.php
	}
}
CADDY
  [[ -f "${DATA_DIR}/caddy/sites/000-placeholder.caddy" ]] || printf '# placeholder\n' > "${DATA_DIR}/caddy/sites/000-placeholder.caddy"
}

_chown_caddy_volumes() {
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  if has_service "php"; then
    chown -R 33:33 "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" 2>/dev/null || true
    return 0
  fi
  has_service "caddy" || return 0
  local ids u
  u=$(docker image inspect "${CADDY_IMAGE:-caddy:2.9.1-alpine}" --format '{{.Config.User}}' 2>/dev/null || true)
  case "$u" in
    ""|root|0|0:0) return 0 ;;
    [0-9]*:[0-9]*) ids="$u" ;;
    [0-9]*) ids="${u}:${u}" ;;
    *)
      ids=$(docker run --rm --entrypoint sh "${CADDY_IMAGE:-caddy:2.9.1-alpine}" -c 'printf %s:%s "$(id -u)" "$(id -g)"' 2>/dev/null || true)
      [[ "$ids" =~ ^[0-9]+:[0-9]+$ ]] || ids="1000:1000"
      ;;
  esac
  chown -R "$ids" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" 2>/dev/null || true
}

_lnmp_host_mem_mb() {
  local kb
  kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  if [[ "$kb" =~ ^[0-9]+$ ]] && (( kb > 0 )); then
    printf '%s' $(( kb / 1024 ))
  else
    printf '2048'
  fi
}

_lnmp_db_buffer_mb() {
  local mb buf
  mb="$(_lnmp_host_mem_mb)"
  if (( mb < 2048 )); then buf=128
  elif (( mb < 4096 )); then buf=256
  elif (( mb < 8192 )); then buf=512
  elif (( mb < 16384 )); then buf=1024
  else buf=2048
  fi
  printf '%s' "$buf"
}

_lnmp_db_mem_limit_mb() {
  local mb buf limit cap
  mb="$(_lnmp_host_mem_mb)"
  buf="$(_lnmp_db_buffer_mb)"
  limit=$(( buf * 2 ))
  (( limit < 384 )) && limit=384
  cap=$(( mb * 40 / 100 ))
  (( cap >= 256 && limit > cap )) && limit=$cap
  printf '%s' "$limit"
}

_lnmp_svc_mem_limit_mb() {
  local mb limit
  mb="$(_lnmp_host_mem_mb)"
  limit=$(( mb * 20 / 100 ))
  (( limit < 256 )) && limit=256
  (( limit > 2048 )) && limit=2048
  printf '%s' "$limit"
}

_compose_env_quote() {
  local v="$1"
  v="${v//\\/\\\\}"
  v="${v//\$/\$\$}"
  v="${v//\"/\\\"}"
  v="${v//$'\n'/}"
  printf '"%s"' "$v"
}

_write_compose_env() {
  local f="${DATA_DIR}/compose.env"
  umask 077
  {
    if has_service "mysql"; then
      printf 'MYSQL_ROOT_PASSWORD=%s\n' "$(_compose_env_quote "${MYSQL_ROOT_PWD:-}")"
      printf 'MYSQL_PWD=%s\n' "$(_compose_env_quote "${MYSQL_ROOT_PWD:-}")"
    fi
    if has_service "postgres"; then
      printf 'POSTGRES_PASSWORD=%s\n' "$(_compose_env_quote "${POSTGRES_PWD:-}")"
    fi
    if has_service "redis"; then
      printf 'REDIS_PASSWORD=%s\n' "$(_compose_env_quote "${REDIS_PASSWORD:-}")"
      printf 'REDISCLI_AUTH=%s\n' "$(_compose_env_quote "${REDIS_PASSWORD:-}")"
    fi
  } > "$f"
  chmod 600 "$f"
}

_redis_conf_quote() {
  local v="$1"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}

_write_redis_conf() {
  has_service "redis" || return 0
  mkdir -p "${DATA_DIR}/redis" "${DATA_DIR}/redis-docker"
  umask 077
  cat > "${DATA_DIR}/redis-docker/lnmp-redis.conf" <<EOF
requirepass $(_redis_conf_quote "${REDIS_PASSWORD:-}")
save 60 1
save 300 10
loglevel warning
dir /data
EOF
  chown 999:999 "${DATA_DIR}/redis-docker/lnmp-redis.conf" 2>/dev/null || true
  chmod 600 "${DATA_DIR}/redis-docker/lnmp-redis.conf"
}

_write_mysql_low_memory_conf() {
  has_service "mysql" || return 0
  mkdir -p "${DATA_DIR}/mysql-docker/conf.d"
  local buf perf="OFF"
  buf="$(_lnmp_db_buffer_mb)"
  (( buf >= 512 )) && perf="ON"
  cat > "${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf" <<MYCNF
[mysqld]
innodb_buffer_pool_size = ${buf}M
performance_schema = ${perf}
max_connections = 100
MYCNF
}

_lnmp_ssl_key_perms() {
  [[ -d "${DATA_DIR}/ssl" ]] || return 0
  chmod 755 "${DATA_DIR}/ssl" 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type d -exec chmod 755 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f ! -name '*.key' -exec chmod 644 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chown 33:33 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chmod 640 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f -name '*.key' ! -path "${DATA_DIR}/ssl/*/*.key" -exec chown root:root {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f -name '*.key' ! -path "${DATA_DIR}/ssl/*/*.key" -exec chmod 600 {} + 2>/dev/null || true
}

_lnmp_restore_special_perms() {
  chmod 755 "${DATA_DIR}/ssl" 2>/dev/null || true
  _lnmp_ssl_key_perms
  mkdir -p "${DATA_DIR}/logs"
  find "${DATA_DIR}/logs" -type d -exec chmod 700 {} + 2>/dev/null || true
  find "${DATA_DIR}/logs" -type f -exec chmod 600 {} + 2>/dev/null || true
  if has_service "php"; then
    local _ev
    chmod 1777 "${DATA_DIR}/php/composer-cache" 2>/dev/null || true
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      chmod 1777 "${DATA_DIR}/$(_php_data_subdir "$_ev")/composer-cache" 2>/dev/null || true
    done < <(_php_extra_list)
  fi
  [[ -f "${DATA_DIR}/compose.env" ]] && chmod 600 "${DATA_DIR}/compose.env"
  [[ -f "${DATA_DIR}/redis-docker/lnmp-redis.conf" ]] && chmod 600 "${DATA_DIR}/redis-docker/lnmp-redis.conf"
  if [[ -d "${DATA_DIR}/postgres" ]]; then
    chmod 700 "${DATA_DIR}/postgres" 2>/dev/null || true
    chown -R 70:70 "${DATA_DIR}/postgres" 2>/dev/null || true
    find "${DATA_DIR}/postgres" -type d -exec chmod 700 {} + 2>/dev/null || true
    find "${DATA_DIR}/postgres" -type f -exec chmod 600 {} + 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/mysql" ]]; then
    chmod 750 "${DATA_DIR}/mysql" 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/redis" ]]; then
    chmod 750 "${DATA_DIR}/redis" 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/webhook" ]]; then
    chown root:root "${DATA_DIR}/webhook" 2>/dev/null || true
    chmod 755 "${DATA_DIR}/webhook" 2>/dev/null || true
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      [[ -d "${DATA_DIR}/webhook/incoming" ]] && chown "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/webhook/incoming" 2>/dev/null || true
      [[ -d "${DATA_DIR}/webhook/deliveries" ]] && chown -R "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/webhook/deliveries" 2>/dev/null || true
      mkdir -p "${DATA_DIR}/webhook/handle-tmp"
      chown "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/webhook/handle-tmp" 2>/dev/null || true
    fi
    [[ -d "${DATA_DIR}/webhook/incoming" ]] && chmod 700 "${DATA_DIR}/webhook/incoming" 2>/dev/null || true
    [[ -d "${DATA_DIR}/webhook/deliveries" ]] && chmod 700 "${DATA_DIR}/webhook/deliveries" 2>/dev/null || true
    [[ -d "${DATA_DIR}/webhook/handle-tmp" ]] && chmod 700 "${DATA_DIR}/webhook/handle-tmp" 2>/dev/null || true
  fi
  if [[ -f "${DATA_DIR}/webhook/listener.env" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown "root:${DEVOPS_USER:-devops}" "${DATA_DIR}/webhook/listener.env" 2>/dev/null || true
      chmod 640 "${DATA_DIR}/webhook/listener.env"
    else
      chmod 600 "${DATA_DIR}/webhook/listener.env"
    fi
  fi
  if [[ -d "${DATA_DIR}/nginx/conf.d" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      find "${DATA_DIR}/nginx/conf.d" -type f -name '*.webhook' -exec chown "root:${DEVOPS_USER:-devops}" {} + 2>/dev/null || true
      find "${DATA_DIR}/nginx/conf.d" -type f -name '*.webhook' -exec chmod 640 {} + 2>/dev/null || true
    else
      find "${DATA_DIR}/nginx/conf.d" -type f -name '*.webhook' -exec chmod 600 {} + 2>/dev/null || true
    fi
  fi
  if [[ -d "${DATA_DIR}/nginx/conf.d" ]]; then
    find "${DATA_DIR}/nginx/conf.d" -type f -name '*.spring-env' -exec chmod 600 {} + 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/www" ]]; then
    find "${DATA_DIR}/www" -type f \( -name '.env' -o -name '.env.*' -o -name '.env.production' -o -name '.env.production.local' \) -exec chmod 640 {} + 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/backups" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown -R "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/backups" 2>/dev/null || true
    fi
    chmod 700 "${DATA_DIR}/backups" 2>/dev/null || true
    find "${DATA_DIR}/backups" -type d -exec chmod 700 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f -name 'db.sql' -exec chmod 600 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f \( -name '.env' -o -name '.env.*' -o -name '.env.production' -o -name '.env.production.local' \) -exec chmod 640 {} + 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/deploy-history" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown -R "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/deploy-history" 2>/dev/null || true
    fi
    chmod 700 "${DATA_DIR}/deploy-history" 2>/dev/null || true
    find "${DATA_DIR}/deploy-history" -type d -exec chmod 700 {} + 2>/dev/null || true
  fi
  local _caddy_store
  for _caddy_store in "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" "${DATA_DIR}/php/caddy-data" "${DATA_DIR}/php/caddy-config" "${DATA_DIR}"/php-*/caddy-data "${DATA_DIR}"/php-*/caddy-config; do
    [[ -d "$_caddy_store" ]] || continue
    find "$_caddy_store" -type d -exec chmod 700 {} + 2>/dev/null || true
    find "$_caddy_store" -type f -exec chmod 600 {} + 2>/dev/null || true
  done
}

_lnmp_chown_www() {
  mkdir -p "${DATA_DIR}/www"
  chown "${DEVOPS_USER}:${DEVOPS_USER}" "${DATA_DIR}/www" 2>/dev/null || true
  chmod g+s "${DATA_DIR}/www"
  shopt -s nullglob
  local _wd
  for _wd in "${DATA_DIR}/www"/*/; do
    [[ -d "$_wd" ]] || continue
    if [[ -z "$(ls -A "$_wd" 2>/dev/null)" ]]; then
      chown "${DEVOPS_USER}:${DEVOPS_USER}" "$_wd" 2>/dev/null || true
    fi
  done
  shopt -u nullglob
}

_ensure_php_pgsql_ext() {
  has_service "postgres" || return 0
  case ",${PHP_EXTENSIONS}," in
    *,pdo_pgsql,*) return 0 ;;
  esac
  PHP_EXTENSIONS="${PHP_EXTENSIONS},pdo_pgsql"
  PHP_EXTENSIONS="${PHP_EXTENSIONS#,}"
}

_php_franken_image() { printf 'dunglas/frankenphp:1.14.2-php%s' "${1:-${PHP_VERSION}}"; }

_php_ext_vol_local() {
  local ver="${1:-$PHP_VERSION}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php-extensions'; else printf 'php-extensions-%s' "$(_php_ver_no_dot "$ver")"; fi
}

_php_ext_vol_docker() {
  printf '%s_%s' "${COMPOSE_PROJECT_NAME:-$(basename "$DATA_DIR")}" "$(_php_ext_vol_local "$1")"
}

_php_ver_for_cname() {
  local cname="$1" _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    if [[ "$(_php_container_name "$_ev")" = "$cname" ]]; then
      printf '%s' "$_ev"
      return 0
    fi
  done < <(_php_extra_list)
  printf '%s' "$PHP_VERSION"
}

# 卷挂到 /usr/local/lib/php/extensions 后会挡住镜像自带的 .so。
# 只把卷里缺失的文件从镜像补回去，已编译进卷的扩展保持不动。
_seed_php_ext_volume() {
  local ver="${1:-$PHP_VERSION}" vol img copied
  vol="$(_php_ext_vol_docker "$ver")"
  img="$(_php_franken_image "$ver")"
  docker volume create "$vol" >/dev/null
  copied="$(docker run --rm -v "${vol}:/dest" --entrypoint sh "$img" -c '
    set -e
    src=/usr/local/lib/php/extensions
    [ -d "$src" ] || exit 0
    mkdir -p /dest
    cd "$src"
    find . -type d -exec mkdir -p "/dest/{}" \;
    find . -type f | while IFS= read -r f; do
      if [ ! -e "/dest/$f" ]; then
        cp -a "$src/$f" "/dest/$f"
        echo copied
      fi
    done
  ')" || die "无法同步 PHP 扩展数据卷（${ver} / ${vol}）"
  if printf '%s\n' "$copied" | grep -q '^copied$'; then
    info "已补回镜像内缺失的 PHP 扩展文件（${ver}）"
  fi
}

_seed_all_php_ext_volumes() {
  has_service "php" || return 0
  _seed_php_ext_volume "$PHP_VERSION"
  local _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _seed_php_ext_volume "$_ev"
  done < <(_php_extra_list)
}

_ensure_php_ext_swap() {
  local total
  total=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  (( total > 0 && total < 2097152 )) || return 0
  [[ -n "$(swapon --show=NAME --noheadings 2>/dev/null)" ]] && return 0
  local f="/var/lib/lnmp-ext-swap"
  mkdir -p /var/lib
  if [[ ! -f "$f" ]]; then
    info "内存不足 2G，创建 2G swap 供编译 PHP 扩展"
    fallocate -l 2G "$f" 2>/dev/null || dd if=/dev/zero of="$f" bs=1M count=2048 status=none
    chmod 600 "$f"
    mkswap "$f" >/dev/null
  fi
  swapon "$f" 2>/dev/null || true
}

_php_service_yaml() {
  local ver="$1" php_deps="$2" php_env="$3"
  local sub svc cname volname
  sub="$(_php_data_subdir "$ver")"
  svc="$(_php_service_name "$ver")"
  cname="$(_php_container_name "$ver")"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then volname="php-extensions"; else volname="php-extensions-$(_php_ver_no_dot "$ver")"; fi
  local vol_caddy="" ports="" cap=""
  if [[ "$ver" = "${PHP_VERSION}" ]]; then
    ports="
    ports: [\"80:80\", \"443:443\", \"443:443/udp\"]"
    cap="
    cap_add: [NET_BIND_SERVICE]"
    vol_caddy="      - ${DATA_DIR}/caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ${DATA_DIR}/caddy/sites:/etc/caddy/sites
      - ${DATA_DIR}/caddy/data:/data
      - ${DATA_DIR}/caddy/config:/config
      - ${DATA_DIR}/ssl:/ssl:ro"
    php_env+="      - ACME_EMAIL=${ACME_EMAIL}
"
  else
    vol_caddy="      - ${DATA_DIR}/caddy/Caddyfile.internal:/etc/caddy/Caddyfile:ro
      - ${DATA_DIR}/${sub}/caddy-data:/data
      - ${DATA_DIR}/${sub}/caddy-config:/config"
  fi
  local out="
  ${svc}:
    image: $(_php_franken_image "$ver")
    container_name: ${cname}
    user: \"33:33\"
    mem_limit: $(_lnmp_svc_mem_limit_mb)m
    security_opt: [\"no-new-privileges:true\"]${cap}${ports}
    volumes:
      - ${DATA_DIR}/www:${CONTAINER_WWW}
      - ${DATA_DIR}/${sub}/conf.d/99-laravel.ini:/usr/local/etc/php/conf.d/99-laravel.ini:ro
      - ${DATA_DIR}/${sub}/conf.d/lnmp-umask.php:/usr/local/etc/php/lnmp-umask.php:ro
      - ${DATA_DIR}/${sub}/composer-cache:/tmp/composer-cache
      - ${volname}:/usr/local/lib/php/extensions
${vol_caddy}"
  if [[ -n "$php_env" ]]; then out+="
    environment:
${php_env}"; fi
  if [[ -n "$php_deps" ]]; then out+="
    depends_on:
${php_deps}"; fi
  out+="
    healthcheck:
      test: [\"CMD\", \"php\", \"-r\", \"exit(0);\"]
      interval: 15s
      timeout: 5s
      retries: 5
      start_period: 20s
    restart: always
    networks: [lnmp-net]
"
  printf '%s' "$out"
}

lnmp_gen_compose() {
  mkdir -p "${DATA_DIR}"/{nginx/conf.d,mysql,mysql-docker/conf.d,postgres,redis,www,ssl,php/conf.d,php/composer-cache,caddy/sites,caddy/data,caddy/config}
  chmod 1777 "${DATA_DIR}/php/composer-cache" 2>/dev/null || true
  _write_caddy_global

  if has_service "php"; then
    _php_franken_ok "${PHP_VERSION}" || die "FrankenPHP 仅支持 PHP 8.2–8.5（当前默认: ${PHP_VERSION}）"
    _write_php_laravel_conf "php"
    local _ev _esub
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _php_franken_ok "$_ev" || die "FrankenPHP 仅支持 PHP 8.2–8.5（额外版本: ${_ev}）"
      _esub="$(_php_data_subdir "$_ev")"
      mkdir -p "${DATA_DIR}/${_esub}"/{conf.d,composer-cache,caddy-data,caddy-config}
      chmod 1777 "${DATA_DIR}/${_esub}/composer-cache" 2>/dev/null || true
      _write_php_laravel_conf "$_esub"
    done < <(_php_extra_list)
  fi
  _write_mysql_low_memory_conf
  _write_compose_env
  _write_redis_conf

  local yaml="services:"
  local volumes_section=""

  if has_service "caddy" && ! has_service "php"; then
    yaml+="
  caddy:
    image: ${CADDY_IMAGE}
    container_name: lnmp-caddy
    cap_add: [NET_BIND_SERVICE]
    mem_limit: $(_lnmp_svc_mem_limit_mb)m
    security_opt: [\"no-new-privileges:true\"]
    ports: [\"80:80\", \"443:443\", \"443:443/udp\"]
    volumes:
      - ${DATA_DIR}/caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ${DATA_DIR}/caddy/sites:/etc/caddy/sites
      - ${DATA_DIR}/caddy/data:/data
      - ${DATA_DIR}/caddy/config:/config
      - ${DATA_DIR}/www:${CONTAINER_WWW}
      - ${DATA_DIR}/ssl:/ssl:ro
    environment:
      - ACME_EMAIL=${ACME_EMAIL}
    healthcheck:
      test: [\"CMD\", \"caddy\", \"version\"]
      interval: 15s
      timeout: 5s
      retries: 5
      start_period: 15s
    restart: always
    networks: [lnmp-net]
"
  fi

  if has_service "php"; then
    local php_deps="" php_env=""
    if has_service "mysql"; then
      php_deps+="      mysql:
        condition: service_healthy
"
      php_env+="      - DB_HOST=mysql
"
    fi
    if has_service "postgres"; then
      php_deps+="      postgres:
        condition: service_healthy
"
    fi
    if has_service "redis"; then
      php_deps+="      redis:
        condition: service_healthy
"
      php_env+="      - REDIS_HOST=redis
"
    fi

    yaml+="$(_php_service_yaml "$PHP_VERSION" "$php_deps" "$php_env")"
    volumes_section="
volumes:
  php-extensions:"

    local _ev
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      yaml+="$(_php_service_yaml "$_ev" "$php_deps" "$php_env")"
      volumes_section+="
  php-extensions-$(_php_ver_no_dot "$_ev"):"
    done < <(_php_extra_list)
  fi

  local _db_buf _db_limit
  _db_buf="$(_lnmp_db_buffer_mb)"
  _db_limit="$(_lnmp_db_mem_limit_mb)"

  if has_service "mysql"; then
    yaml+="
  mysql:
    image: ${MYSQL_IMAGE}
    container_name: lnmp-mysql
    security_opt: [\"no-new-privileges:true\"]
    mem_limit: ${_db_limit}m
    volumes:
      - ${DATA_DIR}/mysql:/var/lib/mysql
      - ${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf:/etc/mysql/conf.d/99-lnmp-low-memory.cnf:ro
    healthcheck:
      test: [\"CMD\", \"mysqladmin\", \"ping\", \"-h\", \"127.0.0.1\", \"-uroot\", \"--silent\"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s
    restart: always
    networks: [lnmp-net]
    env_file:
      - ${DATA_DIR}/compose.env
    environment:
      - TZ=Asia/Shanghai
"
  fi

  if has_service "postgres"; then
    yaml+="
  postgres:
    image: ${POSTGRES_IMAGE}
    container_name: lnmp-postgres
    security_opt: [\"no-new-privileges:true\"]
    mem_limit: ${_db_limit}m
    command: [\"postgres\", \"-c\", \"shared_buffers=${_db_buf}MB\", \"-c\", \"max_connections=100\"]
    volumes:
      - ${DATA_DIR}/postgres:/var/lib/postgresql/data
    healthcheck:
      test: [\"CMD-SHELL\", \"pg_isready -U postgres\"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 20s
    restart: always
    networks: [lnmp-net]
    env_file:
      - ${DATA_DIR}/compose.env
    environment:
      - TZ=Asia/Shanghai
"
  fi

  if has_service "redis"; then
    yaml+="
  redis:
    image: ${REDIS_IMAGE}
    container_name: lnmp-redis
    user: \"999:999\"
    mem_limit: $(_lnmp_svc_mem_limit_mb)m
    security_opt: [\"no-new-privileges:true\"]
    command: [\"redis-server\", \"/usr/local/etc/redis/lnmp-redis.conf\"]
    volumes:
      - ${DATA_DIR}/redis:/data
      - ${DATA_DIR}/redis-docker/lnmp-redis.conf:/usr/local/etc/redis/lnmp-redis.conf:ro
    env_file:
      - ${DATA_DIR}/compose.env
    healthcheck:
      test: [\"CMD-SHELL\", \"redis-cli ping | grep -q PONG\"]
      interval: 10s
      timeout: 3s
      retries: 3
    restart: always
    networks: [lnmp-net]
"
  fi

  if has_service "phpmyadmin"; then
    local pma_deps=""
    has_service "mysql" && pma_deps="
    depends_on:
      mysql:
        condition: service_healthy"
    yaml+="
  phpmyadmin:
    image: ${PHPMYADMIN_IMAGE}
    container_name: lnmp-phpmyadmin
    mem_limit: $(_lnmp_svc_mem_limit_mb)m
    security_opt: [\"no-new-privileges:true\"]${pma_deps}
    ports: [\"${PHPMYADMIN_BIND}:${PHPMYADMIN_PORT}:80\"]
    environment:
      - PMA_HOST=mysql
      - PMA_PORT=3306
      - UPLOAD_LIMIT=128M
      - TZ=Asia/Shanghai
    healthcheck:
      test: [\"CMD\", \"php\", \"-r\", \"exit(0);\"]
      interval: 20s
      timeout: 5s
      retries: 5
      start_period: 20s
    restart: always
    networks: [lnmp-net]
"
  fi

  if has_service "acme"; then
    yaml+="
  acme:
    image: ${ACME_IMAGE}
    container_name: lnmp-acme
    mem_limit: 128m
    security_opt: [\"no-new-privileges:true\"]
    volumes:
      - ${DATA_DIR}/ssl:/acme.sh
      - ${DATA_DIR}/www:/www
    environment:
      - ACME_EMAIL=${ACME_EMAIL}
    entrypoint: /bin/sh
    command: \"-c \\\"while true; do sleep 86400; done\\\"\"
    healthcheck:
      test: [\"CMD-SHELL\", \"kill -0 1\"]
      interval: 30s
      timeout: 5s
      retries: 3
    restart: always
    networks: [lnmp-net]
"
  fi

  yaml+="
networks:
  lnmp-net:
${volumes_section}"

  echo "$yaml" > "$COMPOSE_FILE"
}

install_lnmp() {
  local component="${1:-all}"
  hr; info "部署 LNMP (${component})"; echo ""

  run_pkg install -y acl 2>/dev/null || true
  if ! getent group 33 >/dev/null 2>&1; then
    groupadd -g 33 lnmp-php 2>/dev/null || true
  fi
  if id "${DEVOPS_USER}" >/dev/null 2>&1; then
    local _php_g
    _php_g="$(getent group 33 | cut -d: -f1 || true)"
    [[ -n "$_php_g" ]] && usermod -aG "$_php_g" "${DEVOPS_USER}" 2>/dev/null || true
  fi

  if ! is_docker_ok; then
    info "LNMP 依赖 Docker，先安装 Docker"
    if interactive_tty_ok && declare -F collect_docker_mirrors &>/dev/null && [[ -z "${DOCKER_MIRRORS_STR:-}" ]]; then
      collect_docker_mirrors
    fi
    install_docker
  fi
  _drop_devops_docker_group
  systemctl start docker 2>/dev/null || true

  if [[ "$component" != "all" ]]; then
    if [[ "$component" = "nginx" ]]; then component="caddy"; fi
    if [[ ",$LNMP_SERVICES," != *",$component,"* ]]; then LNMP_SERVICES="${LNMP_SERVICES},${component}"; fi
    if [[ "$component" = "phpmyadmin" && ",$LNMP_SERVICES," != *",mysql,"* ]]; then
      info "phpMyAdmin 依赖 MySQL，先加入 mysql"
      LNMP_SERVICES="${LNMP_SERVICES},mysql"
    fi
  fi

  lnmp_gen_compose

  docker stop lnmp-nginx 2>/dev/null || true
  docker rm lnmp-nginx 2>/dev/null || true

  local _dg
  _dg=$(id -gn "${DEVOPS_USER}" 2>/dev/null || echo "${DEVOPS_USER}")
  _lnmp_chown_www
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  chmod 755 "${DATA_DIR}/caddy/sites" 2>/dev/null || true
  chmod 755 "${DATA_DIR}/ssl" 2>/dev/null || true
  _lnmp_ssl_key_perms
  if [[ -z "$(ls -A "${DATA_DIR}/redis" 2>/dev/null)" ]]; then chown -R 999:999 "${DATA_DIR}/redis" 2>/dev/null || true; fi
  if has_service "postgres" && [[ -z "$(ls -A "${DATA_DIR}/postgres" 2>/dev/null)" ]]; then
    chown -R 70:70 "${DATA_DIR}/postgres" 2>/dev/null || true
  fi
  # 不递归改 www 下已有站点树，避免盖掉 Laravel .env 640 和 storage 组权限
  local _top
  shopt -s nullglob
  for _top in "${DATA_DIR}"/*; do
    case "$(basename "$_top")" in
      www|mysql|postgres|redis|backups|deploy-history|nginx|caddy|php|php-*|ssl) continue ;;
    esac
    chmod -R 755 "$_top" 2>/dev/null || true
  done
  shopt -u nullglob
  [[ -d "${DATA_DIR}/www" ]] && chmod 755 "${DATA_DIR}/www" 2>/dev/null || true
  if [[ -d "${DATA_DIR}/nginx" ]]; then
    chmod 755 "${DATA_DIR}/nginx" 2>/dev/null || true
    [[ -d "${DATA_DIR}/nginx/conf.d" ]] && chmod 755 "${DATA_DIR}/nginx/conf.d" 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/backups" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown -R "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/backups" 2>/dev/null || true
    fi
    chmod 700 "${DATA_DIR}/backups" 2>/dev/null || true
    find "${DATA_DIR}/backups" -type d -exec chmod 700 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f -name 'db.sql' -exec chmod 600 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f \( -name '.env' -o -name '.env.*' -o -name '.env.production' -o -name '.env.production.local' \) -exec chmod 640 {} + 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/deploy-history" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown -R "${DEVOPS_USER:-devops}:${DEVOPS_USER:-devops}" "${DATA_DIR}/deploy-history" 2>/dev/null || true
    fi
    chmod 700 "${DATA_DIR}/deploy-history" 2>/dev/null || true
    find "${DATA_DIR}/deploy-history" -type d -exec chmod 700 {} + 2>/dev/null || true
  fi
  chown root:"${_dg}" "${DATA_DIR}" 2>/dev/null || true
  chmod 771 "${DATA_DIR}"
  # 顶层递归 chmod 会盖掉 ssl *.key 的 640、composer-cache 的 1777，以及 compose.env / Redis 密码文件
  _lnmp_restore_special_perms
  _write_compose_env
  _write_redis_conf

  _lnmp_pull_images
  _seed_all_php_ext_volumes
  _chown_caddy_volumes
  if has_service "php"; then
    local _ev _esub
    chown -R 33:33 "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" 2>/dev/null || true
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _esub="$(_php_data_subdir "$_ev")"
      mkdir -p "${DATA_DIR}/${_esub}"/{caddy-data,caddy-config}
      chown -R 33:33 "${DATA_DIR}/${_esub}/caddy-data" "${DATA_DIR}/${_esub}/caddy-config" 2>/dev/null || true
    done < <(_php_extra_list)
  fi

  _ensure_php_pgsql_ext

  _compose_up up -d --remove-orphans

  if has_service "php"; then
    _wait_container "php" 45
    _install_php_extensions
  elif has_service "caddy"; then
    _wait_container "caddy" 45
  fi

  if has_service "acme"; then
    _setup_acme_cron
  fi

  _setup_logrotate

  conf_save
  ok "LNMP 部署完成"
}

_setup_logrotate() {
  command -v logrotate &>/dev/null || { info "logrotate 未安装，跳过日志轮转配置"; return 0; }
  local extra_logs="" _ev _esub
  extra_logs="${DATA_DIR}/php/log/*.log"
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _esub="$(_php_data_subdir "$_ev")"
    extra_logs+="
${DATA_DIR}/${_esub}/log/*.log"
  done < <(_php_extra_list)
  cat > /etc/logrotate.d/lnmp <<LOGROTATE
${DATA_DIR}/logs/*/*.log
${DATA_DIR}/logs/_global/*.log
${extra_logs}
/var/log/acme-renew.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    dateext
    dateformat -%Y%m%d
}
LOGROTATE
  ok "logrotate 已配置（/etc/logrotate.d/lnmp，每日轮转保留 14 天）"
}

_lnmp_pull_images() {
  local force="${1:-}" one="${2:-}"
  local -a imgs=()
  if [[ -n "$one" ]]; then
    case "$one" in
      php) imgs+=("$(_php_franken_image)") ;;
      php-*) imgs+=("$(_php_franken_image "${one#php-}")") ;;
      caddy) imgs+=("${CADDY_IMAGE}") ;;
      mysql) imgs+=("${MYSQL_IMAGE}") ;;
      postgres) imgs+=("${POSTGRES_IMAGE}") ;;
      redis) imgs+=("${REDIS_IMAGE}") ;;
      acme) imgs+=("${ACME_IMAGE}") ;;
      phpmyadmin) imgs+=("${PHPMYADMIN_IMAGE}") ;;
    esac
  else
    if has_service "php"; then
      imgs+=("$(_php_franken_image)")
      local _ev
      while IFS= read -r _ev; do
        [[ -z "$_ev" ]] && continue
        imgs+=("$(_php_franken_image "$_ev")")
      done < <(_php_extra_list)
    elif has_service "caddy"; then
      imgs+=("${CADDY_IMAGE}")
    fi
    has_service "mysql" && imgs+=("${MYSQL_IMAGE}")
    has_service "postgres" && imgs+=("${POSTGRES_IMAGE}")
    has_service "redis" && imgs+=("${REDIS_IMAGE}")
    has_service "acme" && imgs+=("${ACME_IMAGE}")
    has_service "phpmyadmin" && imgs+=("${PHPMYADMIN_IMAGE}")
  fi
  local img
  for img in "${imgs[@]}"; do
    _docker_pull "$img" "$force" || die "无法拉取镜像: ${img}"
  done
}

_compose_up() {
  _write_compose_env
  _write_redis_conf
  if has_service "mysql" && [[ -z "${MYSQL_ROOT_PWD:-}" ]]; then
    die "MySQL root 密码为空，拒绝启动"
  fi
  if has_service "postgres" && [[ -z "${POSTGRES_PWD:-}" ]]; then
    die "PostgreSQL 密码为空，拒绝启动"
  fi
  if has_service "redis" && [[ -z "${REDIS_PASSWORD:-}" ]]; then
    die "Redis 密码为空，拒绝启动"
  fi
  compose_cmd -f "$COMPOSE_FILE" "$@"
}

_compose_lnmp_up_recreate() {
  local svc="${1:-}"
  if [[ -n "$svc" ]]; then
    _compose_up up -d --force-recreate --no-deps "$svc"
  else
    _compose_up up -d --force-recreate
  fi
}

update_lnmp() {
  local one="${1:-}"
  hr
  if [[ -n "$one" ]]; then info "更新 LNMP 容器: ${one}"; else info "更新 LNMP 镜像并重拉容器"; fi
  echo ""
  is_docker_ok || die "需要先安装 Docker"
  _drop_devops_docker_group
  [[ -f "$COMPOSE_FILE" ]] || die "未找到 LNMP 编排，请先安装 LNMP"
  lnmp_gen_compose
  docker stop lnmp-nginx 2>/dev/null || true
  docker rm lnmp-nginx 2>/dev/null || true
  if [[ -n "$one" ]]; then
    [[ "$one" = "nginx" ]] && one="caddy"
    if [[ "$one" = "caddy" ]] && has_service "php"; then one="php"; fi
    case "$one" in
      caddy|php|mysql|postgres|redis|acme|phpmyadmin) ;;
      php-*)
        local _ev="${one#php-}"
        _php_extra_list | grep -qx "$_ev" || die "未知 LNMP 组件: $one（请确认 EXTRA_PHP_VERSIONS 含此版本）"
        local _esvc; _esvc="$(_php_service_name "$_ev")"
        _lnmp_pull_images force "$one"
        _seed_php_ext_volume "$_ev"
        _compose_lnmp_up_recreate "$_esvc"
        _wait_container "$(_php_container_name "$_ev")" 45
        _install_php_extensions_one "$(_php_container_name "$_ev")"
        conf_save; ok "LNMP 已更新"; return 0
        ;;
      *) die "未知 LNMP 组件: $one（caddy|php|mysql|postgres|redis|acme|phpmyadmin|php-<版本>）" ;;
    esac
    has_service "$one" || die "当前编排未包含 lnmp-${one}"
    _lnmp_pull_images force "$one"
    [[ "$one" = "php" ]] && _seed_php_ext_volume "$PHP_VERSION"
    _compose_lnmp_up_recreate "$one"
    if [[ "$one" = "php" ]]; then
      _wait_container "php" 45
      _install_php_extensions_one "lnmp-php"
    elif [[ "$one" = "caddy" ]]; then
      _wait_container "caddy" 45
    fi
  else
    _lnmp_pull_images force
    _seed_all_php_ext_volumes
    _compose_lnmp_up_recreate ""
    if has_service "php"; then
      _wait_container "php" 45
      _install_php_extensions
    elif has_service "caddy"; then
      _wait_container "caddy" 45
    fi
  fi
  conf_save
  ok "LNMP 已更新"
}

_wait_container() {
  local name="$1" max="${2:-30}"
  local cname="lnmp-${name}"
  [[ "$name" = lnmp-* ]] && cname="$name"
  for _ in $(seq 1 "$max"); do
    docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${cname}$" \
      && docker exec "$cname" true &>/dev/null && return 0
    sleep 2
  done
  docker logs --tail 40 "$cname" 2>&1 | sed 's/^/  /' || true
  die "容器 ${cname} 启动超时"
}

_php_ext_show_log_tail() {
  local logfile="$1"
  [[ -f "$logfile" ]] || return 0
  warn "=== 扩展安装日志（末尾 60 行）: ${logfile} ==="
  tail -n 60 "$logfile" >&2
  warn "=== 日志结束 ==="
}

_install_php_extensions_one() {
  local cname="$1"
  local logfile="${DATA_DIR}/php/log/ext-install-${cname}.log"
  mkdir -p "${DATA_DIR}/php/log"
  : > "$logfile" 2>/dev/null || logfile="/tmp/php-ext-install-${cname}.log"; : > "$logfile"
  info "安装 PHP 扩展（${cname}），日志：${logfile}"

  _seed_php_ext_volume "$(_php_ver_for_cname "$cname")"

  IFS=',' read -ra exts <<< "$PHP_EXTENSIONS"
  local e
  local -a need=()
  for e in "${exts[@]}"; do
    e="${e//[[:space:]]/}"
    [[ -z "$e" ]] && continue
    [[ "$e" =~ ^[A-Za-z0-9_]+$ ]] || die "无效 PHP 扩展名: ${e}"
    _php_ext_loaded "$cname" "$e" && continue
    need+=("$e")
  done
  if [[ ${#need[@]} -eq 0 ]]; then
    if ! _php_ext_restart_satisfied "$cname"; then
      die "PHP 扩展已安装但 ${cname} 尚未重启，Web 进程仍未加载。请在维护窗口执行: docker restart ${cname}"
    fi
    ok "PHP 扩展已齐全（${cname}）"
    return 0
  fi

  _ensure_php_ext_swap
  _php_container_os_mirror "$cname"
  _php_apt_clear "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
  for e in "${need[@]}"; do
    info "安装扩展 ${e}（${cname}）"
    _php_apt_wait "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
    if ! docker exec -u root -e IPE_PROCESSOR_COUNT=1 -e MAKEFLAGS=-j1 \
      "$cname" install-php-extensions "$e" 2>&1 | tee -a "$logfile"; then
      _php_ext_show_log_tail "$logfile"
      die "PHP 扩展安装失败（${e} / ${cname}）。日志：${logfile}"
    fi
  done

  local _other=0 _sf
  shopt -s nullglob
  for _sf in "${DATA_DIR}/nginx/conf.d"/*.site-type; do
    [[ -f "$_sf" ]] && _other=1 && break
  done
  shopt -u nullglob
  if [[ "$_other" -eq 1 ]]; then
    _php_ext_mark_restart_needed "$cname"
    die "共享 PHP 容器 ${cname} 已安装缺失扩展，但未重启以免中断其他站点。请在维护窗口执行: docker restart ${cname}"
  else
    docker restart "$cname"
    local svc="${cname#lnmp-}"
    _wait_container "$svc" 20
    _php_ext_clear_restart_needed "$cname"
  fi
  ok "PHP 扩展安装完成（${cname}）"
}


_install_php_extensions() {
  _install_php_extensions_one "lnmp-php"
  local _ev _ec
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _ec="$(_php_container_name "$_ev")"
    _wait_container "$_ec" 45
    _install_php_extensions_one "$_ec"
  done < <(_php_extra_list)
}

_setup_acme_cron() {
  local common_sh="${SCRIPT_DIR}/lib/common.sh"
  local data_q conf_q common_q
  data_q="$(printf '%q' "${DATA_DIR}")"
  conf_q="$(printf '%q' "${CONF_FILE:-/etc/lnmp-env.conf}")"
  common_q="$(printf '%q' "${common_sh}")"
  cat > /usr/local/bin/acme-renew.sh <<SH
#!/bin/bash
DATA_DIR=${data_q}
CONF_FILE=${conf_q}
DEPLOY_LOG_TEE=1
# shellcheck disable=SC1091
[[ -f ${common_q} ]] && . ${common_q}
deploy_log_init ""
rc=0
docker exec lnmp-acme acme.sh --renew-all --server letsencrypt || rc=\$?
if [[ "\$rc" -ne 0 && "\$rc" -ne 2 ]]; then
  ops_notify_exception "ACME 续期失败" "acme.sh --renew-all exit=\${rc}"
fi
if ! caddy_reload; then
  ops_notify_exception "ACME 续期后 Caddy reload 失败" "caddy_reload"
fi
SH
  chmod +x /usr/local/bin/acme-renew.sh
  if ! ensure_crontab; then
    warn "未安装 crontab，已跳过 ACME 续期 cron。可稍后: dnf install -y cronie && systemctl enable --now crond"
    warn "然后执行: echo '0 3 1 * * /usr/local/bin/acme-renew.sh >> /var/log/acme-renew.log 2>&1' | crontab -"
    return 0
  fi
  local cron_line="0 3 1 * * /usr/local/bin/acme-renew.sh >> /var/log/acme-renew.log 2>&1"
  local existing
  existing=$(crontab -l 2>/dev/null || true)
  existing=$(echo "$existing" | { grep -v "acme-renew" || true; } | { grep -v "^$" || true; })
  if [[ -n "$existing" ]]; then
    printf '%s\n%s\n' "$existing" "$cron_line" | crontab -
  else
    echo "$cron_line" | crontab -
  fi
  ok "ACME 续期 cron 已添加"
}

uninstall_lnmp() {
  local component="${1:-all}"
  [[ "$component" = "nginx" ]] && component="caddy"
  hr; info "卸载 LNMP (${component})"; echo ""

  if [[ "$component" = "all" ]]; then
    if [[ -f "$COMPOSE_FILE" ]]; then
      cd "$DATA_DIR" && compose_cmd -f "$COMPOSE_FILE" down -v 2>/dev/null || true
    fi
    LNMP_SERVICES=""
    EXTRA_PHP_VERSIONS=""
    /bin/rm -f "$COMPOSE_FILE" "${DATA_DIR}/compose.env"
    if confirm "是否删除数据目录 ${DATA_DIR}？" "n"; then
      /bin/rm -rf "$DATA_DIR"
    fi
  elif [[ "$component" = php-* ]]; then
    local _ev="${component#php-}"
    local _esvc; _esvc="$(_php_service_name "$_ev")"
    local _ec;   _ec="$(_php_container_name "$_ev")"
    local _esub; _esub="$(_php_data_subdir "$_ev")"
    docker stop "$_ec" 2>/dev/null || true
    docker rm "$_ec" 2>/dev/null || true
    # compose project 名取决于 cwd basename / -p 参数；用模糊匹配兜底防漏删
    local _vsfx="php-extensions-$(_php_ver_no_dot "$_ev")"
    docker volume rm "$(basename "$DATA_DIR")_${_vsfx}" 2>/dev/null || true
    docker volume ls -q 2>/dev/null | awk -v p="_${_vsfx}\$" '$0 ~ p' \
      | xargs -r docker volume rm 2>/dev/null || true
    local newv="" v
    while IFS= read -r v; do
      [[ -z "$v" ]] && continue
      [[ "$v" = "$_ev" ]] && continue
      newv+="${newv:+,}${v}"
    done < <(_php_extra_list)
    EXTRA_PHP_VERSIONS="$newv"
    if [[ -d "${DATA_DIR}/${_esub}" ]] && confirm "是否删除 ${DATA_DIR}/${_esub} 数据目录（含日志/扩展缓存）？" "n"; then
      /bin/rm -rf "${DATA_DIR}/${_esub}"
    fi
    if has_service "php"; then
      lnmp_gen_compose
      _compose_up up -d --remove-orphans || die "卸载后拉起剩余 LNMP 栈失败"
    fi
  else
    if [[ "$component" = "mysql" ]] && has_service "phpmyadmin"; then
      info "phpMyAdmin 依赖 MySQL，先卸载 phpMyAdmin"
      uninstall_lnmp "phpmyadmin"
    fi
    local new_services=""
    IFS=',' read -ra svcs <<< "$LNMP_SERVICES"
    for s in "${svcs[@]}"; do
      if [[ "$s" = "$component" ]]; then continue; fi
      if [[ -n "$new_services" ]]; then new_services+=","; fi
      new_services+="$s"
    done
    LNMP_SERVICES="$new_services"

    docker stop "lnmp-${component}" 2>/dev/null || true
    docker rm "lnmp-${component}" 2>/dev/null || true

    if [[ "$component" = "php" ]]; then
      local _ev _ec
      while IFS= read -r _ev; do
        [[ -z "$_ev" ]] && continue
        _ec="$(_php_container_name "$_ev")"
        docker stop "$_ec" 2>/dev/null || true
        docker rm "$_ec" 2>/dev/null || true
      done < <(_php_extra_list)
      EXTRA_PHP_VERSIONS=""
    fi

    if [[ -n "$LNMP_SERVICES" ]]; then
      lnmp_gen_compose
      _compose_up up -d --remove-orphans || die "卸载后拉起剩余 LNMP 栈失败"
    fi
  fi

  conf_save
  ok "LNMP (${component}) 已卸载"
}

