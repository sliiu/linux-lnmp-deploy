# shellcheck shell=bash

# ─── 站点类型 / PM2 元数据（存于 conf.d，与 .php-version 同目录）───

site_type_file() { printf '%s/%s.site-type' "$NGINX_CONF" "$1"; }
site_pm2_port_file() { printf '%s/%s.pm2-port' "$NGINX_CONF" "$1"; }
site_pm2_cmd_file() { printf '%s/%s.pm2-cmd' "$NGINX_CONF" "$1"; }
site_pm2_build_file() { printf '%s/%s.pm2-build' "$NGINX_CONF" "$1"; }
site_proxy_pass_file() { printf '%s/%s.proxy-pass' "$NGINX_CONF" "$1"; }

write_site_proxy_pass() {
  local domain="$1" url="$2"
  _write_site_meta_atomic "$(site_proxy_pass_file "$domain")" "$url" 664
}

proxy_pass_for_site() {
  local domain="$1" f t
  f="$(site_proxy_pass_file "$domain")"
  if [[ -f "$f" ]]; then
    t="$(head -n1 "$f" 2>/dev/null || true)"
    t="${t#"${t%%[![:space:]]*}"}"
    t="${t%"${t##*[![:space:]]}"}"
    [[ -n "$t" ]] && { printf '%s' "$t"; return 0; }
  fi
  printf '%s' "${SITE_PROXY_PASS:-}"
}

apply_site_proxy_pass_cli() {
  local domain="$1" v
  [[ "${SITE_PROXY_PASS_CLI:-0}" -ne 1 ]] && return 0
  v="$(_normalize_proxy_pass "${SITE_PROXY_PASS:-}")" || die "无效 --proxy-pass: ${SITE_PROXY_PASS:-<空>}"
  write_site_proxy_pass "$domain" "$v"
  SITE_PROXY_PASS="$v"
  info "站点 ${domain} 反代上游：${v}"
}

write_site_type_file() {
  local domain="$1" stype="$2"
  _write_site_meta_atomic "$(site_type_file "$domain")" "$stype" 664
}

_is_standalone_webhook_caddy() {
  local domain="$1" cf
  [[ ! -f "$(site_type_file "$domain")" ]] || return 1
  cf="$(site_caddy_file "$domain" 2>/dev/null || true)"
  [[ -n "$cf" && -f "$cf" ]] || return 1
  grep -q '^# lnmp-standalone-webhook-proxy$' "$cf" 2>/dev/null
}

_site_type_for_domain() {
  local domain="$1" f t
  f="$(site_type_file "$domain")"
  if [[ -f "$f" ]]; then
    t="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
    case "$t" in
      laravel|frontend|pm2|proxy|spring) printf '%s' "$t"; return 0 ;;
    esac
  fi
  if _is_standalone_webhook_caddy "$domain"; then
    printf 'webhook'
    return 0
  fi
  [[ -f "${WWW_ROOT}/${domain}/artisan" ]] && { printf 'laravel'; return 0; }
  printf 'frontend'
}

# ecosystem 里的 apps[].name 才是 PM2 实际注册的进程名。
# `pm2 start ecosystem.config.* --name` 不会覆盖该字段。
_pm2_ecosystem_file() {
  local site_dir="${WWW_ROOT}/$1"
  if [[ -f "${site_dir}/ecosystem.config.cjs" ]]; then
    printf '%s' "${site_dir}/ecosystem.config.cjs"
  elif [[ -f "${site_dir}/ecosystem.config.js" ]]; then
    printf '%s' "${site_dir}/ecosystem.config.js"
  else
    return 1
  fi
}

