# shellcheck shell=bash

# ═══════════════════════════════════════════════
#  轻量级站点配置查看、修改 (config) 与声明式编辑 (edit)
#  不执行 git pull、全量快照备份、依赖重装/构建或数据库迁移
# ═══════════════════════════════════════════════

_site_config_has_mutating_flags() {
  [[ -n "${FROM_FILE:-}" \
    || "${SITE_PHP_VERSION_CLI:-0}" -eq 1 \
    || "${SITE_SSE_PREFIXES_CLI:-0}" -eq 1 \
    || "${SITE_MERCURE_CLI:-0}" -eq 1 \
    || "${SITE_MERCURE_CORS_CLI:-0}" -eq 1 \
    || "${SITE_MERCURE_COMPAT_CLI:-0}" -eq 1 \
    || "${APP_NAME_CLI:-0}" -eq 1 \
    || "${REDIS_HOST_FROM_CLI:-0}" -eq 1 \
    || "${REDIS_PORT_FROM_CLI:-0}" -eq 1 \
    || "${REDIS_PASSWORD_FROM_CLI:-0}" -eq 1 \
    || -n "${DB_CONNECTION:-}${DB_HOST:-}${DB_PORT:-}${DB_NAME:-}${DB_USERNAME:-}" \
    || "${DB_PWD_FROM_CLI:-0}" -eq 1 \
    || "${ADD_CRONTAB_CLI:-0}" -eq 1 \
    || "${NEED_HORIZON_CLI:-0}" -eq 1 \
    || "${FRONTEND_ROOT_CLI:-0}" -eq 1 \
    || "${FRONTEND_BUILD_CLI:-0}" -eq 1 \
    || "${FRONTEND_BUILD_CMD_CLI:-0}" -eq 1 \
    || "${SITE_PM2_PORT_CLI:-0}" -eq 1 \
    || "${SITE_PM2_CMD_CLI:-0}" -eq 1 \
    || "${PM2_BUILD_CLI:-0}" -eq 1 \
    || "${SITE_SPRING_PORT_CLI:-0}" -eq 1 \
    || "${SITE_SPRING_JAR_CLI:-0}" -eq 1 \
    || "${SPRING_BUILD_CLI:-0}" -eq 1 \
    || "${SITE_SPRING_PROFILES_CLI:-0}" -eq 1 \
    || "${SITE_SPRING_JAVA_OPTS_CLI:-0}" -eq 1 \
    || "${SITE_PROXY_PASS_CLI:-0}" -eq 1 \
    || ${#CUSTOM_ENV[@]} -gt 0 \
    || ${#UNSET_ENV[@]} -gt 0 \
    || -n "${SITE_CONF_MAINTENANCE:-}" ]]
}

_env_key_is_sensitive() {
  local k_up
  k_up="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]')"
  case "$k_up" in
    *PASS*|*PWD*|*SECRET*|*TOKEN*|*KEY*|*AUTH*|*PRIV*|*CERT*|*DSN*|*URI*|*WEBHOOK*|*SIGN*)
      return 0
      ;;
  esac
  return 1
}

_site_env_file_for_inspect() {
  local domain="$1" st="$2"
  case "$st" in
    spring) printf '%s' "$(site_spring_env_file "$domain")" ;;
    laravel|pm2) printf '%s/%s/.env' "${WWW_ROOT}" "$domain" ;;
    *) printf '' ;;
  esac
}

_site_inspect_redacted_env_pairs() {
  local envf="$1" line k raw val
  [[ -n "$envf" && -f "$envf" && -r "$envf" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]] || continue
    k="${BASH_REMATCH[1]}"
    raw="${BASH_REMATCH[2]}"
    val="$(_env_unquote "$raw")"
    if _env_key_is_sensitive "$k"; then
      if [[ -n "$val" ]]; then
        printf '%s\t***\n' "$k"
      else
        printf '%s\t\n' "$k"
      fi
    else
      printf '%s\t%s\n' "$k" "$val"
    fi
  done < "$envf"
}

