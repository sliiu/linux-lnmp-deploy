# shellcheck shell=bash
_php_ver_no_dot() { printf '%s' "${1//./}"; }

# 按 Compose v2 规则将项目名归一化为合法小写标识，确保预填充卷名与 compose 实际卷名严格一致
_compose_project_name() {
  local raw="${COMPOSE_PROJECT_NAME:-$(basename "${DATA_DIR:-/data/docker-lnmp}")}"
  local norm
  norm="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]//g' -e 's/^[^a-z0-9]*//')"
  printf '%s' "${norm:-docker-lnmp}"
}

_lnmp_compose_cmd() {
  if declare -F _is_docker_compose_v2 >/dev/null 2>&1; then
    _is_docker_compose_v2 || die "需要 Docker Compose v2（拒绝回退不支持当前编排的 docker-compose v1）"
  fi
  compose_cmd -p "$(_compose_project_name)" "$@"
}

# 输出去重、跳过空与主版本（PHP_VERSION）的额外版本列表（一行一个）
_php_extra_list() {
  local seen=" ${PHP_VERSION} "
  local v
  local -a _vs=()
  IFS=',' read -ra _vs <<< "${EXTRA_PHP_VERSIONS:-}"
  for v in ${_vs[@]+"${_vs[@]}"}; do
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
  chmod 0755 "${DATA_DIR}/${sub}" "${DATA_DIR}/${sub}/conf.d" 2>/dev/null || true
  cat > "${DATA_DIR}/${sub}/conf.d/99-laravel.ini" <<'PHPINI'
output_buffering = 4096
auto_prepend_file = /usr/local/etc/php/lnmp-umask.php

opcache.enable = 1
opcache.memory_consumption = 96
opcache.interned_strings_buffer = 8
opcache.max_accelerated_files = 10000
opcache.validate_timestamps = 1
opcache.revalidate_freq = 2
PHPINI
  cat > "${DATA_DIR}/${sub}/conf.d/lnmp-umask.php" <<'PHPUMASK'
<?php
umask(0002);
PHPUMASK
  chmod 0644 "${DATA_DIR}/${sub}/conf.d/99-laravel.ini" "${DATA_DIR}/${sub}/conf.d/lnmp-umask.php"
}

_write_caddy_global() {
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  chmod 0755 "${DATA_DIR}/caddy" "${DATA_DIR}/caddy/sites" 2>/dev/null || true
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
  # 保留容器内默认 localhost:2019 管理端点，使多版本容器 frankenphp reload 正常生效
  cat > "${DATA_DIR}/caddy/Caddyfile.internal" <<CADDY
{
	auto_https off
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
  chmod 0644 "${DATA_DIR}/caddy/Caddyfile" "${DATA_DIR}/caddy/Caddyfile.internal"
  chmod 0664 "${DATA_DIR}/caddy/sites/000-placeholder.caddy" 2>/dev/null || chmod 0644 "${DATA_DIR}/caddy/sites/000-placeholder.caddy"
}

_chown_caddy_volumes() {
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  if has_service "php"; then
    chown -R 33:33 "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" 2>/dev/null || true
    local _ev _esub _d
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _esub="$(_php_data_subdir "$_ev")"
      mkdir -p "${DATA_DIR}/${_esub}/caddy-data" "${DATA_DIR}/${_esub}/caddy-config"
    done < <(_php_extra_list)
    shopt -s nullglob
    for _d in "${DATA_DIR}/php/caddy-data" "${DATA_DIR}/php/caddy-config" "${DATA_DIR}"/php-*/caddy-data "${DATA_DIR}"/php-*/caddy-config; do
      [[ -d "$_d" ]] && { chown -R 33:33 "$_d" 2>/dev/null || true; }
    done
    shopt -u nullglob
    return 0
  fi
  has_service "caddy" || return 0
  local ids u caddy_img
  caddy_img="$(_lnmp_effective_image "caddy" "${CADDY_IMAGE:-caddy:2.9.1-alpine}")"
  u=$(docker image inspect "$caddy_img" --format '{{.Config.User}}' 2>/dev/null || true)
  case "$u" in
    ""|root|0|0:0) return 0 ;;
    [0-9]*:[0-9]*) ids="$u" ;;
    [0-9]*) ids="${u}:${u}" ;;
    *)
      ids=$(docker run --rm --entrypoint sh "$caddy_img" -c 'printf %s:%s "$(id -u)" "$(id -g)"' 2>/dev/null || true)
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

# PHP 容器需承载 FrankenPHP + Composer 依赖解析与扩展编译，最低给足 512m 防止 256m cgroup OOM
_lnmp_php_mem_limit_mb() {
  local limit
  limit="$(_lnmp_svc_mem_limit_mb)"
  (( limit < 512 )) && limit=512
  printf '%s' "$limit"
}

