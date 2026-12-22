# shellcheck shell=bash

_webhook_save_on_add() {
  [[ "${WEBHOOK_ENABLE:-0}" -ne 1 && -z "${WEBHOOK_MODE:-}" ]] && return 0
  local mode="${WEBHOOK_MODE:-}"
  if [[ -z "$mode" && "${WEBHOOK_ENABLE:-0}" -eq 1 ]]; then
    mode="$([[ "$SITE_TYPE" = "frontend" ]] && echo release || echo tag)"
  fi
  [[ -n "$mode" ]] || return 0
  [[ -n "$GIT_REPO" ]] || die "启用 webhook 需指定 --git="
  case "$mode" in
    release|tag) ;;
    *) die "无效 --webhook=${mode}（release | tag）" ;;
  esac
  if [[ "$mode" = "release" && "${SITE_TYPE:-}" != "frontend" && "${SITE_TYPE:-}" != "pm2" ]]; then
    die "仅 frontend / pm2 站点支持 webhook release；当前类型 ${SITE_TYPE:-} 请使用 --webhook=tag"
  fi
  [[ "$mode" != "release" || -n "$WEBHOOK_RELEASE_NAME" ]] \
    || die "静态站点 release 模式需 --webhook-release-name="
  local sec
  _webhook_collect_secret ""
  sec="$(_webhook_write_site_config "$DOMAIN" "$mode" "$GIT_REPO" "${WEBHOOK_RELEASE_NAME:-}" "${WEBHOOK_SECRET}")"
  ok "Webhook 已配置（mode=${mode}）"
  if [[ "$mode" = "release" ]]; then
    if [[ "${SITE_TYPE:-}" = "pm2" ]]; then
      info "  Gateway 产物将解压到 ${WWW_ROOT}/${DOMAIN}/（CI gateway-release）"
    else
      info "  静态产物将解压到 ${WWW_ROOT}/${DOMAIN}/（站点根，不用 dist）"
    fi
  fi
  info "  回调 URL: $(_webhook_public_callback_url)"
  info "  Secret: $(_webhook_secret_prefix "$sec")...（写入 $(site_webhook_file "$DOMAIN")）"
  info "  执行 webhook setup 安装 systemd 监听服务"
}

# release 模式：交互收集 token / asset / 增量开关（更新时留空保留原值）
_webhook_collect_site_release_opts() {
  local wf_old="${1:-}" old_gh="" old_ge="" old_asset="" old_inc="0" repo_lc _mi
  [[ -f "$wf_old" ]] && {
    old_gh="$(_webhook_read_kv "$wf_old" github_token)" || true
    old_ge="$(_webhook_read_kv "$wf_old" gitee_token)" || true
    old_asset="$(_webhook_read_kv "$wf_old" asset_name)" || true
    old_inc="$(_webhook_read_kv "$wf_old" incremental)" || old_inc="0"
  }
  old_inc="$(_webhook_normalize_incremental "$old_inc")"
  if [[ "${YES:-0}" -eq 1 ]]; then
    [[ -z "${WEBHOOK_ASSET_NAME:-}" && -n "$old_asset" ]] && WEBHOOK_ASSET_NAME="$old_asset"
    [[ -z "${WEBHOOK_SITE_GITHUB_TOKEN:-}" && -n "$old_gh" ]] && WEBHOOK_SITE_GITHUB_TOKEN="$old_gh"
    [[ -z "${WEBHOOK_SITE_GITEE_TOKEN:-}" && -n "$old_ge" ]] && WEBHOOK_SITE_GITEE_TOKEN="$old_ge"
    WEBHOOK_INCREMENTAL="$(_webhook_normalize_incremental "${WEBHOOK_INCREMENTAL:-$old_inc}")"
    return 0
  fi
  repo_lc="$(printf '%s' "${GIT_REPO:-}" | tr '[:upper:]' '[:lower:]')"

  if [[ -z "${WEBHOOK_ASSET_NAME:-}" ]]; then
    prompt "Release 附件名关键字（如 slimppt-standalone.tar.gz，留空不限制）" "${old_asset:-}"
    WEBHOOK_ASSET_NAME="$PROMPT_RESULT"
  fi

  if [[ "$repo_lc" == *github.com* || "$repo_lc" == git@github.com:* ]]; then
    if [[ -z "${WEBHOOK_SITE_GITHUB_TOKEN:-}" ]]; then
      [[ -n "$old_gh" ]] && info "已有 GitHub Token，留空保留"
      prompt_secret "GitHub Token（私有仓 release 下载，留空保留/跳过）"
      [[ -n "$PROMPT_RESULT" ]] && WEBHOOK_SITE_GITHUB_TOKEN="$PROMPT_RESULT"
      if [[ -z "${WEBHOOK_SITE_GITHUB_TOKEN:-}" && -n "$old_gh" ]]; then
        WEBHOOK_SITE_GITHUB_TOKEN="$old_gh"
      fi
    fi
  elif [[ "$repo_lc" == *gitee.com* ]]; then
    if [[ -z "${WEBHOOK_SITE_GITEE_TOKEN:-}" ]]; then
      [[ -n "$old_ge" ]] && info "已有 Gitee Token，留空保留"
      prompt_secret "Gitee Token（私有仓 release 下载，留空保留/跳过）"
      [[ -n "$PROMPT_RESULT" ]] && WEBHOOK_SITE_GITEE_TOKEN="$PROMPT_RESULT"
      if [[ -z "${WEBHOOK_SITE_GITEE_TOKEN:-}" && -n "$old_ge" ]]; then
        WEBHOOK_SITE_GITEE_TOKEN="$old_ge"
      fi
    fi
  fi

  if [[ -z "${WEBHOOK_INCREMENTAL:-}" ]]; then
    if [[ "$old_inc" = "1" ]]; then
      menu_select "Release 部署方式" \
        "增量覆盖（下载后保留旧文件，仅覆盖同名）" \
        "全量替换（下载后清空站点再写入）"
    else
      menu_select "Release 部署方式" \
        "全量替换（下载后清空站点再写入）" \
        "增量覆盖（下载后保留旧文件，仅覆盖同名）"
    fi
    _mi=$MENU_SELECT_RESULT
    if [[ "$old_inc" = "1" ]]; then
      [[ "$_mi" -eq 0 ]] && WEBHOOK_INCREMENTAL=1 || WEBHOOK_INCREMENTAL=0
    else
      [[ "$_mi" -eq 0 ]] && WEBHOOK_INCREMENTAL=0 || WEBHOOK_INCREMENTAL=1
    fi
  else
    WEBHOOK_INCREMENTAL="$(_webhook_normalize_incremental "$WEBHOOK_INCREMENTAL")"
  fi
  return 0
}