_site_config_show() {
  local domain="$1"
  local st site_dir cf custom_cf sconf envf tls_mode="auto" maint=0 wh_on=0 wh_mode=""
  local custom_active=0 inline_active=0 git_repo="" git_branch=""
  st="$(_site_type_for_domain "$domain")"
  site_dir="${WWW_ROOT}/${domain}"
  cf="$(site_caddy_file "$domain")"
  custom_cf="$(site_custom_caddy_file "$domain")"
  sconf="$(site_conf_file "$domain")"
  envf="$(_site_env_file_for_inspect "$domain" "$st")"
  if [[ -f "${NGINX_CONF}/${domain}.tls-mode" ]]; then
    tls_mode="$(head -n1 "${NGINX_CONF}/${domain}.tls-mode" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$tls_mode" ]] || tls_mode="auto"
  fi
  site_is_in_maintenance "$domain" && maint=1
  [[ -f "$custom_cf" && -s "$custom_cf" ]] && custom_active=1
  if [[ -f "$cf" && -n "$(_caddy_extract_inline_custom "$cf")" ]]; then
    inline_active=1
  fi
  git_repo="$(_site_conf_git_repo_for_domain "$domain")"
  git_branch="$(_site_conf_git_branch_for_domain "$domain")"
  if declare -F site_webhook_file >/dev/null 2>&1; then
    local wf
    wf="$(site_webhook_file "$domain")"
    if [[ -f "$wf" ]]; then
      wh_on=1
      if [[ -r "$wf" ]] && declare -F _webhook_read_kv >/dev/null 2>&1; then
        wh_mode="$(_webhook_read_kv "$wf" mode 2>/dev/null || true)"
      fi
    fi
  fi

  local runtime_json=""
  case "$st" in
    laravel)
      local phpv phpc sse cron_b="false" hz_b="false" merc_b="false" merc_cors="" merc_compat="8"
      phpv="$(_php_ver_resolved_for_site "$domain")"
      phpc="$(_php_container_for_site "$domain")"
      sse="$(_laravel_sse_prefixes_resolve "$domain" | tr '\n' ' ' | tr -s '[:space:]' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      site_has_crontab "$domain" && cron_b="true"
      site_has_horizon "$domain" && hz_b="true"
      if _site_mercure_enabled "$domain"; then
        merc_b="true"
        merc_cors="$(_site_mercure_cors_origins "$domain")"
        merc_compat="$(_site_mercure_compat "$domain")"
      fi
      runtime_json="$(printf '{"php_version":"%s","php_container":"%s","sse_prefixes":"%s","crontab":%s,"horizon":%s,"mercure":%s,"mercure_cors":"%s","mercure_compat":"%s"}' \
        "$(_json_escape "$phpv")" "$(_json_escape "$phpc")" "$(_json_escape "$sse")" "$cron_b" "$hz_b" \
        "$merc_b" "$(_json_escape "$merc_cors")" "$(_json_escape "$merc_compat")")"
      ;;
    frontend)
      local fe_sub fe_b fe_bcmd
      fe_sub="$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "$domain")"
      fe_b="$(FRONTEND_BUILD="" FRONTEND_BUILD_CLI=0 effective_frontend_build "$domain")"
      fe_bcmd="$(FRONTEND_BUILD_CMD="" FRONTEND_BUILD_CMD_CLI=0 effective_frontend_build_cmd "$domain")"
      runtime_json="$(printf '{"frontend_root":"%s","frontend_build":"%s","frontend_build_cmd":"%s"}' \
        "$(_json_escape "${fe_sub:-.}")" "$(_json_escape "$fe_b")" "$(_json_escape "$fe_bcmd")")"
      ;;
    pm2)
      local papp pport pcmd="" pbuild
      papp="$(pm2_app_name "$domain")"
      pport="$(pm2_port_for_site "$domain" 2>/dev/null || true)"
      pcmd="$(pm2_start_cmd_for_site "$domain" 2>/dev/null || true)"
      pbuild="$(PM2_BUILD="" PM2_BUILD_CLI=0 _pm2_effective_build "$domain")"
      runtime_json="$(printf '{"pm2_app":"%s","pm2_port":"%s","pm2_cmd":"%s","pm2_build":"%s"}' \
        "$(_json_escape "$papp")" "$(_json_escape "$pport")" "$(_json_escape "$pcmd")" "$(_json_escape "$pbuild")")"
      ;;
    spring)
      local scname sport sjar="" sbuild sprof sopts
      scname="$(spring_container_name "$domain")"
      sport="$(spring_listen_port "$domain")"
      sjar="$(spring_jar_for_site "$domain" 2>/dev/null || true)"
      sbuild="$(SPRING_BUILD="" _spring_effective_build "$domain")"
      sprof="$(SITE_SPRING_PROFILES_CLI=0 _spring_effective_profiles "$domain")"
      sopts="$(SITE_SPRING_JAVA_OPTS_CLI=0 _spring_effective_java_opts "$domain")"
      runtime_json="$(printf '{"spring_container":"%s","spring_port":"%s","spring_jar":"%s","spring_build":"%s","spring_profiles":"%s","spring_java_opts":"%s"}' \
        "$(_json_escape "$scname")" "$(_json_escape "$sport")" "$(_json_escape "$sjar")" \
        "$(_json_escape "$sbuild")" "$(_json_escape "$sprof")" "$(_json_escape "$sopts")")"
      ;;
    proxy)
      local ppass
      ppass="$(proxy_pass_for_site "$domain")"
      runtime_json="$(printf '{"proxy_pass":"%s"}' "$(_json_escape "$ppass")")"
      ;;
    *)
      runtime_json="{}"
      ;;
  esac

  local env_json="" ek ev env_readable="false"
  if [[ -n "$envf" && -f "$envf" && -r "$envf" ]]; then
    env_readable="true"
    while IFS=$'\t' read -r ek ev || [[ -n "${ek:-}" ]]; do
      [[ -n "$ek" ]] || continue
      local pair
      pair="$(printf '"%s":"%s"' "$(_json_escape "$ek")" "$(_json_escape "$ev")")"
      [[ -n "$env_json" ]] && env_json+=","
      env_json+="$pair"
    done < <(_site_inspect_redacted_env_pairs "$envf")
  fi

  if [[ "${OUTPUT_JSON:-0}" -eq 1 ]]; then
    printf '{"domain":"%s","type":"%s","site_dir":"%s","caddy_file":"%s","custom_caddy_file":"%s","custom_caddy_active":%s,"inline_custom_active":%s,"site_conf_file":"%s","tls_mode":"%s","maintenance":%s,"git_repo":"%s","git_branch":"%s","webhook_enabled":%s,"webhook_mode":"%s","runtime":%s,"env_readable":%s,"env":{%s}}\n' \
      "$(_json_escape "$domain")" \
      "$(_json_escape "$st")" \
      "$(_json_escape "$site_dir")" \
      "$(_json_escape "$cf")" \
      "$(_json_escape "$custom_cf")" \
      "$([[ "$custom_active" -eq 1 ]] && printf 'true' || printf 'false')" \
      "$([[ "$inline_active" -eq 1 ]] && printf 'true' || printf 'false')" \
      "$(_json_escape "$sconf")" \
      "$(_json_escape "$tls_mode")" \
      "$([[ "$maint" -eq 1 ]] && printf 'true' || printf 'false')" \
      "$(_json_escape "$git_repo")" \
      "$(_json_escape "$git_branch")" \
      "$([[ "$wh_on" -eq 1 ]] && printf 'true' || printf 'false')" \
      "$(_json_escape "$wh_mode")" \
      "$runtime_json" \
      "$env_readable" \
      "$env_json"
    return 0
  fi

  echo ""
  hr
  info "站点配置总览: ${domain}（类型: ${st}）"
  hr
  printf "  %-20s %s\n" "源码目录" "$site_dir"
  printf "  %-20s %s\n" "Caddy 站点配置" "$cf"
  printf "  %-20s %s (%s)\n" "Caddy 自定义片段" "$custom_cf" "$([[ "$custom_active" -eq 1 ]] && printf '已启用' || printf '未创建，创建后自动 import')"
  [[ "$inline_active" -eq 1 ]] && printf "  %-20s %s\n" "内联自定义块" "已检测 (# USER CUSTOM BEGIN ... END)"
  printf "  %-20s %s (%s)\n" "声明式站点配置" "$sconf" "$([[ -f "$sconf" ]] && printf '已同步' || printf '待同步')"
  printf "  %-20s %s\n" "TLS 模式" "$tls_mode"
  printf "  %-20s %s\n" "维护模式" "$([[ "$maint" -eq 1 ]] && printf '维护中 (on)' || printf '正常运行 (off)')"
  [[ -n "$git_repo" ]] && printf "  %-20s %s%s\n" "Git 仓库" "$git_repo" "${git_branch:+ (${git_branch})}"
  printf "  %-20s %s\n" "Webhook" "$([[ "$wh_on" -eq 1 ]] && printf '已启用 (%s)' "${wh_mode:-未知}" || printf '未启用')"

  case "$st" in
    laravel)
      printf "  %-20s %s (%s)\n" "PHP 版本/容器" "$(_php_ver_resolved_for_site "$domain")" "$(_php_container_for_site "$domain")"
      printf "  %-20s %s\n" "SSE 前缀" "$(_laravel_sse_prefixes_resolve "$domain" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
      if _site_mercure_enabled "$domain"; then
        local _mc_cors _mc_compat
        _mc_cors="$(_site_mercure_cors_origins "$domain")"
        _mc_compat="$(_site_mercure_compat "$domain")"
        printf "  %-20s %s\n" "Mercure Hub" "已启用 (y, compat=${_mc_compat}${_mc_cors:+, cors=${_mc_cors}})"
      else
        printf "  %-20s %s\n" "Mercure Hub" "未启用 (n)"
      fi
      printf "  %-20s %s\n" "定时任务 (cron)" "$(site_has_crontab "$domain" && printf '已启用 (y)' || printf '未启用 (n)')"
      printf "  %-20s %s\n" "Horizon 队列守护" "$(site_has_horizon "$domain" && printf '已启用 (y)' || printf '未启用 (n)')"
      ;;
    frontend)
      local _fe_s
      _fe_s="$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "$domain")"
      printf "  %-20s %s\n" "前端子目录" "${_fe_s:-. (站点根目录)}"
      printf "  %-20s %s\n" "服务端构建" "$(FRONTEND_BUILD="" FRONTEND_BUILD_CLI=0 effective_frontend_build "$domain")"
      local _fe_c
      _fe_c="$(FRONTEND_BUILD_CMD="" FRONTEND_BUILD_CMD_CLI=0 effective_frontend_build_cmd "$domain")"
      [[ -n "$_fe_c" ]] && printf "  %-20s %s\n" "自定义构建命令" "$_fe_c"
      ;;
    pm2)
      printf "  %-20s %s\n" "PM2 进程名" "$(pm2_app_name "$domain")"
      printf "  %-20s %s\n" "PM2 端口" "$(pm2_port_for_site "$domain" 2>/dev/null || printf '未分配')"
      printf "  %-20s %s\n" "PM2 启动命令" "$(pm2_start_cmd_for_site "$domain" 2>/dev/null || printf '自动检测')"
      printf "  %-20s %s\n" "构建开关" "$(PM2_BUILD="" PM2_BUILD_CLI=0 _pm2_effective_build "$domain")"
      ;;
    spring)
      printf "  %-20s %s\n" "Spring 容器" "$(spring_container_name "$domain")"
      printf "  %-20s %s\n" "容器内端口" "$(spring_listen_port "$domain")"
      printf "  %-20s %s\n" "Jar 路径" "$(spring_jar_for_site "$domain" 2>/dev/null || printf '自动发现')"
      printf "  %-20s %s\n" "构建开关" "$(SPRING_BUILD="" _spring_effective_build "$domain")"
      printf "  %-20s %s\n" "Profile" "$(SITE_SPRING_PROFILES_CLI=0 _spring_effective_profiles "$domain")"
      printf "  %-20s %s\n" "JVM 参数" "$(SITE_SPRING_JAVA_OPTS_CLI=0 _spring_effective_java_opts "$domain")"
      ;;
    proxy)
      printf "  %-20s %s\n" "反代上游" "$(proxy_pass_for_site "$domain")"
      ;;
  esac

  if [[ -n "$envf" && -f "$envf" ]]; then
    echo ""
    if [[ -r "$envf" ]]; then
      info "环境变量摘要 (${envf}，敏感值已脱敏):"
      while IFS=$'\t' read -r ek ev || [[ -n "${ek:-}" ]]; do
        [[ -n "$ek" ]] || continue
        printf "    %-24s = %s\n" "$ek" "$ev"
      done < <(_site_inspect_redacted_env_pairs "$envf")
    else
      info "环境变量文件: ${envf}（当前非 root 用户无读取权限，已隐藏）"
    fi
  fi
  echo ""
  info "快捷改配: deploy-site config --domain=${domain} --env=KEY=VAL | deploy-site edit --domain=${domain}"
  hr
}