_compose_env_quote() {
  local v="$1"
  [[ "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die "数据库或 Redis 密码不能包含换行符"
  v="${v//\\/\\\\}"
  v="${v//\$/\$\$}"
  v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}

# 子 shell 内设 umask 077，绝不污染主进程 umask
_write_compose_env() {
  local f="${DATA_DIR}/compose.env"
  mkdir -p "${DATA_DIR}"
  local q_mysql="" q_pg="" q_redis=""
  if has_service "mysql"; then
    q_mysql="$(_compose_env_quote "${MYSQL_ROOT_PWD:-}")"
  fi
  if has_service "postgres"; then
    q_pg="$(_compose_env_quote "${POSTGRES_PWD:-}")"
  fi
  if has_service "redis"; then
    q_redis="$(_compose_env_quote "${REDIS_PASSWORD:-}")"
  fi
  (
    umask 077
    {
      if has_service "mysql"; then
        printf 'MYSQL_ROOT_PASSWORD=%s\n' "$q_mysql"
        printf 'MYSQL_PWD=%s\n' "$q_mysql"
      fi
      if has_service "postgres"; then
        printf 'POSTGRES_PASSWORD=%s\n' "$q_pg"
      fi
      if has_service "redis"; then
        printf 'REDIS_PASSWORD=%s\n' "$q_redis"
        printf 'REDISCLI_AUTH=%s\n' "$q_redis"
      fi
    } > "$f"
    chmod 0600 "$f"
  )
}

_redis_conf_quote() {
  local v="$1"
  [[ "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die "Redis 密码不能包含换行符"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}

_write_redis_conf() {
  has_service "redis" || return 0
  mkdir -p "${DATA_DIR}/redis" "${DATA_DIR}/redis-docker"
  chmod 0755 "${DATA_DIR}/redis-docker" 2>/dev/null || true
  local q_pwd
  q_pwd="$(_redis_conf_quote "${REDIS_PASSWORD:-}")"
  (
    umask 077
    cat > "${DATA_DIR}/redis-docker/lnmp-redis.conf" <<EOF
requirepass ${q_pwd}
save 60 1
save 300 10
loglevel warning
dir /data
EOF
    chmod 0600 "${DATA_DIR}/redis-docker/lnmp-redis.conf"
  )
  chown 999:999 "${DATA_DIR}/redis-docker/lnmp-redis.conf" 2>/dev/null || true
}

_write_mysql_low_memory_conf() {
  has_service "mysql" || return 0
  mkdir -p "${DATA_DIR}/mysql-docker/conf.d"
  chmod 0755 "${DATA_DIR}/mysql-docker" "${DATA_DIR}/mysql-docker/conf.d" 2>/dev/null || true
  local buf perf="OFF"
  buf="$(_lnmp_db_buffer_mb)"
  (( buf >= 512 )) && perf="ON"
  cat > "${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf" <<MYCNF
[mysqld]
innodb_buffer_pool_size = ${buf}M
performance_schema = ${perf}
max_connections = 100
MYCNF
  chmod 0644 "${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf"
}

# 探测 Postgres 镜像期望的 UID:GID（Alpine 为 70:70，Debian 版官方镜像为 999:999）
_postgres_expected_uid_gid() {
  local img ids=""
  img="$(_lnmp_effective_image "postgres" "${POSTGRES_IMAGE:-postgres:16.6-alpine}")"
  if command -v docker >/dev/null 2>&1 && docker image inspect "$img" >/dev/null 2>&1; then
    ids="$(docker run --rm --entrypoint sh "$img" -c 'printf "%s:%s" "$(id -u postgres 2>/dev/null || echo 70)" "$(id -g postgres 2>/dev/null || echo 70)"' 2>/dev/null || true)"
  fi
  if [[ "$ids" =~ ^[0-9]+:[0-9]+$ ]]; then
    printf '%s' "$ids"
  elif [[ "$img" == *alpine* ]]; then
    printf '70:70'
  else
    printf '999:999'
  fi
}

_postgres_init_dir_perms() {
  has_service "postgres" || return 0
  mkdir -p "${DATA_DIR}/postgres"
  chmod 0700 "${DATA_DIR}/postgres" 2>/dev/null || true
  # 仅在空目录首次初始化时按镜像预期 UID:GID 赋权，绝不强刷非空运行库为 70:70
  if [[ -z "$(ls -A "${DATA_DIR}/postgres" 2>/dev/null)" ]]; then
    local pg_ids
    pg_ids="$(_postgres_expected_uid_gid)"
    chown "$pg_ids" "${DATA_DIR}/postgres" 2>/dev/null || true
  fi
}

# 确保 DEVOPS_USER 及共享 GID 33 组已就绪，解决先 install lnmp 后装 devops 的权限断层
_lnmp_ensure_devops_account() {
  local u="${DEVOPS_USER:-devops}"
  [[ "$u" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 DEVOPS_USER: ${u}"

  if ! getent group 33 >/dev/null 2>&1; then
    groupadd -g 33 lnmp-php 2>/dev/null || true
  fi
  getent group devops >/dev/null 2>&1 || groupadd devops 2>/dev/null || true
  getent group lnmp-deploy >/dev/null 2>&1 || groupadd lnmp-deploy 2>/dev/null || true

  if ! id "$u" >/dev/null 2>&1; then
    info "创建部署用户 ${u} ..."
    if declare -F _useradd_login >/dev/null 2>&1; then
      _useradd_login "$u" "/bin/bash" || die "创建用户 ${u} 失败"
    else
      useradd -m -s /bin/bash "$u" || die "创建用户 ${u} 失败"
    fi
    local dhome
    dhome="$(getent passwd "$u" | cut -d: -f6 || true)"
    [[ -n "$dhome" && -d "$dhome" ]] && chmod 0700 "$dhome" 2>/dev/null || true
  fi

  local php_g
  php_g="$(getent group 33 | cut -d: -f1 || true)"
  [[ -n "$php_g" ]] && usermod -aG "$php_g" "$u" 2>/dev/null || true
}

_lnmp_ssl_key_perms() {
  [[ -d "${DATA_DIR}/ssl" ]] || return 0
  chmod 0755 "${DATA_DIR}/ssl" 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type d -exec chmod 0755 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f ! -name '*.key' -exec chmod 0644 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chown 33:33 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chmod 0640 {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f -name '*.key' ! -path "${DATA_DIR}/ssl/*/*.key" -exec chown root:root {} + 2>/dev/null || true
  find "${DATA_DIR}/ssl" -type f -name '*.key' ! -path "${DATA_DIR}/ssl/*/*.key" -exec chmod 0600 {} + 2>/dev/null || true
}

_lnmp_restore_special_perms() {
  local _du="${DEVOPS_USER:-devops}" _dg="" _has_du=0
  if id "$_du" &>/dev/null; then
    _has_du=1
    _dg="$(id -gn "$_du" 2>/dev/null || printf '%s' "$_du")"
  fi

  chmod 0755 "${DATA_DIR}/ssl" 2>/dev/null || true
  _lnmp_ssl_key_perms

  mkdir -p "${DATA_DIR}/logs" "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d"
  if [[ "$_has_du" -eq 1 ]]; then
    chown "root:${_dg}" "${DATA_DIR}/logs" 2>/dev/null || chgrp "$_dg" "${DATA_DIR}/logs" 2>/dev/null || true
    find "${DATA_DIR}/logs" -type d -exec chgrp "$_dg" {} + 2>/dev/null || true
    find "${DATA_DIR}/logs" -type d -exec sh -c 'for d; do chmod 2770 "$d" 2>/dev/null || chmod 0770 "$d" 2>/dev/null || true; done' sh {} +
    find "${DATA_DIR}/logs" -type f -exec chgrp "$_dg" {} + 2>/dev/null || true
    find "${DATA_DIR}/logs" -type f -exec chmod 0660 {} + 2>/dev/null || true

    # caddy/sites 与 nginx/conf.d 允许 devops 组在 webhook handle 时原子更新配置与元数据
    chown "root:${_dg}" "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d" 2>/dev/null \
      || chgrp "$_dg" "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d" 2>/dev/null || true
    chmod 2775 "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d" 2>/dev/null \
      || chmod 0775 "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d" 2>/dev/null || true
    find "${DATA_DIR}/caddy/sites" -maxdepth 1 -type f -name '*.caddy' -exec chgrp "$_dg" {} + 2>/dev/null || true
    find "${DATA_DIR}/caddy/sites" -maxdepth 1 -type f -name '*.caddy' -exec chmod 0664 {} + 2>/dev/null || true
    find "${DATA_DIR}/nginx/conf.d" -maxdepth 1 -type f ! -name '*.webhook' ! -name '*.spring-env' -exec chgrp "$_dg" {} + 2>/dev/null || true
    find "${DATA_DIR}/nginx/conf.d" -maxdepth 1 -type f ! -name '*.webhook' ! -name '*.spring-env' -exec chmod 0664 {} + 2>/dev/null || true
  else
    find "${DATA_DIR}/logs" -type d -exec chmod 0700 {} + 2>/dev/null || true
    find "${DATA_DIR}/logs" -type f -exec chmod 0600 {} + 2>/dev/null || true
    chmod 0755 "${DATA_DIR}/caddy/sites" "${DATA_DIR}/nginx/conf.d" 2>/dev/null || true
  fi

  [[ -f "${DATA_DIR}/caddy/Caddyfile" ]] && chmod 0644 "${DATA_DIR}/caddy/Caddyfile" 2>/dev/null || true
  [[ -f "${DATA_DIR}/caddy/Caddyfile.internal" ]] && chmod 0644 "${DATA_DIR}/caddy/Caddyfile.internal" 2>/dev/null || true

  if has_service "php"; then
    local _ev _esub
    chmod 1777 "${DATA_DIR}/php/composer-cache" 2>/dev/null || true
    [[ -f "${DATA_DIR}/php/conf.d/99-laravel.ini" ]] && chmod 0644 "${DATA_DIR}/php/conf.d/99-laravel.ini" 2>/dev/null || true
    [[ -f "${DATA_DIR}/php/conf.d/lnmp-umask.php" ]] && chmod 0644 "${DATA_DIR}/php/conf.d/lnmp-umask.php" 2>/dev/null || true
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _esub="$(_php_data_subdir "$_ev")"
      chmod 1777 "${DATA_DIR}/${_esub}/composer-cache" 2>/dev/null || true
      [[ -f "${DATA_DIR}/${_esub}/conf.d/99-laravel.ini" ]] && chmod 0644 "${DATA_DIR}/${_esub}/conf.d/99-laravel.ini" 2>/dev/null || true
      [[ -f "${DATA_DIR}/${_esub}/conf.d/lnmp-umask.php" ]] && chmod 0644 "${DATA_DIR}/${_esub}/conf.d/lnmp-umask.php" 2>/dev/null || true
    done < <(_php_extra_list)
  fi

  [[ -f "${DATA_DIR}/compose.env" ]] && chmod 0600 "${DATA_DIR}/compose.env"
  [[ -f "${DATA_DIR}/redis-docker/lnmp-redis.conf" ]] && chmod 0600 "${DATA_DIR}/redis-docker/lnmp-redis.conf"

  if [[ -d "${DATA_DIR}/postgres" ]]; then
    chmod 0700 "${DATA_DIR}/postgres" 2>/dev/null || true
    if [[ -z "$(ls -A "${DATA_DIR}/postgres" 2>/dev/null)" ]]; then
      chown "$(_postgres_expected_uid_gid)" "${DATA_DIR}/postgres" 2>/dev/null || true
    fi
  fi
  if [[ -d "${DATA_DIR}/mysql" ]]; then
    chmod 0750 "${DATA_DIR}/mysql" 2>/dev/null || true
  fi
  if [[ -d "${DATA_DIR}/redis" ]]; then
    chmod 0750 "${DATA_DIR}/redis" 2>/dev/null || true
  fi

  if [[ -d "${DATA_DIR}/webhook" || "$_has_du" -eq 1 ]]; then
    mkdir -p "${DATA_DIR}/webhook/logs" "${DATA_DIR}/webhook/handle-tmp"
    chown root:root "${DATA_DIR}/webhook" 2>/dev/null || true
    chmod 0755 "${DATA_DIR}/webhook" 2>/dev/null || true
    if [[ "$_has_du" -eq 1 ]]; then
      [[ -d "${DATA_DIR}/webhook/incoming" ]] && chown "${_du}:${_dg}" "${DATA_DIR}/webhook/incoming" 2>/dev/null || true
      [[ -d "${DATA_DIR}/webhook/deliveries" ]] && chown -R "${_du}:${_dg}" "${DATA_DIR}/webhook/deliveries" 2>/dev/null || true
      chown -R "${_du}:${_dg}" "${DATA_DIR}/webhook/handle-tmp" "${DATA_DIR}/webhook/logs" 2>/dev/null || true
      chmod 2770 "${DATA_DIR}/webhook/logs" 2>/dev/null || chmod 0770 "${DATA_DIR}/webhook/logs" 2>/dev/null || true
    fi
    [[ -d "${DATA_DIR}/webhook/incoming" ]] && chmod 0700 "${DATA_DIR}/webhook/incoming" 2>/dev/null || true
    [[ -d "${DATA_DIR}/webhook/deliveries" ]] && chmod 0700 "${DATA_DIR}/webhook/deliveries" 2>/dev/null || true
    [[ -d "${DATA_DIR}/webhook/handle-tmp" ]] && chmod 0700 "${DATA_DIR}/webhook/handle-tmp" 2>/dev/null || true
  fi

  if [[ -f "${DATA_DIR}/webhook/listener.env" ]]; then
    if [[ "$_has_du" -eq 1 ]]; then
      chown "root:${_dg}" "${DATA_DIR}/webhook/listener.env" 2>/dev/null || true
      chmod 0640 "${DATA_DIR}/webhook/listener.env"
    else
      chmod 0600 "${DATA_DIR}/webhook/listener.env"
    fi
  fi

  if [[ -d "${DATA_DIR}/nginx/conf.d" ]]; then
    if [[ "$_has_du" -eq 1 ]]; then
      find "${DATA_DIR}/nginx/conf.d" -type f \( -name '*.webhook' -o -name '*.spring-env' \) -exec chown "root:${_dg}" {} + 2>/dev/null \
        || find "${DATA_DIR}/nginx/conf.d" -type f \( -name '*.webhook' -o -name '*.spring-env' \) -exec chgrp "${_dg}" {} + 2>/dev/null || true
      find "${DATA_DIR}/nginx/conf.d" -type f \( -name '*.webhook' -o -name '*.spring-env' \) -exec chmod 0640 {} + 2>/dev/null || true
    else
      find "${DATA_DIR}/nginx/conf.d" -type f \( -name '*.webhook' -o -name '*.spring-env' \) -exec chmod 0600 {} + 2>/dev/null || true
    fi
  fi

  if [[ -d "${DATA_DIR}/www" ]]; then
    find "${DATA_DIR}/www" -type f \( -name '.env' -o -name '.env.*' -o -name '.env.production' -o -name '.env.production.local' \) -exec chmod 0640 {} + 2>/dev/null || true
  fi

  if [[ -d "${DATA_DIR}/backups" ]]; then
    if [[ "$_has_du" -eq 1 ]]; then
      chown -R "${_du}:${_dg}" "${DATA_DIR}/backups" 2>/dev/null || true
    fi
    chmod 0700 "${DATA_DIR}/backups" 2>/dev/null || true
    find "${DATA_DIR}/backups" -type d -exec chmod 0700 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f -name 'db.sql' -exec chmod 0600 {} + 2>/dev/null || true
    find "${DATA_DIR}/backups" -type f \( -name '.env' -o -name '.env.*' -o -name '.env.production' -o -name '.env.production.local' \) -exec chmod 0640 {} + 2>/dev/null || true
  fi

  if [[ -d "${DATA_DIR}/deploy-history" ]]; then
    if [[ "$_has_du" -eq 1 ]]; then
      chown -R "${_du}:${_dg}" "${DATA_DIR}/deploy-history" 2>/dev/null || true
    fi
    chmod 0700 "${DATA_DIR}/deploy-history" 2>/dev/null || true
    find "${DATA_DIR}/deploy-history" -type d -exec chmod 0700 {} + 2>/dev/null || true
  fi

  if [[ -d "${DATA_DIR}/cache" && "$_has_du" -eq 1 ]]; then
    chown -R "${_du}:${_dg}" "${DATA_DIR}/cache" 2>/dev/null || true
  fi

  local _caddy_store
  for _caddy_store in "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" "${DATA_DIR}/php/caddy-data" "${DATA_DIR}/php/caddy-config" "${DATA_DIR}"/php-*/caddy-data "${DATA_DIR}"/php-*/caddy-config; do
    [[ -d "$_caddy_store" ]] || continue
    find "$_caddy_store" -type d -exec chmod 0700 {} + 2>/dev/null || true
    find "$_caddy_store" -type f -exec chmod 0600 {} + 2>/dev/null || true
  done
}

_lnmp_chown_www() {
  local _du="${DEVOPS_USER:-devops}" _dg
  _dg="$(id -gn "$_du" 2>/dev/null || printf '%s' "$_du")"
  mkdir -p "${DATA_DIR}/www"
  chown "${_du}:${_dg}" "${DATA_DIR}/www" 2>/dev/null || true
  chmod 2775 "${DATA_DIR}/www" 2>/dev/null || chmod g+s "${DATA_DIR}/www"
  shopt -s nullglob
  local _wd
  for _wd in "${DATA_DIR}/www"/*/; do
    [[ -d "$_wd" ]] || continue
    if [[ -z "$(ls -A "$_wd" 2>/dev/null)" ]]; then
      chown "${_du}:${_dg}" "$_wd" 2>/dev/null || true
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

# 运行时镜像回退映射（仅在 update_lnmp 生命周期内生效，绝不污染 conf_save 持久化变量）
_LNMP_RUNTIME_IMG_OVERRIDES=""

_lnmp_set_runtime_img_override() {
  local key="$1" val="$2" line out=""
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == "${key}="* ]] && continue
    out+="${line}"$'\n'
  done <<< "${_LNMP_RUNTIME_IMG_OVERRIDES:-}"
  out+="${key}=${val}"
  _LNMP_RUNTIME_IMG_OVERRIDES="$out"
}

_lnmp_get_runtime_img_override() {
  local key="$1" line
  while IFS= read -r line; do
    if [[ "$line" == "${key}="* ]]; then
      printf '%s' "${line#*=}"
      return 0
    fi
  done <<< "${_LNMP_RUNTIME_IMG_OVERRIDES:-}"
  return 1
}

_lnmp_effective_image() {
  local key="$1" default_img="$2" ov=""
  if ov="$(_lnmp_get_runtime_img_override "$key")" && [[ -n "$ov" ]]; then
    printf '%s' "$ov"
  else
    printf '%s' "$default_img"
  fi
}

_php_desired_franken_image() {
  local ver="${1:-${PHP_VERSION}}"
  if [[ "$ver" = "${PHP_VERSION}" && -n "${PHP_IMAGE:-}" ]]; then
    printf '%s' "$PHP_IMAGE"
  else
    printf 'dunglas/frankenphp:1.14.2-php%s' "$ver"
  fi
}

_php_franken_image() {
  local ver="${1:-${PHP_VERSION}}" ov=""
  if ov="$(_lnmp_get_runtime_img_override "php:${ver}")" && [[ -n "$ov" ]]; then
    printf '%s' "$ov"
  else
    _php_desired_franken_image "$ver"
  fi
}

_php_ext_vol_local() {
  local ver="${1:-$PHP_VERSION}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php-extensions'; else printf 'php-extensions-%s' "$(_php_ver_no_dot "$ver")"; fi
}

_php_confd_vol_local() {
  local ver="${1:-$PHP_VERSION}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php-confd'; else printf 'php-confd-%s' "$(_php_ver_no_dot "$ver")"; fi
}

_php_ext_vol_docker() {
  printf '%s_%s' "$(_compose_project_name)" "$(_php_ext_vol_local "$1")"
}

_php_confd_vol_docker() {
  printf '%s_%s' "$(_compose_project_name)" "$(_php_confd_vol_local "$1")"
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

# 同步预填充 PHP 扩展 .so 卷与 conf.d 配置卷，防止卷挂载遮蔽镜像自带文件且保证 docker-php-ext-*.ini 重建不丢
_seed_php_dir_volume() {
  local vol="$1" img="$2" src_dir="$3" label="$4" copied
  docker volume create "$vol" >/dev/null
  copied="$(docker run --rm -v "${vol}:/dest" --entrypoint sh "$img" -c '
    set -e
    src="$1"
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
    chmod -R a+rX /dest 2>/dev/null || true
  ' sh "$src_dir")" || die "无法同步 PHP 数据卷（${label} / ${vol}）"
  if grep -q '^copied$' <<< "$copied"; then
    info "已同步镜像内置文件到数据卷（${label}）"
  fi
}

_seed_php_ext_volume() {
  local ver="${1:-$PHP_VERSION}" img="${2:-}"
  [[ -n "$img" ]] || img="$(_php_franken_image "$ver")"
  _seed_php_dir_volume "$(_php_ext_vol_docker "$ver")" "$img" "/usr/local/lib/php/extensions" "extensions:${ver}"
  _seed_php_dir_volume "$(_php_confd_vol_docker "$ver")" "$img" "/usr/local/etc/php/conf.d" "conf.d:${ver}"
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
    info "内存不足 2G，创建 2G swap 供编译 PHP 扩展与 Composer"
    (
      umask 077
      fallocate -l 2G "$f" 2>/dev/null || dd if=/dev/zero of="$f" bs=1M count=2048 status=none
      chmod 0600 "$f"
      mkswap "$f" >/dev/null
    )
  fi
  swapon "$f" 2>/dev/null || true
}

_php_service_yaml() {
  local ver="$1" php_deps="$2" php_env="$3"
  local sub svc cname volname confd_vol
  sub="$(_php_data_subdir "$ver")"
  svc="$(_php_service_name "$ver")"
  cname="$(_php_container_name "$ver")"
  volname="$(_php_ext_vol_local "$ver")"
  confd_vol="$(_php_confd_vol_local "$ver")"
  local vol_caddy="" ports="" cap="" php_mem
  php_mem="$(_lnmp_php_mem_limit_mb)"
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
  local out
  out="
  ${svc}:
    image: $(_php_franken_image "$ver")
    container_name: ${cname}
    user: \"33:33\"
    mem_limit: ${php_mem}m
    security_opt: [\"no-new-privileges:true\"]${cap}${ports}
    volumes:
      - ${DATA_DIR}/www:${CONTAINER_WWW}
      - ${confd_vol}:/usr/local/etc/php/conf.d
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
    image: $(_lnmp_effective_image "caddy" "${CADDY_IMAGE}")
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
  php-extensions:
  php-confd:"

    local _ev
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      yaml+="$(_php_service_yaml "$_ev" "$php_deps" "$php_env")"
      volumes_section+="
  php-extensions-$(_php_ver_no_dot "$_ev"):
  php-confd-$(_php_ver_no_dot "$_ev"):"
    done < <(_php_extra_list)
  fi

  local _db_buf _db_limit
  _db_buf="$(_lnmp_db_buffer_mb)"
  _db_limit="$(_lnmp_db_mem_limit_mb)"

  if has_service "mysql"; then
    yaml+="
  mysql:
    image: $(_lnmp_effective_image "mysql" "${MYSQL_IMAGE}")
    container_name: lnmp-mysql
    security_opt: [\"no-new-privileges:true\"]
    mem_limit: ${_db_limit}m
    volumes:
      - ${DATA_DIR}/mysql:/var/lib/mysql
      - ${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf:/etc/mysql/conf.d/99-lnmp-low-memory.cnf:ro
    healthcheck:
      test: [\"CMD-SHELL\", \"if command -v healthcheck.sh >/dev/null 2>&1; then healthcheck.sh --connect --innodb_initialized; elif command -v mariadb-admin >/dev/null 2>&1; then mariadb-admin ping -h 127.0.0.1 -uroot --silent; else mysqladmin ping -h 127.0.0.1 -uroot --silent; fi\"]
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
    image: $(_lnmp_effective_image "postgres" "${POSTGRES_IMAGE}")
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
    image: $(_lnmp_effective_image "redis" "${REDIS_IMAGE}")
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
    image: $(_lnmp_effective_image "phpmyadmin" "${PHPMYADMIN_IMAGE}")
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
    image: $(_lnmp_effective_image "acme" "${ACME_IMAGE}")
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

  printf '%s\n' "$yaml" > "$COMPOSE_FILE"
  chmod 0644 "$COMPOSE_FILE"
}

_read_saved_secret() {
  local key="$1" val=""
  if [[ -f /etc/lnmp-secrets.conf ]]; then
    val="$(
      # shellcheck disable=SC1091
      source /etc/lnmp-secrets.conf 2>/dev/null || true
      printf '%s' "${!key:-}"
    )"
  fi
  printf '%s' "$val"
}

# 非空 MySQL/MariaDB 数据目录重跑传入新密码时，同步执行容器内 ALTER USER；若失败则回退原密码防止配置失步
_sync_mysql_root_password() {
  local old_pwd="$1" new_pwd="$2"
  [[ -n "$new_pwd" ]] || return 0
  _docker_name_running "lnmp-mysql" || return 0

  local cli="mysql" i=0
  if docker exec lnmp-mysql sh -c 'command -v mariadb >/dev/null 2>&1'; then
    cli="mariadb"
  fi

  for ((i = 0; i < 30; i++)); do
    if docker exec -e MYSQL_PWD="$new_pwd" lnmp-mysql "$cli" -uroot -e "SELECT 1" >/dev/null 2>&1; then
      return 0
    fi
    if [[ -n "$old_pwd" ]] && docker exec -e MYSQL_PWD="$old_pwd" lnmp-mysql "$cli" -uroot -e "SELECT 1" >/dev/null 2>&1; then
      break
    fi
    if docker exec lnmp-mysql "$cli" -uroot -e "SELECT 1" >/dev/null 2>&1; then
      old_pwd=""
      break
    fi
    sleep 2
  done

  local esc_pwd="${new_pwd//\\/\\\\}"
  esc_pwd="${esc_pwd//\'/\'\'}"
  local sql="ALTER USER 'root'@'localhost' IDENTIFIED BY '${esc_pwd}'; ALTER USER IF EXISTS 'root'@'%' IDENTIFIED BY '${esc_pwd}'; FLUSH PRIVILEGES;"

  if [[ -n "$old_pwd" ]]; then
    docker exec -e MYSQL_PWD="$old_pwd" lnmp-mysql "$cli" -uroot -e "$sql" >/dev/null 2>&1 || true
  else
    docker exec lnmp-mysql "$cli" -uroot -e "$sql" >/dev/null 2>&1 || true
  fi

  if docker exec -e MYSQL_PWD="$new_pwd" lnmp-mysql "$cli" -uroot -e "SELECT 1" >/dev/null 2>&1; then
    ok "已同步更新现有 MySQL/MariaDB root 密码"
    _write_compose_env
    return 0
  fi

  if [[ -n "$old_pwd" ]] && docker exec -e MYSQL_PWD="$old_pwd" lnmp-mysql "$cli" -uroot -e "SELECT 1" >/dev/null 2>&1; then
    warn "MySQL/MariaDB 数据目录非空且自动改密未成功，已回退保留原密码以避免 /etc/lnmp-secrets.conf 失步"
    MYSQL_ROOT_PWD="$old_pwd"
    _write_compose_env
    return 0
  fi

  warn "无法验证现有 MySQL/MariaDB root 密码，请核对数据卷原密码与 /etc/lnmp-secrets.conf 是否一致"
}

# 非空 PostgreSQL 数据目录重跑传入新密码时，通过 psql 参数化 format(%L) + \gexec 安全同步改密
_sync_postgres_password() {
  local old_pwd="$1" new_pwd="$2"
  [[ -n "$new_pwd" ]] || return 0
  _docker_name_running "lnmp-postgres" || return 0

  local i=0
  for ((i = 0; i < 30; i++)); do
    if docker exec lnmp-postgres pg_isready -U postgres >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done

  if docker exec -e PGPASSWORD="$new_pwd" lnmp-postgres psql -h 127.0.0.1 -U postgres -d postgres -c "SELECT 1" >/dev/null 2>&1; then
    return 0
  fi

  if docker exec -e NEW_PG_PWD="$new_pwd" lnmp-postgres sh -c \
    'psql -U postgres -d postgres -v ON_ERROR_STOP=1 -v p="$NEW_PG_PWD" -c "SELECT format('\''ALTER USER postgres WITH PASSWORD %L'\'', :'\''p'\'') \gexec"' \
    >/dev/null 2>&1 \
    || ( [[ -n "$old_pwd" ]] && docker exec -e PGPASSWORD="$old_pwd" -e NEW_PG_PWD="$new_pwd" lnmp-postgres sh -c \
      'psql -h 127.0.0.1 -U postgres -d postgres -v ON_ERROR_STOP=1 -v p="$NEW_PG_PWD" -c "SELECT format('\''ALTER USER postgres WITH PASSWORD %L'\'', :'\''p'\'') \gexec"' \
      >/dev/null 2>&1 ); then
    ok "已同步更新现有 PostgreSQL 超级用户密码"
    _write_compose_env
    return 0
  fi

  if [[ -n "$old_pwd" ]] && docker exec -e PGPASSWORD="$old_pwd" lnmp-postgres psql -h 127.0.0.1 -U postgres -d postgres -c "SELECT 1" >/dev/null 2>&1; then
    warn "PostgreSQL 数据目录非空且自动改密未成功，已回退保留原密码以避免 /etc/lnmp-secrets.conf 失步"
    POSTGRES_PWD="$old_pwd"
    _write_compose_env
    return 0
  fi

  warn "无法验证现有 PostgreSQL 密码，请核对数据卷原密码与 /etc/lnmp-secrets.conf 是否一致"
}

install_lnmp() {
  local component="${1:-all}"
  hr; info "部署 LNMP (${component})"; echo ""

  run_pkg install -y acl 2>/dev/null || true
  _lnmp_ensure_devops_account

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
    [[ "$component" = "nginx" ]] && component="caddy"
    if declare -F _append_service >/dev/null 2>&1; then
      _append_service "$component"
    elif [[ ",${LNMP_SERVICES:-}," != *",$component,"* ]]; then
      LNMP_SERVICES="${LNMP_SERVICES:+${LNMP_SERVICES#,},}${component}"
    fi
    if [[ "$component" = "phpmyadmin" ]] && ! has_service "mysql"; then
      [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "phpMyAdmin 依赖 MySQL，请先提供 --mysql-pwd="
      info "phpMyAdmin 依赖 MySQL，先加入 mysql"
      if declare -F _append_service >/dev/null 2>&1; then
        _append_service "mysql"
      else
        LNMP_SERVICES="${LNMP_SERVICES},mysql"
      fi
    fi
  fi

  # 若安装了 php（FrankenPHP 已内置 Caddy），移除残留 caddy 服务项防止 status 误报
  if has_service "php" && has_service "caddy"; then
    if declare -F _lnmp_service_remove >/dev/null 2>&1; then
      _lnmp_service_remove "caddy"
    else
      LNMP_SERVICES="${LNMP_SERVICES//caddy/}"
      LNMP_SERVICES="${LNMP_SERVICES//,,/,}"
      LNMP_SERVICES="${LNMP_SERVICES#,}"
      LNMP_SERVICES="${LNMP_SERVICES%,}"
    fi
  fi

  local _mysql_had_data=0 _pg_had_data=0 _prev_mysql_pwd="" _prev_pg_pwd=""
  [[ -d "${DATA_DIR}/mysql" && -n "$(ls -A "${DATA_DIR}/mysql" 2>/dev/null)" ]] && _mysql_had_data=1
  [[ -d "${DATA_DIR}/postgres" && -n "$(ls -A "${DATA_DIR}/postgres" 2>/dev/null)" ]] && _pg_had_data=1
  _prev_mysql_pwd="$(_read_saved_secret MYSQL_ROOT_PWD)"
  _prev_pg_pwd="$(_read_saved_secret POSTGRES_PWD)"

  _LNMP_RUNTIME_IMG_OVERRIDES=""
  _ensure_php_pgsql_ext
  lnmp_gen_compose

  docker stop lnmp-nginx 2>/dev/null || true
  docker rm lnmp-nginx 2>/dev/null || true

  local _dg
  _dg="$(id -gn "${DEVOPS_USER}" 2>/dev/null || printf '%s' "${DEVOPS_USER}")"
  _lnmp_chown_www
  mkdir -p "${DATA_DIR}/caddy/sites" "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config"
  chmod 0755 "${DATA_DIR}/ssl" 2>/dev/null || true
  _lnmp_ssl_key_perms
  if [[ -z "$(ls -A "${DATA_DIR}/redis" 2>/dev/null)" ]]; then chown -R 999:999 "${DATA_DIR}/redis" 2>/dev/null || true; fi

  # 不递归改 www 下已有站点树，避免盖掉 Laravel .env 640 和 storage 组权限
  local _top
  shopt -s nullglob
  for _top in "${DATA_DIR}"/*; do
    case "$(basename "$_top")" in
      www|mysql|mysql-docker|postgres|redis|redis-docker|backups|deploy-history|cache|nginx|caddy|php|php-*|ssl|logs|webhook) continue ;;
    esac
    chmod -R 0755 "$_top" 2>/dev/null || true
  done
  shopt -u nullglob
  [[ -d "${DATA_DIR}/nginx" ]] && chmod 0755 "${DATA_DIR}/nginx" 2>/dev/null || true
  chown "root:${_dg}" "${DATA_DIR}" 2>/dev/null || true
  chmod 0771 "${DATA_DIR}"

  _lnmp_pull_images
  _postgres_init_dir_perms
  _lnmp_restore_special_perms
  _write_compose_env
  _write_redis_conf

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
    _ensure_php_ext_swap
  fi

  _compose_up up -d --remove-orphans

  if has_service "mysql" && [[ "$_mysql_had_data" -eq 1 ]]; then
    _sync_mysql_root_password "$_prev_mysql_pwd" "${MYSQL_ROOT_PWD:-}"
  fi
  if has_service "postgres" && [[ "$_pg_had_data" -eq 1 ]]; then
    _sync_postgres_password "$_prev_pg_pwd" "${POSTGRES_PWD:-}"
  fi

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
${DATA_DIR}/webhook/logs/*/*.log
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
  chmod 0644 /etc/logrotate.d/lnmp
  ok "logrotate 已配置（/etc/logrotate.d/lnmp，每日轮转保留 14 天）"
}

_php_image_matches_version() {
  local img="$1" ver="$2" tag_part="" probed="" _re
  [[ -n "$img" && -n "$ver" ]] || return 1
  if [[ "$img" == *:* ]]; then
    tag_part="${img##*:}"
    tag_part="${tag_part%%@*}"
  fi
  _re="(^|[^0-9])php${ver//./\\.}([^0-9]|$)"
  if [[ -n "$tag_part" && "$tag_part" =~ $_re ]]; then
    return 0
  fi
  probed="$(docker run --rm --entrypoint php "$img" -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
  probed="${probed//[[:space:]]/}"
  [[ "$probed" = "$ver" ]]
}

# 按优先级在本机查找兼容镜像：
# 1) 本机已存在 $desired_img
# 2) 现有容器 $cname 绑定的镜像在本机存在（PHP 容器额外校验匹配 PHP X.Y 主次版本）
# 3) PHP 服务回退检查旧版遗留 tag dunglas/frankenphp:phpX.Y
_lnmp_find_local_fallback_image() {
  local desired_img="$1" cname="$2" php_ver="${3:-}"
  if [[ -n "$desired_img" ]] && docker image inspect "$desired_img" &>/dev/null; then
    printf '%s' "$desired_img"
    return 0
  fi
  if [[ -n "$cname" ]]; then
    local cur_img=""
    cur_img="$(docker inspect -f '{{.Config.Image}}' "$cname" 2>/dev/null || true)"
    cur_img="${cur_img//[[:space:]]/}"
    if [[ -n "$cur_img" ]] && _validate_image_ref "$cur_img" && docker image inspect "$cur_img" &>/dev/null; then
      if [[ -z "$php_ver" ]] || _php_image_matches_version "$cur_img" "$php_ver"; then
        printf '%s' "$cur_img"
        return 0
      fi
    fi
  fi
  if [[ -n "$php_ver" ]]; then
    local legacy_img="dunglas/frankenphp:php${php_ver}"
    if docker image inspect "$legacy_img" &>/dev/null; then
      printf '%s' "$legacy_img"
      return 0
    fi
  fi
  return 1
}

_lnmp_collect_image_specs() {
  local one="${1:-}"
  if [[ -n "$one" ]]; then
    case "$one" in
      php) printf 'php:%s|%s|lnmp-php|%s\n' "$PHP_VERSION" "$(_php_desired_franken_image "$PHP_VERSION")" "$PHP_VERSION" ;;
      php-*)
        local _v="${one#php-}"
        printf 'php:%s|%s|%s|%s\n' "$_v" "$(_php_desired_franken_image "$_v")" "$(_php_container_name "$_v")" "$_v"
        ;;
      caddy) printf 'caddy|%s|lnmp-caddy|\n' "${CADDY_IMAGE}" ;;
      mysql) printf 'mysql|%s|lnmp-mysql|\n' "${MYSQL_IMAGE}" ;;
      postgres) printf 'postgres|%s|lnmp-postgres|\n' "${POSTGRES_IMAGE}" ;;
      redis) printf 'redis|%s|lnmp-redis|\n' "${REDIS_IMAGE}" ;;
      acme) printf 'acme|%s|lnmp-acme|\n' "${ACME_IMAGE}" ;;
      phpmyadmin) printf 'phpmyadmin|%s|lnmp-phpmyadmin|\n' "${PHPMYADMIN_IMAGE}" ;;
    esac
    return 0
  fi
  if has_service "php"; then
    printf 'php:%s|%s|lnmp-php|%s\n' "$PHP_VERSION" "$(_php_desired_franken_image "$PHP_VERSION")" "$PHP_VERSION"
    local _ev
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      printf 'php:%s|%s|%s|%s\n' "$_ev" "$(_php_desired_franken_image "$_ev")" "$(_php_container_name "$_ev")" "$_ev"
    done < <(_php_extra_list)
  elif has_service "caddy"; then
    printf 'caddy|%s|lnmp-caddy|\n' "${CADDY_IMAGE}"
  fi
  has_service "mysql" && printf 'mysql|%s|lnmp-mysql|\n' "${MYSQL_IMAGE}"
  has_service "postgres" && printf 'postgres|%s|lnmp-postgres|\n' "${POSTGRES_IMAGE}"
  has_service "redis" && printf 'redis|%s|lnmp-redis|\n' "${REDIS_IMAGE}"
  has_service "acme" && printf 'acme|%s|lnmp-acme|\n' "${ACME_IMAGE}"
  has_service "phpmyadmin" && printf 'phpmyadmin|%s|lnmp-phpmyadmin|\n' "${PHPMYADMIN_IMAGE}"
  return 0
}

