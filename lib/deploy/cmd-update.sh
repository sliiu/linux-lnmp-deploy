# shellcheck shell=bash

# ═══════════════════════════════════════════════
#  子命令: update（支持单站点更新、--config-only 轻量刷配置、--all 批量更新）
# ═══════════════════════════════════════════════

_cmd_update_restore_backup() {
  local bak="${_CMD_UPDATE_BAK:-}" site="${_CMD_UPDATE_SITE:-}"
  [[ -n "$bak" && -d "${bak}/site" && -n "$site" ]] || return 0
  warn "更新失败，正在从 ${bak} 恢复站点"
  mkdir -p "$site" || return 1
  if command -v rsync >/dev/null 2>&1; then
    rsync -aI --delete "${bak}/site/" "${site}/" || return 1
  else
    find "$site" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || return 1
    cp -a "${bak}/site/." "${site}/" || return 1
  fi
  ok "已恢复更新前站点文件"
  # 快照已被 chown 给 devops：恢复后必须重建 .env 属组/ACL 与 storage 权限（P2-1）
  local _rst_dom _rst_type _rst_fe=""
  _rst_dom="$(basename "$site")"
  _rst_type="$(_site_type_for_domain "$_rst_dom" 2>/dev/null || true)"
  if [[ "$_rst_type" = "frontend" ]] && declare -F effective_frontend_subdir >/dev/null 2>&1; then
    _rst_fe="$(effective_frontend_subdir "$_rst_dom" 2>/dev/null || true)"
  fi
  if [[ -n "$_rst_type" ]]; then
    fix_site_readable_for_nginx "$_rst_dom" "$_rst_type" "$_rst_fe" \
      || warn "恢复后刷新站点权限失败（${_rst_dom}）"
  fi
  if [[ -f "${bak}/db.sql" ]] && declare -F restore_site_database >/dev/null 2>&1; then
    restore_site_database "$(basename "$site")" "${bak}/db.sql" \
      || warn "更新失败后恢复站点数据库失败"
  fi
}