_apply_site_config_tx() {
  local domain="$1"
  local st site_dir="${WWW_ROOT}/${domain}"
  st="$(_site_type_for_domain "$domain")"
  if [[ "$st" = "webhook" ]]; then
    die "独立 Webhook 反代域名 (${domain}) 请使用 webhook setup 管理"
  fi
  if [[ "$st" != "proxy" && ! -d "$site_dir" ]]; then
    die "站点源码目录不存在: ${site_dir}"
  fi

  if [[ -n "${GIT_BRANCH:-}" ]]; then
    _validate_git_ref "$GIT_BRANCH" || die "无效 --git-branch: ${GIT_BRANCH}"
    _write_site_meta_atomic "${NGINX_CONF}/${domain}.git-branch" "$GIT_BRANCH" 664
  fi

  case "$st" in
    laravel)
      local envfile="${site_dir}/.env" prev_php cname env_changed=0
      prev_php="$(_php_ver_for_site "$domain")"
      apply_site_php_version_cli "$domain"
      apply_site_sse_prefixes_cli "$domain"
      persist_site_mercure_config "$domain"
      cname="$(_php_container_for_site "$domain")"

      if [[ "${APP_NAME_CLI:-0}" -eq 1 || "${REDIS_HOST_FROM_CLI:-0}" -eq 1 \
        || "${REDIS_PORT_FROM_CLI:-0}" -eq 1 || "${REDIS_PASSWORD_FROM_CLI:-0}" -eq 1 \
        || -n "${DB_CONNECTION:-}${DB_HOST:-}${DB_PORT:-}${DB_NAME:-}${DB_USERNAME:-}" \
        || "${DB_PWD_FROM_CLI:-0}" -eq 1 \
        || ${#CUSTOM_ENV[@]} -gt 0 || ${#UNSET_ENV[@]} -gt 0 ]]; then
        if [[ ! -f "$envfile" ]]; then
          # umask 027：新建 .env 从一开始就是 0640，消除写入密码前的 0644 明文窗口（P2-8）
          if [[ -f "${site_dir}/.env.example" ]]; then
            ( umask 027; _devops_exec_cmd cp -- "${site_dir}/.env.example" "$envfile" 2>/dev/null || cp "${site_dir}/.env.example" "$envfile" )
          else
            ( umask 077; : > "$envfile" )
          fi
          chmod 640 "$envfile" 2>/dev/null || true
          chown "${DEVOPS_USER}:${PHP_C_GID}" "$envfile" 2>/dev/null || true
        fi
        [[ "${APP_NAME_CLI:-0}" -eq 1 ]] && env_set "APP_NAME" "${APP_NAME}" "$envfile" && env_changed=1
        [[ "${REDIS_HOST_FROM_CLI:-0}" -eq 1 ]] && env_set "REDIS_HOST" "${REDIS_HOST}" "$envfile" && env_changed=1
        [[ "${REDIS_PORT_FROM_CLI:-0}" -eq 1 ]] && env_set "REDIS_PORT" "${REDIS_PORT}" "$envfile" && env_changed=1
        [[ "${REDIS_PASSWORD_FROM_CLI:-0}" -eq 1 ]] && env_set "REDIS_PASSWORD" "${REDIS_PASSWORD}" "$envfile" && env_changed=1
        if [[ -n "${DB_CONNECTION:-}" ]]; then
          env_set "DB_CONNECTION" "$(_normalize_db_connection "$DB_CONNECTION")" "$envfile"
          env_changed=1
        fi
        [[ -n "${DB_HOST:-}" ]] && env_set "DB_HOST" "$DB_HOST" "$envfile" && env_changed=1
        if [[ -n "${DB_PORT:-}" ]]; then
          _validate_port "$DB_PORT" || die "无效 --db-port: ${DB_PORT}"
          env_set "DB_PORT" "$DB_PORT" "$envfile"
          env_changed=1
        fi
        if [[ -n "${DB_NAME:-}" ]]; then
          _validate_db_name "$DB_NAME"
          env_set "DB_DATABASE" "$DB_NAME" "$envfile"
          env_changed=1
        fi
        if [[ -n "${DB_USERNAME:-}" ]]; then
          _validate_db_user "$DB_USERNAME"
          env_set "DB_USERNAME" "$DB_USERNAME" "$envfile"
          env_changed=1
        fi
        [[ "${DB_PWD_FROM_CLI:-0}" -eq 1 ]] && env_set "DB_PASSWORD" "$DB_PWD" "$envfile" && env_changed=1

        local uk kv k v
        for uk in ${UNSET_ENV[@]+"${UNSET_ENV[@]}"}; do
          [[ -n "$uk" ]] || continue
          env_unset "$uk" "$envfile"
          env_changed=1
        done
        for kv in "${CUSTOM_ENV[@]+"${CUSTOM_ENV[@]}"}"; do
          [[ -n "$kv" ]] || continue
          k="${kv%%=*}"
          v="${kv#*=}"
          env_set "$k" "$v" "$envfile"
          env_changed=1
        done
        chown "${DEVOPS_USER}:${PHP_C_GID}" "$envfile" 2>/dev/null || chown "${DEVOPS_USER}:$(_devops_primary_group)" "$envfile" 2>/dev/null || true
        chmod 640 "$envfile" 2>/dev/null || true
        _laravel_acl_usable "$envfile" r || true
        ok "已更新 Laravel .env (${envfile})"
      fi

      if _site_mercure_enabled "$domain" && [[ -f "$envfile" ]]; then
        if [[ "${SITE_MERCURE_CLI:-0}" -eq 1 || "${SITE_MERCURE_CORS_CLI:-0}" -eq 1 || "${SITE_MERCURE_COMPAT_CLI:-0}" -eq 1 || "$env_changed" -eq 1 ]]; then
          _laravel_sync_mercure_env "$domain"
          env_changed=1
        fi
      fi

      if [[ "$env_changed" -eq 1 ]]; then
        if [[ "${NO_RESTART:-0}" -ne 1 ]] && container_ok "$cname" && [[ -f "${site_dir}/artisan" ]]; then
          local _lv
          _lv="$(_laravel_min_for_site "$domain")"
          if _lv_supports_optimize "$_lv"; then
            docker_php_artisan "$domain" optimize:clear >/dev/null 2>&1 || true
            docker_php_artisan "$domain" optimize >/dev/null 2>&1 || docker_php_artisan "$domain" config:cache >/dev/null 2>&1 || true
          else
            docker_php_artisan "$domain" config:cache >/dev/null 2>&1 || true
          fi
          fix_site_readable_for_nginx "$domain" "laravel" ""
        else
          # 容器未运行或 --no-restart 时移除旧的缓存配置，避免下次读取过期 .env 快照
          rm -f "${site_dir}/bootstrap/cache/config.php" 2>/dev/null || true
        fi
      fi

      local cur_php
      cur_php="$(_php_ver_for_site "$domain")"
      if [[ "${ADD_CRONTAB_CLI:-0}" -eq 1 ]]; then
        if [[ "${ADD_CRONTAB}" = "y" ]]; then
          setup_crontab "$domain"
        else
          remove_site_crontab "$domain"
        fi
      elif [[ "$cur_php" != "$prev_php" ]] && site_has_crontab "$domain"; then
        setup_crontab "$domain"
      fi

      if [[ "${NEED_HORIZON_CLI:-0}" -eq 1 ]]; then
        if [[ "${NEED_HORIZON}" = "y" ]]; then
          setup_horizon "$domain"
        else
          remove_site_horizon "$domain"
        fi
      elif [[ "$cur_php" != "$prev_php" || ( "$env_changed" -eq 1 && "${NO_RESTART:-0}" -ne 1 ) ]] && site_has_horizon "$domain"; then
        setup_horizon "$domain"
      fi

      gen_caddy_laravel "$domain"
      if [[ "${NO_RESTART:-0}" -ne 1 ]]; then
        _caddy_validate_and_reload_soft "$domain" "Caddy 已按最新配置重载"
        if container_ok "$cname"; then
          _laravel_refresh_opcache "$domain" "$cname"
        fi
      else
        _caddy_backup_commit
      fi
      ;;
    frontend)
      local _fe_sub=""
      if frontend_release_webhook_site "$domain" 2>/dev/null; then
        rm -f "$(site_frontend_root_file "$domain")" 2>/dev/null || true
      else
        apply_site_frontend_root_cli "$domain"
        apply_site_frontend_build_cli "$domain"
        _fe_sub="$(effective_frontend_subdir "$domain")"
      fi
      gen_caddy_frontend "$domain" "$_fe_sub"
      fix_site_readable_for_nginx "$domain" "frontend" "$_fe_sub"
      if [[ "${NO_RESTART:-0}" -ne 1 ]]; then
        _caddy_validate_and_reload_soft "$domain" "Caddy 已按最新配置重载"
      else
        _caddy_backup_commit
      fi
      ;;
    pm2)
      reload_pm2_site_config_only "$domain"
      gen_caddy_pm2 "$domain"
      if [[ "${NO_RESTART:-0}" -ne 1 ]]; then
        _caddy_validate_and_reload_soft "$domain" "Caddy 已按最新配置重载"
      else
        _caddy_backup_commit
      fi
      ;;
    spring)
      reload_spring_site_config_only "$domain"
      gen_caddy_spring "$domain"
      if [[ "${NO_RESTART:-0}" -ne 1 ]]; then
        _caddy_validate_and_reload_soft "$domain" "Caddy 已按最新配置重载"
      else
        _caddy_backup_commit
      fi
      ;;
    proxy)
      apply_site_proxy_pass_cli "$domain"
      gen_caddy_proxy "$domain"
      if [[ "${NO_RESTART:-0}" -ne 1 ]]; then
        _caddy_validate_and_reload_soft "$domain" "Caddy 已按最新配置重载（→ $(proxy_pass_for_site "$domain")）"
      else
        _caddy_backup_commit
      fi
      ;;
    *)
      die "不支持配置管理的站点类型: ${st}"
      ;;
  esac

  if [[ -n "${SITE_CONF_MAINTENANCE:-}" ]]; then
    local cur_m="off"
    site_is_in_maintenance "$domain" && cur_m="on"
    if [[ "${SITE_CONF_MAINTENANCE}" != "$cur_m" ]]; then
      cmd_maintenance "${SITE_CONF_MAINTENANCE}" "--domain=${domain}"
    fi
  fi

  site_conf_sync "$domain"
  ok "站点 ${domain} 配置已更新生效（轻量模式，未拉取代码/未重装构建）"
}