# 单组件更新重生成完整 docker-compose.yml 时，对未参与本次拉取但本机尚无新版 tag 的其余已启用服务，保持其本机已有镜像
_lnmp_preserve_other_local_images() {
  local target_one="$1" target_skey="" spec skey desired_img cname php_ver fb=""
  case "$target_one" in
    php) target_skey="php:${PHP_VERSION}" ;;
    php-*) target_skey="php:${target_one#php-}" ;;
    *) target_skey="$target_one" ;;
  esac
  while IFS= read -r spec; do
    [[ -n "$spec" ]] || continue
    IFS='|' read -r skey desired_img cname php_ver <<< "$spec"
    [[ "$skey" = "$target_skey" ]] && continue
    if ! docker image inspect "$desired_img" &>/dev/null; then
      if fb="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fb" && "$fb" != "$desired_img" ]]; then
        _lnmp_set_runtime_img_override "$skey" "$fb"
      fi
    fi
  done < <(_lnmp_collect_image_specs "")
}

_lnmp_pull_images() {
  local force="${1:-}" one="${2:-}"
  local spec skey desired_img cname php_ver fallback_img=""
  while IFS= read -r spec; do
    [[ -n "$spec" ]] || continue
    IFS='|' read -r skey desired_img cname php_ver <<< "$spec"
    if [[ "$force" = "no-pull" ]]; then
      if fallback_img="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fallback_img" ]]; then
        if [[ "$fallback_img" = "$desired_img" ]]; then
          info "跳过远端拉取 (--no-pull)，复用本机已有镜像: ${desired_img}"
        else
          warn "跳过远端拉取 (--no-pull)，本机未找到 ${desired_img}，已回退复用本机现有兼容镜像 ${fallback_img} 继续完成容器编排与配置升级"
          _lnmp_set_runtime_img_override "$skey" "$fallback_img"
        fi
        continue
      fi
      die "无法拉取镜像: ${desired_img}（已指定 --no-pull 且本机无可用兼容镜像）"
    elif [[ "$force" = "force" ]]; then
      if _docker_pull "$desired_img" "force"; then
        continue
      fi
      if fallback_img="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fallback_img" ]]; then
        warn "远端镜像 ${desired_img} 拉取失败（常见原因为 /etc/docker/daemon.json 中旧国内镜像源如 1hdd0hae.mirror.aliyuncs.com 返回 403、ccr.ccs.tencentyun.com 返回 404 或 Docker Hub 网络不可达），已自动回退复用本机现有镜像 ${fallback_img} 继续完成容器编排与配置升级"
        if [[ "$fallback_img" != "$desired_img" ]]; then
          _lnmp_set_runtime_img_override "$skey" "$fallback_img"
        fi
        continue
      fi
      die "无法拉取镜像: ${desired_img}（且本机无可用兼容镜像可回退）"
    else
      _docker_pull "$desired_img" "$force" || die "无法拉取镜像: ${desired_img}"
    fi
  done < <(_lnmp_collect_image_specs "$one")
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
  _lnmp_compose_cmd -f "$COMPOSE_FILE" "$@"
}

