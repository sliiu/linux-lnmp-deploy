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
  local _email="" _servers="" _frankenphp=""
  [[ -n "${ACME_EMAIL:-}" ]] && _email="	email ${ACME_EMAIL}
"
  if [[ "${CADDY_ENABLE_FULL_DUPLEX:-}" = "1" ]]; then
    _servers="	servers {
		enable_full_duplex
	}
"
  fi
  if has_service "php"; then
    if [[ -n "${FRANKENPHP_NUM_THREADS:-}" || -n "${FRANKENPHP_MAX_THREADS:-}" ]]; then
      _frankenphp="	frankenphp {
"
      [[ -n "${FRANKENPHP_NUM_THREADS:-}" ]] && _frankenphp+="		num_threads ${FRANKENPHP_NUM_THREADS}
"
      [[ -n "${FRANKENPHP_MAX_THREADS:-}" ]] && _frankenphp+="		max_threads ${FRANKENPHP_MAX_THREADS}
"
      _frankenphp+="	}"
    else
      _frankenphp="	frankenphp"
    fi
    cat > "${DATA_DIR}/caddy/Caddyfile" <<CADDY
{
${_email}${_servers}${_frankenphp}
}

import /etc/caddy/sites/*.caddy
CADDY
  else
    cat > "${DATA_DIR}/caddy/Caddyfile" <<CADDY
{
${_email}${_servers}}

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

_lnmp_host_cpus() {
  local cpus=""
  if command -v nproc >/dev/null 2>&1; then
    cpus="$(nproc 2>/dev/null || true)"
  fi
  if [[ ! "$cpus" =~ ^[1-9][0-9]*$ ]] && command -v getconf >/dev/null 2>&1; then
    cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
  fi
  if [[ ! "$cpus" =~ ^[1-9][0-9]*$ ]] && [[ -r /proc/cpuinfo ]]; then
    cpus="$(grep -c '^processor[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true)"
  fi
  if [[ "$cpus" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s' "$cpus"
  else
    printf '2'
  fi
}

_lnmp_has_local_db() {
  if declare -F has_service >/dev/null 2>&1; then
    has_service "mysql" || has_service "postgres"
    return $?
  fi
  case ",${LNMP_SERVICES:-}," in
    *,mysql,*|*,postgres,*) return 0 ;;
  esac
  return 1
}

# PHP 容器需承载 FrankenPHP + Composer 依赖解析与扩展编译：
# - 显式配置了有效正整数 PHP_MEM_LIMIT_MB 时优先使用
# - 未启用本机 mysql/postgres（纯应用机走外部 DB）按宿主机内存 50% 计算（512..4096 MB）
# - 启用本机 mysql/postgres 时按宿主机内存 20% 计算（512..2048 MB）
_lnmp_php_mem_limit_mb() {
  if [[ "${PHP_MEM_LIMIT_MB:-}" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s' "${PHP_MEM_LIMIT_MB}"
    return 0
  fi
  local mb limit
  mb="$(_lnmp_host_mem_mb)"
  if _lnmp_has_local_db; then
    limit=$(( mb * 20 / 100 ))
    (( limit < 512 )) && limit=512
    (( limit > 2048 )) && limit=2048
  else
    limit=$(( mb * 50 / 100 ))
    (( limit < 512 )) && limit=512
    (( limit > 4096 )) && limit=4096
  fi
  printf '%s' "$limit"
}

_lnmp_auto_php_num_threads() {
  local cpus mem_mb cap num
  cpus="$(_lnmp_host_cpus)"
  mem_mb="$(_lnmp_php_mem_limit_mb)"
  cap=$(( mem_mb / 128 ))
  (( cap > 16 )) && cap=16
  (( cap < 2 )) && cap=2
  num=$(( cpus * 2 ))
  (( num < 2 )) && num=2
  (( num > cap )) && num=$cap
  printf '%s' "$num"
}

_lnmp_auto_php_max_threads() {
  local num="${1:-}" mem_mb cap max_t
  if [[ ! "$num" =~ ^[1-9][0-9]*$ ]]; then
    num="$(_lnmp_auto_php_num_threads)"
  fi
  mem_mb="$(_lnmp_php_mem_limit_mb)"
  cap=$(( mem_mb / 96 ))
  (( cap > 64 )) && cap=64
  (( cap < num )) && cap=$num
  max_t=$(( num * 3 ))
  (( max_t < num )) && max_t=$num
  (( max_t > cap )) && max_t=$cap
  printf '%s' "$max_t"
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

_mercure_has_keys() {
  [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" || -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]
}

# 独立 mercure.env：仅含 Mercure JWT 密钥，严禁将 compose.env（含 DB/Redis 根密码）挂给 lnmp-php
_write_mercure_env() {
  local f="${DATA_DIR}/mercure.env"
  if ! _mercure_has_keys; then
    rm -f "$f"
    return 0
  fi
  [[ "${MERCURE_PUBLISHER_JWT_KEY:-}" != *$'\n'* && "${MERCURE_PUBLISHER_JWT_KEY:-}" != *$'\r'* ]] || die "MERCURE_PUBLISHER_JWT_KEY 不能包含换行符"
  [[ "${MERCURE_SUBSCRIBER_JWT_KEY:-}" != *$'\n'* && "${MERCURE_SUBSCRIBER_JWT_KEY:-}" != *$'\r'* ]] || die "MERCURE_SUBSCRIBER_JWT_KEY 不能包含换行符"
  mkdir -p "${DATA_DIR}"
  (
    umask 077
    {
      if [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" ]]; then
        printf 'MERCURE_PUBLISHER_JWT_KEY=%s\n' "${MERCURE_PUBLISHER_JWT_KEY}"
      fi
      if [[ -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]; then
        printf 'MERCURE_SUBSCRIBER_JWT_KEY=%s\n' "${MERCURE_SUBSCRIBER_JWT_KEY}"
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

# SSL 目录权限收敛（自包含：会被 declare -f 原样嵌入 acme-renew.sh，只依赖 DATA_DIR）
# - 仅站点证书目录 ssl/<合法域名>/ 对 Caddy(33) 可读：证书 0644、私钥 33:33 0640、目录 0755
# - account.conf / http.header 等顶层文件与 ca、*_ecc、隐藏目录等 acme.sh 内部数据一律 root 0600/0700
#   （account.conf 含 DNS API 凭据，绝不能被 find 一刀切改成 0644）
_lnmp_ssl_perms_apply() {
  local _ssl="${DATA_DIR}/ssl" _e _n
  [[ -d "$_ssl" && ! -L "$_ssl" ]] || return 0
  chown root:root "$_ssl" 2>/dev/null || true
  chmod 0755 "$_ssl" 2>/dev/null || true
  for _e in "$_ssl"/* "$_ssl"/.[!.]* "$_ssl"/..?*; do
    [[ -e "$_e" ]] || continue
    [[ -L "$_e" ]] && continue
    _n="${_e##*/}"
    if [[ -d "$_e" ]] && [[ "$_n" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]; then
      chown root:root "$_e" 2>/dev/null || true
      chmod 0755 "$_e" 2>/dev/null || true
      find "$_e" -mindepth 1 -maxdepth 1 -type f \( -name '*.cer' -o -name '*.pem' -o -name '*.crt' \) -exec chmod 0644 {} + 2>/dev/null || true
      find "$_e" -mindepth 1 -maxdepth 1 -type f -name '*.key' -exec chown 33:33 {} + 2>/dev/null || true
      find "$_e" -mindepth 1 -maxdepth 1 -type f -name '*.key' -exec chmod 0640 {} + 2>/dev/null || true
      find "$_e" -mindepth 1 -maxdepth 1 -type f ! -name '*.cer' ! -name '*.pem' ! -name '*.crt' ! -name '*.key' -exec chown root:root {} + 2>/dev/null || true
      find "$_e" -mindepth 1 -maxdepth 1 -type f ! -name '*.cer' ! -name '*.pem' ! -name '*.crt' ! -name '*.key' -exec chmod 0600 {} + 2>/dev/null || true
      find "$_e" -mindepth 2 -exec chown root:root {} + 2>/dev/null || true
      find "$_e" -mindepth 1 -type d -exec chmod 0700 {} + 2>/dev/null || true
      find "$_e" -mindepth 2 -type f -exec chmod 0600 {} + 2>/dev/null || true
    elif [[ -d "$_e" ]]; then
      chown -R root:root "$_e" 2>/dev/null || true
      find "$_e" -type d -exec chmod 0700 {} + 2>/dev/null || true
      find "$_e" -type f -exec chmod 0600 {} + 2>/dev/null || true
    elif [[ -f "$_e" ]]; then
      chown root:root "$_e" 2>/dev/null || true
      chmod 0600 "$_e" 2>/dev/null || true
    fi
  done
  return 0
}

