# shellcheck shell=bash

# 显式指定了非本机容器名的 REDIS_HOST，视为第三方 Redis。不探测是否连通。
_redis_is_external() {
  [[ "${REDIS_HOST_FROM_CLI:-0}" -eq 1 && -n "${REDIS_HOST}" && "${REDIS_HOST}" != "redis" ]]
}

# 本机 lnmp-redis 在跑，或已指定第三方地址
_redis_queue_available() {
  if _redis_is_external; then
    return 0
  fi
  container_ok "lnmp-redis"
}

_laravel_mercure_read_host_key() {
  local key_name="$1" val="" menv="${DATA_DIR}/mercure.env"
  case "$key_name" in
    MERCURE_PUBLISHER_JWT_KEY) val="${MERCURE_PUBLISHER_JWT_KEY:-}" ;;
    MERCURE_SUBSCRIBER_JWT_KEY) val="${MERCURE_SUBSCRIBER_JWT_KEY:-}" ;;
    *) return 1 ;;
  esac
  if [[ -z "$val" && -f "$menv" && -r "$menv" ]]; then
    val="$(_env_get_key "$menv" "$key_name" 2>/dev/null || true)"
  fi
  printf '%s' "$val"
}

_laravel_sync_mercure_env() {
  local domain="$1"
  declare -F _site_mercure_enabled >/dev/null 2>&1 || return 0
  _site_mercure_enabled "$domain" || return 0
  local envfile="${WWW_ROOT}/${domain}/.env"
  [[ -f "$envfile" ]] || return 0

  env_set "MERCURE_URL" "https://${domain}/.well-known/mercure" "$envfile"
  env_set "MERCURE_PUBLIC_URL" "https://${domain}/.well-known/mercure" "$envfile"

  local pub_key sub_key
  pub_key="$(_laravel_mercure_read_host_key "MERCURE_PUBLISHER_JWT_KEY")"
  sub_key="$(_laravel_mercure_read_host_key "MERCURE_SUBSCRIBER_JWT_KEY")"
  [[ -n "$pub_key" ]] && env_set "MERCURE_PUBLISHER_JWT_KEY" "$pub_key" "$envfile"
  [[ -n "$sub_key" ]] && env_set "MERCURE_SUBSCRIBER_JWT_KEY" "$sub_key" "$envfile"

  chown "${DEVOPS_USER}:${PHP_C_GID}" "$envfile" 2>/dev/null || chown "${DEVOPS_USER}:$(_devops_primary_group)" "$envfile" 2>/dev/null || true
  chmod 640 "$envfile" 2>/dev/null || true
  _laravel_acl_usable "$envfile" r || true

  if [[ -z "$pub_key" || -z "$sub_key" ]]; then
    warn "宿主机尚未配置 Mercure JWT 密钥，站点 ${domain} 的 .env 缺少 MERCURE_*_JWT_KEY；请执行: sudo lnmp-init config set MERCURE_PUBLISHER_JWT_KEY=auto && sudo lnmp-init config set MERCURE_SUBSCRIBER_JWT_KEY=auto && sudo lnmp-init update lnmp --no-pull"
  fi
}