_compose_lnmp_up_recreate() {
  local svc="${1:-}"
  if [[ -n "$svc" ]]; then
    _compose_up up -d --force-recreate --no-deps "$svc"
  else
    _compose_up up -d --force-recreate
  fi
}

_ensure_php_container_composer() {
  local cname="${1:-lnmp-php}"
  _docker_name_running "$cname" || return 0
  if docker exec "$cname" sh -c 'test -x /usr/local/bin/composer || command -v composer >/dev/null 2>&1' >/dev/null 2>&1; then
    return 0
  fi
  info "检测到 ${cname} 缺少 /usr/local/bin/composer，自动恢复安装 Composer 2.x ..."
  if docker exec -u root "$cname" sh -c '
    set -e
    inst=/tmp/composer-setup.php
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL --connect-timeout 10 --max-time 60 https://getcomposer.org/installer -o "$inst"
      actual="$(curl -fsSL --connect-timeout 10 --max-time 15 https://getcomposer.org/installer.sig)"
    elif command -v wget >/dev/null 2>&1; then
      wget -q -T 30 -O "$inst" https://getcomposer.org/installer
      actual="$(wget -q -T 15 -O- https://getcomposer.org/installer.sig)"
    else
      echo "容器内缺少 curl/wget" >&2
      exit 1
    fi
    expected="$(php -r '\''echo hash_file("sha384", $argv[1]);'\'' -- "$inst")"
    [ -n "$actual" ] && [ "$expected" = "$actual" ] || { rm -f "$inst"; echo "Composer 安装器签名校验失败" >&2; exit 1; }
    php "$inst" --install-dir=/usr/local/bin --filename=composer --2
    rm -f "$inst"
    chmod 0755 /usr/local/bin/composer
  '; then
    ok "Composer 已恢复就绪（${cname}）"
  else
    warn "${cname} 自动恢复 Composer 未完成（可稍后以 root 执行 deploy-site update 重试）"
  fi
}

