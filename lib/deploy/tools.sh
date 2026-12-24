# shellcheck shell=bash

_install_lnmp_docker_helper() {
  local sudo_tmp
  if [[ "$(id -u)" -eq 0 ]]; then
    mkdir -p /usr/local/libexec
    if [[ -f "${SCRIPT_DIR}/scripts/lnmp-docker" ]]; then
      install -m 755 "${SCRIPT_DIR}/scripts/lnmp-docker" /usr/local/libexec/lnmp-docker
    elif [[ ! -x /usr/local/libexec/lnmp-docker ]]; then
      die "缺少 ${SCRIPT_DIR}/scripts/lnmp-docker"
    fi
    if [[ -f "${SCRIPT_DIR}/scripts/lnmp-horizon" ]]; then
      install -m 755 "${SCRIPT_DIR}/scripts/lnmp-horizon" /usr/local/libexec/lnmp-horizon
    fi
    mkdir -p /etc/sudoers.d
    sudo_tmp="$(umask 077; mktemp /etc/sudoers.d/.lnmp-docker.tmp.XXXXXX)"
    {
      printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *\n' "${DEVOPS_USER}"
      printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-horizon *\n' "${DEVOPS_USER}"
    } > "$sudo_tmp"
    chmod 440 "$sudo_tmp"
    chown root:root "$sudo_tmp" 2>/dev/null || chown root "$sudo_tmp" 2>/dev/null || true
    command -v visudo >/dev/null 2>&1 || { rm -f "$sudo_tmp"; die "缺少 visudo，拒绝写入 docker 助手 sudoers"; }
    if ! visudo -cf "$sudo_tmp" >/dev/null 2>&1; then
      rm -f "$sudo_tmp"
      die "写入 docker 助手 sudoers 失败"
    fi
    mv -f "$sudo_tmp" /etc/sudoers.d/lnmp-docker
    chmod 440 /etc/sudoers.d/lnmp-docker
    command -v restorecon >/dev/null 2>&1 && restorecon -F /etc/sudoers.d/lnmp-docker 2>/dev/null || true
  fi
  [[ -x /usr/local/libexec/lnmp-docker ]] || die "缺少 /usr/local/libexec/lnmp-docker"
}

# 在独立子 shell 中强制开启 set -e 执行事务函数，避免外层 if ! / || true 导致整个调用树 set -e 失效
_ERREXIT_TX_RC=0
_run_errexit_tx() {
  _ERREXIT_TX_RC=0
  set +e
  (
    set -euo pipefail
    # 子 shell 退出时不可误释放或误删除父进程持有的锁与快照文件
    # shellcheck disable=SC2034
    _WEBHOOK_PARENT_LOCK_DOMAIN="${_WEBHOOK_LOCK_DOMAIN:-${_WEBHOOK_PARENT_LOCK_DOMAIN:-}}"
    # shellcheck disable=SC2034
    _WEBHOOK_INHERITED_FDS="${_WEBHOOK_INHERITED_FDS:-} ${_WEBHOOK_LOCK_FD:-} ${_WEBHOOK_DELIVERY_FD:-}"
    # shellcheck disable=SC2034
    _WEBHOOK_LOCK_FD=""
    # shellcheck disable=SC2034
    _WEBHOOK_MKDIR_LOCK=""
    # shellcheck disable=SC2034
    _WEBHOOK_LOCK_DOMAIN=""
    # shellcheck disable=SC2034
    _WEBHOOK_DELIVERY_FD=""
    # shellcheck disable=SC2034
    _WEBHOOK_DELIVERY_MKDIR_LOCK=""
    # shellcheck disable=SC2034
    _WEBHOOK_BODY_CLEAN=""
    # shellcheck disable=SC2034
    _WEBHOOK_HEADERS_CLEAN=""
    # shellcheck disable=SC2034
    _WEBHOOK_SNAP_BODY=""
    # shellcheck disable=SC2034
    _WEBHOOK_SNAP_HEADERS=""
    # shellcheck disable=SC2034
    _LIB_TMPDIR=""
    # shellcheck disable=SC2034
    _LIB_TMP_FOR_CLEANUP=""
    # shellcheck disable=SC2034
    _LIB_EXIT_PREV=""
    # shellcheck disable=SC2034
    _CMD_UPDATE_RESTORE=0
    # shellcheck disable=SC2034
    _OPS_NOTIFY_CTX_KEEP=1
    trap '_lib_cleanup_run' EXIT
    "$@"
  )
  _ERREXIT_TX_RC=$?
  set -e
}

