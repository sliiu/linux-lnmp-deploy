# shellcheck shell=bash

if ! declare -F lnmp_gen_compose >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lnmp-compose.sh"
fi
if ! declare -F _lnmp_pull_images >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lnmp-php.sh"
fi

_lnmp_print_effective_summary() {
  local cpus host_mem svcs php_mem mem_desc num_desc max_desc fd_desc mercure_desc auto_num auto_max
  cpus="$(_lnmp_host_cpus)"
  host_mem="$(_lnmp_host_mem_mb)"
  svcs="${LNMP_SERVICES:-<无>}"

  php_mem="$(_lnmp_php_mem_limit_mb)"
  if [[ "${PHP_MEM_LIMIT_MB:-}" =~ ^[1-9][0-9]*$ ]]; then
    mem_desc="${php_mem} MB (manual)"
  elif _lnmp_has_local_db; then
    mem_desc="${php_mem} MB (auto: 含本机 DB 按 20%)"
  else
    mem_desc="${php_mem} MB (auto: 无本机 DB 按 50%)"
  fi

  auto_num="$(_lnmp_auto_php_num_threads)"
  auto_max="$(_lnmp_auto_php_max_threads "${FRANKENPHP_NUM_THREADS:-$auto_num}")"
  if [[ -n "${FRANKENPHP_NUM_THREADS:-}" ]]; then
    num_desc="${FRANKENPHP_NUM_THREADS} (manual)"
  else
    num_desc="auto (建议 ${auto_num})"
  fi
  if [[ -n "${FRANKENPHP_MAX_THREADS:-}" ]]; then
    max_desc="${FRANKENPHP_MAX_THREADS} (manual)"
  else
    max_desc="auto (建议 ${auto_max})"
  fi
  case "${CADDY_ENABLE_FULL_DUPLEX:-}" in
    1) fd_desc="已开启 (1)" ;;
    0) fd_desc="已关闭 (0)" ;;
    *) fd_desc="默认关闭" ;;
  esac

  if [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" && -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]; then
    mercure_desc="已就绪"
  elif [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" || -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]; then
    local _p="未配置" _s="未配置"
    [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" ]] && _p="已就绪"
    [[ -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]] && _s="已就绪"
    mercure_desc="部分配置 (Publisher=${_p}, Subscriber=${_s})"
  else
    mercure_desc="未配置"
  fi

  hr
  info "生效配置摘要："
  info "  宿主机规格         : ${cpus} vCPU / ${host_mem} MB | 已启用服务: ${svcs}"
  if has_service "php"; then
    info "  lnmp-php 内存上限  : ${mem_desc}"
    info "  FrankenPHP 线程    : num_threads=${num_desc}, max_threads=${max_desc}"
    info "  enable_full_duplex : ${fd_desc}"
    info "  Mercure JWT 密钥   : ${mercure_desc}"
    local php_ver_desc="${PHP_VERSION:-8.3}"
    [[ -n "${EXTRA_PHP_VERSIONS:-}" ]] && php_ver_desc+=" (额外: ${EXTRA_PHP_VERSIONS})"
    info "  PHP 版本           : ${php_ver_desc}"
    if _docker_name_running "lnmp-php"; then
      local ext_total=0 ext_ok=0 e
      local -a _exts=() _missing=()
      IFS=',' read -ra _exts <<< "${PHP_EXTENSIONS:-}"
      for e in ${_exts[@]+"${_exts[@]}"}; do
        e="${e//[[:space:]]/}"
        [[ -n "$e" ]] || continue
        ext_total=$((ext_total + 1))
        if _php_ext_loaded "lnmp-php" "$e"; then
          ext_ok=$((ext_ok + 1))
        else
          _missing+=("$e")
        fi
      done
      if [[ $ext_total -gt 0 ]]; then
        if [[ ${#_missing[@]} -eq 0 ]]; then
          info "  PHP 扩展 (lnmp-php): ${ext_ok}/${ext_total} 已就绪"
        else
          info "  PHP 扩展 (lnmp-php): ${ext_ok}/${ext_total} 已就绪（缺失: ${_missing[*]}）"
        fi
      fi
      local comp_desc="未就绪" comp_ver=""
      if docker exec "lnmp-php" sh -c 'test -x /usr/local/bin/composer || command -v composer >/dev/null 2>&1' >/dev/null 2>&1; then
        comp_ver="$(docker exec "lnmp-php" sh -c 'COMPOSER_ALLOW_SUPERUSER=1 composer --version 2>/dev/null | head -n 1' 2>/dev/null || true)"
        if [[ -n "$comp_ver" ]]; then
          comp_desc="已就绪 (${comp_ver})"
        else
          comp_desc="已就绪"
        fi
      fi
      info "  Composer (lnmp-php): ${comp_desc}"
    fi
  else
    info "  enable_full_duplex : ${fd_desc}"
  fi
  hr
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
  # P2-19：安装阶段即落地受限 helper，不等首次配置 cron/webhook（devops 的 deploy-site status/doctor 依赖它）
  _ensure_lnmp_docker_helper_root || warn "受限 helper lnmp-docker/lnmp-horizon 安装未完成（缺 visudo 或仓库 scripts/），首次配置 cron/webhook 时会自动补装"
  # P2-22：加固镜像 umask 077 下保证仓库对 devops 可读
  _lnmp_repo_ensure_readable "${SCRIPT_DIR:-}"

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
      www|mysql|mysql-docker|postgres|redis|redis-docker|backups|deploy-history|cache|nginx|caddy|sites|php|php-*|ssl|logs|webhook) continue ;;
    esac
    chmod -R 0755 "$_top" 2>/dev/null || true
  done
  shopt -u nullglob
  [[ -d "${DATA_DIR}/nginx" ]] && chmod 0755 "${DATA_DIR}/nginx" 2>/dev/null || true
  chown "root:${_dg}" "${DATA_DIR}" 2>/dev/null || true
  chmod 0771 "${DATA_DIR}"
  # P2-22：/data 等 root 祖先目录缺 o+x 时 devops/33 无法进入 DATA_DIR
  _lnmp_ensure_ancestors_traverse "${DATA_DIR}"

  _lnmp_pull_images
  _postgres_init_dir_perms
  _lnmp_restore_special_perms
  _write_compose_env
  _write_mercure_env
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
  # runc 首次启动容器时才在 caddy-data 里创建 CONTAINER_WWW 挂载桩中间目录，启动后再放开穿透（P0-1）
  _lnmp_fix_caddy_mount_traverse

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
  _lnmp_print_effective_summary
  ok "LNMP 部署完成"
}

_lnmp_log_retention_cron_text() {
  local d="$1"
  cat <<CRON
# 由 lnmp-init 生成：部署/webhook 日志文件名自带日期（YYYY-MM-DD.log），按 mtime 保留 14 天
# find -delete 不跟随符号链接，可安全作用于 devops 组可写目录（绝不用 logrotate su root 截断）
SHELL=/bin/sh
PATH=/usr/sbin:/usr/bin:/sbin:/bin
17 4 * * * root for d in '${d}/logs' '${d}/webhook/logs'; do [ -d "\$d" ] && find "\$d" -xdev -type f -name '*.log*' -mtime +14 -delete; done; true
CRON
}

_setup_log_retention_cron() {
  local f="${LNMP_LOG_RETENTION_CRON:-/etc/cron.d/lnmp-log-retention}" dir tmp
  if [[ ! "${DATA_DIR}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
    warn "DATA_DIR 含特殊字符，跳过日志保留 cron: ${DATA_DIR}"
    return 0
  fi
  dir="$(dirname "$f")"
  mkdir -p "$dir" 2>/dev/null || { warn "无法创建 ${dir}，跳过日志保留 cron"; return 0; }
  tmp="$(umask 022 && mktemp "${dir}/.lnmp-log-retention.XXXXXX")" || return 0
  _lnmp_log_retention_cron_text "${DATA_DIR}" > "$tmp"
  chmod 0644 "$tmp"
  chown root:root "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$f"
  _lnmp_restorecon "$f"
}

_setup_logrotate() {
  # 带日期文件名的 logs/*/*.log 与 webhook/logs/*/*.log 不再交给 logrotate（重复条目整块跳过 + 2770 目录缺 su + rotate 按文件名计数永不清理）
  _setup_log_retention_cron
  if ! command -v logrotate &>/dev/null && [[ "${LNMP_LOGROTATE_FORCE:-0}" != "1" ]]; then
    info "logrotate 未安装，跳过日志轮转配置"
    return 0
  fi
  local f="${LNMP_LOGROTATE_FILE:-/etc/logrotate.d/lnmp}" dir tmp
  dir="$(dirname "$f")"
  mkdir -p "$dir"
  tmp="$(umask 022 && mktemp "${dir}/.lnmp-logrotate.XXXXXX")"
  cat > "$tmp" <<LOGROTATE
${DATA_DIR}/php/log/*.log
${DATA_DIR}/php-*/log/*.log
/var/log/acme-renew.log {
    su root root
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
  chmod 0644 "$tmp"
  chown root:root "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$f"
  _lnmp_restorecon "$f"
  ok "logrotate 已配置（${f}，php/acme 日志每日轮转保留 14 天；部署日志由 ${LNMP_LOG_RETENTION_CRON:-/etc/cron.d/lnmp-log-retention} 按 14 天清理）"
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

  local _wd_upd_flag="${DATA_DIR}/watchdog/lnmp-updating"
  mkdir -p "${DATA_DIR}/watchdog" 2>/dev/null || true
  printf '%s\n' "$(( $(date +%s) + 600 ))" > "$_wd_upd_flag" 2>/dev/null || true

  if [[ -n "$one" ]]; then
    if [[ "$one" == php-* ]]; then
      _seed_php_ext_volume "$_ev"
      _chown_caddy_volumes
      _ensure_php_ext_swap
      _compose_lnmp_up_recreate "$_esvc"
      _lnmp_fix_caddy_mount_traverse
      _wait_container "$_ecname" 45
      _install_php_extensions_one "$_ecname"
      _ensure_php_container_composer "$_ecname"
      rm -f "$_wd_upd_flag" 2>/dev/null || true
      _LNMP_RUNTIME_IMG_OVERRIDES=""
      conf_save
      _lnmp_print_effective_summary
      ok "LNMP 已更新"
      return 0
    fi
    if [[ "$one" = "php" ]]; then
      _seed_php_ext_volume "$PHP_VERSION"
      _ensure_php_ext_swap
    fi
    _chown_caddy_volumes
    _compose_lnmp_up_recreate "$one"
    _lnmp_fix_caddy_mount_traverse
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
    _lnmp_fix_caddy_mount_traverse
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
  rm -f "$_wd_upd_flag" 2>/dev/null || true
  _LNMP_RUNTIME_IMG_OVERRIDES=""
  conf_save
  _lnmp_print_effective_summary
  ok "LNMP 已更新"
}

_setup_acme_cron() {
  local acme_bin="${LNMP_ACME_RENEW_BIN:-/usr/local/bin/acme-renew.sh}"
  local data_q conf_q grp_q
  data_q="$(printf '%q' "${DATA_DIR}")"
  conf_q="$(printf '%q' "${CONF_FILE:-/etc/lnmp-env.conf}")"
  grp_q="$(printf '%q' "$(id -gn "${DEVOPS_USER:-devops}" 2>/dev/null || true)")"
  mkdir -p "$(dirname "$acme_bin")"
  cat > "$acme_bin" <<SH
#!/bin/bash
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\${PATH:-}"
DATA_DIR=${data_q}
CONF_FILE=${conf_q}
LOG_GROUP=${grp_q}

# root cron 默认 umask 022 会建出 0644 的当日日志，devops 无法追加；收敛为 <devops组> 0660（P2-9）
_log() {
  local msg="[\$(date '+%Y-%m-%d %H:%M:%S')] \$*"
  local log_dir="\${DATA_DIR}/logs/_global" log_file
  log_file="\${log_dir}/\$(date '+%Y-%m-%d').log"
  (
    umask 0007
    mkdir -p "\$log_dir" 2>/dev/null || true
    { printf '%s\n' "\$msg" >> "\$log_file"; } 2>/dev/null || true
  )
  if [[ -n "\$LOG_GROUP" && -f "\$log_file" ]]; then
    chgrp "\$LOG_GROUP" "\$log_file" 2>/dev/null || true
    chmod 0660 "\$log_file" 2>/dev/null || true
  fi
  printf '%s\n' "\$msg"
}

_notify_err() {
  local title="\$1" err="\$2" level="\${3:-error}" url="" envf="\${DATA_DIR}/webhook/listener.env"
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
  local payload host now
  host="\$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  now="\$(date '+%Y-%m-%d %H:%M:%S')"
  payload="\$(NOTIFY_URL="\$url" python3 -c '
import json, os, sys
title, err, host, now, level = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
url = os.environ.get("NOTIFY_URL", "")
meta = {
    "critical": ("🚨 【紧急】", "紧急 (P0)", "warning"),
    "error":    ("❌ 【严重】", "严重 (P1)", "warning"),
    "warning":  ("⚠️ 【告警】", "告警 (P2)", "warning"),
}.get(level, ("❌ 【严重】", "严重 (P1)", "warning"))
badge, label, color = meta
if "dingtalk.com" in url:
    text = "### %s %s\n> **%s**\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (badge, title, err, label, host, now)
    dt_title = "%s %s · %s" % (badge, title, host)
    body = {"msgtype": "markdown", "markdown": {"title": dt_title[:80], "text": text}}
else:
    text = "### <font color=\"%s\">%s %s</font>\n> **<font color=\"%s\">%s</font>**\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (color, badge, title, color, err, label, host, now)
    body = {"msgtype": "markdown", "markdown": {"content": text}}
print(json.dumps(body, ensure_ascii=False))
' "\$title" "\$err" "\$host" "\$now" "\$level" 2>/dev/null)" || return 0
  curl -fsS --connect-timeout 8 --max-time 15 -H 'Content-Type: application/json' -d "\$payload" "\$url" >/dev/null 2>&1 || true
}

# P1-3：只放开 ssl/<域名>/ 下的证书与私钥；account.conf、ca、*_ecc 等 acme.sh 内部数据一律 root 0600/0700
$(declare -f _lnmp_ssl_perms_apply)

_fix_ssl_perms() {
  _lnmp_ssl_perms_apply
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
  _notify_err "ACME 续期失败" "acme.sh --renew-all exit=\${rc}" "error"
fi
if ! _reload_caddy; then
  _log "ACME 续期后 Caddy reload 失败"
  _notify_err "ACME 续期后 Caddy reload 失败" "caddy_reload" "critical"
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
    /bin/rm -f /etc/logrotate.d/lnmp "${LNMP_LOG_RETENTION_CRON:-/etc/cron.d/lnmp-log-retention}"
    LNMP_SERVICES=""
    EXTRA_PHP_VERSIONS=""
    /bin/rm -f "$COMPOSE_FILE" "${DATA_DIR}/compose.env" "${DATA_DIR}/mercure.env"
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
      _lnmp_fix_caddy_mount_traverse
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
      # shellcheck disable=SC2034
      EXTRA_PHP_VERSIONS=""
      /bin/rm -f "${DATA_DIR}/mercure.env"
    fi

    if [[ -n "$LNMP_SERVICES" ]]; then
      lnmp_gen_compose
      _compose_up up -d --remove-orphans || die "卸载后拉起剩余 LNMP 栈失败"
    fi
  fi

  conf_save
  ok "LNMP (${component}) 已卸载"
}