_ensure_all_php_composers() {
  has_service "php" || return 0
  _ensure_php_container_composer "lnmp-php"
  local _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _ensure_php_container_composer "$(_php_container_name "$_ev")"
  done < <(_php_extra_list)
}

update_lnmp() {
  local one="${1:-}"
  local pull_mode="force"
  [[ "${LNMP_NO_PULL:-0}" = "1" ]] && pull_mode="no-pull"
  hr
  if [[ -n "$one" ]]; then
    if [[ "$pull_mode" = "no-pull" ]]; then
      info "更新 LNMP 容器（--no-pull 仅用本地镜像）: ${one}"
    else
      info "更新 LNMP 容器: ${one}"
    fi
  else
    if [[ "$pull_mode" = "no-pull" ]]; then
      info "更新 LNMP 编排并重建容器（--no-pull 仅用本地镜像）"
    else
      info "更新 LNMP 镜像并重拉容器"
    fi
  fi
  echo ""
  is_docker_ok || die "需要先安装 Docker"
  _drop_devops_docker_group
  [[ -f "$COMPOSE_FILE" ]] || die "未找到 LNMP 编排，请先安装 LNMP"

  local _ev="" _esvc="" _ecname=""
  if [[ -n "$one" ]]; then
    [[ "$one" = "nginx" ]] && one="caddy"
    if [[ "$one" = "caddy" ]] && has_service "php"; then one="php"; fi
    case "$one" in
      caddy|php|mysql|postgres|redis|acme|phpmyadmin)
        has_service "$one" || die "当前编排未包含 lnmp-${one}"
        ;;
      php-*)
        _ev="${one#php-}"
        local _extras_txt
        _extras_txt="$(_php_extra_list)"
        grep -qx "$_ev" <<< "$_extras_txt" || die "未知 LNMP 组件: $one（请确认 EXTRA_PHP_VERSIONS 含此版本）"
        _esvc="$(_php_service_name "$_ev")"
        _ecname="$(_php_container_name "$_ev")"
        ;;
      *) die "未知 LNMP 组件: $one（caddy|php|mysql|postgres|redis|acme|phpmyadmin|php-<版本>）" ;;
    esac
  fi

  if has_service "php"; then
    _php_franken_ok "${PHP_VERSION}" || die "FrankenPHP 仅支持 PHP 8.2–8.5（当前默认: ${PHP_VERSION}）"
    local _chk_ev
    while IFS= read -r _chk_ev; do
      [[ -z "$_chk_ev" ]] && continue
      _php_franken_ok "$_chk_ev" || die "FrankenPHP 仅支持 PHP 8.2–8.5（额外版本: ${_chk_ev}）"
    done < <(_php_extra_list)
  fi

  _LNMP_RUNTIME_IMG_OVERRIDES=""
  _ensure_php_pgsql_ext

  # 先解析/拉取镜像（远端失败时自动回退复用本机兼容镜像），确认全部可用后再调用 lnmp_gen_compose 覆写 docker-compose.yml
  _lnmp_pull_images "$pull_mode" "$one"
  if [[ -n "$one" ]]; then
    _lnmp_preserve_other_local_images "$one"
  fi

  lnmp_gen_compose
  _lnmp_restore_special_perms
  docker stop lnmp-nginx 2>/dev/null || true
  docker rm lnmp-nginx 2>/dev/null || true

  if [[ -n "$one" ]]; then
    if [[ "$one" == php-* ]]; then
      _seed_php_ext_volume "$_ev"
      _chown_caddy_volumes
      _ensure_php_ext_swap
      _compose_lnmp_up_recreate "$_esvc"
      _wait_container "$_ecname" 45
      _install_php_extensions_one "$_ecname"
      _ensure_php_container_composer "$_ecname"
      _LNMP_RUNTIME_IMG_OVERRIDES=""
      conf_save
      ok "LNMP 已更新"
      return 0
    fi
    if [[ "$one" = "php" ]]; then
      _seed_php_ext_volume "$PHP_VERSION"
      _ensure_php_ext_swap
    fi
    _chown_caddy_volumes
    _compose_lnmp_up_recreate "$one"
    if [[ "$one" = "php" ]]; then
      _wait_container "php" 45
      _install_php_extensions_one "lnmp-php"
      _ensure_php_container_composer "lnmp-php"
    elif [[ "$one" = "caddy" ]]; then
      _wait_container "caddy" 45
    elif [[ "$one" = "acme" ]]; then
      _setup_acme_cron
    fi
  else
    _seed_all_php_ext_volumes
    _chown_caddy_volumes
    has_service "php" && _ensure_php_ext_swap
    _compose_lnmp_up_recreate ""
    if has_service "php"; then
      _wait_container "php" 45
      _install_php_extensions
      _ensure_all_php_composers
    elif has_service "caddy"; then
      _wait_container "caddy" 45
    fi
    if has_service "acme" || [[ -f "${LNMP_ACME_RENEW_BIN:-/usr/local/bin/acme-renew.sh}" ]]; then
      _setup_acme_cron
    fi
  fi
  _LNMP_RUNTIME_IMG_OVERRIDES=""
  conf_save
  ok "LNMP 已更新"
}