_lnmp_ssl_key_perms() {
  _lnmp_ssl_perms_apply
}

# P0-1：caddy/data、php*/caddy-data 挂到容器 /data（config 同理挂 /config）。
# 当 CONTAINER_WWW 位于 /data/ 下（默认 /data/docker-lnmp/www）时，容器内 devops（docker exec -u uid:gid）
# 必须能穿透 /data 及挂载桩祖先目录（runc 首次 up 时在宿主机存储目录里创建，如 caddy/data/docker-lnmp）。
# 存储目录顶层与这些祖先目录设为 0711（33:33）：只给 x、不给列目录；真实 Caddy 存储子目录 caddy/ 保持 0700。
_lnmp_caddy_store_list() {
  local _d
  shopt -s nullglob
  for _d in "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" "${DATA_DIR}/php/caddy-data" "${DATA_DIR}/php/caddy-config" \
    "${DATA_DIR}"/php-*/caddy-data "${DATA_DIR}"/php-*/caddy-config; do
    [[ -d "$_d" && ! -L "$_d" ]] && printf '%s\n' "$_d"
  done
  shopt -u nullglob
}

# 输出存储目录 $1 内需要 0711 的挂载桩祖先相对路径（每行一级，由浅到深）；无需穿透时无输出
_lnmp_caddy_store_traverse_rel() {
  local _store="$1" _prefix _cw="${CONTAINER_WWW:-${DATA_DIR}/www}" _rel _parent _acc="" _part
  case "$_store" in
    */data|*/caddy-data) _prefix="/data" ;;
    */config|*/caddy-config) _prefix="/config" ;;
    *) return 0 ;;
  esac
  [[ "$_cw" == "${_prefix}/"* ]] || return 0
  _rel="${_cw#"${_prefix}"/}"
  _rel="${_rel%/}"
  [[ "$_rel" == */* ]] || return 0
  _parent="${_rel%/*}"
  local -a _parts=()
  IFS='/' read -ra _parts <<< "$_parent"
  # 绝不放宽 Caddy 自身的证书/状态存储目录（/data/caddy、/config/caddy）
  [[ "${_parts[0]:-}" = "caddy" ]] && return 0
  for _part in ${_parts[@]+"${_parts[@]}"}; do
    [[ -z "$_part" || "$_part" = "." ]] && continue
    [[ "$_part" = ".." ]] && return 0
    _acc="${_acc:+${_acc}/}${_part}"
    printf '%s\n' "$_acc"
  done
}

_lnmp_fix_caddy_mount_traverse() {
  local _store _rel _p _own=1
  # caddy-only（非 FrankenPHP）模式下属主由 _chown_caddy_volumes 按镜像 UID 决定，这里只调模式
  if declare -F has_service >/dev/null 2>&1 && ! has_service "php"; then
    _own=0
  fi
  while IFS= read -r _store; do
    [[ -n "$_store" ]] || continue
    chmod 0711 "$_store" 2>/dev/null || true
    [[ "$_own" -eq 1 ]] && { chown 33:33 "$_store" 2>/dev/null || true; }
    [[ -d "${_store}/caddy" && ! -L "${_store}/caddy" ]] && { chmod 0700 "${_store}/caddy" 2>/dev/null || true; }
    while IFS= read -r _rel; do
      [[ -n "$_rel" ]] || continue
      _p="${_store}/${_rel}"
      [[ -L "$_p" ]] && break
      if [[ ! -d "$_p" ]]; then
        mkdir "$_p" 2>/dev/null || break
      fi
      chmod 0711 "$_p" 2>/dev/null || true
      [[ "$_own" -eq 1 ]] && { chown 33:33 "$_p" 2>/dev/null || true; }
    done < <(_lnmp_caddy_store_traverse_rel "$_store")
  done < <(_lnmp_caddy_store_list)
  return 0
}

# 检查穿透权限（doctor 用）：输出缺少 other x 位的路径；全部合规时无输出
_lnmp_caddy_mount_traverse_issues() {
  local _store _rel _p _m
  while IFS= read -r _store; do
    [[ -n "$_store" ]] || continue
    _m="$(stat -c '%a' "$_store" 2>/dev/null || stat -f '%Lp' "$_store" 2>/dev/null || echo 0)"
    (( (8#${_m:-0} & 8#0001) != 0 )) || printf '%s\n' "$_store"
    while IFS= read -r _rel; do
      [[ -n "$_rel" ]] || continue
      _p="${_store}/${_rel}"
      [[ -d "$_p" && ! -L "$_p" ]] || break
      _m="$(stat -c '%a' "$_p" 2>/dev/null || stat -f '%Lp' "$_p" 2>/dev/null || echo 0)"
      (( (8#${_m:-0} & 8#0001) != 0 )) || printf '%s\n' "$_p"
    done < <(_lnmp_caddy_store_traverse_rel "$_store")
  done < <(_lnmp_caddy_store_list)
}

# 宿主机可解析的 DEVOPS_USER 主组数字 GID（用于 lnmp-php* group_add）；不可解析时无输出
_lnmp_devops_gid() {
  local _u="${DEVOPS_USER:-devops}" _g
  id "$_u" >/dev/null 2>&1 || return 0
  _g="$(id -g "$_u" 2>/dev/null || true)"
  [[ "$_g" =~ ^[0-9]+$ && "$_g" -ne 0 ]] && printf '%s' "$_g"
  return 0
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
    if [[ -d "${DATA_DIR}/caddy/sites/custom" ]]; then
      chown "root:${_dg}" "${DATA_DIR}/caddy/sites/custom" 2>/dev/null || chgrp "$_dg" "${DATA_DIR}/caddy/sites/custom" 2>/dev/null || true
      chmod 2775 "${DATA_DIR}/caddy/sites/custom" 2>/dev/null || chmod 0775 "${DATA_DIR}/caddy/sites/custom" 2>/dev/null || true
      find "${DATA_DIR}/caddy/sites/custom" -maxdepth 1 -type f -name '*.caddy' -exec chgrp "$_dg" {} + 2>/dev/null || true
      find "${DATA_DIR}/caddy/sites/custom" -maxdepth 1 -type f -name '*.caddy' -exec chmod 0664 {} + 2>/dev/null || true
    fi
    if [[ -d "${DATA_DIR}/sites" ]]; then
      chown "root:${_dg}" "${DATA_DIR}/sites" 2>/dev/null || chgrp "$_dg" "${DATA_DIR}/sites" 2>/dev/null || true
      chmod 2775 "${DATA_DIR}/sites" 2>/dev/null || chmod 0775 "${DATA_DIR}/sites" 2>/dev/null || true
      find "${DATA_DIR}/sites" -maxdepth 1 -type f -name '*.conf' -exec chgrp "$_dg" {} + 2>/dev/null || true
      find "${DATA_DIR}/sites" -maxdepth 1 -type f -name '*.conf' -exec chmod 0664 {} + 2>/dev/null || true
    fi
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
  if [[ -f "${DATA_DIR}/mercure.env" ]]; then
    chown root:root "${DATA_DIR}/mercure.env" 2>/dev/null || true
    chmod 0600 "${DATA_DIR}/mercure.env"
  fi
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
    # 手动删除后重建的空目录为 root:root，redis(999) 无法 chdir 会循环重启
    if [[ -z "$(ls -A "${DATA_DIR}/redis" 2>/dev/null)" ]]; then
      chown 999:999 "${DATA_DIR}/redis" 2>/dev/null || true
    fi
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
  # 内部 ACME 存储保持 0700/0600，仅存储顶层与 CONTAINER_WWW 挂载桩祖先放开 0711（P0-1）
  _lnmp_fix_caddy_mount_traverse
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

_php_service_yaml() {
  local ver="$1" php_deps="$2" php_env="$3"
  local sub svc cname volname confd_vol
  sub="$(_php_data_subdir "$ver")"
  svc="$(_php_service_name "$ver")"
  cname="$(_php_container_name "$ver")"
  volname="$(_php_ext_vol_local "$ver")"
  confd_vol="$(_php_confd_vol_local "$ver")"
  local vol_caddy="" ports="" cap="" php_mem group_add="" dgid php_env_file=""
  php_mem="$(_lnmp_php_mem_limit_mb)"
  dgid="$(_lnmp_devops_gid)"
  if [[ -n "$dgid" && "$dgid" != "33" ]]; then
    group_add="
    group_add: [\"${dgid}\"]"
  fi
  php_env="      - COMPOSER_HOME=/tmp/composer-cache
${php_env}"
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
    if _mercure_has_keys; then
      php_env_file="
    env_file:
      - ${DATA_DIR}/mercure.env"
    fi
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
    command: [\"frankenphp\", \"run\", \"--config\", \"/etc/caddy/Caddyfile\", \"--adapter\", \"caddyfile\"]
    user: \"33:33\"
    mem_limit: ${php_mem}m
    security_opt: [\"no-new-privileges:true\"]${group_add}${cap}${ports}
    volumes:
      - ${DATA_DIR}/www:${CONTAINER_WWW}
      - ${confd_vol}:/usr/local/etc/php/conf.d
      - ${DATA_DIR}/${sub}/conf.d/99-laravel.ini:/usr/local/etc/php/conf.d/99-laravel.ini:ro
      - ${DATA_DIR}/${sub}/conf.d/lnmp-umask.php:/usr/local/etc/php/lnmp-umask.php:ro
      - ${DATA_DIR}/${sub}/composer-cache:/tmp/composer-cache
      - ${volname}:/usr/local/lib/php/extensions
${vol_caddy}${php_env_file}"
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
  _write_mercure_env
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