_ensure_shared_conf_dir() {
  local d="$1" _dg
  mkdir -p "$d"
  if [[ "$(id -u)" -eq 0 ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      _dg="$(id -gn "${DEVOPS_USER:-devops}" 2>/dev/null || printf '%s' "${DEVOPS_USER:-devops}")"
      chown "root:${_dg}" "$d" 2>/dev/null || true
      chmod 2775 "$d" 2>/dev/null || true
    else
      chmod 755 "$d" 2>/dev/null || true
    fi
  fi
}

_apply_shared_conf_file_perms() {
  local f="$1" mode="${2:-664}" _dg
  [[ -f "$f" ]] || return 0
  if [[ "$(id -u)" -eq 0 ]] && id "${DEVOPS_USER:-devops}" &>/dev/null; then
    _dg="$(id -gn "${DEVOPS_USER:-devops}" 2>/dev/null || printf '%s' "${DEVOPS_USER:-devops}")"
    chown "root:${_dg}" "$f" 2>/dev/null || true
  fi
  chmod "$mode" "$f" 2>/dev/null || true
}

_write_site_meta_atomic() {
  local dest="$1" content="$2" mode="${3:-664}" dir tmp
  dir="$(dirname "$dest")"
  _ensure_shared_conf_dir "$dir"
  tmp="$(mktemp "${dir}/.$(basename "$dest").tmp.XXXXXX")"
  printf '%s\n' "$content" > "$tmp"
  _apply_shared_conf_file_perms "$tmp" "$mode"
  mv "$tmp" "$dest"
  _apply_shared_conf_file_perms "$dest" "$mode"
}

# printf -v 写入命名变量，避免 stdout 被 tee 记入日志（兼容 bash 3.2）
prompt_secret_into() {
  local msg="$1" _var="$2" val=""
  [[ "$_var" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || die "内部错误: 无效变量名"
  if [[ "${YES:-0}" -eq 1 ]]; then
    die "${msg} 不能为空（--yes 非交互模式请通过命令行参数指定）"
  fi
  if interactive_tty_ok; then
    printf '  %s: ' "${msg}" >/dev/tty
    read -rs val </dev/tty || die "读取输入失败: ${msg}"
    printf '\n' >/dev/tty
  else
    printf '  %s: ' "${msg}" >&2
    read -rs val || die "非交互环境且标准输入已关闭，无法读取: ${msg}"
    printf '\n' >&2
  fi
  printf -v "$_var" '%s' "$val"
}

env_set() {
  local key="$1" val="$2" envfile="$3"
  # key 必须符合 .env 规范，避免元字符注入（CUSTOM_ENV 来源不可信）
  [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "env_set: 非法 key: ${key}"
  # val 含换行 dotenv 解析不一致；显式拒绝
  [[ "$val" == *$'\n'* || "$val" == *$'\r'* ]] && die "env_set: ${key} 值含换行符，不支持"
  local quoted esc tmp
  # phpdotenv 对双引号内的 $VAR 做变量插值：含 $ 且无单引号时用单引号字面量包裹；否则在双引号内转义 \ " $
  if [[ "$val" == *'$'* && "$val" != *"'"* ]]; then
    quoted="'${val}'"
  else
    esc="$val"
    esc="${esc//\\/\\\\}"
    esc="${esc//\"/\\\"}"
    esc="${esc//\$/\\\$}"
    quoted="\"${esc}\""
  fi
  tmp="$(mktemp)"
  if [[ -f "$envfile" ]]; then
    ENV_SET_K="$key" ENV_SET_Q="$quoted" awk '
      BEGIN {
        k = ENVIRON["ENV_SET_K"]
        q = ENVIRON["ENV_SET_Q"]
        done_active = 0
        done_comment = 0
      }
      {
        line = $0
        if (!done_active && line ~ "^[[:space:]]*" k "[[:space:]]*=") {
          print k "=" q
          done_active = 1
          next
        }
        lines[NR] = line
      }
      END {
        if (done_active) {
          for (i = 1; i <= NR; i++) {
            if (i in lines) print lines[i]
          }
        } else {
          for (i = 1; i <= NR; i++) {
            if (!(i in lines)) continue
            if (!done_comment && lines[i] ~ "^[[:space:]]*#+[[:space:]]*" k "[[:space:]]*=") {
              print k "=" q
              done_comment = 1
            } else {
              print lines[i]
            }
          }
          if (!done_comment) {
            print k "=" q
          }
        }
      }
    ' "$envfile" > "$tmp"
  else
    printf '%s=%s\n' "$key" "$quoted" > "$tmp"
  fi
  # 保持目标文件原有 inode、属主、权限与 POSIX ACL
  cat "$tmp" > "$envfile"
  rm -f "$tmp"
}

env_unset() {
  local key="$1" envfile="$2" tmp
  [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "env_unset: 非法 key: ${key}"
  [[ -f "$envfile" ]] || return 0
  tmp="$(mktemp)"
  ENV_UNSET_K="$key" awk '
    BEGIN { k = ENVIRON["ENV_UNSET_K"] }
    $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { next }
    { print }
  ' "$envfile" > "$tmp"
  cat "$tmp" > "$envfile"
  rm -f "$tmp"
}

container_ok() {
  local names
  names="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  [[ $'\n'"${names}"$'\n' == *$'\n'"${1}"$'\n'* ]]
}

# ─── 站点 PHP 版本：未指定时走默认 lnmp-php / service php ───
_php_ver_no_dot() { printf '%s' "${1//./}"; }

site_php_version_file() { printf '%s/%s.php-version' "$NGINX_CONF" "$1"; }

_php_ver_for_site() {
  local f; f="$(site_php_version_file "$1")"
  [[ -f "$f" ]] || { printf ''; return 0; }
  local v; v="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
  [[ "$v" =~ ^[0-9]+\.[0-9]+$ ]] && printf '%s' "$v" || printf ''
}

# 计算默认 PHP_VERSION（来自 /etc/lnmp-env.conf），缓存到内存避免重复 source
_default_php_ver() {
  if [[ -z "${_DEFAULT_PHP_VER_CACHE:-}" ]]; then
    if [[ -n "${CONF_FILE:-}" && -f "${CONF_FILE}" ]]; then
      _DEFAULT_PHP_VER_CACHE="$(grep -E '^PHP_VERSION=' "${CONF_FILE}" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d '[:space:]' || true)"
    fi
    : "${_DEFAULT_PHP_VER_CACHE:=}"
  fi
  printf '%s' "$_DEFAULT_PHP_VER_CACHE"
}

_php_service_for_site() {
  local v; v="$(_php_ver_for_site "$1")"
  local d; d="$(_default_php_ver)"
  [[ -z "$v" || ( -n "$d" && "$v" = "$d" ) ]] && { printf 'php'; return 0; }
  printf 'php%s' "$(_php_ver_no_dot "$v")"
}

_php_container_for_site() {
  local v; v="$(_php_ver_for_site "$1")"
  local d; d="$(_default_php_ver)"
  [[ -z "$v" || ( -n "$d" && "$v" = "$d" ) ]] && { printf 'lnmp-php'; return 0; }
  printf 'lnmp-php%s' "$(_php_ver_no_dot "$v")"
}

_iter_php_containers() {
  # 默认 lnmp-php 在最前；其余 lnmp-phpNN（与 compose container_name 一致）按数值升序
  local names
  names="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  printf '%s\n' "$names" \
    | awk '
      $0 == "lnmp-php" { has_def = 1; next }
      $0 ~ /^lnmp-php[0-9]+$/ {
        n = $0; sub(/^lnmp-php/, "", n); list[++idx] = n + 0; orig[n + 0] = $0
      }
      END {
        if (has_def) print "lnmp-php"
        # 简单插入排序
        for (i = 2; i <= idx; i++) {
          k = list[i]; j = i - 1
          while (j > 0 && list[j] > k) { list[j+1] = list[j]; j-- }
          list[j+1] = k
        }
        for (i = 1; i <= idx; i++) print orig[list[i]]
      }
    ' | awk '!seen[$0]++'
}

# ─── Laravel 版本（从站点 composer.json 提取 laravel/framework 约束的最低 X.Y）───
# 使用 awk 一次性完成解析，规避 set -euo pipefail 下 grep|head 的 SIGPIPE 风险
_site_composer_json() { printf '%s/%s/composer.json' "$WWW_ROOT" "$1"; }
_laravel_min_for_site() {
  local f; f="$(_site_composer_json "$1")"
  [[ -f "$f" ]] || { printf ''; return 0; }
  awk '
    match($0, /"laravel\/framework"[[:space:]]*:[[:space:]]*"[^"]+"/) {
      seg = substr($0, RSTART, RLENGTH)
      sub(/.*:[[:space:]]*"/, "", seg); sub(/".*/, "", seg)
      if (match(seg, /[0-9]+(\.[0-9]+)?/)) {
        printf "%s", substr(seg, RSTART, RLENGTH); exit
      }
    }
  ' "$f" 2>/dev/null || true
}

# 站点解析后的 PHP 版本（默认走 /etc/lnmp-env.conf 的 PHP_VERSION）
_php_ver_resolved_for_site() {
  local v; v="$(_php_ver_for_site "$1")"
  if [[ -z "$v" ]]; then
    v="${PHP_VERSION:-}"
    [[ -n "$v" ]] || v="$(_conf_get "${CONF_FILE:-/etc/lnmp-env.conf}" PHP_VERSION 2>/dev/null || true)"
    v="${v:-8.3}"
  fi
  printf '%s' "$v"
}

# 容器内运行时 PHP 主.次（取自镜像，不依赖 conf）
_php_runtime_ver_in_container() {
  local v
  v="$(docker exec "$1" php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
  [[ "$v" =~ ^[0-9]+\.[0-9]+$ ]] || v=""
  printf '%s' "$v"
}

# 按站点类型与 Laravel 版本决定健康探测路径（11+ 默认有 /up，独立 webhook 反代探测 /hooks，否则用 /）
_status_probe_path_for_site() {
  local d="$1" t="$2" lv
  if [[ "$t" = "webhook" ]]; then
    if declare -F _webhook_load_listener_env >/dev/null 2>&1; then
      _webhook_load_listener_env 2>/dev/null || true
    fi
    printf '%s' "${WEBHOOK_PATH:-/hooks}"
    return
  fi
  [[ "$t" != "laravel" ]] && { printf '/'; return; }
  lv="$(_laravel_min_for_site "$d")"
  if [[ -n "$lv" ]] && _lv_ge "$lv" "11"; then printf '/up'; else printf '/'; fi
}

# Laravel 版本支持 artisan optimize（5.7+）
_lv_supports_optimize() {
  local lv="$1"
  [[ -z "$lv" ]] && return 0
  _lv_ge "$lv" "5.7"
}
# Horizon 要求 Laravel ≥ 5.7.7 + PHP ≥ 7.2 + Redis（5.7 简化等价）
# 任一参数为空或非法格式时返回 1（保守拒绝），避免误启不兼容环境
_lv_supports_horizon() {
  local lv="${1:-}" php_ver="${2:-}"
  [[ "$php_ver" =~ ^[0-9]+\.[0-9]+$ ]] || return 1
  _lv_ge "$php_ver" "7.2" || return 1
  [[ -z "$lv" ]] && return 0
  [[ "$lv" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  _lv_ge "$lv" "5.7" || return 1
  return 0
}

ensure_php_fpm_slowlog_host_artifacts() { return 0; }
warn_php_fpm_slowlog_compose_missing() { return 0; }
ensure_php_fpm_wave_pool_host_artifacts() { return 0; }
warn_php_fpm_wave_pool_compose_missing() { return 0; }

ensure_mysql_low_memory_host_artifacts() {
  [[ -d "${DATA_DIR}" ]] || return 0
  mkdir -p "${DATA_DIR}/mysql-docker/conf.d"
  local _mf="${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf"
  [[ -f "$_mf" ]] && return 0
  cat > "$_mf" <<'MYCNF'
[mysqld]
innodb_buffer_pool_size = 256M
performance_schema = OFF
max_connections = 100
MYCNF
}

warn_mysql_low_memory_compose_missing() {
  container_ok "lnmp-mysql" || return 0
  [[ -f "${DATA_DIR}/docker-compose.yml" ]] || return 0
  grep -q '99-lnmp-low-memory.cnf' "${DATA_DIR}/docker-compose.yml" 2>/dev/null && return 0
  grep -q 'container_name: lnmp-mysql' "${DATA_DIR}/docker-compose.yml" 2>/dev/null || return 0
  warn "docker-compose 未挂载 MySQL 低内存配置；请 init.sh 重新生成 LNMP 编排后: cd ${DATA_DIR} && docker compose up -d --force-recreate mysql"
}

supervisord_ready() {
  command -v supervisorctl &>/dev/null || return 1
  local s
  for s in /run/supervisor/supervisor.sock /var/run/supervisor/supervisor.sock /var/run/supervisord.sock /tmp/supervisor.sock; do
    [[ -S "$s" ]] && return 0
  done
  supervisorctl status &>/dev/null
}

horizon_supervisor_conf_path() {
  local domain="$1" d f ext
  for d in /etc/supervisord.d /etc/supervisor/conf.d; do
    for ext in conf ini; do
      f="${d}/${domain}-horizon.${ext}"
      [[ -f "$f" ]] && { echo "$f"; return 0; }
    done
  done
  return 1
}

_horizon_supervisor_conf_dir() {
  if [[ -f /etc/supervisor/supervisord.conf || -d /etc/supervisor/conf.d ]] && [[ ! -f /etc/supervisord.conf ]]; then
    printf '%s' /etc/supervisor/conf.d
  elif [[ -f /etc/supervisord.conf || -d /etc/supervisord.d ]]; then
    printf '%s' /etc/supervisord.d
  else
    printf '%s' /etc/supervisor/conf.d
  fi
}

horizon_supervisor_conf_write_path() {
  local domain="$1" dir
  dir="$(_horizon_supervisor_conf_dir)"
  mkdir -p "$dir"
  if [[ "$dir" = /etc/supervisord.d ]]; then
    echo "${dir}/${domain}-horizon.ini"
  else
    echo "${dir}/${domain}-horizon.conf"
  fi
}

# 运行期 Laravel CLI 身份：与 Web FrankenPHP 同为 PHP_C_UID:PHP_C_GID（默认 33:33）。
# migrate / optimize / config:cache / schedule:run / Horizon 读写 storage、bootstrap/cache 时与 Web 同 UID，
# 避免 Flysystem 显式 chmod(0644/0700) 截断 ACL mask 及跨日按天日志的双 UID 互锁。
_laravel_runtime_ids() {
  printf '%s:%s' "${PHP_C_UID:-33}" "${PHP_C_GID:-33}"
}

# 运行期 artisan（33:33）；工作目录在站点根目录（root 跑脚本时避免用绝对路径直开 artisan 与卷内路径不一致）
docker_php_artisan() {
  local domain="$1"
  shift
  local cname; cname="$(_php_container_for_site "$domain")"
  docker exec -u "$(_laravel_runtime_ids)" -w "${CONTAINER_WWW}/${domain}" "$cname" \
    /bin/sh -c 'umask 0002; exec php artisan "$@"' artisan "$@"
}

# 需要写代码树（.env、public/storage 软链）的 artisan（key:generate / storage:link）以 devops 运行，
# 使 .env 0640 与 public/ 0755 对 Web 33:33 保持只读，不降低 Web 安全边界
docker_php_artisan_devops() {
  local domain="$1"
  shift
  local cname; cname="$(_php_container_for_site "$domain")"
  docker exec -u "$(id -u "${DEVOPS_USER}")":"$(id -g "${DEVOPS_USER}")" -w "${CONTAINER_WWW}/${domain}" "$cname" \
    /bin/sh -c 'umask 0002; exec php artisan "$@"' artisan "$@"
}

# 代码树（vendor/）属 devops：composer install 仍以 devops 运行；COMPOSER_HOME 指向可写缓存目录（P2-3）
docker_composer_install_devops() {
  local domain="$1" cname="$2"
  docker exec -u "$(id -u "${DEVOPS_USER}")":"$(id -g "${DEVOPS_USER}")" \
    -e COMPOSER_HOME=/tmp/composer-cache -e COMPOSER_CACHE_DIR=/tmp/composer-cache "$cname" \
    /bin/sh -c 'umask 0002; exec composer "$@"' composer install \
    --working-dir="${CONTAINER_WWW}/${domain}" \
    --no-dev --no-interaction --optimize-autoloader --no-progress --prefer-dist
}

ensure_composer_in_lnmp_php() {
  local cname="${1:-lnmp-php}"
  container_ok "$cname" || die "${cname} 容器未运行"
  local php_ver want_major cur_major
  php_ver="$(_php_runtime_ver_in_container "$cname")"; : "${php_ver:=8.3}"
  want_major=2
  _lv_ge "$php_ver" "7.2" || want_major=1
  if docker exec "$cname" sh -c 'command -v composer >/dev/null 2>&1'; then
    # 用 awk 取首次出现的版本主号，避免 grep|grep|head SIGPIPE 与解析失败
    cur_major="$(docker exec "$cname" composer --version 2>/dev/null \
      | awk 'match($0, /version[[:space:]]+[0-9]+/) {s=substr($0,RSTART,RLENGTH); sub(/.*[[:space:]]/,"",s); print s; exit}' \
      || true)"
    [[ -z "$cur_major" || "$cur_major" = "$want_major" ]] && return 0
    info "${cname} 现有 Composer ${cur_major}.x 与 PHP ${php_ver} 期望 ${want_major}.x 不符，重装..."
  else
    info "在 ${cname} 内安装 Composer ${want_major}.x（PHP ${php_ver}）..."
  fi
  [[ "$(id -u)" -eq 0 ]] || die "${cname} 内缺少匹配的 Composer ${want_major}.x，非 root（webhook）环境无法动态安装，请先以 root 执行 deploy-site.sh update"
  _install_composer_in_php_container "$cname" "$want_major" "${GH_PROXY:-}" \
    || die "${cname} 内安装 Composer 失败"
  docker exec "$cname" sh -c 'command -v composer >/dev/null 2>&1' \
    || die "${cname} 内安装 Composer 后仍找不到 composer"
}

ensure_lnmp_php_laravel_extensions() {
  local cname="${1:-lnmp-php}"
  local db_conn="${2:-mysql}"
  local need_pgsql=0
  container_ok "$cname" || die "${cname} 容器未运行"
  [[ "$(_normalize_db_connection "$db_conn")" = "pgsql" ]] && need_pgsql=1
  local _req='foreach (["bcmath","pcntl","gd","zip","pdo_mysql","redis"] as $e) { if (!extension_loaded($e)) exit(1); } exit(0);'
  [[ $need_pgsql -eq 1 ]] && _req='foreach (["bcmath","pcntl","gd","zip","pdo_pgsql","redis"] as $e) { if (!extension_loaded($e)) exit(1); } exit(0);'
  if docker exec "$cname" php -r "$_req" 2>/dev/null; then
    if _php_ext_restart_satisfied "$cname"; then
      return 0
    fi
    local _other_pending=0 _d_pending
    if declare -F _list_deployed_domains >/dev/null 2>&1; then
      while IFS= read -r _d_pending; do
        [[ -n "$_d_pending" && "$_d_pending" != "${DOMAIN:-}" ]] && _other_pending=1 && break
      done < <(_list_deployed_domains)
    fi
    if [[ $_other_pending -eq 1 ]]; then
      die "PHP 扩展已安装但 ${cname} 尚未重启，Web 进程仍未加载。请在维护窗口执行: docker restart ${cname}"
    fi
    docker restart "$cname"
    wait_container_running "$cname" 45
    # 非 root（webhook devops）对 ${DATA_DIR}/php 无写权限时清理标记失败不应中断事务（P2-13）
    _php_ext_clear_restart_needed "$cname" 2>/dev/null || true
    docker exec "$cname" php -r "$_req" 2>/dev/null \
      || die "Laravel 所需扩展仍未齐全，请检查 ${cname}"
    return 0
  fi
  local _ipe="bcmath pcntl gd zip redis"
  [[ $need_pgsql -eq 1 ]] && _ipe+=" pdo_pgsql" || _ipe+=" pdo_mysql"
  [[ "$(id -u)" -eq 0 ]] || die "${cname} 缺少 Laravel 所需 PHP 扩展，非 root（webhook）环境无法动态安装，请先以 root 执行 deploy-site.sh update 或 init.sh update lnmp php"
  info "安装 Laravel 所需 PHP 扩展（${cname}）..."
  _php_container_os_mirror "$cname"
  _php_apt_clear "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
  local _e _installed=0
  for _e in ${_ipe}; do
    _php_ext_loaded "$cname" "$_e" && continue
    _php_apt_wait "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
    docker exec -u root -e IPE_PROCESSOR_COUNT=1 -e MAKEFLAGS=-j1 "$cname" install-php-extensions "${_e}" \
      || die "PHP 扩展安装失败（${_e} / ${cname}）"
    _installed=1
  done
  if [[ $_installed -eq 1 ]]; then
    local _other=0 _d
    if declare -F _list_deployed_domains >/dev/null 2>&1; then
      while IFS= read -r _d; do
        [[ -n "$_d" && "$_d" != "${DOMAIN:-}" ]] && _other=1 && break
      done < <(_list_deployed_domains)
    fi
    if [[ $_other -eq 1 ]]; then
      _php_ext_mark_restart_needed "$cname"
      die "共享 PHP 容器 ${cname} 已安装缺失扩展，但未重启以免中断其他站点。请在维护窗口执行: docker restart ${cname}"
    fi
    docker restart "$cname"
    _php_ext_clear_restart_needed "$cname" 2>/dev/null || true
  fi
  wait_container_running "$cname" 45
  docker exec "$cname" php -r "$_req" 2>/dev/null \
    || die "Laravel 所需扩展仍未齐全，请检查 ${cname}"
  ok "PHP 扩展就绪（${cname}）"
  return 0
}

ensure_composer_cache_writable() {
  local cname="${1:-lnmp-php}" uid gid
  uid="$(id -u "${DEVOPS_USER}")"
  gid="$(id -g "${DEVOPS_USER}")"
  if docker exec -u "${uid}:${gid}" "$cname" sh -c 'mkdir -p /tmp/composer-cache && test -w /tmp/composer-cache' >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$(id -u)" -eq 0 ]]; then
    docker exec -u root "$cname" sh -c 'mkdir -p /tmp/composer-cache && chmod -R 1777 /tmp/composer-cache' \
      || die "${cname} 无法写入 Composer 缓存目录 /tmp/composer-cache"
    return 0
  fi
  die "${cname} 的 /tmp/composer-cache 不可写，请以 root 执行 deploy-site.sh update 或 init.sh update lnmp php 修复"
}

wait_container_running() {
  local name="$1" max="${2:-45}" i st shown=0
  for ((i = 0; i < max; i++)); do
    if st="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null)"; then
      st="${st//[[:space:]]/}"
    else
      st=""
    fi
    [[ -n "$st" ]] || st="missing"
    if [[ "$st" = "running" ]] && docker exec "$name" true &>/dev/null; then
      return 0
    fi
    if [[ $shown -eq 0 ]]; then
      info "等待容器 ${name} 就绪（当前: ${st}）..."
      shown=1
    fi
    sleep 2
  done
  die "容器 ${name} 未就绪（最后状态: ${st}）。请检查: docker logs --tail 80 ${name}"
}

_deploy_docker_compose_v2_standalone_ok() {
  command -v docker-compose &>/dev/null || return 1
  local ver
  ver="$(docker-compose version --short 2>/dev/null || docker-compose version 2>/dev/null || true)"
  [[ "$ver" =~ (^|[[:space:]])v?2\. ]]
}

compose_cmd() {
  if docker compose version &>/dev/null; then
    docker compose "$@"
  elif _deploy_docker_compose_v2_standalone_ok; then
    docker-compose "$@"
  else
    die "Docker Compose v2 未安装（不支持旧版 docker-compose v1）"
  fi
}

fix_nginx_conf_d_file() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  _apply_shared_conf_file_perms "$f" 664
}

normalize_nginx_conf_d() {
  local caddy_dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  local sites_dir="${SITES_META_DIR:-${DATA_DIR}/sites}"
  mkdir -p "${DATA_DIR}/nginx" "${DATA_DIR}/caddy"
  chmod 755 "${DATA_DIR}/nginx" "${DATA_DIR}/caddy" 2>/dev/null || true
  _ensure_shared_conf_dir "${NGINX_CONF}"
  _ensure_shared_conf_dir "$caddy_dir"
  [[ -d "${caddy_dir}/custom" ]] && _ensure_shared_conf_dir "${caddy_dir}/custom"
  [[ -d "$sites_dir" ]] && _ensure_shared_conf_dir "$sites_dir"
  local f bn
  shopt -s nullglob
  for f in "${NGINX_CONF}"/* "$caddy_dir"/*.caddy "$caddy_dir"/*.security "${caddy_dir}/custom"/*.caddy "$sites_dir"/*.conf; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    case "$bn" in
      *.spring-env|*.webhook)
        _apply_shared_conf_file_perms "$f" 640
        ;;
      *)
        fix_nginx_conf_d_file "$f"
        ;;
    esac
  done
  shopt -u nullglob
}

# acme.sh 内部目录（<dom>_ecc、ca、隐藏目录）不是站点证书目录，不得按 Web 证书权限处理（P2-6）
_ssl_is_acme_internal_dir() {
  local bn="${1##*/}"
  case "$bn" in
    ''|.*|ca|*_ecc) return 0 ;;
  esac
  return 1
}

# acme.sh account.conf 可能含 DNS API 凭据（SAVED_CF_Token / SAVED_Ali_Key 等），固定 root 0600（P1-3）
_ssl_secure_acme_account_conf() {
  local f="${SSL_DIR}/account.conf"
  [[ -f "$f" && ! -L "$f" ]] || return 0
  if [[ "$(id -u)" -eq 0 ]]; then
    chown root:root "$f" 2>/dev/null || chown root "$f" 2>/dev/null || true
  fi
  chmod 600 "$f" 2>/dev/null || true
}

fix_nginx_ssl_domain() {
  local domain="$1"
  if _ssl_is_acme_internal_dir "$domain"; then
    return 0
  fi
  local d="${SSL_DIR}/${domain}"
  mkdir -p "$d" 2>/dev/null || true
  chmod 755 "${SSL_DIR}" "$d" 2>/dev/null || true
  local f bn
  shopt -s nullglob
  for f in "$d"/*; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    bn="${f##*/}"
    case "$bn" in
      *.key)
        chmod 640 "$f" 2>/dev/null || true
        chown "${NGINX_C_UID}:${NGINX_C_GID}" "$f" 2>/dev/null || true
        ;;
      *.cer|*.crt|*.pem)
        chmod 644 "$f" 2>/dev/null || true
        chown "${NGINX_C_UID}:${NGINX_C_GID}" "$f" 2>/dev/null || true
        ;;
      *)
        # 证书/私钥以外的文件（acme.sh 域名 conf、csr 等）一律 root 0600
        if [[ "$(id -u)" -eq 0 ]]; then
          chown root:root "$f" 2>/dev/null || chown root "$f" 2>/dev/null || true
        fi
        chmod 600 "$f" 2>/dev/null || true
        ;;
    esac
  done
  shopt -u nullglob
  chown "${NGINX_C_UID}:${NGINX_C_GID}" "$d" 2>/dev/null || true
  _ssl_secure_acme_account_conf
}

