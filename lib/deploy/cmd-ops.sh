# shellcheck shell=bash

_ops_require_or_pick_domain() {
  local title="$1"
  if [[ -z "${DOMAIN:-}" ]]; then
    if [[ "${YES:-0}" -eq 1 ]] || ! interactive_tty_ok; then
      die "请通过 --domain=<域名> 指定目标站点"
    fi
    prompt_pick_domain "$title"
  fi
  [[ -n "${DOMAIN:-}" ]] || { menu_fail "域名不能为空" || return 1; }
  require_domain "$DOMAIN"
}

_ops_assert_site_exists() {
  local dom="$1"
  if [[ ! -d "${WWW_ROOT}/${dom}" && ! -f "$(site_caddy_file "$dom")" && ! -f "$(site_type_file "$dom")" && ! -f "${NGINX_CONF}/${dom}.conf" ]]; then
    die "站点 ${dom} 不存在"
  fi
}

# ═══════════════════════════════════════════════
#  子命令: backup
# ═══════════════════════════════════════════════
cmd_backup() {
  _ops_require_or_pick_domain "选择要备份的站点" || return 0
  local site_dir="${WWW_ROOT}/${DOMAIN}"
  [[ -d "$site_dir" ]] || die "站点 ${DOMAIN} 代码目录不存在: ${site_dir}"

  local note="${BACKUP_NOTE:-}"
  if [[ -z "$note" && "${YES:-0}" -ne 1 ]] && interactive_tty_ok; then
    prompt "备份备注说明（记入 history.tsv）" "manual"
    note="$PROMPT_RESULT"
  fi
  note="${note:-manual}"
  [[ "$note" != *$'\n'* && "$note" != *$'\r'* && "$note" != *'|'* ]] \
    || die "无效备份备注：不能包含换行符或管道符 |"

  local own_lock=0
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]]; then
    _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
    own_lock=1
  fi

  local bid="" idx=0 rc=0
  bid="$(_webhook_backup_site "$DOMAIN" "manual" "$note")" || rc=$?
  if [[ "$rc" -ne 0 || -z "$bid" ]]; then
    [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
    die "站点 ${DOMAIN} 手动备份失败"
  fi
  idx="$(_webhook_history_count "$DOMAIN")"
  [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"

  echo ""
  hr
  ok "站点备份已创建: ${DOMAIN}"
  info "备份序号: #${idx}（备注: ${note}）"
  info "快照路径: ${bid}"
  info "一键恢复: $0 rollback --domain=${DOMAIN} --rollback-index=${idx}"
  hr
}

# ═══════════════════════════════════════════════
#  子命令: logs
# ═══════════════════════════════════════════════
_logs_newest_files_in_dir() {
  local dir="$1" pattern="${2:-*.log}" max_files="${3:-2}"
  [[ -d "$dir" ]] || return 0
  local -a matched=()
  local f
  shopt -s nullglob
  # shellcheck disable=SC2206
  matched=( "$dir"/$pattern )
  shopt -u nullglob
  [[ ${#matched[@]} -gt 0 ]] || return 0
  # shellcheck disable=SC2012
  ls -1t "${matched[@]}" 2>/dev/null | head -n "$max_files" || true
}

_logs_print_file_tail() {
  local label="$1" file="$2" lines="$3"
  [[ -f "$file" ]] || return 1
  info "── ${label}: ${file}（最近 ${lines} 行）──"
  tail -n "$lines" "$file" 2>/dev/null | sed 's/^/  /' || true
  echo ""
  return 0
}

cmd_logs() {
  _ops_require_or_pick_domain "选择要查看日志的站点" || return 0
  local src="${LOG_SOURCE:-all}"
  local lines="${LOG_LINES:-100}"
  local follow="${LOG_FOLLOW:-0}"

  _validate_log_source "$src" || die "无效 --source: ${src}（可选: all|deploy|caddy|app|webhook）"
  _validate_positive_int "$lines" || die "无效 --lines: ${lines}（须为正整数）"

  if [[ ! -d "${WWW_ROOT}/${DOMAIN}" && ! -f "$(site_caddy_file "$DOMAIN")" \
    && ! -d "${DATA_DIR}/logs/${DOMAIN}" && ! -d "${DATA_DIR}/webhook/logs/${DOMAIN}" ]]; then
    die "站点 ${DOMAIN} 不存在"
  fi

  local site_type slug
  site_type="$(_site_type_for_domain "$DOMAIN")"
  slug="$(_deploy_log_safe_slug "$DOMAIN")"
  local -a follow_files=()
  local f shown_any=0

  echo ""
  hr
  info "站点聚合日志: ${DOMAIN}（类型: ${site_type} | 来源: ${src} | 行数: ${lines}）"
  hr
  echo ""

  if [[ "$src" = "all" || "$src" = "deploy" ]]; then
    local shown_deploy=0
    local -a ddirs=("${DATA_DIR}/logs/${DOMAIN}")
    [[ "$slug" != "$DOMAIN" ]] && ddirs+=("${DATA_DIR}/logs/${slug}")
    ddirs+=("${DATA_DIR}/webhook/logs/${DOMAIN}")
    local ddir
    for ddir in "${ddirs[@]}"; do
      while IFS= read -r f; do
        [[ -n "$f" && -f "$f" ]] || continue
        _logs_print_file_tail "部署日志 [deploy]" "$f" "$lines"
        follow_files+=("$f")
        shown_deploy=1
        shown_any=1
      done < <(_logs_newest_files_in_dir "$ddir" "*.log" 2)
    done
    if [[ "$shown_deploy" -eq 0 && "$src" = "deploy" ]]; then
      info "[deploy] 暂无站点部署日志文件（${DATA_DIR}/logs/${DOMAIN}）"
      echo ""
    fi
  fi

  if [[ "$src" = "all" || "$src" = "caddy" ]]; then
    local shown_caddy=0 cfile
    for cfile in \
      "${DATA_DIR}/logs/caddy/${DOMAIN}.log" \
      "${DATA_DIR}/logs/caddy/${DOMAIN}.access.log" \
      "${DATA_DIR}/logs/caddy/${DOMAIN}.error.log" \
      "${DATA_DIR}/caddy/logs/${DOMAIN}.log"; do
      if [[ -f "$cfile" ]]; then
        _logs_print_file_tail "网关日志 [caddy]" "$cfile" "$lines"
        follow_files+=("$cfile")
        shown_caddy=1
        shown_any=1
      fi
    done
    for cfile in "${DATA_DIR}/logs/caddy/access.log" "${DATA_DIR}/logs/caddy/caddy.log"; do
      if [[ -f "$cfile" ]]; then
        info "── 网关日志 [caddy 过滤 ${DOMAIN}]: ${cfile} ──"
        grep -F -- "$DOMAIN" "$cfile" 2>/dev/null | tail -n "$lines" | sed 's/^/  /' || true
        echo ""
        follow_files+=("$cfile")
        shown_caddy=1
        shown_any=1
      fi
    done
    local web_c
    web_c="$(_web_container)"
    if container_ok "$web_c"; then
      info "── 网关容器日志 [caddy: ${web_c}] ──"
      local c_out=""
      c_out="$(docker logs --tail "$((lines * 3))" "$web_c" 2>&1 | grep -F -- "$DOMAIN" | tail -n "$lines" || true)"
      if [[ -n "$c_out" ]]; then
        printf '%s\n' "$c_out" | sed 's/^/  /'
      else
        docker logs --tail "$lines" "$web_c" 2>&1 | sed 's/^/  /' || true
      fi
      echo ""
      shown_caddy=1
      shown_any=1
    fi
    if [[ "$shown_caddy" -eq 0 && "$src" = "caddy" ]]; then
      info "[caddy] 未发现宿主机 Caddy 日志文件且 Web 容器未运行"
      echo ""
    fi
  fi

  if [[ "$src" = "all" || "$src" = "app" ]]; then
    local site_dir="${WWW_ROOT}/${DOMAIN}" shown_app=0
    case "$site_type" in
      laravel)
        while IFS= read -r f; do
          [[ -n "$f" && -f "$f" ]] || continue
          _logs_print_file_tail "Laravel 应用日志 [app]" "$f" "$lines"
          follow_files+=("$f")
          shown_app=1
          shown_any=1
        done < <(_logs_newest_files_in_dir "${site_dir}/storage/logs" "laravel*.log" 2)
        if [[ -f "${site_dir}/storage/logs/horizon.log" ]]; then
          _logs_print_file_tail "Laravel Horizon 日志 [app]" "${site_dir}/storage/logs/horizon.log" "$lines"
          follow_files+=("${site_dir}/storage/logs/horizon.log")
          shown_app=1
          shown_any=1
        fi
        if [[ -f "${site_dir}/storage/logs/cron.log" ]]; then
          _logs_print_file_tail "Laravel Cron 日志 [app]" "${site_dir}/storage/logs/cron.log" "$lines"
          follow_files+=("${site_dir}/storage/logs/cron.log")
          shown_app=1
          shown_any=1
        fi
        ;;
      pm2)
        local app dhome=""
        app="$(pm2_app_name "$DOMAIN")"
        dhome="$(_lookup_user_home "${DEVOPS_USER:-devops}" 2>/dev/null || _devops_home 2>/dev/null || true)"
        if [[ -n "$dhome" && -d "${dhome}/.pm2/logs" ]]; then
          local pf
          for pf in "${dhome}/.pm2/logs/${app}-out.log" "${dhome}/.pm2/logs/${app}-error.log"; do
            if [[ -f "$pf" ]]; then
              _logs_print_file_tail "PM2 日志 [app: ${app}]" "$pf" "$lines"
              follow_files+=("$pf")
              shown_app=1
              shown_any=1
            fi
          done
        fi
        while IFS= read -r f; do
          [[ -n "$f" && -f "$f" ]] || continue
          _logs_print_file_tail "Node 站点日志 [app]" "$f" "$lines"
          follow_files+=("$f")
          shown_app=1
          shown_any=1
        done < <(_logs_newest_files_in_dir "${site_dir}/logs" "*.log" 2)
        if [[ "$shown_app" -eq 0 ]] && _pm2_devops_bash_c "command -v pm2 >/dev/null 2>&1" 2>/dev/null; then
          info "── PM2 实时缓冲区 [app: ${app}] ──"
          _pm2_devops_bash_c "pm2 logs --nostream --lines ${lines} $(_shell_quote "$app") 2>&1" | sed 's/^/  /' || true
          echo ""
          shown_app=1
          shown_any=1
        fi
        ;;
      spring)
        local scname
        scname="$(spring_container_name "$DOMAIN")"
        while IFS= read -r f; do
          [[ -n "$f" && -f "$f" ]] || continue
          _logs_print_file_tail "Spring 应用日志 [app]" "$f" "$lines"
          follow_files+=("$f")
          shown_app=1
          shown_any=1
        done < <(_logs_newest_files_in_dir "${site_dir}/.lnmp-spring-data/logs" "*.log" 2)
        if docker inspect "$scname" >/dev/null 2>&1; then
          info "── Spring 容器日志 [app: ${scname}]（最近 ${lines} 行）──"
          docker logs --tail "$lines" "$scname" 2>&1 | sed 's/^/  /' || true
          echo ""
          shown_app=1
          shown_any=1
        fi
        ;;
      *)
        while IFS= read -r f; do
          [[ -n "$f" && -f "$f" ]] || continue
          _logs_print_file_tail "站点日志 [app]" "$f" "$lines"
          follow_files+=("$f")
          shown_app=1
          shown_any=1
        done < <(_logs_newest_files_in_dir "${site_dir}/logs" "*.log" 2)
        if [[ "$shown_app" -eq 0 && "$src" = "app" ]]; then
          info "[app] ${site_type} 类型站点无独立应用进程日志，请查看 --source=caddy 或 --source=deploy"
          echo ""
        fi
        ;;
    esac
    if [[ "$shown_app" -eq 0 && "$src" = "app" && "$site_type" != "frontend" && "$site_type" != "proxy" ]]; then
      info "[app] 暂无应用日志输出"
      echo ""
    fi
  fi

  if [[ "$src" = "all" || "$src" = "webhook" ]]; then
    local hf shown_wh=0
    hf="$(_webhook_history_file "$DOMAIN")"
    if [[ -f "$hf" ]]; then
      _logs_print_file_tail "部署与备份历史 [webhook: history.tsv]" "$hf" "$lines"
      shown_wh=1
      shown_any=1
    fi
    while IFS= read -r f; do
      [[ -n "$f" && -f "$f" ]] || continue
      _logs_print_file_tail "Webhook 全局处理日志 [webhook]" "$f" "$lines"
      follow_files+=("$f")
      shown_wh=1
      shown_any=1
    done < <(_logs_newest_files_in_dir "${DATA_DIR}/webhook/logs/_global" "*.log" 1)
    if command -v journalctl >/dev/null 2>&1; then
      local jout=""
      jout="$(journalctl -u lnmp-deploy-webhook -n "$lines" --no-pager 2>/dev/null || true)"
      if [[ -n "$jout" ]]; then
        info "── systemd 服务日志 [webhook: lnmp-deploy-webhook] ──"
        printf '%s\n' "$jout" | sed 's/^/  /'
        echo ""
        shown_wh=1
        shown_any=1
      fi
    fi
    if [[ "$shown_wh" -eq 0 && "$src" = "webhook" ]]; then
      info "[webhook] 暂无部署历史或 lnmp-deploy-webhook 服务日志"
      echo ""
    fi
  fi

  if [[ "$shown_any" -eq 0 ]]; then
    info "当前站点暂无匹配日志输出"
  fi

  if [[ "$follow" -eq 1 ]]; then
    if [[ "$src" = "app" && "$site_type" = "spring" ]] && docker inspect "$(spring_container_name "$DOMAIN")" >/dev/null 2>&1; then
      info "实时追踪 Spring 容器日志: $(spring_container_name "$DOMAIN")（Ctrl+C 退出）..."
      docker logs -f --tail "$lines" "$(spring_container_name "$DOMAIN")"
      return 0
    fi
    if [[ "$src" = "caddy" && ${#follow_files[@]} -eq 0 ]] && container_ok "$(_web_container)"; then
      info "实时追踪 Web 容器日志: $(_web_container)（Ctrl+C 退出）..."
      docker logs -f --tail "$lines" "$(_web_container)"
      return 0
    fi
    if [[ "$src" = "webhook" && ${#follow_files[@]} -eq 0 ]] && command -v journalctl >/dev/null 2>&1; then
      info "实时追踪 lnmp-deploy-webhook 服务日志（Ctrl+C 退出）..."
      journalctl -u lnmp-deploy-webhook -n "$lines" -f
      return 0
    fi
    if [[ "$src" = "app" && "$site_type" = "pm2" && ${#follow_files[@]} -eq 0 ]] \
      && _pm2_devops_bash_c "command -v pm2 >/dev/null 2>&1" 2>/dev/null; then
      local papp
      papp="$(pm2_app_name "$DOMAIN")"
      info "实时追踪 PM2 日志: ${papp}（Ctrl+C 退出）..."
      _pm2_devops_bash_c "pm2 logs --lines ${lines} $(_shell_quote "$papp")"
      return 0
    fi
    if [[ ${#follow_files[@]} -gt 0 ]]; then
      local -a uniq_files=()
      local seen_f="|" uf
      for uf in "${follow_files[@]}"; do
        [[ "$seen_f" == *"|${uf}|"* ]] && continue
        seen_f+="${uf}|"
        uniq_files+=("$uf")
      done
      info "实时追踪日志文件（Ctrl+C 退出）: ${uniq_files[*]}"
      tail -n "$lines" -f "${uniq_files[@]}"
    else
      warn "未找到可实时追踪的日志文件流"
    fi
  fi
}

# ═══════════════════════════════════════════════
#  子命令: restart
# ═══════════════════════════════════════════════
_restart_reload_caddy_strict() {
  local domain="$1" web_c
  web_c="$(_web_container)"
  container_ok "$web_c" || die "Web 容器 ${web_c} 未运行"
  caddy_validate "$web_c" || die "Caddy 配置校验失败（${domain}）"
  caddy_reload "$web_c" || die "Caddy 重载失败（${domain}）"
  ok "Caddy 已校验并重载（${web_c}）"
}

_restart_site_tx() {
  local domain="$1" site_type site_dir
  site_type="$(_site_type_for_domain "$domain")"
  site_dir="${WWW_ROOT}/${domain}"

  echo ""
  hr
  info "重启站点运行时: ${domain}（类型: ${site_type}）"
  hr
  echo ""

  case "$site_type" in
    laravel)
      local cname sup_conf=""
      cname="$(_php_container_for_site "$domain")"
      container_ok "$cname" || die "PHP 容器 ${cname} 未运行"
      sup_conf="$(horizon_supervisor_conf_path "$domain" 2>/dev/null || true)"
      if [[ -n "$sup_conf" ]]; then
        info "通知 Horizon 优雅退出并重载守护进程..."
        docker_php_artisan "$domain" horizon:terminate >/dev/null 2>&1 || warn "artisan horizon:terminate 返回非零，继续重载 supervisor"
        if [[ "$(id -u)" -ne 0 ]]; then
          if supervisord_ready; then
            sudo -n /usr/local/libexec/lnmp-horizon reload "$domain" || die "Horizon supervisor 重载失败（${domain}）"
            ok "Horizon 已重载"
          fi
        elif supervisord_ready; then
          supervisorctl reread >/dev/null 2>&1 || true
          supervisorctl update >/dev/null 2>&1 || true
          supervisorctl restart "laravel-horizon-${domain}" >/dev/null \
            || supervisorctl start "laravel-horizon-${domain}" >/dev/null \
            || die "Horizon supervisor 重启失败（laravel-horizon-${domain}）"
          ok "Horizon 已重启（laravel-horizon-${domain}）"
        fi
      fi
      caddy_validate "$cname" || die "FrankenPHP/Caddy 配置校验失败（${cname}）"
      caddy_reload "$cname" || die "FrankenPHP/Caddy 重载失败（${cname}）"
      ok "FrankenPHP 已重载（${cname}）"
      local web_c
      web_c="$(_web_container)"
      if [[ "$web_c" != "$cname" ]] && container_ok "$web_c"; then
        caddy_validate "$web_c" || die "Caddy 配置校验失败（${web_c}）"
        caddy_reload "$web_c" || die "Caddy 重载失败（${web_c}）"
        ok "Caddy 已重载（${web_c}）"
      fi
      if [[ -d "${site_dir}/public" ]] && command -v curl >/dev/null 2>&1; then
        local tok fname fpath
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
      ;;
    pm2)
      local app port env_prefix cmd
      port="$(pm2_port_for_site "$domain" || true)"
      [[ -n "$port" ]] || die "缺少 ${NGINX_CONF}/${domain}.pm2-port"
      app="$(pm2_app_name "$domain")"
      env_prefix="$(_pm2_env_prefix "$port")"
      _pm2_drop_legacy_fallback "$domain" "$app"
      if _pm2_devops_bash_c "pm2 describe $(_shell_quote "$app") &>/dev/null"; then
        info "重载 PM2 进程 ${app}..."
        _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} pm2 reload $(_shell_quote "$app") --update-env" \
          || _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} pm2 restart $(_shell_quote "$app") --update-env" \
          || die "PM2 重启失败: ${app}"
      else
        cmd="$(pm2_start_cmd_for_site "$domain")" || die "无法推断 PM2 启动命令（${domain}）"
        info "启动 PM2 进程 ${app}..."
        _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} ${cmd}" \
          || die "PM2 启动失败: ${app}"
      fi
      _pm2_wait_app_online "$app" "${PM2_WAIT_MAX:-15}"
      _pm2_devops_bash_c "pm2 save" || die "PM2 save 失败"
      ok "PM2 进程在线: ${app}"
      _restart_reload_caddy_strict "$domain"
      ;;
    spring)
      local scname sport
      scname="$(spring_container_name "$domain")"
      sport="$(spring_listen_port "$domain")"
      docker inspect "$scname" >/dev/null 2>&1 || die "Spring 容器 ${scname} 不存在"
      _spring_refuse_foreign_container "$scname" "$domain"
      info "重启 Spring 容器 ${scname}..."
      docker restart "$scname" >/dev/null || die "重启 Spring 容器失败: ${scname}"
      _spring_wait_ready "$scname" "${SPRING_WAIT_MAX:-45}" "$sport"
      ok "Spring 容器已就绪: ${scname}"
      _restart_reload_caddy_strict "$domain"
      ;;
    frontend|proxy|webhook)
      _restart_reload_caddy_strict "$domain"
      ;;
    *)
      die "不支持重启的站点类型: ${site_type}"
      ;;
  esac

  echo ""
  ok "站点 ${domain} 重启完成"
}

cmd_restart() {
  _ops_require_or_pick_domain "选择要重启的站点" || return 0
  _ops_assert_site_exists "$DOMAIN"

  local own_lock=0
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]]; then
    _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
    own_lock=1
  fi

  _run_errexit_tx _restart_site_tx "$DOMAIN"
  local rc="${_ERREXIT_TX_RC:-0}"
  [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
  return "$rc"
}

# ═══════════════════════════════════════════════
#  子命令: maintenance
# ═══════════════════════════════════════════════
_maintenance_validate_and_reload() {
  wait_container_running "$(_web_container)" 45 && caddy_validate && caddy_reload
}

_maintenance_rollback_all() {
  local domain="$1" had_prev_mf="$2" prev_mf_content="$3" mf
  mf="$(site_maintenance_file "$domain")"
  _caddy_backup_rollback "$domain"
  if [[ "$had_prev_mf" -eq 1 ]]; then
    _write_site_meta_atomic "$mf" "$prev_mf_content" 664
  else
    rm -f "$mf" 2>/dev/null || true
  fi
}

cmd_maintenance() {
  local action=""
  local -a passthrough=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      on|off|status)
        [[ -z "$action" ]] || die "重复指定维护模式操作: $1"
        action="$1"
        shift
        ;;
      *)
        if _parse_flag_needs_value "$1" && [[ $# -ge 2 ]]; then
          passthrough+=("$1" "$2")
          shift 2
        elif [[ "$1" = "--note" || "$1" = "--source" || "$1" = "--lines" ]] && [[ $# -ge 2 ]]; then
          passthrough+=("$1" "$2")
          shift 2
        else
          passthrough+=("$1")
          shift
        fi
        ;;
    esac
  done

  if [[ ${#passthrough[@]} -gt 0 ]]; then
    parse_args "${passthrough[@]}"
  fi

  _ops_require_or_pick_domain "选择要管理维护模式的站点" || return 0
  _ops_assert_site_exists "$DOMAIN"

  local cf mf
  cf="$(site_caddy_file "$DOMAIN")"
  mf="$(site_maintenance_file "$DOMAIN")"

  if [[ -z "$action" ]]; then
    if ! interactive_tty_ok; then
      die "请指定维护模式操作: on | off | status"
    fi
    local cur_label="未开启"
    site_is_in_maintenance "$DOMAIN" && cur_label="维护中"
    local _mi
    menu_select "站点维护模式: ${DOMAIN}（当前: ${cur_label}）" \
      "查看当前状态 (status)" \
      "开启维护模式 (on — 返回 503，保留 Webhook 发布通道)" \
      "关闭维护模式 (off — 恢复正常访问)"
    _mi=$MENU_SELECT_RESULT
    case "$_mi" in
      0) action="status" ;;
      1) action="on" ;;
      2) action="off" ;;
    esac
  fi

  case "$action" in
    status)
      if site_is_in_maintenance "$DOMAIN"; then
        local meta_line=""
        meta_line="$(head -n1 "$mf" 2>/dev/null || true)"
        info "站点 ${DOMAIN} 当前状态: [维护中] (on)${meta_line:+ — ${meta_line}}"
      else
        info "站点 ${DOMAIN} 当前状态: 正常运行 (off)"
      fi
      return 0
      ;;
    on)
      [[ -f "$cf" ]] || die "站点 ${DOMAIN} 缺少 Caddy 配置文件: ${cf}"
      local own_lock=0
      if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]]; then
        _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
        own_lock=1
      fi
      local had_prev=0 prev_content=""
      if [[ -f "$mf" ]]; then
        had_prev=1
        prev_content="$(cat "$mf" 2>/dev/null || true)"
      fi
      _caddy_backup_begin "$DOMAIN"
      _write_site_meta_atomic "$mf" "enabled_at=$(date '+%Y-%m-%dT%H:%M:%S%z')" 664
      _caddy_merge_maintenance "$cf"
      _run_errexit_tx _maintenance_validate_and_reload
      if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
        _maintenance_rollback_all "$DOMAIN" "$had_prev" "$prev_content"
        [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
        die "Caddy 配置校验或重载失败，已原子回滚站点 ${DOMAIN} 的维护模式变更"
      fi
      _caddy_backup_commit
      declare -F site_conf_sync >/dev/null 2>&1 && site_conf_sync "$DOMAIN"
      [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
      ok "站点 ${DOMAIN} 已进入 [维护中]（HTTP 503，Retry-After: 60，Webhook 自动部署通道保持畅通）"
      ;;
    off)
      [[ -f "$cf" ]] || die "站点 ${DOMAIN} 缺少 Caddy 配置文件: ${cf}"
      local own_lock=0
      if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$DOMAIN" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$DOMAIN" ]]; then
        _webhook_acquire_lock "$DOMAIN" || die "无法获取站点 ${DOMAIN} 部署锁"
        own_lock=1
      fi
      local had_prev=0 prev_content=""
      if [[ -f "$mf" ]]; then
        had_prev=1
        prev_content="$(cat "$mf" 2>/dev/null || true)"
      fi
      _caddy_backup_begin "$DOMAIN"
      rm -f "$mf" 2>/dev/null || true
      _caddy_strip_maintenance "$cf"
      _run_errexit_tx _maintenance_validate_and_reload
      if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
        _maintenance_rollback_all "$DOMAIN" "$had_prev" "$prev_content"
        [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
        die "Caddy 配置校验或重载失败，已原子回滚站点 ${DOMAIN} 的维护模式变更"
      fi
      _caddy_backup_commit
      declare -F site_conf_sync >/dev/null 2>&1 && site_conf_sync "$DOMAIN"
      [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$DOMAIN"
      ok "站点 ${DOMAIN} 已退出维护模式，正常恢复访问"
      ;;
    *)
      die "未知维护模式操作: ${action}（用法: maintenance [--domain=...] <on|off|status>）"
      ;;
  esac
}