_config_interactive_menu() {
  local domain="$1" st _ci
  st="$(_site_type_for_domain "$domain")"
  _site_config_show "$domain"
  [[ "$(id -u)" -eq 0 ]] || return 0
  echo ""
  menu_select "站点配置操作: ${domain}" \
    "仅查看并返回" \
    "打开编辑器修改声明式配置 (edit)" \
    "添加/覆盖环境变量 (--env)" \
    "删除环境变量 (--unset-env)" \
    "重新生成并重载 Caddy 站点配置"
  _ci=$MENU_SELECT_RESULT
  case "$_ci" in
    0) return 0 ;;
    1) cmd_edit ;;
    2)
      prompt_required "输入 KEY=VALUE"
      [[ "$PROMPT_RESULT" == *=* ]] || { menu_fail "格式须为 KEY=VALUE" || return 0; }
      CUSTOM_ENV+=("$PROMPT_RESULT")
      _cmd_config_apply_locked "$domain"
      ;;
    3)
      prompt_required "输入要删除的变量名 KEY"
      _validate_env_key_name "$PROMPT_RESULT" || { menu_fail "无效变量名: ${PROMPT_RESULT}" || return 0; }
      UNSET_ENV+=("$PROMPT_RESULT")
      _cmd_config_apply_locked "$domain"
      ;;
    4)
      _cmd_config_apply_locked "$domain"
      ;;
  esac
}