setup_laravel() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}"
  local envfile="${site_dir}/.env"

  if [[ ! -f "$envfile" ]]; then
    [[ -f "${site_dir}/.env.example" ]] || die ".env.example 不存在"
    # umask 027：.env 从创建起就是 0640，消除写入 DB_PASSWORD 前后的 0644 明文窗口（P2-8）
    ( umask 027; _devops_exec_cmd cp -- "${site_dir}/.env.example" "${envfile}" ) || die "复制 .env.example 失败"
    chmod 640 "$envfile" 2>/dev/null || true
    chown "${DEVOPS_USER}:${PHP_C_GID}" "$envfile" 2>/dev/null || true
  fi

  local queue_conn="redis" session_drv="redis" cache_drv="redis"
  if ! _redis_queue_available; then
    queue_conn="sync"
    session_drv="file"
    cache_drv="file"
    warn "无可用 Redis（本机 lnmp-redis 未运行，也未指定第三方 --redis-host），队列 sync、session/cache 使用 file"
  elif _redis_is_external; then
    info "使用第三方 Redis: ${REDIS_HOST}:${REDIS_PORT:-6379}（不探测连通性）"
  fi

  local lv; lv="$(_laravel_min_for_site "$domain")"

  env_set "APP_NAME"         "${APP_NAME}"     "$envfile"
  env_set "APP_ENV"          "production"       "$envfile"
  env_set "APP_DEBUG"        "false"            "$envfile"
  env_set "APP_URL"          "https://${domain}" "$envfile"
  env_set "REDIS_HOST"       "${REDIS_HOST}"    "$envfile"
  env_set "REDIS_PORT"       "${REDIS_PORT}"    "$envfile"
  env_set "REDIS_PASSWORD"   "${REDIS_PASSWORD}" "$envfile"
  env_set "QUEUE_CONNECTION" "${queue_conn}"    "$envfile"
  env_set "SESSION_DRIVER"   "${session_drv}"   "$envfile"
  if [[ -n "$lv" ]] && _lv_ge "$lv" "10"; then
    env_set "CACHE_STORE"    "${cache_drv}"     "$envfile"
  else
    env_set "CACHE_DRIVER"   "${cache_drv}"     "$envfile"
  fi
  if [[ -n "$lv" ]] && ! _lv_ge "$lv" "6"; then
    env_set "REDIS_CLIENT"   "predis"           "$envfile"
  else
    env_set "REDIS_CLIENT"   "phpredis"         "$envfile"
  fi
  env_set "LOG_CHANNEL"      "daily"            "$envfile"
  env_set "LOG_LEVEL"        "warning"          "$envfile"

  if [[ "${NEED_DB:-y}" = "y" ]]; then
    _write_laravel_db_env "$envfile"
  fi

  local uk
  for uk in ${UNSET_ENV[@]+"${UNSET_ENV[@]}"}; do
    [[ -n "$uk" ]] || continue
    env_unset "$uk" "$envfile"
  done

  local kv k v
  for kv in "${CUSTOM_ENV[@]+"${CUSTOM_ENV[@]}"}"; do
    [[ -n "$kv" ]] || continue
    k="${kv%%=*}"
    v="${kv#*=}"
    env_set "$k" "$v" "$envfile"
  done

  chown "${DEVOPS_USER}:${PHP_C_GID}" "$envfile" 2>/dev/null || chown "${DEVOPS_USER}:$(_devops_primary_group)" "$envfile"
  chmod 640 "$envfile"
  _laravel_acl_usable "$envfile" r || true

  [[ -f "${site_dir}/artisan" ]] || die "未找到 ${site_dir}/artisan，请确认仓库为 Laravel 且 Git 已拉取成功"

  # Laravel 5.x 部分仓库未提交 storage 子目录的 .gitkeep，提前补齐避免 view/session/cache 写入失败
  local _s
  for _s in sessions views cache testing; do
    mkdir -p "${site_dir}/storage/framework/${_s}"
  done
  mkdir -p "${site_dir}/storage/logs" "${site_dir}/storage/app/public" "${site_dir}/bootstrap/cache"
  chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${site_dir}/storage" "${site_dir}/bootstrap/cache"

  info "composer install..."
  local cname; cname="$(_php_container_for_site "$domain")"
  ensure_lnmp_php_laravel_extensions "$cname" "${DB_CONNECTION:-mysql}"
  ensure_composer_in_lnmp_php "$cname"
  ensure_composer_cache_writable "$cname"
  # vendor/ 属代码树：composer 仍以 devops 执行
  docker_composer_install_devops "$domain" "$cname" \
    || die "composer install 失败（${domain}）"
  [[ -f "${site_dir}/vendor/autoload.php" ]] || die "composer install 后仍缺少 ${site_dir}/vendor/autoload.php"

  # ACL 按 setfacl 真实结果判断，失败自动回退属主 33 的组写方案（P1-5）
  _laravel_apply_storage_perms "$site_dir"

  local _app_key=""
  _app_key="$(grep -E '^APP_KEY=' "${site_dir}/.env" 2>/dev/null | tail -1 | cut -d= -f2- || true)"
  if [[ -z "$_app_key" || "$_app_key" = "base64:" ]]; then
    info "artisan key:generate..."
    # 写 .env：以 devops 运行，.env 对 Web 33 保持只读
    docker_php_artisan_devops "$domain" key:generate --force || die "artisan key:generate 失败（${domain}）"
  else
    info "APP_KEY 已存在，跳过 key:generate"
  fi

  info "artisan storage:link..."
  # 写 public/storage 软链：以 devops 运行，public/ 对 Web 33 保持只读
  docker_php_artisan_devops "$domain" storage:link --force 2>/dev/null \
    || docker_php_artisan_devops "$domain" storage:link 2>/dev/null || true

  # 同步 Mercure .env（在 optimize 之前写入，确保 config:cache 生效）
  _laravel_sync_mercure_env "$domain"

  # 运行期 artisan（33:33）之前：代码树与 .env 对 33 可读，storage / bootstrap/cache 对 33 可写
  fix_site_readable_for_nginx "$domain" "laravel" ""

  if _lv_supports_optimize "$lv"; then
    info "artisan optimize..."
    docker_php_artisan "$domain" optimize || die "artisan optimize 失败（${domain}）"
    [[ -f "${site_dir}/bootstrap/cache/config.php" ]] || die "optimize 后缺少 bootstrap/cache/config.php"
  else
    info "跳过 artisan optimize（Laravel ${lv:-未知} < 5.7 不支持，仅做 config:cache + route:cache 兼容尝试）"
    docker_php_artisan "$domain" config:cache || die "config:cache 失败（${domain}）"
    docker_php_artisan "$domain" route:cache 2>/dev/null || true
  fi
  fix_site_readable_for_nginx "$domain" "laravel" ""

  # 通过全局变量返回，避免调用方用 $() 捕获时吞掉所有 info/ok/warn 输出
  # shellcheck disable=SC2034
  _QUEUE_CONN="$queue_conn"
}