_pm2_ecosystem_app_name() {
  local file line
  file="$(_pm2_ecosystem_file "$1")" || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*// ]] && continue
    if [[ "$line" =~ ^[[:space:]]*name:[[:space:]]*[\'\"]([A-Za-z0-9._:-]+)[\'\"] ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return 0
    fi
  done < "$file"
  return 1
}

# 无 ecosystem 名字时的回退名：点号编码为 _dot_，保证按域名唯一。
_pm2_fallback_app_name() {
  printf 'lnmp-%s' "${1//./_dot_}"
}

_pm2_legacy_fallback_app_name() {
  printf 'lnmp-%s' "${1//./-}"
}

# 派生 PM2 等常驻守护进程前关闭当前 shell 打开的 webhook 锁 FD，防止子进程长期占锁死锁
_pm2_devops_bash_c() {
  (
    local _fd
    for _fd in ${_WEBHOOK_LOCK_FD:-} ${_WEBHOOK_DELIVERY_FD:-} ${_WEBHOOK_INHERITED_FDS:-}; do
      [[ "$_fd" =~ ^[0-9]+$ ]] && eval "exec ${_fd}>&-" 2>/dev/null || true
    done
    devops_bash_c "$1"
  )
}

_pm2_drop_legacy_fallback() {
  local domain="$1" app="$2" legacy cwd site_dir real_cwd="" real_site=""
  legacy="$(_pm2_legacy_fallback_app_name "$domain")"
  [[ "$legacy" != "$app" ]] || return 0
  site_dir="${WWW_ROOT}/${domain}"
  _pm2_devops_bash_c "pm2 describe $(_shell_quote "$legacy") &>/dev/null" || return 0
  cwd="$(_pm2_process_cwd "$legacy" 2>/dev/null || true)"
  cwd="${cwd%/}"
  [[ -n "$cwd" && -d "$cwd" ]] && real_cwd="$(cd -P "$cwd" 2>/dev/null && pwd || true)"
  [[ -d "$site_dir" ]] && real_site="$(cd -P "$site_dir" 2>/dev/null && pwd || true)"
  if [[ "$cwd" = "${site_dir%/}" || ( -n "$real_cwd" && -n "$real_site" && "$real_cwd" = "$real_site" ) ]]; then
    info "删除旧 PM2 回退进程名 ${legacy}"
    _pm2_devops_bash_c "pm2 delete $(_shell_quote "$legacy")" 2>/dev/null || true
  fi
}

pm2_app_name() {
  local domain="$1" eco
  eco="$(_pm2_ecosystem_app_name "$domain" 2>/dev/null || true)"
  if [[ -n "$eco" ]]; then
    printf '%s' "$eco"
    return 0
  fi
  _pm2_fallback_app_name "$domain"
}

_pm2_jlist() {
  _pm2_devops_bash_c "pm2 jlist 2>/dev/null" || echo "[]"
}

_pm2_process_cwd() {
  local app_name="$1" jlist_output cwd=""
  jlist_output="$(_pm2_jlist)"
  [[ -z "$jlist_output" || "$jlist_output" = "[]" ]] && return 1
  if command -v jq &>/dev/null; then
    cwd="$(echo "$jlist_output" | jq -r --arg n "$app_name" '.[] | select(.name==$n) | .pm2_env.pm_cwd // .pm2_env.PWD // empty' 2>/dev/null | head -n1 || true)"
  elif command -v python3 &>/dev/null; then
    cwd="$(PM2_JLIST="$jlist_output" PM2_APP="$app_name" python3 -c '
import json, os, sys
try:
    apps = json.loads(os.environ.get("PM2_JLIST") or "[]")
    name = os.environ.get("PM2_APP") or ""
    for app in apps:
        if app.get("name") == name:
            env = app.get("pm2_env") or {}
            print(env.get("pm_cwd") or env.get("PWD") or "")
            sys.exit(0)
except Exception:
    pass
' 2>/dev/null || true)"
  fi
  [[ -n "$cwd" ]] || return 1
  printf '%s' "$cwd"
}

_pm2_assert_name_available() {
  local domain="$1" name="$2" f d other cwd site_dir
  site_dir="${WWW_ROOT}/${domain}"
  shopt -s nullglob
  for f in "${NGINX_CONF}"/*.site-type; do
    d="$(basename "$f" .site-type)"
    [[ "$d" = "$domain" ]] && continue
    [[ "$(_site_type_for_domain "$d")" = "pm2" ]] || continue
    other="$(pm2_app_name "$d")"
    if [[ "$other" = "$name" ]]; then
      shopt -u nullglob
      die "PM2 进程名 ${name} 已被站点 ${d} 使用，拒绝部署 ${domain}"
    fi
  done
  shopt -u nullglob
  if cwd="$(_pm2_process_cwd "$name")"; then
    cwd="${cwd%/}"
    if [[ "$cwd" != "$site_dir" && "$cwd" != "${site_dir}/" ]]; then
      die "PM2 进程名 ${name} 已被其他目录占用（${cwd}），拒绝部署 ${domain}"
    fi
  fi
}

_ipv4_is_local() {
  local ip="$1" addrs a
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  addrs="$(ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 || true)"
  while IFS= read -r a; do
    [[ "$a" = "$ip" ]] && return 0
  done <<< "$addrs"
  return 1
}

# Web 容器访问宿主机 PM2 进程用的网关 IP（必须是宿主机本地地址）
_docker_host_gateway() {
  local gw="" c
  c="$(_web_container)"
  if container_ok "$c"; then
    gw="$(docker exec "$c" sh -c "ip route 2>/dev/null | awk '/default/ {print \$3; exit}'" 2>/dev/null || true)"
    _ipv4_is_local "$gw" && { printf '%s' "$gw"; return 0; }
  fi
  gw="$(docker network inspect bridge --format '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null || true)"
  [[ "$gw" = "<no value>" ]] && gw=""
  _ipv4_is_local "$gw" && { printf '%s' "$gw"; return 0; }
  gw="$(ip -4 -o addr show docker0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  [[ -n "$gw" ]] && { printf '%s' "$gw"; return 0; }
  printf '172.17.0.1'
}

_pm2_port_in_use_on_host() {
  local port="$1" out line
  out="$(ss -ltn 2>/dev/null || true)"
  if [[ -n "$out" ]]; then
    while IFS= read -r line; do
      [[ "$line" =~ :${port}[[:space:]] ]] && return 0
    done <<< "$out"
  fi
  out="$(netstat -ltn 2>/dev/null || true)"
  if [[ -n "$out" ]]; then
    while IFS= read -r line; do
      [[ "$line" == *":${port} "* ]] && return 0
    done <<< "$out"
  fi
  return 1
}

_pm2_port_claimed_by_site() {
  local port="$1" exclude="${2:-}" f d p
  for f in "${NGINX_CONF}"/*.pm2-port; do
    [[ -f "$f" ]] || continue
    d="$(basename "$f" .pm2-port)"
    [[ "$d" = "$exclude" ]] && continue
    p="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ "$p" = "$port" ]] && return 0
  done
  return 1
}

allocate_pm2_port() {
  local domain="$1" start port cur
  start="${2:-3000}"
  _validate_port "$start" || start=3000
  port="$start"
  cur="$(pm2_port_for_site "$domain" 2>/dev/null || true)"
  if [[ -n "$cur" ]] && _validate_port "$cur"; then
    if ! _pm2_port_claimed_by_site "$cur" "$domain"; then
      printf '%s' "$cur"
      return 0
    fi
  fi
  while [[ "$port" -le 65535 ]]; do
    _pm2_port_claimed_by_site "$port" "$domain" && { port=$((port + 1)); continue; }
    _pm2_port_in_use_on_host "$port" && { port=$((port + 1)); continue; }
    printf '%s' "$port"
    return 0
  done
  die "无法分配 PM2 端口（${start}+ 均被占用）"
}

pm2_port_for_site() {
  local domain="$1" f p
  f="$(site_pm2_port_file "$domain")"
  [[ -f "$f" ]] || return 1
  p="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
  [[ "$p" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$p"
}

_pm2_cmd_ok() {
  local c="${1:-}"
  [[ -n "$c" ]] || return 1
  [[ "$c" != *$'\n'* && "$c" != *$'\r'* ]] || return 1
  [[ "$c" =~ ^[A-Za-z0-9._/@:+%=,\ -]+$ ]]
}

pm2_start_cmd_for_site() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" f cmd
  f="$(site_pm2_cmd_file "$domain")"
  if [[ -f "$f" ]]; then
    cmd="$(head -n1 "$f" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
    if [[ -n "$cmd" ]]; then
      _pm2_cmd_ok "$cmd" || die "无效 PM2 启动命令"
      printf '%s' "$cmd"
      return 0
    fi
  fi
  if [[ -f "${site_dir}/ecosystem.config.cjs" ]]; then
    if _pm2_ecosystem_app_name "$domain" >/dev/null; then
      printf 'pm2 start ecosystem.config.cjs --env production'
    else
      printf 'pm2 start ecosystem.config.cjs --env production --name %s' "$(_pm2_fallback_app_name "$domain")"
    fi
    return 0
  fi
  if [[ -f "${site_dir}/ecosystem.config.js" ]]; then
    if _pm2_ecosystem_app_name "$domain" >/dev/null; then
      printf 'pm2 start ecosystem.config.js --env production'
    else
      printf 'pm2 start ecosystem.config.js --env production --name %s' "$(_pm2_fallback_app_name "$domain")"
    fi
    return 0
  fi
  if [[ -f "${site_dir}/package.json" ]] && grep -q '"start"' "${site_dir}/package.json" 2>/dev/null; then
    printf 'pm2 start npm --name %s -- start' "$(_pm2_fallback_app_name "$domain")"
    return 0
  fi
  return 1
}

apply_site_pm2_port_cli() {
  local domain="$1" cur=""
  [[ "${SITE_PM2_PORT_CLI:-0}" -ne 1 ]] && return 0
  local v="${SITE_PM2_PORT// /}"
  if [[ -z "$v" || "$v" = "-" || "$v" = "auto" ]]; then
    rm -f "$(site_pm2_port_file "$domain")" 2>/dev/null || true
    info "站点 ${domain} PM2 端口：清除 → 自动分配"
    return 0
  fi
  _validate_port "$v" || die "无效 --pm2-port: $v（须为 1-65535）"
  if _pm2_port_claimed_by_site "$v" "$domain"; then
    die "PM2 端口 ${v} 已被其他站点占用"
  fi
  cur="$(pm2_port_for_site "$domain" 2>/dev/null || true)"
  if [[ "$v" != "$cur" ]] && _pm2_port_in_use_on_host "$v"; then
    die "PM2 端口 ${v} 已被宿主机其他进程监听占用"
  fi
  _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$v" 664
  info "站点 ${domain} PM2 端口：${v}"
}

apply_site_pm2_cmd_cli() {
  local domain="$1"
  [[ "${SITE_PM2_CMD_CLI:-0}" -ne 1 ]] && return 0
  if [[ -z "${SITE_PM2_CMD}" || "${SITE_PM2_CMD}" = "-" ]]; then
    rm -f "$(site_pm2_cmd_file "$domain")" 2>/dev/null || true
    info "站点 ${domain} PM2 启动命令：清除 → 自动检测"
    return 0
  fi
  _pm2_cmd_ok "$SITE_PM2_CMD" || die "无效 --pm2-cmd"
  _write_site_meta_atomic "$(site_pm2_cmd_file "$domain")" "$SITE_PM2_CMD" 664
  info "站点 ${domain} PM2 启动命令：${SITE_PM2_CMD}"
}

apply_site_pm2_build_cli() {
  local domain="$1"
  if [[ "${PM2_BUILD_CLI:-0}" -ne 1 && -z "${PM2_BUILD:-}" ]]; then
    return 0
  fi
  if [[ -z "${PM2_BUILD:-}" || "${PM2_BUILD}" = "-" ]]; then
    rm -f "$(site_pm2_build_file "$domain")" 2>/dev/null || true
    return 0
  fi
  case "$PM2_BUILD" in
    y|n) _write_site_meta_atomic "$(site_pm2_build_file "$domain")" "$PM2_BUILD" 664 ;;
    *) die "无效 --pm2-build: ${PM2_BUILD}（y|n）" ;;
  esac
}

_pm2_effective_build() {
  local domain="$1" f v
  if [[ -n "${PM2_BUILD:-}" ]]; then
    case "$PM2_BUILD" in
      y|n) printf '%s' "$PM2_BUILD"; return 0 ;;
      *) die "无效 --pm2-build: ${PM2_BUILD}（y|n）" ;;
    esac
  fi
  f="$(site_pm2_build_file "$domain")"
  if [[ -f "$f" ]]; then
    v="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
    case "$v" in
      y|n) printf '%s' "$v"; return 0 ;;
    esac
  fi
  printf 'y'
}

_pm2_run_as_devops() {
  local site_dir="$1" cmd="$2" tmp_out rc=0
  tmp_out="$(mktemp)"
  _pm2_devops_bash_c "cd '${site_dir}' && { ${cmd}; }" >"$tmp_out" 2>&1 || rc=$?
  cat "$tmp_out"
  if [[ "$rc" -ne 0 ]]; then
    rm -f "$tmp_out"
    die "PM2/Node 命令失败: ${cmd}"
  fi
  rm -f "$tmp_out"
}

_pm2_systemd_enabled() {
  local st
  st="$(systemctl is-enabled "pm2-${DEVOPS_USER}.service" 2>/dev/null || true)"
  [[ "$st" = "enabled" || "$st" = "enabled-runtime" ]]
}

_pm2_enable_systemd() {
  local home line out unit="pm2-${DEVOPS_USER}.service"
  _pm2_systemd_enabled && return 0
  systemctl enable "$unit" 2>/dev/null || true
  _pm2_systemd_enabled && return 0
  home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
  [[ -n "$home" ]] || return 1
  out="$(devops_bash_c "pm2 startup systemd -u ${DEVOPS_USER} --hp ${home}" 2>&1 || true)"
  line="$(printf '%s\n' "$out" | awk '/sudo env PATH=.*pm2 startup/ {sub(/^sudo /,""); print; exit}' || true)"
  if [[ -n "$line" ]]; then
    eval "$line" >/dev/null 2>&1 || true
  fi
  systemctl enable "$unit" 2>/dev/null || true
  _pm2_systemd_enabled
}

ensure_pm2_runtime() {
  [[ "${_PM2_RUNTIME_OK:-0}" = "1" ]] && return 0
  local out node_v pm2_v
  out="$(devops_bash_c 'node -v && pm2 -v' 2>/dev/null || true)"
  node_v="$(printf '%s\n' "$out" | sed -n '1p')"
  pm2_v="$(printf '%s\n' "$out" | sed -n '2p')"
  [[ -n "$node_v" ]] || die "未找到 node（用户 ${DEVOPS_USER}）；请先执行 init.sh install node"
  [[ -n "$pm2_v" ]] || die "未找到 pm2（用户 ${DEVOPS_USER}）；请先执行 init.sh install pm2"
  ok "Node: ${node_v}  PM2: ${pm2_v}"
  if ! _pm2_enable_systemd; then
    die "PM2 systemd 单元 pm2-${DEVOPS_USER} 未启用。请执行: su - ${DEVOPS_USER} -c 'pm2 startup' && systemctl enable pm2-${DEVOPS_USER}"
  fi
  ok "PM2 systemd 已启用: pm2-${DEVOPS_USER}"
  _PM2_RUNTIME_OK=1
}

_pm2_bind_host() {
  _docker_host_gateway
}

_pm2_env_prefix() {
  local port="$1" host
  host="$(_pm2_bind_host)"
  printf 'PORT=%s HOST=%s NODE_ENV=production' "$port" "$host"
}

_pm2_get_app_status() {
  local app_name="$1"
  local jlist_output status_val=""
  jlist_output="$(_pm2_jlist)"
  [[ -z "$jlist_output" || "$jlist_output" = "[]" ]] && { echo ""; return 0; }

  if command -v jq &>/dev/null; then
    status_val="$(printf '%s' "$jlist_output" | jq -r --arg n "$app_name" '.[] | select(.name==$n) | .pm2_env.status // empty' 2>/dev/null | head -n1 || true)"
  elif command -v python3 &>/dev/null; then
    status_val="$(PM2_JLIST="$jlist_output" PM2_APP="$app_name" python3 -c '
import json, os, sys
try:
    apps = json.loads(os.environ.get("PM2_JLIST") or "[]")
    name = os.environ.get("PM2_APP") or ""
    for app in apps:
        if app.get("name") == name:
            print((app.get("pm2_env") or {}).get("status") or "")
            sys.exit(0)
except Exception:
    pass
' 2>/dev/null || true)"
  fi

  [[ -n "$status_val" ]] && echo "$status_val" || echo ""
}

check_pm2_app_running() {
  local app_name="$1"
  local status
  status="$(_pm2_get_app_status "$app_name")"
  if [[ -z "$status" ]]; then
    return 2
  elif [[ "$status" = "online" ]]; then
    return 0
  else
    return 1
  fi
}

_pm2_wait_app_online() {
  local app_name="$1" max="${2:-15}" i rc=0
  for ((i = 0; i < max; i++)); do
    rc=0
    check_pm2_app_running "$app_name" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
      if [[ "$i" -ge 1 ]]; then
        return 0
      fi
    elif [[ "$rc" -eq 1 && "$i" -ge 2 ]]; then
      _pm2_devops_bash_c "pm2 logs --nostream --lines 30 '${app_name}' 2>&1" || true
      die "PM2 进程 ${app_name} 启动后异常退出（非 online 状态）"
    fi
    sleep 1
  done
  if check_pm2_app_running "$app_name"; then
    return 0
  fi
  _pm2_devops_bash_c "pm2 logs --nostream --lines 30 '${app_name}' 2>&1" || true
  die "PM2 进程 ${app_name} 在 ${max}s 内未进入 online 状态"
}

_pm2_apply_custom_env() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" envfile="${WWW_ROOT}/${domain}/.env" kv k v uk
  [[ ${#CUSTOM_ENV[@]} -gt 0 || ${#UNSET_ENV[@]} -gt 0 ]] || return 0
  mkdir -p "$site_dir"
  if [[ ! -f "$envfile" ]]; then
    [[ ${#CUSTOM_ENV[@]} -gt 0 ]] || return 0
    ( umask 077; : > "$envfile" )
  fi
  for uk in ${UNSET_ENV[@]+"${UNSET_ENV[@]}"}; do
    [[ -n "$uk" ]] || continue
    env_unset "$uk" "$envfile"
  done
  for kv in "${CUSTOM_ENV[@]+"${CUSTOM_ENV[@]}"}"; do
    [[ -n "$kv" ]] || continue
    k="${kv%%=*}"
    v="${kv#*=}"
    env_set "$k" "$v" "$envfile"
  done
  chown "${DEVOPS_USER}:$(_devops_primary_group)" "$envfile" 2>/dev/null || true
  chmod 640 "$envfile" 2>/dev/null || true
}

_pm2_detect_pkg_manager() {
  local site_dir="$1"
  [[ -f "${site_dir}/pnpm-lock.yaml" ]] && { printf 'pnpm'; return 0; }
  [[ -f "${site_dir}/yarn.lock" ]] && { printf 'yarn'; return 0; }
  [[ -f "${site_dir}/package-lock.json" ]] && { printf 'npm'; return 0; }
  [[ -f "${site_dir}/package.json" ]] && { printf 'npm'; return 0; }
  return 1
}

_pm2_install_deps() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" pm
  [[ "${PM2_INSTALL:-y}" != "y" ]] && return 0
  [[ -f "${site_dir}/package.json" ]] || die "未找到 ${site_dir}/package.json"
  pm="$(_pm2_detect_pkg_manager "$site_dir")" || die "无法检测包管理器"
  info "${pm} install..."
  case "$pm" in
    pnpm) _pm2_run_as_devops "$site_dir" "pnpm install --frozen-lockfile || pnpm install" ;;
    yarn) _pm2_run_as_devops "$site_dir" "yarn install --frozen-lockfile || yarn install" ;;
    npm)  _pm2_run_as_devops "$site_dir" "npm ci || npm install" ;;
  esac
  ok "依赖安装完成"
}

_pm2_run_build() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" pm bflag
  bflag="$(_pm2_effective_build "$domain")"
  [[ "$bflag" != "y" ]] && { info "跳过构建（PM2_BUILD=n）"; return 0; }
  [[ -f "${site_dir}/package.json" ]] || return 0
  grep -q '"build"' "${site_dir}/package.json" 2>/dev/null || { info "package.json 无 build 脚本，跳过"; return 0; }
  pm="$(_pm2_detect_pkg_manager "$site_dir")"
  info "${pm} run build..."
  case "$pm" in
    pnpm) _pm2_run_as_devops "$site_dir" "pnpm run build" ;;
    yarn) _pm2_run_as_devops "$site_dir" "yarn run build" ;;
    npm)  _pm2_run_as_devops "$site_dir" "npm run build" ;;
  esac
  ok "构建完成"
}

setup_pm2() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" port app cmd env_prefix
  ensure_pm2_runtime
  apply_site_pm2_port_cli "$domain"
  apply_site_pm2_cmd_cli "$domain"
  apply_site_pm2_build_cli "$domain"
  _pm2_apply_custom_env "$domain"

  port="$(allocate_pm2_port "$domain" "${SITE_PM2_PORT:-3000}")"
  _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$port" 664

  cmd="$(pm2_start_cmd_for_site "$domain")" || die "无法推断 PM2 启动命令；请提供 ecosystem.config.js 或 package.json scripts.start，或使用 --pm2-cmd"
  app="$(pm2_app_name "$domain")"
  _pm2_assert_name_available "$domain" "$app"
  env_prefix="$(_pm2_env_prefix "$port")"

  _pm2_install_deps "$domain"
  _pm2_run_build "$domain"
  _pm2_drop_legacy_fallback "$domain" "$app"

  info "PM2 启动（端口 ${port}）..."
  if _pm2_devops_bash_c "pm2 describe '${app}' &>/dev/null"; then
    _pm2_devops_bash_c "cd '${site_dir}' && ${env_prefix} pm2 reload '${app}' --update-env" \
      || _pm2_devops_bash_c "cd '${site_dir}' && ${env_prefix} ${cmd}" \
      || die "PM2 启动/重载失败: ${app}"
    _pm2_wait_app_online "$app" 15
    _pm2_devops_bash_c "pm2 save" || die "PM2 save 失败"
    ok "PM2 已 reload: ${app}"
  else
    _pm2_devops_bash_c "cd '${site_dir}' && ${env_prefix} ${cmd}" \
      || die "PM2 启动失败: ${app}"
    _pm2_wait_app_online "$app" 15
    _pm2_devops_bash_c "pm2 save" || die "PM2 save 失败"
    ok "PM2 已启动: ${app}（监听 $(_pm2_bind_host):${port}）"
  fi
}

reload_pm2_site() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" port app cmd env_prefix
  [[ "$(_site_type_for_domain "$domain")" = "pm2" ]] || return 0
  ensure_pm2_runtime
  apply_site_pm2_build_cli "$domain"
  _pm2_apply_custom_env "$domain"
  port="$(pm2_port_for_site "$domain" || true)"
  if [[ -z "$port" ]]; then
    port="$(allocate_pm2_port "$domain" "${SITE_PM2_PORT:-3000}")"
    _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$port" 664
  fi
  app="$(pm2_app_name "$domain")"
  _pm2_assert_name_available "$domain" "$app"
  env_prefix="$(_pm2_env_prefix "$port")"

  _pm2_install_deps "$domain"
  _pm2_run_build "$domain"
  _pm2_drop_legacy_fallback "$domain" "$app"

  if _pm2_devops_bash_c "pm2 describe '${app}' &>/dev/null"; then
    info "PM2 reload ${app}..."
    cmd="$(pm2_start_cmd_for_site "$domain")" || die "无法推断 PM2 启动命令（${domain}）"
    _pm2_devops_bash_c "cd '${site_dir}' && ${env_prefix} pm2 reload '${app}' --update-env" \
      || _pm2_devops_bash_c "cd '${site_dir}' && ${env_prefix} ${cmd}" \
      || die "PM2 reload 失败: ${app}"
    _pm2_wait_app_online "$app" 15
    _pm2_devops_bash_c "pm2 save" || die "PM2 save 失败"
    ok "PM2 已 reload"
  else
    warn "PM2 进程 ${app} 不存在，重新 setup..."
    setup_pm2 "$domain"
  fi
}

reload_pm2_site_config_only() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" port app cmd env_prefix
  [[ "$(_site_type_for_domain "$domain")" = "pm2" ]] || return 0
  apply_site_pm2_port_cli "$domain"
  apply_site_pm2_cmd_cli "$domain"
  apply_site_pm2_build_cli "$domain"
  _pm2_apply_custom_env "$domain"
  port="$(pm2_port_for_site "$domain" || true)"
  if [[ -z "$port" ]]; then
    port="$(allocate_pm2_port "$domain" "${SITE_PM2_PORT:-3000}")"
    _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$port" 664
  fi
  [[ "${NO_RESTART:-0}" -eq 1 ]] && return 0
  if ! _pm2_devops_bash_c "command -v pm2 >/dev/null 2>&1" 2>/dev/null; then
    warn "当前环境未检测到 pm2，已仅写入配置元数据"
    return 0
  fi
  app="$(pm2_app_name "$domain")"
  if _pm2_devops_bash_c "pm2 describe $(_shell_quote "$app") &>/dev/null"; then
    env_prefix="$(_pm2_env_prefix "$port")"
    cmd="$(pm2_start_cmd_for_site "$domain" 2>/dev/null || true)"
    info "PM2 配置热重载 ${app}（不重装依赖与构建）..."
    if [[ "${SITE_PM2_CMD_CLI:-0}" -eq 1 && -n "$cmd" ]]; then
      _pm2_devops_bash_c "pm2 delete $(_shell_quote "$app")" 2>/dev/null || true
      _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} ${cmd}" || die "PM2 按新命令启动失败: ${app}"
    else
      _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} pm2 reload $(_shell_quote "$app") --update-env" \
        || { [[ -n "$cmd" ]] && _pm2_devops_bash_c "cd $(_shell_quote "$site_dir") && ${env_prefix} ${cmd}"; } \
        || die "PM2 reload 失败: ${app}"
    fi
    _pm2_wait_app_online "$app" "${PM2_WAIT_MAX:-15}"
    _pm2_devops_bash_c "pm2 save" || die "PM2 save 失败"
    ok "PM2 已按最新配置重载: ${app}"
  fi
}

stop_pm2_site() {
  local domain="$1" app
  [[ "$(_site_type_for_domain "$domain")" = "pm2" ]] || return 0
  app="$(pm2_app_name "$domain")"
  _pm2_drop_legacy_fallback "$domain" "$app"
  if _pm2_devops_bash_c "pm2 describe $(_shell_quote "$app") &>/dev/null"; then
    _pm2_devops_bash_c "pm2 delete $(_shell_quote "$app")" 2>/dev/null || true
    _pm2_devops_bash_c "pm2 save" 2>/dev/null || true
    ok "PM2 进程已删除: ${app}"
  fi
}