_cmd_config_apply_locked() {
  local domain="$1" own_lock=0 rc=0
  [[ "$(id -u)" -eq 0 ]] || die "修改站点配置请用 root 执行"
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" != "$domain" && "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" != "$domain" ]] && declare -F _webhook_acquire_lock >/dev/null 2>&1; then
    _webhook_acquire_lock "$domain" || die "无法获取站点 ${domain} 部署锁"
    own_lock=1
  fi
  _run_errexit_tx _apply_site_config_tx "$domain"
  rc="${_ERREXIT_TX_RC:-0}"
  [[ "$own_lock" -eq 1 ]] && _webhook_release_lock "$domain"
  unset SITE_CONF_MAINTENANCE
  return "$rc"
}

cmd_config() {
  local had_cli_domain=0
  [[ -n "${DOMAIN:-}" ]] && had_cli_domain=1
  if [[ -z "${DOMAIN:-}" ]]; then
    if [[ "${YES:-0}" -eq 1 || "${OUTPUT_JSON:-0}" -eq 1 || "${EXPORT_CONF:-0}" -eq 1 ]] || ! interactive_tty_ok; then
      die "请通过 --domain=<域名> 指定目标站点"
    fi
    prompt_pick_domain "选择要查看或修改配置的站点"
  fi
  [[ -n "${DOMAIN:-}" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"
  _ops_assert_site_exists "$DOMAIN"

  if [[ "${EXPORT_CONF:-0}" -eq 1 ]]; then
    site_conf_export "$DOMAIN"
    return 0
  fi

  if _site_config_has_mutating_flags; then
    _cmd_config_apply_locked "$DOMAIN"
    return $?
  fi

  if [[ "${OUTPUT_JSON:-0}" -eq 1 || "$had_cli_domain" -eq 1 ]] || ! interactive_tty_ok; then
    _site_config_show "$DOMAIN"
    return 0
  fi

  _config_interactive_menu "$DOMAIN"
}

cmd_edit() {
  [[ "$(id -u)" -eq 0 ]] || die "编辑站点配置请用 root 执行"
  if [[ -z "${DOMAIN:-}" ]]; then
    if [[ "${YES:-0}" -eq 1 ]] || ! interactive_tty_ok; then
      die "请通过 --domain=<域名> 指定要编辑的站点"
    fi
    prompt_pick_domain "选择要编辑声明式配置的站点"
  fi
  [[ -n "${DOMAIN:-}" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"
  _ops_assert_site_exists "$DOMAIN"

  local domain="$DOMAIN" st orig_conf tmp_edit editor_cmd parsed line k v cur_st
  cur_st="$(_site_type_for_domain "$domain")"
  [[ "$cur_st" != "webhook" ]] || die "独立 Webhook 反代域名 (${domain}) 请使用 webhook setup 管理"

  site_conf_sync "$domain"
  orig_conf="$(site_conf_file "$domain")"
  tmp_edit="$(umask 077; mktemp "/tmp/lnmp-site-edit-${domain}.XXXXXX")"
  cp "$orig_conf" "$tmp_edit"

  editor_cmd="${LNMP_EDITOR_CMD:-${VISUAL:-${EDITOR:-vi}}}"
  while true; do
    # shellcheck disable=SC2086
    $editor_cmd "$tmp_edit" || {
      rm -f "$tmp_edit"
      die "编辑器非正常退出，已放弃修改 (${domain})"
    }

    if cmp -s "$orig_conf" "$tmp_edit"; then
      rm -f "$tmp_edit"
      info "站点 ${domain} 配置未发生变更"
      return 0
    fi

    if ! parsed="$(site_conf_parse_file "$tmp_edit")"; then
      warn "配置校验失败: ${_SITE_CONF_PARSE_ERR}"
      if [[ "${YES:-0}" -eq 0 && -z "${LNMP_EDITOR_CMD:-}" ]] && interactive_tty_ok && confirm "是否重新打开编辑器修正？" "y"; then
        continue
      fi
      rm -f "$tmp_edit"
      die "站点配置校验未通过，未对现网应用任何修改: ${_SITE_CONF_PARSE_ERR}"
    fi

    local edited_dom="" edited_st=""
    while IFS=$'\t' read -r k v || [[ -n "${k:-}" ]]; do
      [[ "$k" = "DOMAIN" ]] && edited_dom="$v"
      [[ "$k" = "SITE_TYPE" ]] && edited_st="$v"
    done <<< "$parsed"

    if [[ -n "$edited_dom" && "$edited_dom" != "$domain" ]]; then
      warn "不允许在 edit 中修改 DOMAIN（原值 ${domain}，修改值 ${edited_dom}）"
      if [[ "${YES:-0}" -eq 0 && -z "${LNMP_EDITOR_CMD:-}" ]] && interactive_tty_ok && confirm "是否重新打开编辑器修正？" "y"; then
        continue
      fi
      rm -f "$tmp_edit"
      die "不允许在 edit 中修改 DOMAIN（原值 ${domain}）"
    fi
    if [[ -n "$edited_st" && "$edited_st" != "$cur_st" ]]; then
      warn "不允许直接修改已部署站点的 SITE_TYPE（原值 ${cur_st}，修改值 ${edited_st}）"
      if [[ "${YES:-0}" -eq 0 && -z "${LNMP_EDITOR_CMD:-}" ]] && interactive_tty_ok && confirm "是否重新打开编辑器修正？" "y"; then
        continue
      fi
      rm -f "$tmp_edit"
      die "不允许直接修改已部署站点的 SITE_TYPE（原值 ${cur_st}）"
    fi
    break
  done

  site_conf_load_into_cli_defaults "$tmp_edit"
  rm -f "$tmp_edit"
  DOMAIN="$domain"
  # shellcheck disable=SC2034
  SITE_TYPE="$cur_st"
  _cmd_config_apply_locked "$domain"
}