run_migrations() {
  local domain="$1"
  info "artisan migrate..."
  docker_php_artisan "$domain" migrate --force || die "artisan migrate 失败（${domain}）"
}

run_seed() {
  local domain="$1"
  info "artisan db:seed..."
  docker_php_artisan "$domain" db:seed --force || die "artisan db:seed 失败（${domain}）"
}

site_has_crontab() {
  local domain="$1" existing cron_log art
  existing="$(_devops_crontab -l 2>/dev/null || true)"
  [[ -n "$existing" ]] || return 1
  cron_log="${WWW_ROOT}/${domain}/storage/logs/cron.log"
  art="${CONTAINER_WWW}/${domain}/artisan"
  _cron_text_has_site "$existing" "$domain" "$cron_log" "$art"
}

setup_crontab() {
  local domain="$1"
  ensure_crontab || die "未安装 crontab（RHEL/Amazon: cronie；Debian/Ubuntu: cron）"
  local cron_log cname rt_ids
  rt_ids="$(_laravel_runtime_ids)"
  cname="$(_php_container_for_site "$domain")"
  cron_log="${WWW_ROOT}/${domain}/storage/logs/cron.log"
  _install_lnmp_docker_helper
  # 运行期 schedule:run 与 Web 同为 PHP_C_UID:PHP_C_GID（33:33）
  local cron_cmd="* * * * * sudo -n /usr/local/libexec/lnmp-docker exec -u ${rt_ids} -w \"${CONTAINER_WWW}/${domain}\" ${cname} /bin/sh -c 'umask 0002; php artisan schedule:run' >> \"${cron_log}\" 2>&1 # lnmp-site:${domain}"
  local existing filtered
  existing=$(_devops_crontab -l 2>/dev/null || true)
  filtered="$(_cron_text_without_site "$existing" "$domain" "$cron_log" "${CONTAINER_WWW}/${domain}/artisan")"
  { printf '%s\n' "$filtered" | grep -v '^$' || true; echo "$cron_cmd"; } | _devops_crontab - || die "更新 crontab 失败（${domain}）"
  ok "schedule:run crontab 已更新（${cname}）"
}