# 为已有站点写入/恢复 ${NGINX_CONF}/<域名>.webhook（update / webhook enable 共用）
_webhook_configure_site() {
  local site_dir="${WWW_ROOT}/${DOMAIN}"
  [[ -d "$site_dir" ]] || { menu_fail "站点 ${DOMAIN} 不存在" || return 1; }

  local st
  st="$(_site_type_for_domain "$DOMAIN")"

  local wf_old="" old_secret old_rel
  wf_old="$(site_webhook_file "$DOMAIN")"
  if [[ -f "$wf_old" ]]; then
    old_secret="$(_webhook_read_kv "$wf_old" secret)" || true
    old_rel="$(_webhook_read_kv "$wf_old" release_name)" || true
    info "检测到已有 Webhook 配置，将更新（未指定 --webhook-secret 时保留原 Secret）"
  fi

  echo ""
  hr; info "配置 Webhook: ${DOMAIN}"; hr; echo ""

  if [[ -z "$WEBHOOK_MODE" ]]; then
    if [[ "$st" = "frontend" || "$st" = "pm2" ]]; then
      WEBHOOK_MODE="release"
    elif [[ "$st" = "spring" ]]; then
      WEBHOOK_MODE="tag"
    else
      WEBHOOK_MODE="tag"
      info "当前站点类型 ${st} 仅支持 tag 模式 webhook"
    fi
  fi
  if [[ "$WEBHOOK_MODE" = "release" && "$st" != "frontend" && "$st" != "pm2" ]]; then
    die "仅 frontend / pm2 站点支持 webhook release；当前类型 ${st} 请使用 --webhook=tag"
  fi

  [[ -n "$GIT_REPO" ]] || {
    local remote=""
    if [[ -d "${site_dir}/.git" ]]; then
      remote="$(_devops_git "$site_dir" remote get-url origin 2>/dev/null || true)"
    fi
    if [[ -n "$remote" ]]; then
      GIT_REPO="$remote"
    elif [[ -f "$wf_old" ]]; then
      GIT_REPO="$(_webhook_read_kv "$wf_old" git_repo)"
    elif [[ "${YES:-0}" -eq 1 ]]; then
      die "--yes 模式下启用 webhook 必须指定 --git="
    else
      prompt_required "Git 仓库地址（release 仅匹配用；tag 模式需可 pull）"
      GIT_REPO=$PROMPT_RESULT
    fi
  }
  [[ -n "$GIT_REPO" ]] || { menu_fail "Git 仓库地址不能为空" || return 1; }

  if [[ "$WEBHOOK_MODE" = "release" && -z "$WEBHOOK_RELEASE_NAME" ]]; then
    if [[ "${YES:-0}" -eq 1 ]]; then
      if [[ -n "${old_rel:-}" ]]; then
        WEBHOOK_RELEASE_NAME="$old_rel"
      else
        die "--yes 模式下 release webhook 必须指定 --webhook-release-name="
      fi
    fi
    while [[ -z "$WEBHOOK_RELEASE_NAME" ]]; do
      prompt "Release 名称（前缀匹配 CI 的 release/app/tag，如 admin 或 slimppt）" "${old_rel:-}"
      WEBHOOK_RELEASE_NAME=$PROMPT_RESULT
      if [[ -z "$WEBHOOK_RELEASE_NAME" ]]; then
        interactive_tty_ok || die "Release 名称不能为空（请在本机终端交互运行，勿用管道）"
        warn "Release 名称不能为空"
      fi
    done
  fi
  [[ "$WEBHOOK_MODE" != "release" || -n "$WEBHOOK_RELEASE_NAME" ]] \
    || die "Release 名称不能为空（请在本机终端交互运行，勿用管道）"

  [[ "$WEBHOOK_MODE" = "release" ]] && _webhook_collect_site_release_opts "$wf_old"

  if [[ "${YES:-0}" -eq 1 && -z "${WEBHOOK_SECRET:-}" && -z "${old_secret:-}" ]]; then
    die "--yes 模式下首次启用 webhook 必须指定 --webhook-secret="
  fi
  _webhook_collect_secret "${old_secret:-}"
  local sec="${WEBHOOK_SECRET}"
  sec="$(_webhook_write_site_config "$DOMAIN" "$WEBHOOK_MODE" "$GIT_REPO" "${WEBHOOK_RELEASE_NAME:-}" "$sec")"
  WEBHOOK_ENABLE=1
  ok "Webhook 已配置: ${DOMAIN} (${WEBHOOK_MODE})"
  if [[ "$WEBHOOK_MODE" = "release" ]]; then
    if [[ "$st" = "pm2" ]]; then
      info "Gateway 产物将解压到 ${WWW_ROOT}/${DOMAIN}/（CI gateway-release）"
      if container_ok "$(_web_container)"; then
        gen_nginx_pm2 "$DOMAIN" || warn "Caddy 配置写入失败"
        fix_site_readable_for_nginx "$DOMAIN" "pm2" "" || true
        _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已切换为 PM2 反代"
      fi
    elif [[ "$st" = "frontend" ]]; then
      info "静态产物将解压到 ${WWW_ROOT}/${DOMAIN}/（站点根，不用 dist）"
      if container_ok "$(_web_container)"; then
        gen_nginx_frontend "$DOMAIN" "" || warn "Caddy 配置写入失败"
        fix_site_readable_for_nginx "$DOMAIN" "frontend" "" || true
        _caddy_validate_and_reload_soft "$DOMAIN" "Caddy 已切换为站点根目录"
      fi
    fi
  fi
  info "Secret: $(_webhook_secret_prefix "$sec")..."
  [[ -n "${WEBHOOK_SITE_GITHUB_TOKEN:-}" ]] && info "GitHub Token 已写入站点配置"
  [[ -n "${WEBHOOK_SITE_GITEE_TOKEN:-}" ]] && info "Gitee Token 已写入站点配置"
  [[ -n "${WEBHOOK_ASSET_NAME:-}" ]] && info "Release 附件: ${WEBHOOK_ASSET_NAME}"
  if [[ "$WEBHOOK_MODE" = "release" ]]; then
    local _inc; _inc="$(_webhook_read_kv "$(site_webhook_file "$DOMAIN")" incremental)" || _inc="0"
    if [[ "$(_webhook_normalize_incremental "$_inc")" = "1" ]]; then
      info "部署方式: 增量覆盖"
    else
      info "部署方式: 全量替换（下载后清空站点）"
    fi
  fi
  info "回调 URL: $(_webhook_public_callback_url)"
  info "请执行: $0 webhook setup（若尚未安装监听）"
}

