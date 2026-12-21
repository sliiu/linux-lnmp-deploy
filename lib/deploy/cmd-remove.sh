# shellcheck shell=bash

cmd_remove() {
  prompt_pick_domain "选择要移除的站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"

  echo ""
  hr; info "移除站点: ${DOMAIN}"; echo ""

  [[ "${YES:-0}" -eq 0 ]] && ! confirm "确认移除 ${DOMAIN} 的站点配置？数据库和代码目录会另行确认" "n" && { info "已取消"; return; }

  local _own_rm_lock=0
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]] && declare -F _webhook_acquire_lock >/dev/null 2>&1; then
    _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
    _own_rm_lock=1
  fi

  if declare -F _webhook_load_listener_env >/dev/null 2>&1; then
    _webhook_load_listener_env
    if [[ "${WEBHOOK_PUBLIC_MODE:-}" = "nginx" && "${WEBHOOK_PROXY_DOMAIN:-}" = "$DOMAIN" ]]; then
      warn "注意: ${DOMAIN} 当前被配置为 Webhook 公网反代域名，移除后需重新执行 webhook setup 指定新域名"
    fi
  fi

  stop_spring_site "$DOMAIN"
  stop_pm2_site "$DOMAIN"

  local _hz=0 d ext
  for d in /etc/supervisord.d /etc/supervisor/conf.d; do
    for ext in conf ini; do
      [[ -f "${d}/${DOMAIN}-horizon.${ext}" ]] && _hz=1 && break 2
    done
  done
  if [[ $_hz -eq 1 ]]; then
    if [[ -d "${WWW_ROOT}/${DOMAIN}" ]] && container_ok "$(_php_container_for_site "$DOMAIN")"; then
      docker_php_artisan "$DOMAIN" horizon:terminate &>/dev/null || true
    fi
    for d in /etc/supervisord.d /etc/supervisor/conf.d; do
      rm -f "${d}/${DOMAIN}-horizon.conf" "${d}/${DOMAIN}-horizon.ini"
    done
    if supervisord_ready; then
      supervisorctl stop "laravel-horizon-${DOMAIN}" &>/dev/null || true
      supervisorctl remove "laravel-horizon-${DOMAIN}" &>/dev/null || true
      supervisorctl reread &>/dev/null || true
      supervisorctl update &>/dev/null || true
    fi
    ok "Horizon 配置已删除"
  fi

  rm -f "${NGINX_CONF}/${DOMAIN}.sse-prefixes" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.php-version" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.site-type" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.frontend-root" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.git-branch" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.pm2-port" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.pm2-cmd" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-port" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-jar" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-build" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-profiles" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-java-opts" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.spring-env" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.proxy-pass" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.webhook" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.maintenance" 2>/dev/null || true
  rm -f "$(site_caddy_file "$DOMAIN")" "$(site_security_file "$DOMAIN")" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.conf" 2>/dev/null || true
  rm -f "${NGINX_CONF}/${DOMAIN}.tls-mode" 2>/dev/null || true
  container_ok "$(_web_container)" && caddy_reload 2>/dev/null || true
  ok "Caddy 站点配置已删除"

  if [[ -d "${SSL_DIR}/${DOMAIN}" ]]; then
    rm -rf "${SSL_DIR:?}/${DOMAIN:?}"
    ok "SSL 证书已删除"
  fi

  local existing _cron_log _art filtered
  existing=$(_devops_crontab -l 2>/dev/null || true)
  _cron_log="${WWW_ROOT}/${DOMAIN}/storage/logs/cron.log"
  _art="${CONTAINER_WWW}/${DOMAIN}/artisan"
  if _cron_text_has_site "$existing" "$DOMAIN" "$_cron_log" "$_art"; then
    filtered="$(_cron_text_without_site "$existing" "$DOMAIN" "$_cron_log" "$_art")"
    { printf '%s\n' "$filtered" | grep -v '^$' || true; } | _devops_crontab -
    ok "Crontab 已清理"
  fi

  local _did_drop_db=0 _did_purge_code=0
  if [[ "${DROP_DB:-0}" -eq 1 ]]; then
    drop_site_database "$DOMAIN"
    _did_drop_db=1
  elif [[ "${YES:-0}" -eq 0 ]] && confirm "同时删除该站点数据库？" "n"; then
    drop_site_database "$DOMAIN"
    _did_drop_db=1
  else
    info "保留站点数据库（如需删除请加 --drop-db）"
  fi

  if [[ -d "${WWW_ROOT}/${DOMAIN}" ]]; then
    if [[ "${PURGE_CODE:-0}" -eq 1 ]]; then
      rm -rf "${WWW_ROOT:?}/${DOMAIN:?}"
      _did_purge_code=1
      ok "代码目录已删除"
    elif [[ "${YES:-0}" -eq 0 ]] && confirm "删除代码目录 ${WWW_ROOT}/${DOMAIN}？" "n"; then
      rm -rf "${WWW_ROOT:?}/${DOMAIN:?}"
      _did_purge_code=1
      ok "代码目录已删除"
    else
      info "保留代码目录 ${WWW_ROOT}/${DOMAIN}（如需删除请加 --purge-code）"
    fi
  else
    _did_purge_code=1
  fi

  if [[ -d "${DATA_DIR}/webhook/${DOMAIN}" ]]; then
    rm -rf "${DATA_DIR:?}/webhook/${DOMAIN:?}"
    ok "Webhook 目录已删除"
  fi

  # 删除站点专属日志目录前必须先切回全局日志，否则后续 ok/info 写已删除父目录会在 set -e 下立即崩溃
  local _log_slug
  _log_slug="$(_deploy_log_safe_slug "$DOMAIN")"
  deploy_log_init ""
  if [[ -d "${DATA_DIR}/logs/${DOMAIN}" ]]; then
    rm -rf "${DATA_DIR:?}/logs/${DOMAIN:?}"
    ok "部署日志已删除"
  elif [[ -n "$_log_slug" && "$_log_slug" != "_global" && -d "${DATA_DIR}/logs/${_log_slug}" ]]; then
    rm -rf "${DATA_DIR:?}/logs/${_log_slug:?}"
    ok "部署日志已删除"
  fi

  if [[ "$_own_rm_lock" -eq 1 ]]; then
    _webhook_release_lock "$DOMAIN"
  fi

  if [[ "$_did_purge_code" -eq 1 && "$_did_drop_db" -eq 1 ]]; then
    if [[ -d "${DATA_DIR}/deploy-history/${DOMAIN}" ]]; then
      rm -rf "${DATA_DIR:?}/deploy-history/${DOMAIN:?}"
      ok "Webhook 历史已删除"
    fi
    if [[ -d "${DATA_DIR}/backups/${DOMAIN}" ]]; then
      rm -rf "${DATA_DIR:?}/backups/${DOMAIN:?}"
      ok "站点备份已删除"
    fi
  else
    if [[ -d "${DATA_DIR}/deploy-history/${DOMAIN}" || -d "${DATA_DIR}/backups/${DOMAIN}" ]]; then
      info "已保留站点备份与部署历史（因保留了数据库或代码目录）"
    fi
  fi

  echo ""
  ok "站点 ${DOMAIN} 已移除"
}