remove_site_crontab() {
  local domain="$1" existing cron_log art filtered
  existing="$(_devops_crontab -l 2>/dev/null || true)"
  cron_log="${WWW_ROOT}/${domain}/storage/logs/cron.log"
  art="${CONTAINER_WWW}/${domain}/artisan"
  if _cron_text_has_site "$existing" "$domain" "$cron_log" "$art"; then
    filtered="$(_cron_text_without_site "$existing" "$domain" "$cron_log" "$art")"
    { printf '%s\n' "$filtered" | grep -v '^$' || true; } | _devops_crontab -
    ok "Crontab 已清理"
  fi
}

site_has_horizon() {
  horizon_supervisor_conf_path "$1" >/dev/null 2>&1
}

setup_horizon() {
  local domain="$1"
  local _hlv _hphp
  _hlv="$(_laravel_min_for_site "$domain")"
  _hphp="$(_php_ver_resolved_for_site "$domain")"
  if ! _lv_supports_horizon "$_hlv" "$_hphp"; then
    warn "Horizon 跳过：要求 Laravel ≥ 5.7.7（当前 ${_hlv:-未知}）+ PHP ≥ 7.2（当前 ${_hphp}）；老站请改用 supervisor + queue:work"
    return 0
  fi
  local sup_path had_existing=0
  if sup_path=$(horizon_supervisor_conf_path "$domain"); then
    had_existing=1
  else
    sup_path=$(horizon_supervisor_conf_write_path "$domain")
  fi
  mkdir -p "$(dirname "$sup_path")" 2>/dev/null || true

  local _hrt _hc _horizon_body
  # 运行期 Horizon worker 与 Web 同为 PHP_C_UID:PHP_C_GID（33:33；lnmp-horizon --check 放行）
  _hrt="$(_laravel_runtime_ids)"
  _hc="$(_php_container_for_site "$domain")"
  _horizon_body="$(cat <<HORIZON
[program:laravel-horizon-${domain}]
command=docker exec -u ${_hrt} -w "${CONTAINER_WWW}/${domain}" ${_hc} /bin/sh -c 'umask 0002; exec php artisan horizon'
process_name=%(program_name)s
autostart=true
autorestart=true
user=root
numprocs=1
redirect_stderr=true
stdout_logfile=${WWW_ROOT}/${domain}/storage/logs/horizon.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=3
stopwaitsecs=60
stopsignal=TERM
stopasgroup=true
killasgroup=true
HORIZON
)"
  if [[ "$had_existing" -eq 1 ]] && container_ok "$_hc"; then
    docker_php_artisan "$domain" horizon:terminate >/dev/null 2>&1 || true
  fi
  if [[ "$(id -u)" -eq 0 ]]; then
    local _hdir _htmp
    _hdir="$(dirname "$sup_path")"
    _htmp="$(umask 077; mktemp "${_hdir}/.${domain}-horizon.tmp.XXXXXX")" \
      || die "创建 Horizon 临时配置失败: ${_hdir}"
    printf '%s\n' "$_horizon_body" > "$_htmp"
    chmod 644 "$_htmp" 2>/dev/null || true
    chown root:root "$_htmp" 2>/dev/null || chown root "$_htmp" 2>/dev/null || true
    mv -f "$_htmp" "$sup_path" || { rm -f "$_htmp"; die "写入 Horizon 配置失败: ${sup_path}"; }
    command -v restorecon >/dev/null 2>&1 && restorecon -F "$sup_path" 2>/dev/null || true
  else
    printf '%s\n' "$_horizon_body" | sudo -n /usr/local/libexec/lnmp-horizon write "$domain" \
      || die "写入 Horizon 配置失败"
  fi

  if [[ "$(id -u)" -ne 0 ]]; then
    if supervisord_ready; then
      sudo -n /usr/local/libexec/lnmp-horizon reload "$domain" || warn "Horizon reload 失败"
      ok "Horizon 已启动"
    else
      warn "supervisord 未运行，已更新 Horizon 配置"
    fi
  elif supervisord_ready; then
    supervisorctl reread &>/dev/null || true
    supervisorctl update &>/dev/null || true
    supervisorctl start "laravel-horizon-${domain}" &>/dev/null \
      || supervisorctl restart "laravel-horizon-${domain}" &>/dev/null || true
    ok "Horizon 已启动"
  elif command -v supervisorctl &>/dev/null; then
    warn "supervisord 未运行（无监听 socket），已写入配置；请 systemctl start supervisord 或 supervisor 后执行: supervisorctl reread && supervisorctl update"
  else
    warn "supervisorctl 不可用，请手动 reread && update"
  fi
}