_wait_container() {
  local name="$1" max="${2:-30}"
  local cname="lnmp-${name}"
  [[ "$name" = lnmp-* ]] && cname="$name"
  local _i
  for ((_i = 1; _i <= max; _i++)); do
    _docker_name_running "$cname" \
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
  : > "$logfile" 2>/dev/null || { logfile="/tmp/php-ext-install-${cname}.log"; : > "$logfile"; }
  info "检查/安装 PHP 扩展（${cname}），日志：${logfile}"

  _seed_php_ext_volume "$(_php_ver_for_cname "$cname")"

  local -a exts=()
  IFS=',' read -ra exts <<< "$PHP_EXTENSIONS"
  local e
  local -a need=()
  for e in "${exts[@]}"; do
    e="${e//[[:space:]]/}"
    [[ -z "$e" ]] && continue
    [[ "$e" =~ ^[A-Za-z0-9_-]+$ && "$e" != -* ]] || die "无效 PHP 扩展名: ${e}"
    _php_ext_loaded "$cname" "$e" && continue
    need+=("$e")
  done

  local svc="${cname#lnmp-}"
  if [[ ${#need[@]} -eq 0 ]]; then
    if ! _php_ext_restart_satisfied "$cname"; then
      info "重启 ${cname} 以使早先安装的 PHP 扩展在 Web 进程生效..."
      docker restart "$cname" >/dev/null
      _wait_container "$svc" 30
      _php_ext_clear_restart_needed "$cname"
    fi
    ok "PHP 扩展已齐全（${cname}）"
    return 0
  fi

  _ensure_php_ext_swap
  _php_container_os_mirror "$cname"
  _php_apt_clear "$cname" || die "${cname} 内 apt/dpkg 锁未释放"

  # 编译扩展期间临时放宽内存上限，避免低配机 cgroup 256m/512m OOM
  local base_mem
  base_mem="$(_lnmp_php_mem_limit_mb)"
  if (( base_mem < 1024 )); then
    docker update --memory 1024m --memory-swap -1 "$cname" >/dev/null 2>&1 || true
  fi

  for e in "${need[@]}"; do
    info "安装扩展 ${e}（${cname}）"
    _php_apt_wait "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
    # 若持久化卷残留了因容器重建丢失系统依赖库而无法 dlopen 的旧 .so/.ini，先清理以便 install-php-extensions 完整补装依赖库
    # shellcheck disable=SC2016
    docker exec -u root "$cname" sh -c '
      ext="$1"
      check_code="$2"
      ext_lc="$(printf "%s" "$ext" | tr "[:upper:]" "[:lower:]")"
      rm -f "/usr/local/etc/php/conf.d/docker-php-ext-${ext}.ini"
      if [ "$ext_lc" != "$ext" ]; then
        rm -f "/usr/local/etc/php/conf.d/docker-php-ext-${ext_lc}.ini"
      fi
      ext_dir="$(php -r "echo ini_get(\"extension_dir\");" 2>/dev/null || true)"
      if [ -n "$ext_dir" ] && [ -f "${ext_dir}/${ext}.so" ]; then
        so_ok=0
        case "$ext_lc" in
          opcache|xdebug|ioncube|ioncube_loader)
            if php -d "zend_extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext_dir}/${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1; then
              so_ok=1
            fi
            ;;
          *)
            if php -d "extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext_dir}/${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1; then
              so_ok=1
            fi
            ;;
        esac
        if [ "$so_ok" -ne 1 ]; then
          rm -f "${ext_dir}/${ext}.so"
        fi
      fi
    ' sh "$e" "$_PHP_EXT_LOADED_PHP_CODE" >/dev/null 2>&1 || true

    if ! docker exec -u root -e IPE_PROCESSOR_COUNT=1 -e MAKEFLAGS=-j1 \
      "$cname" install-php-extensions "$e" 2>&1 | tee -a "$logfile"; then
      if (( base_mem < 1024 )); then
        docker update --memory "${base_mem}m" --memory-swap "$((base_mem * 2))m" "$cname" >/dev/null 2>&1 || true
      fi
      _php_ext_show_log_tail "$logfile"
      die "PHP 扩展安装失败（${e} / ${cname}）。日志：${logfile}"
    fi
  done

  if (( base_mem < 1024 )); then
    docker update --memory "${base_mem}m" --memory-swap "$((base_mem * 2))m" "$cname" >/dev/null 2>&1 || true
  fi

  # 扩展安装/恢复完成后必须立即重启容器使 FrankenPHP 主进程加载扩展，绝不在无扩展半瘫痪状态直接 die 或跳过 conf_save
  docker restart "$cname" >/dev/null
  _wait_container "$svc" 30
  _php_ext_clear_restart_needed "$cname"

  for e in "${need[@]}"; do
    _php_ext_loaded "$cname" "$e" || die "PHP 扩展 ${e} 在 ${cname} 重启后仍未就绪"
  done
  ok "PHP 扩展安装并生效完成（${cname}）"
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
  local acme_bin="${LNMP_ACME_RENEW_BIN:-/usr/local/bin/acme-renew.sh}"
  local data_q conf_q
  data_q="$(printf '%q' "${DATA_DIR}")"
  conf_q="$(printf '%q' "${CONF_FILE:-/etc/lnmp-env.conf}")"
  mkdir -p "$(dirname "$acme_bin")"
  cat > "$acme_bin" <<SH
#!/bin/bash
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\${PATH:-}"
DATA_DIR=${data_q}
CONF_FILE=${conf_q}

_log() {
  local msg="[\$(date '+%Y-%m-%d %H:%M:%S')] \$*"
  local log_dir="\${DATA_DIR}/logs/_global"
  mkdir -p "\$log_dir" 2>/dev/null || true
  { printf '%s\n' "\$msg" >> "\${log_dir}/\$(date '+%Y-%m-%d').log"; } 2>/dev/null || true
  printf '%s\n' "\$msg"
}

_notify_err() {
  local title="\$1" err="\$2" url="" envf="\${DATA_DIR}/webhook/listener.env"
  for f in "\$CONF_FILE" "\$envf"; do
    [[ -f "\$f" ]] || continue
    local line
    line="\$(grep -E '^WEBHOOK_NOTIFY_URL=' "\$f" 2>/dev/null | tail -n 1 || true)"
    if [[ -n "\$line" ]]; then
      url="\${line#*=}"
      if [[ "\$url" == \'*\' || "\$url" == \"*\" ]]; then
        url="\${url:1:\${#url}-2}"
      fi
      [[ -n "\$url" ]] && break
    fi
  done
  [[ -n "\$url" ]] || return 0
  command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || return 0
  local payload
  payload="\$(NOTIFY_URL="\$url" python3 -c '
import json, os, sys
title, err = sys.argv[1], sys.argv[2]
text = "**%s**\n> %s" % (title, err)
url = os.environ.get("NOTIFY_URL", "")
if "dingtalk.com" in url:
    body = {"msgtype": "markdown", "markdown": {"title": title[:80], "text": text}}
else:
    body = {"msgtype": "markdown", "markdown": {"content": text}}
print(json.dumps(body, ensure_ascii=False))
' "\$title" "\$err" 2>/dev/null)" || return 0
  curl -fsS --connect-timeout 8 --max-time 15 -H 'Content-Type: application/json' -d "\$payload" "\$url" >/dev/null 2>&1 || true
}

_fix_ssl_perms() {
  [[ -d "\${DATA_DIR}/ssl" ]] || return 0
  chmod 0755 "\${DATA_DIR}/ssl" 2>/dev/null || true
  find "\${DATA_DIR}/ssl" -type d -exec chmod 0755 {} + 2>/dev/null || true
  find "\${DATA_DIR}/ssl" -type f ! -name '*.key' -exec chmod 0644 {} + 2>/dev/null || true
  find "\${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chown 33:33 {} + 2>/dev/null || true
  find "\${DATA_DIR}/ssl" -mindepth 2 -maxdepth 2 -type f -name '*.key' -exec chmod 0640 {} + 2>/dev/null || true
}

_reload_caddy() {
  local c="" bin=""
  local running_names
  running_names="\$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  if grep -qxF 'lnmp-php' <<< "\$running_names"; then
    c="lnmp-php"
  elif grep -qxF 'lnmp-caddy' <<< "\$running_names"; then
    c="lnmp-caddy"
  else
    return 0
  fi
  bin="\$(docker exec "\$c" sh -c '
    if test -x /usr/local/bin/frankenphp; then printf %s /usr/local/bin/frankenphp
    elif test -x /usr/bin/caddy; then printf %s /usr/bin/caddy
    elif test -x /usr/local/bin/caddy; then printf %s /usr/local/bin/caddy
    else printf %s caddy
    fi
  ' 2>/dev/null)" || bin="caddy"
  docker exec "\$c" "\${bin:-caddy}" validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || return 1
  docker exec "\$c" "\${bin:-caddy}" reload --config /etc/caddy/Caddyfile >/dev/null 2>&1
}

rc=0
docker exec lnmp-acme acme.sh --renew-all --config-home /acme.sh --server letsencrypt || rc=\$?
_fix_ssl_perms
if [[ "\$rc" -ne 0 && "\$rc" -ne 2 ]]; then
  _log "ACME 续期失败: exit=\${rc}"
  _notify_err "ACME 续期失败" "acme.sh --renew-all exit=\${rc}"
fi
if ! _reload_caddy; then
  _log "ACME 续期后 Caddy reload 失败"
  _notify_err "ACME 续期后 Caddy reload 失败" "caddy_reload"
  exit 1
fi
_log "ACME 续期检查完成 (exit=\${rc})"
SH
  chmod 0755 "$acme_bin"
  if [[ "${LNMP_ACME_SKIP_CRONTAB:-0}" = "1" ]]; then
    return 0
  fi
  if ! ensure_crontab; then
    warn "未安装 crontab，已跳过 ACME 续期 cron。可稍后: dnf install -y cronie && systemctl enable --now crond"
    warn "然后执行: echo '15 3 * * * /usr/local/bin/acme-renew.sh >> /var/log/acme-renew.log 2>&1' | crontab -"
    return 0
  fi
  local cron_line="15 3 * * * ${acme_bin} >> /var/log/acme-renew.log 2>&1"
  local existing
  existing=$(crontab -l 2>/dev/null || true)
  existing=$(printf '%s\n' "$existing" | { grep -v "acme-renew" || true; } | { grep -v "^$" || true; })
  if [[ -n "$existing" ]]; then
    printf '%s\n%s\n' "$existing" "$cron_line" | crontab -
  else
    printf '%s\n' "$cron_line" | crontab -
  fi
  ok "ACME 续期每日 cron 已添加（15 3 * * *）"
}

_remove_acme_cron() {
  /bin/rm -f /usr/local/bin/acme-renew.sh
  if command -v crontab &>/dev/null; then
    local existing
    existing="$(crontab -l 2>/dev/null || true)"
    if [[ "$existing" == *"acme-renew"* ]]; then
      existing="$(printf '%s\n' "$existing" | { grep -v "acme-renew" || true; } | { grep -v "^$" || true; })"
      if [[ -n "$existing" ]]; then
        printf '%s\n' "$existing" | crontab -
      else
        crontab -r 2>/dev/null || true
      fi
    fi
  fi
}

uninstall_lnmp() {
  local component="${1:-all}"
  [[ "$component" = "nginx" ]] && component="caddy"
  hr; info "卸载 LNMP (${component})"; echo ""

  if [[ "$component" = "all" ]]; then
    if [[ -f "$COMPOSE_FILE" ]]; then
      ( cd "$DATA_DIR" && _lnmp_compose_cmd -f "$COMPOSE_FILE" down -v 2>/dev/null ) || true
    fi
    _remove_acme_cron
    /bin/rm -f /etc/logrotate.d/lnmp
    LNMP_SERVICES=""
    EXTRA_PHP_VERSIONS=""
    /bin/rm -f "$COMPOSE_FILE" "${DATA_DIR}/compose.env"
    if confirm "是否删除数据目录 ${DATA_DIR}？" "n"; then
      /bin/rm -rf "${DATA_DIR:?}"
    fi
  elif [[ "$component" = php-* ]]; then
    local _ev="${component#php-}"
    local _ec _esub _vsfx _csfx
    _ec="$(_php_container_name "$_ev")"
    _esub="$(_php_data_subdir "$_ev")"
    docker stop "$_ec" 2>/dev/null || true
    docker rm "$_ec" 2>/dev/null || true
    _vsfx="php-extensions-$(_php_ver_no_dot "$_ev")"
    _csfx="php-confd-$(_php_ver_no_dot "$_ev")"
    docker volume rm "$(_compose_project_name)_${_vsfx}" "$(_compose_project_name)_${_csfx}" 2>/dev/null || true
    docker volume ls -q 2>/dev/null | awk -v p="_(${_vsfx}|${_csfx})\$" '$0 ~ p' \
      | xargs -r docker volume rm 2>/dev/null || true
    local newv="" v
    while IFS= read -r v; do
      [[ -z "$v" ]] && continue
      [[ "$v" = "$_ev" ]] && continue
      newv+="${newv:+,}${v}"
    done < <(_php_extra_list)
    EXTRA_PHP_VERSIONS="$newv"
    if [[ -n "$_esub" && -d "${DATA_DIR}/${_esub}" ]] && confirm "是否删除 ${DATA_DIR}/${_esub} 数据目录（含日志/扩展缓存）？" "n"; then
      /bin/rm -rf "${DATA_DIR:?}/${_esub:?}"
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
    if [[ "$component" = "acme" ]]; then
      _remove_acme_cron
    fi
    if declare -F _lnmp_service_remove >/dev/null 2>&1; then
      _lnmp_service_remove "$component"
    else
      local new_services="" s
      local -a svcs=()
      IFS=',' read -ra svcs <<< "$LNMP_SERVICES"
      for s in ${svcs[@]+"${svcs[@]}"}; do
        [[ -z "$s" || "$s" = "$component" ]] && continue
        new_services+="${new_services:+,}${s}"
      done
      LNMP_SERVICES="$new_services"
    fi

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