normalize_nginx_ssl_trees() {
  [[ -d "${SSL_DIR}" ]] || return 0
  chmod 755 "${SSL_DIR}" 2>/dev/null || true
  local sub bn
  shopt -s nullglob
  for sub in "${SSL_DIR}"/*/; do
    [[ -d "$sub" ]] || continue
    bn="$(basename "${sub%/}")"
    _ssl_is_acme_internal_dir "$bn" && continue
    fix_nginx_ssl_domain "$bn"
  done
  shopt -u nullglob
  _ssl_secure_acme_account_conf
}

normalize_nginx_cache_dir() {
  mkdir -p "${DATA_DIR}/nginx/cache"
  chown -R "${NGINX_C_UID}:${NGINX_C_GID}" "${DATA_DIR}/nginx/cache" 2>/dev/null || true
  chmod -R 755 "${DATA_DIR}/nginx/cache" 2>/dev/null || true
}

_laravel_ensure_shared_php_group() {
  local gid="${PHP_C_GID:-33}" gname
  if ! getent group "$gid" >/dev/null 2>&1; then
    groupadd -g "$gid" lnmp-php 2>/dev/null || true
  fi
  gname="$(getent group "$gid" | cut -d: -f1 || true)"
  [[ -n "$gname" ]] || return 0
  if id "${DEVOPS_USER}" >/dev/null 2>&1; then
    usermod -aG "$gname" "${DEVOPS_USER}" 2>/dev/null || true
  fi
}

# 无 ACL（缺 setfacl 或文件系统不支持 ACL）回退：storage / bootstrap/cache 属主为运行期 UID（PHP_C_UID，
# 与 Web、schedule:run、Horizon 同为 33），属组为 devops 主组（宿主机备份/清理），目录 2770、文件 0660。
# 属主 33 + 属组 devops 已覆盖全部读写主体，other 不给任何权限（bootstrap/cache/config.php 含明文密钥），避免 777（P1-5）
_laravel_storage_group_write() {
  local base="$1" dg
  dg="$(_devops_primary_group)"
  _laravel_ensure_shared_php_group 2>/dev/null || true
  mkdir -p "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
  chown -R "${PHP_C_UID}:${dg}" "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
  find "${base}/storage" "${base}/bootstrap/cache" -type d -exec chmod 2770 {} + 2>/dev/null || true
  find "${base}/storage" "${base}/bootstrap/cache" -type d ! -perm -020 -exec chmod 770 {} + 2>/dev/null || true
  find "${base}/storage" "${base}/bootstrap/cache" -type f -exec chmod 660 {} + 2>/dev/null || true
}

# 按 setfacl 真实退出码判断 ACL 是否可用（不只看 command -v；EOPNOTSUPP 时走回退分支）
_laravel_acl_usable() {
  local probe="$1" perm="${2:-rwX}"
  [[ -e "$probe" ]] || return 1
  command -v setfacl >/dev/null 2>&1 || return 1
  setfacl -m "u:${PHP_C_UID}:${perm}" "$probe" 2>/dev/null
}

# storage / bootstrap/cache：运行期（Web + CLI）同为 PHP_C_UID 可写；宿主机 devops 仍可备份/清理。
# ACL 可用：devops 属主 2770/0660 + u:33/u:devops rwX（含默认 ACL）+ m::rwX；不可用：_laravel_storage_group_write。
_laravel_apply_storage_perms() {
  local base="$1" du_uid spec dspec
  mkdir -p "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
  if _laravel_acl_usable "${base}/storage" rwX; then
    du_uid="$(id -u "${DEVOPS_USER}" 2>/dev/null || true)"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
    find "${base}/storage" "${base}/bootstrap/cache" -type d -exec chmod 2770 {} + 2>/dev/null || true
    find "${base}/storage" "${base}/bootstrap/cache" -type d ! -perm -020 -exec chmod 770 {} + 2>/dev/null || true
    find "${base}/storage" "${base}/bootstrap/cache" -type f -exec chmod 660 {} + 2>/dev/null || true
    spec="u:${PHP_C_UID}:rwX"
    dspec="u:${PHP_C_UID}:rwX"
    if [[ -n "$du_uid" && "$du_uid" != "${PHP_C_UID}" ]]; then
      spec+=",u:${du_uid}:rwX"
      dspec+=",u:${du_uid}:rwX"
    fi
    setfacl -R  -m "${spec},m::rwX"  "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
    setfacl -dR -m "${dspec},m::rwX" "${base}/storage" "${base}/bootstrap/cache" 2>/dev/null || true
    return 0
  fi
  _laravel_storage_group_write "$base"
}

# FrankenPHP/Caddy 为 PHP_C_UID:PHP_C_GID（33:33）；storage/bootstrap/cache 需可写
fix_laravel_readable_for_web() {
  local base="$1"
  local envf="${base}/.env"
  [[ -d "$base" ]] || { info "  [跳过] fix_laravel_readable_for_web：目录不存在 ${base}"; return 0; }
  info "  执行 fix_laravel_readable_for_web（PHP/Caddy ${PHP_C_UID} 可读、storage 可写、.env）…"
  if [[ -d "${base}/public" ]]; then
    chmod a+rx "${base}/public" 2>/dev/null || true
    chmod -R a+rX "${base}/public" 2>/dev/null || true
  fi
  if _laravel_acl_usable "$base" rX; then
    setfacl -R  -m "u:${PHP_C_UID}:rX"   "${base}" 2>/dev/null || true
    setfacl -dR -m "u:${PHP_C_UID}:rX"   "${base}" 2>/dev/null || true
    setfacl -R  -m "u:${NGINX_C_UID}:rX" "${base}" 2>/dev/null || true
    setfacl -dR -m "u:${NGINX_C_UID}:rX" "${base}" 2>/dev/null || true
    if [[ -f "$envf" ]]; then
      setfacl -b "$envf" 2>/dev/null || true
      chown "${DEVOPS_USER}:${PHP_C_GID}" "$envf" 2>/dev/null || true
      chmod 640 "$envf" 2>/dev/null || true
      setfacl -m "u:${PHP_C_UID}:r" "$envf" 2>/dev/null || true
    fi
    if [[ -f "${base}/bootstrap/cache/config.php" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      chmod 640 "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      setfacl -m "u:${PHP_C_UID}:r" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
    fi
    if [[ -d "${base}/storage" ]]; then
      _laravel_apply_storage_perms "$base"
    fi
    if [[ -f "${base}/bootstrap/cache/config.php" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      chmod 640 "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      setfacl -m "u:${PHP_C_UID}:r" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
    fi
  else
    # 无 ACL：代码对 web uid 可读，.env* 密钥文件保持 640，storage 属主为运行期 UID
    find "$base" \( -path "${base}/.git" -o -path "${base}/storage" -o -path "${base}/bootstrap/cache" \) -prune -o -type d -exec chmod 755 {} + 2>/dev/null || true
    find "$base" \( -path "${base}/.git" -o -path "${base}/storage" -o -path "${base}/bootstrap/cache" -o -name .env -o -name '.env.*' \) -prune -o -type f -exec chmod 644 {} + 2>/dev/null || true
    if [[ -f "$envf" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "$envf" 2>/dev/null || true
      chmod 640 "$envf" 2>/dev/null || true
    fi
    if [[ -d "${base}/bootstrap/cache/config.php" || -f "${base}/bootstrap/cache/config.php" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      chmod 640 "${base}/bootstrap/cache/config.php" 2>/dev/null || true
    fi
    if [[ -d "${base}/storage" ]]; then
      _laravel_storage_group_write "$base"
    fi
    if [[ -f "${base}/bootstrap/cache/config.php" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "${base}/bootstrap/cache/config.php" 2>/dev/null || true
      chmod 640 "${base}/bootstrap/cache/config.php" 2>/dev/null || true
    fi
    if [[ -f "${base}/.env" ]]; then
      chown "${DEVOPS_USER}:${PHP_C_GID}" "${base}/.env" 2>/dev/null || true
      chmod 640 "${base}/.env" 2>/dev/null || true
    fi
  fi
  ok "  fix_laravel_readable_for_web 已执行"
}

# 容器内 Caddy/FrankenPHP 为 33:33
fix_site_readable_for_nginx() {
  local domain="$1" site_type="$2" fe_sub="${3:-}"
  info "执行 fix_site_readable_for_nginx：${domain}（类型: ${site_type}）…"
  chmod a+rx "${WWW_ROOT}" 2>/dev/null || true
  local base="${WWW_ROOT}/${domain}"
  [[ -d "$base" ]] || { info "  [跳过] 站点目录不存在: ${base}"; return 0; }

  case "$site_type" in
    spring|pm2|proxy|webhook)
      # 反代类站点不需要 Web 可读；绝不把 PM2 的 .env* 刷成 0644（P1-4）
      info "  [跳过] ${site_type} 站点由反代进程提供，不调整 Web 文档根权限"
      return 0
      ;;
  esac

  chmod a+rx "$base" 2>/dev/null || true

  if [[ "$site_type" = "laravel" ]]; then
    fix_laravel_readable_for_web "$base"
    ok "fix_site_readable_for_nginx 已执行（Laravel: ${domain}）"
    return 0
  fi

  local docroot="$base"
  if [[ -n "$fe_sub" ]]; then
    _validate_rel_subdir "$fe_sub" || die "无效前端子目录: ${fe_sub}"
    docroot="${base}/${fe_sub}"
  fi
  [[ -d "$docroot" ]] || { info "  [跳过] 前端文档根不存在: ${docroot}"; return 0; }
  chmod a+rx "$docroot" 2>/dev/null || true

  # 排除 .git 与 .env*：静态站点不应把仓库元数据或环境变量文件刷成全局可读
  find "$docroot" \( -name .git -prune \) -o -type d -exec chmod a+rx {} + 2>/dev/null || true
  find "$docroot" \( -name .git -prune \) -o -type f ! -name '.env' ! -name '.env.*' -exec chmod a+r {} + 2>/dev/null || true
  ok "fix_site_readable_for_nginx 已执行（前端: ${domain}，文档根: ${docroot}）"
}

fix_nginx_main_pid_path() {
  local f="${DATA_DIR}/nginx/nginx.conf"
  [[ -f "$f" ]] || return 0
  if grep -q '/var/run/nginx\.pid' "$f" 2>/dev/null; then
    sed -i 's|/var/run/nginx.pid|/var/cache/nginx/nginx.pid|g' "$f" 2>/dev/null || true
  fi
}