remove_site_horizon() {
  local domain="$1" _hz=0 d ext
  for d in /etc/supervisord.d /etc/supervisor/conf.d; do
    for ext in conf ini; do
      [[ -f "${d}/${domain}-horizon.${ext}" ]] && _hz=1 && break 2
    done
  done
  [[ "$_hz" -eq 1 ]] || return 0
  if [[ "$(id -u)" -ne 0 ]]; then
    sudo -n /usr/local/libexec/lnmp-horizon remove "$domain" || die "移除 Horizon 配置失败（${domain}）"
    ok "Horizon 配置已删除"
    return 0
  fi
  if [[ -d "${WWW_ROOT}/${domain}" ]] && container_ok "$(_php_container_for_site "$domain")"; then
    docker_php_artisan "$domain" horizon:terminate &>/dev/null || true
  fi
  for d in /etc/supervisord.d /etc/supervisor/conf.d; do
    rm -f "${d}/${domain}-horizon.conf" "${d}/${domain}-horizon.ini"
  done
  if supervisord_ready; then
    supervisorctl stop "laravel-horizon-${domain}" &>/dev/null || true
    supervisorctl remove "laravel-horizon-${domain}" &>/dev/null || true
    supervisorctl reread &>/dev/null || true
    supervisorctl update &>/dev/null || true
  fi
  ok "Horizon 配置已删除"
}

_laravel_refresh_opcache() {
  local domain="$1" cname="$2"
  local site_dir="${WWW_ROOT}/${domain}" tok fname fpath
  info "FrankenPHP reload（${cname}）..."
  docker exec "$cname" "$(_web_bin "$cname")" reload --config /etc/caddy/Caddyfile 2>/dev/null \
    && ok "FrankenPHP 已 reload（${cname}）" \
    || warn "FrankenPHP reload 失败；可手动: docker restart ${cname}"
  if [[ -d "${site_dir}/public" ]] && command -v curl >/dev/null 2>&1; then
    tok="lnmp-$(date +%s)-$$-${RANDOM:-0}"
    fname=".lnmp-opcache-${RANDOM:-0}-$$.php"
    fpath="${site_dir}/public/${fname}"
    if printf '<?php if (($_SERVER["HTTP_X_LNMP_OPCACHE_TOKEN"] ?? "") === "%s") { if (function_exists("opcache_reset")) { opcache_reset(); } echo "ok"; }\n' "$tok" > "$fpath" 2>/dev/null; then
      chmod 644 "$fpath" 2>/dev/null || true
      curl -sk --connect-timeout 2 --max-time 5 -H "X-Lnmp-Opcache-Token: ${tok}" \
        --resolve "${domain}:443:127.0.0.1" "https://${domain}/${fname}" >/dev/null 2>&1 \
        || curl -s --connect-timeout 2 --max-time 5 -H "X-Lnmp-Opcache-Token: ${tok}" \
          --resolve "${domain}:80:127.0.0.1" "http://${domain}/${fname}" >/dev/null 2>&1 \
        || true
      rm -f "$fpath" 2>/dev/null || true
    fi
  fi
}