_trim_site_update_backups() {
  local keep="${2:-10}" base="${DATA_DIR}/backups/${1}"
  [[ -d "$base" ]] || return 0
  local -a dirs=()
  local d total idx
  shopt -s nullglob
  for d in "${base}"/update-*; do
    [[ -d "$d" ]] && dirs+=("$d")
  done
  shopt -u nullglob
  total=${#dirs[@]}
  (( total <= keep )) && return 0
  for ((idx = 0; idx < total - keep; idx++)); do
    rm -rf "${dirs[$idx]}" 2>/dev/null || true
  done
}

_cmd_update_single_site() {
  local target_dom="$1"
  DOMAIN="$target_dom"
  require_domain "$DOMAIN"
  deploy_log_bind_domain "$DOMAIN"

  local site_dir="${WWW_ROOT}/${DOMAIN}"
  local site_type
  site_type="$(_site_type_for_domain "$DOMAIN")"

  if [[ "${CONFIG_ONLY:-0}" -eq 1 ]]; then
    _ops_assert_site_exists "$DOMAIN"
    _cmd_config_apply_locked "$DOMAIN"
    return $?
  fi

  if [[ "$site_type" != "proxy" && ! -d "$site_dir" ]]; then
    menu_fail "站点 ${DOMAIN} 不存在（${site_dir}）" || return 0
  fi

  local _own_upd_lock=0
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]] && declare -F _webhook_acquire_lock >/dev/null 2>&1; then
    _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
    _own_upd_lock=1
  fi

  _CMD_UPDATE_RESTORE=0
  if [[ "${SKIP_PRE_UPDATE_BACKUP:-0}" -ne 1 && "$site_type" != "proxy" && -d "$site_dir" ]]; then
    local _upd_bak
    _upd_bak="${DATA_DIR}/backups/${DOMAIN}/update-$(date +%Y%m%d%H%M%S)"
    mkdir -p "$_upd_bak"
    chmod 700 "${DATA_DIR}/backups" "${DATA_DIR}/backups/${DOMAIN}" "$_upd_bak" 2>/dev/null || true
    if command -v rsync >/dev/null 2>&1; then
      rsync -a --delete "${site_dir}/" "${_upd_bak}/site/" || die "更新前备份失败"
    else
      mkdir -p "${_upd_bak}/site"
      cp -a "${site_dir}/." "${_upd_bak}/site/" || die "更新前备份失败"
    fi
    if [[ "$site_type" = "laravel" ]] && declare -F dump_site_database >/dev/null 2>&1; then
      dump_site_database "$DOMAIN" "${_upd_bak}/db.sql"
    fi
    if declare -F _webhook_chown_devops >/dev/null 2>&1; then
      _webhook_chown_devops "${DATA_DIR}/backups" "${DATA_DIR}/backups/${DOMAIN}"
      _webhook_chown_devops -R "$_upd_bak"
    fi
    info "已备份当前站点到 ${_upd_bak}"
    _CMD_UPDATE_BAK="$_upd_bak"
    _CMD_UPDATE_SITE="$site_dir"
    _CMD_UPDATE_RESTORE=1
    _trim_site_update_backups "$DOMAIN" "${UPDATE_BACKUP_KEEP:-10}"
    if declare -F _webhook_backup_site >/dev/null 2>&1; then
      _webhook_backup_site "$DOMAIN" "pre-update" "update" >/dev/null \
        || warn "未能写入可回退的更新历史，仍保留 ${_upd_bak}"
    fi
  fi

  echo ""
  hr; info "更新站点: ${DOMAIN} (${site_type})"; echo ""

  if [[ "$site_type" != "proxy" ]]; then
    if [[ "${WEBHOOK_ENABLE:-0}" -eq 1 || -n "${WEBHOOK_MODE:-}" ]]; then
      _webhook_configure_site || { [[ "$_own_upd_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"; return 0; }
      if [[ "${WEBHOOK_ONLY:-0}" -eq 1 ]]; then
        _CMD_UPDATE_RESTORE=0
        site_conf_sync "$DOMAIN"
        [[ "$_own_upd_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
        ok "Webhook 配置完成（未执行代码更新）"
        return 0
      fi
    fi
  fi

  if [[ "$site_type" = "laravel" ]]; then
    ensure_php_fpm_slowlog_host_artifacts
    warn_php_fpm_slowlog_compose_missing
    ensure_php_fpm_wave_pool_host_artifacts
    warn_php_fpm_wave_pool_compose_missing
    ensure_mysql_low_memory_host_artifacts
    warn_mysql_low_memory_compose_missing
  fi

  if [[ "$site_type" = "proxy" ]]; then
    :
  elif frontend_release_webhook_site "$DOMAIN" 2>/dev/null; then
    warn "Webhook Release 站点：跳过 git 操作"
  elif [[ "${SKIP_GIT:-0}" -ne 1 && -d "${site_dir}/.git" ]]; then
    if [[ -n "${GIT_REF:-}" ]]; then
      _git_fetch_checkout "${site_dir}" "${GIT_REF}"
    else
      if [[ -z "${GIT_BRANCH:-}" && "${YES:-0}" -ne 1 ]]; then
        prompt "Git 分支（回车=当前分支 pull）" ""
        GIT_BRANCH=$PROMPT_RESULT
      fi
      _git_pull_or_clone "${site_dir}" "" "${GIT_BRANCH:-}"
    fi
    ok "代码已更新"
  else
    warn "未检测到 .git，跳过 git pull（请事先将新版本同步到 ${site_dir}）"
  fi

  if [[ "$site_type" = "laravel" ]]; then
    if [[ "${YES:-0}" -ne 1 ]]; then
      _collect_site_php_version_interactive
    fi
    apply_site_php_version_cli "$DOMAIN"
    ensure_site_php_container "$DOMAIN"

    if [[ ( ${#CUSTOM_ENV[@]} -gt 0 || ${#UNSET_ENV[@]} -gt 0 ) && -f "${site_dir}/.env" ]]; then
      local _uk _ukv _uv
      for _uk in ${UNSET_ENV[@]+"${UNSET_ENV[@]}"}; do
        [[ -n "$_uk" ]] || continue
        env_unset "$_uk" "${site_dir}/.env"
      done
      for _ukv in "${CUSTOM_ENV[@]+"${CUSTOM_ENV[@]}"}"; do
        [[ -n "$_ukv" ]] || continue
        _uk="${_ukv%%=*}"
        _uv="${_ukv#*=}"
        env_set "$_uk" "$_uv" "${site_dir}/.env"
      done
    fi

    persist_site_mercure_config "$DOMAIN"
    if _site_mercure_enabled "$DOMAIN" && [[ -f "${site_dir}/.env" ]]; then
      _laravel_sync_mercure_env "$DOMAIN"
    fi

    info "composer install..."
    local cname; cname="$(_php_container_for_site "$DOMAIN")"
    local _db_conn="mysql"
    if [[ -f "${site_dir}/.env" ]]; then
      _db_conn="$(_env_get_key "${site_dir}/.env" "DB_CONNECTION")"
      [[ -z "$_db_conn" ]] && _db_conn="mysql"
    fi
    ensure_lnmp_php_laravel_extensions "$cname" "$_db_conn"
    ensure_composer_in_lnmp_php "$cname"
    ensure_composer_cache_writable "$cname"
    # vendor/ 属代码树：composer 仍以 devops 执行
    docker_composer_install_devops "$DOMAIN" "$cname" \
      || die "composer install 失败（${DOMAIN}）"
    [[ -f "${site_dir}/vendor/autoload.php" ]] || die "composer install 后仍缺少 ${site_dir}/vendor/autoload.php"

    # ACL 按 setfacl 真实结果判断，失败自动回退（P1-5）；运行期 artisan（33:33）之前保证可读可写
    _laravel_apply_storage_perms "$site_dir"
    fix_site_readable_for_nginx "$DOMAIN" "laravel" ""

    if [[ -z "${RUN_MIGRATE}" ]]; then
      if [[ "${YES:-0}" -eq 1 ]]; then
        RUN_MIGRATE=y
      else
        confirm "执行 migrate？" "y" && RUN_MIGRATE=y || RUN_MIGRATE=n
      fi
    fi
    if [[ "$RUN_MIGRATE" = "y" ]]; then
      info "artisan migrate..."
      docker_php_artisan "$DOMAIN" migrate --force || die "artisan migrate 失败（${DOMAIN}）"
    else
      info "跳过 migrate（--run-migrate=n）"
    fi

    local _lv; _lv="$(_laravel_min_for_site "$DOMAIN")"
    if _lv_supports_optimize "$_lv"; then
      info "artisan optimize..."
      docker_php_artisan "$DOMAIN" optimize:clear 2>/dev/null || true
      docker_php_artisan "$DOMAIN" optimize || die "artisan optimize 失败（${DOMAIN}）"
      [[ -f "${WWW_ROOT}/${DOMAIN}/bootstrap/cache/config.php" ]] || die "optimize 后缺少 bootstrap/cache/config.php"
    else
      info "跳过 artisan optimize（Laravel ${_lv:-未知} < 5.7 不支持）"
      docker_php_artisan "$DOMAIN" cache:clear 2>/dev/null || true
      docker_php_artisan "$DOMAIN" config:cache || die "config:cache 失败（${DOMAIN}）"
      docker_php_artisan "$DOMAIN" route:cache 2>/dev/null || true
    fi
    fix_site_readable_for_nginx "$DOMAIN" "laravel" ""

    local sup_conf=""
    sup_conf=$(horizon_supervisor_conf_path "$DOMAIN") || true
    if [[ -n "$sup_conf" && ( "${NEED_HORIZON_CLI:-0}" -ne 1 || "${NEED_HORIZON}" != "n" ) ]]; then
      info "优雅通知 Horizon worker 退出（horizon:terminate）..."
      docker_php_artisan "$DOMAIN" horizon:terminate 2>/dev/null || true
    fi

    if [[ "${ADD_CRONTAB_CLI:-0}" -eq 1 ]]; then
      if [[ "${ADD_CRONTAB}" = "y" ]]; then
        setup_crontab "$DOMAIN"
      else
        remove_site_crontab "$DOMAIN"
      fi
    elif site_has_crontab "$DOMAIN"; then
      setup_crontab "$DOMAIN"
    fi

    if [[ "${NEED_HORIZON_CLI:-0}" -eq 1 ]]; then
      if [[ "${NEED_HORIZON}" = "y" ]]; then
        setup_horizon "$DOMAIN"
      else
        remove_site_horizon "$DOMAIN"
      fi
    elif [[ -n "$sup_conf" ]]; then
      setup_horizon "$DOMAIN"
    fi

    interactive_sse_prefixes_maybe_for_update "$DOMAIN"
    apply_site_sse_prefixes_cli "$DOMAIN"
    gen_nginx_laravel "$DOMAIN"
    _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已 reload（与模板同步）"
    _laravel_refresh_opcache "$DOMAIN" "$cname"
  elif [[ "$site_type" = "pm2" ]]; then
    apply_site_pm2_port_cli "$DOMAIN"
    apply_site_pm2_cmd_cli "$DOMAIN"
    apply_site_pm2_build_cli "$DOMAIN"
    if _pm2_site_has_launchable_code "$DOMAIN"; then
      reload_pm2_site "$DOMAIN"
    elif frontend_release_webhook_site "$DOMAIN" 2>/dev/null; then
      _pm2_apply_custom_env "$DOMAIN"
      warn "待 gateway-release webhook 推送产物后再启动 PM2"
    else
      _pm2_apply_custom_env "$DOMAIN"
      warn "站点目录尚无 package.json / ecosystem 配置，跳过 PM2"
    fi
    gen_nginx_pm2 "$DOMAIN"
    _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已 reload"
  elif [[ "$site_type" = "spring" ]]; then
    reload_spring_site "$DOMAIN"
    gen_nginx_spring "$DOMAIN"
    _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已 reload"
  elif [[ "$site_type" = "proxy" ]]; then
    if [[ "${SITE_PROXY_PASS_CLI:-0}" -ne 1 && "${YES:-0}" -ne 1 ]]; then
      prompt "反代上游" "$(proxy_pass_for_site "$DOMAIN")"
      # shellcheck disable=SC2034
      SITE_PROXY_PASS=$PROMPT_RESULT
      SITE_PROXY_PASS_CLI=1
    fi
    apply_site_proxy_pass_cli "$DOMAIN"
    gen_nginx_proxy "$DOMAIN"
    _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已 reload（→ $(proxy_pass_for_site "$DOMAIN")）"
  else
    if frontend_release_webhook_site "$DOMAIN" 2>/dev/null; then
      rm -f "$(site_frontend_root_file "$DOMAIN")" 2>/dev/null || true
      warn "Webhook Release 站点：请通过 Release 推送更新（update 不拉代码）"
      gen_nginx_frontend "$DOMAIN" ""
      fix_site_readable_for_nginx "$DOMAIN" "frontend" ""
    else
      local _feu _dist_u="${WWW_ROOT}/${DOMAIN}"
      apply_site_frontend_build_cli "$DOMAIN"
      run_frontend_build_if_enabled "$DOMAIN"
      apply_site_frontend_root_cli "$DOMAIN"
      _feu=$(effective_frontend_subdir "$DOMAIN")
      [[ -n "$_feu" ]] && _dist_u="${_dist_u}/${_feu}"
      if [[ -d "$_dist_u" ]] && [[ -n "$(ls -A "$_dist_u" 2>/dev/null)" ]]; then
        ok "构建产物就绪: ${_dist_u}"
      else
        warn "构建目录 ${_dist_u} 不存在或为空，请手动执行构建后 reload"
      fi
      gen_nginx_frontend "$DOMAIN" "$_feu"
      fix_site_readable_for_nginx "$DOMAIN" "frontend" "$_feu"
    fi
    _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已 reload"
  fi

  if [[ "${PRUNE_IMAGES:-0}" = "1" ]]; then
    info "清理 Docker 悬空镜像..."
    docker image prune -f >/dev/null 2>&1 && ok "Docker 悬空镜像已清理" || true
  fi

  site_conf_sync "$DOMAIN"

  echo ""
  _CMD_UPDATE_RESTORE=0
  [[ "$_own_upd_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
  ok "站点 ${DOMAIN} 更新完成"
}

cmd_update() {
  if [[ "${STATUS_ALL:-0}" -eq 1 && -z "${DOMAIN:-}" ]]; then
    local -a doms=()
    local d ok_cnt=0 fail_cnt=0
    while IFS= read -r d; do
      [[ -n "$d" ]] || continue
      _is_standalone_webhook_caddy "$d" && continue
      doms+=("$d")
    done < <(_list_deployed_domains)
    if [[ ${#doms[@]} -eq 0 ]]; then
      info "当前无已部署站点"
      return 0
    fi
    if [[ "${YES:-0}" -ne 1 ]]; then
      local mode_label="代码与配置全量更新"
      [[ "${CONFIG_ONLY:-0}" -eq 1 ]] && mode_label="仅刷新配置与 Caddy (--config-only)"
      confirm "确认批量更新全部 ${#doms[@]} 个站点（${mode_label}）？" "y" || { info "已取消"; return 0; }
    fi
    for d in "${doms[@]}"; do
      _run_errexit_tx _cmd_update_single_site "$d"
      if [[ "${_ERREXIT_TX_RC:-0}" -eq 0 ]]; then
        ok_cnt=$((ok_cnt + 1))
      else
        fail_cnt=$((fail_cnt + 1))
        warn "站点 ${d} 更新失败 (exit=${_ERREXIT_TX_RC})"
      fi
    done
    deploy_log_init ""
    echo ""
    hr
    info "批量更新汇总: 成功 ${ok_cnt} | 失败 ${fail_cnt}（共 ${#doms[@]} 个站点）"
    hr
    [[ "$fail_cnt" -eq 0 ]] || return 1
    return 0
  fi

  prompt_pick_domain "选择要更新的站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  _cmd_update_single_site "$DOMAIN"
}