_webhook_prompt_notify_url() {
  [[ "${YES:-0}" -eq 1 ]] && return 0
  while true; do
    prompt "异常通知 URL（企业微信/钉钉机器人 webhook，留空保留，- 清除）" "${WEBHOOK_NOTIFY_URL:-}"
    case "$PROMPT_RESULT" in
      -)
        WEBHOOK_NOTIFY_URL=""
        # shellcheck disable=SC2034
        WEBHOOK_NOTIFY_URL_SET=1
        return 0
        ;;
      "") return 0 ;;
      *)
        if [[ "$PROMPT_RESULT" =~ ^https?:// ]]; then
          WEBHOOK_NOTIFY_URL=$PROMPT_RESULT
          # shellcheck disable=SC2034
          WEBHOOK_NOTIFY_URL_SET=1
          return 0
        fi
        warn "须为 http(s) URL"
        interactive_tty_ok || die "WEBHOOK_NOTIFY_URL 须为 http(s) URL"
        ;;
    esac
  done
}

_collect_webhook_setup_interactive() {
  local cli_only="${1:-0}"
  _webhook_load_listener_env

  if [[ -f "$WEBHOOK_LISTENER_ENV" ]]; then
    info "已有 listener.env：mode=${WEBHOOK_PUBLIC_MODE:-local} ${WEBHOOK_BIND:-127.0.0.1}:${WEBHOOK_PORT:-9080}${WEBHOOK_PATH:-/hooks}"
    [[ -n "${WEBHOOK_PROXY_DOMAIN:-}" ]] && info "  反代域名: ${WEBHOOK_PROXY_DOMAIN}"
    [[ -n "${WEBHOOK_NOTIFY_URL:-}" ]] && info "  异常通知: 已配置"
    info "可重新选择以下选项更新配置"
  fi

  if [[ "$cli_only" -eq 1 || "${YES:-0}" -eq 1 ]]; then
    WEBHOOK_PUBLIC_MODE="${WEBHOOK_PUBLIC_MODE:-local}"
    [[ "${WEBHOOK_PUBLIC_MODE}" = "nginx" && -z "${WEBHOOK_PROXY_DOMAIN:-}" ]] \
      && die "Caddy 反代模式需指定 --webhook-proxy-domain="
    return 0
  fi

  local _i _keep=0
  if [[ -f "$WEBHOOK_LISTENER_ENV" && -n "${WEBHOOK_PUBLIC_MODE:-}" ]]; then
    menu_select "Webhook 公网访问方式" \
      "保持当前（${WEBHOOK_PUBLIC_MODE} ${WEBHOOK_BIND:-127.0.0.1}:${WEBHOOK_PORT:-9080}${WEBHOOK_PATH:-/hooks}）" \
      "Caddy 反代（推荐：HTTPS 域名 → 本机 127.0.0.1）" \
      "直接绑定 0.0.0.0（外网直连端口）" \
      "仅本机 127.0.0.1"
    _i=$MENU_SELECT_RESULT
    case "$_i" in
      0) _keep=1 ;;
      1) WEBHOOK_PUBLIC_MODE=nginx; WEBHOOK_BIND="$(_webhook_nginx_bind_addr)" ;;
      2) WEBHOOK_PUBLIC_MODE=bind; WEBHOOK_BIND=0.0.0.0 ;;
      3) WEBHOOK_PUBLIC_MODE=local; WEBHOOK_BIND=127.0.0.1 ;;
    esac
  else
    menu_select "Webhook 公网访问方式" \
      "Caddy 反代（推荐：HTTPS 域名 → 本机 127.0.0.1）" \
      "直接绑定 0.0.0.0（外网直连端口）" \
      "仅本机 127.0.0.1"
    _i=$MENU_SELECT_RESULT
    case "$_i" in
      0) WEBHOOK_PUBLIC_MODE=nginx; WEBHOOK_BIND="$(_webhook_nginx_bind_addr)" ;;
      1) WEBHOOK_PUBLIC_MODE=bind; WEBHOOK_BIND=0.0.0.0 ;;
      2) WEBHOOK_PUBLIC_MODE=local; WEBHOOK_BIND=127.0.0.1 ;;
    esac
  fi

  if [[ "$_keep" -eq 1 ]]; then
    _webhook_prompt_notify_url
    return 0
  fi

  WEBHOOK_PATH="${WEBHOOK_PATH:-/hooks}"
  [[ "$WEBHOOK_PATH" == /* ]] || die "WEBHOOK_PATH 须以 / 开头"

  if [[ "$WEBHOOK_PUBLIC_MODE" = "nginx" ]]; then
    local -a doms=()
    while IFS= read -r d; do doms+=("$d"); done < <(_list_deployed_domains)
    if [[ ${#doms[@]} -gt 0 ]]; then
      local _items=("${doms[@]}" "手动输入域名...")
      menu_select "反代到哪个域名" "${_items[@]}"
      _i=$MENU_SELECT_RESULT
      if [[ "$_i" -lt ${#doms[@]} ]]; then
        WEBHOOK_PROXY_DOMAIN="${doms[$_i]}"
      else
        prompt_required "Webhook 回调域名" "${WEBHOOK_PROXY_DOMAIN:-}"
        WEBHOOK_PROXY_DOMAIN=$PROMPT_RESULT
      fi
    else
      prompt_required "Webhook 回调域名" "${WEBHOOK_PROXY_DOMAIN:-}"
      WEBHOOK_PROXY_DOMAIN=$PROMPT_RESULT
    fi
    [[ -n "$WEBHOOK_PROXY_DOMAIN" ]] || { menu_fail "反代域名不能为空" || return 1; }
    require_domain "$WEBHOOK_PROXY_DOMAIN"
  elif [[ "$WEBHOOK_PUBLIC_MODE" = "bind" ]]; then
    WEBHOOK_BIND="${WEBHOOK_BIND:-0.0.0.0}"
    WEBHOOK_PORT="${WEBHOOK_PORT:-9080}"
  fi

  _webhook_prompt_notify_url
}

cmd_webhook() {
  local sub="${1:-}"
  (( $# > 0 )) && shift
  case "$sub" in
    enable)  parse_args "$@"; cmd_webhook_enable ;;
    disable) parse_args "$@"; cmd_webhook_disable ;;
    setup)   parse_args "$@"; cmd_webhook_setup ;;
    serve)   cmd_webhook_serve ;;
    handle)  parse_args "$@"; cmd_webhook_handle ;;
    list)    parse_args "$@"; cmd_webhook_list ;;
    "")
      # shellcheck disable=SC2034
      local DEPLOY_IN_MENU=1
      while true; do
        hr
        info "Webhook 管理"
        hr
        local _i
        menu_select "请选择" \
          "为站点启用 webhook" \
          "禁用站点 webhook" \
          "安装/更新监听服务 (systemd)" \
          "查看已启用 webhook 的站点" \
          "返回"
        _i=$MENU_SELECT_RESULT
        echo ""
        case "$_i" in
          0) _webhook_reset_configure_state; DOMAIN=""; _run_errexit_tx cmd_webhook_enable ;;
          1) DOMAIN=""; _run_errexit_tx cmd_webhook_disable ;;
          2) _run_errexit_tx cmd_webhook_setup ;;
          3) _run_errexit_tx cmd_webhook_list ;;
          4) return 0 ;;
        esac
        echo ""
        _ui_wait_enter
      done
      ;;
    *) die "未知 webhook 子命令: ${sub}（enable | disable | setup | serve | handle | list）" ;;
  esac
}

_webhook_reset_configure_state() {
  WEBHOOK_MODE=""
  WEBHOOK_RELEASE_NAME=""
  WEBHOOK_SECRET=""
  WEBHOOK_SITE_GITHUB_TOKEN=""
  WEBHOOK_SITE_GITEE_TOKEN=""
  WEBHOOK_ASSET_NAME=""
  WEBHOOK_INCREMENTAL=""
  GIT_REPO=""
}

cmd_webhook_enable() {
  prompt_pick_domain "选择站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"
  _webhook_configure_site || return 0
  declare -F site_conf_sync >/dev/null 2>&1 && site_conf_sync "$DOMAIN"
}

cmd_webhook_disable() {
  prompt_pick_domain "选择站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"
  rm -f "$(site_webhook_file "$DOMAIN")" 2>/dev/null || true
  declare -F site_conf_sync >/dev/null 2>&1 && site_conf_sync "$DOMAIN"
  ok "已禁用 ${DOMAIN} 的 webhook"
}

cmd_webhook_list() {
  echo ""
  hr; info "Webhook 站点"; hr; echo ""
  local conf found=0 domain mode repo rel secret gh_t asset
  for conf in "${NGINX_CONF}"/*.webhook; do
    [[ -f "$conf" ]] || continue
    found=1
    domain=$(basename "$conf" .webhook)
    _validate_domain "$domain" || continue
    mode="$(_webhook_read_kv "$conf" mode)"
    repo="$(_webhook_read_kv "$conf" git_repo)"
    rel="$(_webhook_read_kv "$conf" release_name)"
    secret="$(_webhook_read_kv "$conf" secret)"
    gh_t="$(_webhook_read_kv "$conf" github_token)" || true
    asset="$(_webhook_read_kv "$conf" asset_name)" || true
    local inc
    inc="$(_webhook_read_kv "$conf" incremental)" || inc="0"
    inc="$(_webhook_normalize_incremental "$inc")"
    printf "  %-28s mode:%-8s release:%-16s\n" "$domain" "$mode" "${rel:--}"
    printf "    repo: %s\n" "$repo"
    printf "    secret: %s...\n" "${secret:0:8}"
    [[ -n "$gh_t" ]] && printf "    github_token: 已配置\n"
    [[ -n "$asset" ]] && printf "    asset_name: %s\n" "$asset"
    [[ "$mode" = "release" ]] && printf "    incremental: %s\n" "$([[ "$inc" = 1 ]] && echo yes || echo no)"
  done
  [[ "$found" -eq 0 ]] && info "暂无"
  _webhook_load_listener_env
  echo ""
  info "监听: ${WEBHOOK_BIND}:${WEBHOOK_PORT}${WEBHOOK_PATH}（mode=${WEBHOOK_PUBLIC_MODE:-local}）"
  info "回调 URL: $(_webhook_public_callback_url)"
  [[ -n "${WEBHOOK_NOTIFY_URL:-}" ]] && info "异常通知: 已配置" || info "异常通知: 未配置"
  systemctl is-active lnmp-deploy-webhook &>/dev/null && ok "systemd: lnmp-deploy-webhook 运行中" \
    || warn "systemd: lnmp-deploy-webhook 未运行（执行 webhook setup）"
  echo ""
}

cmd_webhook_setup() {
  local script_path old_mode old_domain new_proxy cli_reconfig=0
  info "配置 Webhook 监听服务..."
  script_path="${SCRIPT_DIR}/deploy-site.sh"

  cli_reconfig=${WEBHOOK_SETUP_CLI:-0}

  _webhook_load_listener_env
  old_mode="${WEBHOOK_PUBLIC_MODE:-local}"
  old_domain="${WEBHOOK_PROXY_DOMAIN:-}"

  _collect_webhook_setup_interactive "$cli_reconfig" || return 0

  if [[ -n "${WEBHOOK_NOTIFY_URL:-}" && ! "$WEBHOOK_NOTIFY_URL" =~ ^https?:// ]]; then
    menu_fail "WEBHOOK_NOTIFY_URL 须为 http(s) URL" || return 0
  fi

  case "${WEBHOOK_PUBLIC_MODE:-local}" in
    nginx|bind|local) ;;
    *) die "无效 WEBHOOK_PUBLIC_MODE: ${WEBHOOK_PUBLIC_MODE}（nginx | bind | local）" ;;
  esac

  WEBHOOK_PORT="${WEBHOOK_PORT:-9080}"
  _validate_port "$WEBHOOK_PORT" || die "无效 WEBHOOK_PORT: ${WEBHOOK_PORT}"
  WEBHOOK_PATH="${WEBHOOK_PATH:-/hooks}"
  _webhook_validate_path "$WEBHOOK_PATH" || die "无效 WEBHOOK_PATH: ${WEBHOOK_PATH}（须以 / 开头且仅含合法路径字符，不能为根 / 或含 ..）"

  new_proxy="${WEBHOOK_PROXY_DOMAIN:-}"

  if [[ "$WEBHOOK_PUBLIC_MODE" = "nginx" ]]; then
    WEBHOOK_BIND="$(_webhook_nginx_bind_addr)"
    [[ -n "$new_proxy" ]] || { menu_fail "Caddy 反代需指定 --webhook-proxy-domain=" || return 0; }
    require_domain "$new_proxy"
    if [[ "$old_mode" = "nginx" && -n "$old_domain" && "$old_domain" != "$new_proxy" ]]; then
      WEBHOOK_PROXY_DOMAIN="$old_domain"
      _webhook_remove_nginx_proxy
    fi
    WEBHOOK_PROXY_DOMAIN="$new_proxy"
  else
    if [[ "$old_mode" = "nginx" && -n "$old_domain" ]]; then
      WEBHOOK_PROXY_DOMAIN="$old_domain"
      _webhook_remove_nginx_proxy
    fi
    WEBHOOK_PROXY_DOMAIN=""
    if [[ "$WEBHOOK_PUBLIC_MODE" = "local" ]]; then
      WEBHOOK_BIND=127.0.0.1
    fi
    [[ -n "$WEBHOOK_BIND" ]] || WEBHOOK_BIND=127.0.0.1
    _webhook_validate_bind "$WEBHOOK_BIND" || die "无效 WEBHOOK_BIND: ${WEBHOOK_BIND}"
  fi

  _webhook_write_listener_env
  _webhook_write_systemd_unit "$script_path"

  if [[ "$WEBHOOK_PUBLIC_MODE" = "nginx" ]]; then
    _webhook_apply_nginx_proxy "$WEBHOOK_PROXY_DOMAIN"
  fi

  systemctl daemon-reload
  systemctl enable lnmp-deploy-webhook
  systemctl restart lnmp-deploy-webhook || die "systemd 启动 lnmp-deploy-webhook 失败（journalctl -u lnmp-deploy-webhook -n 20）"
  local _wh_wait=0 _wh_ready=0
  while (( _wh_wait < 20 )); do
    if systemctl is-active lnmp-deploy-webhook >/dev/null 2>&1; then
      if command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | grep -q ":${WEBHOOK_PORT} "; then
        _wh_ready=1
        break
      elif command -v timeout >/dev/null 2>&1 && timeout 1 bash -c "echo >/dev/tcp/${WEBHOOK_BIND}/${WEBHOOK_PORT}" 2>/dev/null; then
        _wh_ready=1
        break
      fi
    fi
    _wh_wait=$((_wh_wait + 1))
    sleep 1
  done
  [[ "$_wh_ready" -eq 1 ]] || die "Webhook 监听未就绪（${WEBHOOK_BIND}:${WEBHOOK_PORT}）。journalctl -u lnmp-deploy-webhook -n 20"
  ok "Webhook 监听服务已安装"
  _webhook_load_listener_env
  info "本机监听: ${WEBHOOK_BIND}:${WEBHOOK_PORT}${WEBHOOK_PATH}"
  info "回调 URL: $(_webhook_public_callback_url)"
  [[ -n "${WEBHOOK_NOTIFY_URL:-}" ]] && info "异常通知: 已配置" || info "异常通知: 未配置"
  info "GitHub: 事件 release / 签名 X-Hub-Signature-256"
  info "Gitee:  事件 Release Hook / Push Hook(tag) / Header X-Gitee-Token=secret"
  info "CI:     POST JSON event=static-release|gateway-release / Authorization: Bearer <站点 .webhook 内 secret>"
  [[ "$WEBHOOK_PUBLIC_MODE" = "bind" ]] && info "请确保防火墙/安全组已放行 ${WEBHOOK_PORT}/tcp"
}

cmd_webhook_serve() {
  local script_path="${SCRIPT_DIR}/deploy-site.sh"
  _webhook_run_python_server "$script_path"
}

cmd_webhook_handle() {
  [[ -n "$WEBHOOK_BODY_FILE" && -f "$WEBHOOK_BODY_FILE" ]] || die "缺少 --body-file"
  _webhook_assert_incoming_file "$WEBHOOK_BODY_FILE"
  [[ -z "${WEBHOOK_HEADERS_FILE:-}" ]] || _webhook_assert_incoming_file "$WEBHOOK_HEADERS_FILE"
  local nbytes delivery_id gh_sig="" gitee_token=""
  # trap 在 EXIT 时执行，勿引用 local（函数返回后 set -u 会报 unbound variable）
  # shellcheck disable=SC2034
  _WEBHOOK_BODY_CLEAN="$WEBHOOK_BODY_FILE"
  # shellcheck disable=SC2034
  _WEBHOOK_HEADERS_CLEAN="${WEBHOOK_HEADERS_FILE:-}"
  # shellcheck disable=SC2034
  _WEBHOOK_SNAP_BODY=""
  # shellcheck disable=SC2034
  _WEBHOOK_SNAP_HEADERS=""
  _lib_cleanup_register
  WEBHOOK_BODY_FILE="$(_webhook_snapshot_incoming "$WEBHOOK_BODY_FILE")" || die "无法安全读取 webhook body"
  # shellcheck disable=SC2034
  _WEBHOOK_SNAP_BODY="$WEBHOOK_BODY_FILE"
  if [[ -n "${WEBHOOK_HEADERS_FILE:-}" ]]; then
    WEBHOOK_HEADERS_FILE="$(_webhook_snapshot_incoming "$WEBHOOK_HEADERS_FILE")" || die "无法安全读取 webhook headers"
    # shellcheck disable=SC2034
    _WEBHOOK_SNAP_HEADERS="$WEBHOOK_HEADERS_FILE"
  fi
  nbytes="$(_webhook_file_size "$WEBHOOK_BODY_FILE")"
  if [[ "$nbytes" -gt "${WEBHOOK_MAX_BODY_BYTES:-5242880}" ]]; then
    die "webhook body 超过 Content-Length 上限"
  fi
  if [[ -n "${WEBHOOK_HEADERS_FILE:-}" && -f "$WEBHOOK_HEADERS_FILE" ]]; then
    gh_sig="$(_webhook_header_value "$WEBHOOK_HEADERS_FILE" "X-Hub-Signature-256")" || true
    gitee_token="$(_webhook_header_value "$WEBHOOK_HEADERS_FILE" "X-Gitee-Token")" || true
    if [[ -z "${WEBHOOK_EVENT:-}" ]]; then
      WEBHOOK_EVENT="$(_webhook_header_value "$WEBHOOK_HEADERS_FILE" "X-GitHub-Event")" || true
      [[ -n "${WEBHOOK_EVENT:-}" ]] || WEBHOOK_EVENT="$(_webhook_header_value "$WEBHOOK_HEADERS_FILE" "X-Gitee-Event")" || true
    fi
  fi
  delivery_id="$(_webhook_delivery_id_from_headers "${WEBHOOK_HEADERS_FILE:-}" "$WEBHOOK_BODY_FILE")"
  _webhook_acquire_delivery_lock "$delivery_id" || die "无法锁定 webhook delivery"
  if _webhook_delivery_done "$delivery_id"; then
    _webhook_release_delivery_lock
    ok "webhook delivery 已处理: ${delivery_id}"
    return 0
  fi
  _run_errexit_tx _webhook_process_payload "$WEBHOOK_BODY_FILE" "${WEBHOOK_EVENT:-}" "$gh_sig" "$gitee_token" "${WEBHOOK_HEADERS_FILE:-}"
  if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
    warn "webhook handle 结束: payload 处理失败"
    ops_notify_exception "webhook 处理失败" "payload 处理失败"
    _webhook_release_delivery_lock
    return 1
  fi
  _webhook_remember_delivery "$delivery_id" || true
  _webhook_release_delivery_lock
  ok "webhook handle 结束"
}

cmd_rollback() {
  prompt_pick_domain "选择要回退的站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"
  local hf entry backup_dir idx ver
  hf="$(_webhook_history_file "$DOMAIN")"
  [[ -f "$hf" ]] || { menu_fail "无部署历史（${hf}）" || return 0; }

  echo ""
  hr; info "部署历史: ${DOMAIN}"; hr
  _webhook_list_history "$DOMAIN"
  echo ""

  if [[ -n "$ROLLBACK_TO" ]]; then
    if [[ "$ROLLBACK_TO" =~ ^[0-9]+$ ]]; then
      entry="$(_webhook_history_entry "$DOMAIN" "$ROLLBACK_TO")" || { menu_fail "无效序号" || return 0; }
    else
      while IFS= read -r entry; do
        [[ "$entry" = *"|${ROLLBACK_TO}|"* || "$entry" = *"|${ROLLBACK_TO}" ]] && break
        entry=""
      done < "$hf"
      [[ -n "$entry" ]] || { menu_fail "未找到版本: ${ROLLBACK_TO}" || return 0; }
    fi
  elif [[ "$ROLLBACK_INDEX" -gt 0 ]]; then
    entry="$(_webhook_history_entry "$DOMAIN" "$ROLLBACK_INDEX")" || { menu_fail "无效序号" || return 0; }
  elif [[ "${YES:-0}" -ne 1 ]]; then
    local newest
    newest="$(_webhook_history_count "$DOMAIN")"
    [[ "$newest" -gt 0 ]] || { menu_fail "无历史记录" || return 0; }
    while true; do
      prompt "回退到序号（见上表）" "$newest"
      idx=$PROMPT_RESULT
      entry="$(_webhook_history_entry "$DOMAIN" "$idx")" && break
      warn "无效序号"
      interactive_tty_ok || die "无效序号"
    done
  else
    local newest
    newest="$(_webhook_history_count "$DOMAIN")"
    entry="$(_webhook_history_entry "$DOMAIN" "$newest")" || { menu_fail "无历史记录" || return 0; }
  fi

  backup_dir="${entry##*|}"
  ver="${entry#*|}"; ver="${ver%%|*}"
  [[ "${YES:-0}" -eq 0 ]] && ! confirm "确认回退到 ${ver}？" "n" && { warn "已取消"; return 0; }

  hr; info "回退 ${DOMAIN} → ${ver}"; echo ""
  _webhook_acquire_lock "$DOMAIN" || { menu_fail "无法获取站点部署锁" || return 0; }
  _run_errexit_tx _webhook_restore_backup "$DOMAIN" "$backup_dir"
  if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
    _webhook_release_lock "$DOMAIN"
    menu_fail "回退失败" || return 0
  fi
  _webhook_release_lock "$DOMAIN"
  ok "回退完成"
}
