# shellcheck shell=bash
_php_actual_suffix() {
  local v
  container_ok "$1" || return 0
  v=$(docker exec "$1" php -r 'echo PHP_VERSION;' 2>/dev/null) || true
  [[ -n "$v" ]] && printf '，实际 %s' "$v"
  return 0
}

_java_status_image() {
  local label="$1" img="$2"
  if [[ -z "$img" ]]; then
    printf "  %-20s %s\n" "$label" "未配置"
    return 0
  fi
  if java_image_present "$img"; then
    printf "  %-20s %s\n" "$label" "已拉取 ${img}"
  else
    printf "  %-20s %s\n" "$label" "未拉取 ${img}"
  fi
}

_status_os_pretty() {
  local os=""
  if [[ -f /etc/os-release ]]; then
    os="$(awk -F= '/^PRETTY_NAME=/ {v=$2; gsub(/^"|"$|^'\''|'\''$/, "", v); print v; exit}' /etc/os-release 2>/dev/null || true)"
  fi
  [[ -n "$os" ]] || os="$(uname -s 2>/dev/null || echo "Linux")"
  printf '%s' "$os"
}

_status_disk_free_pct() {
  local p="${1:-${DATA_DIR:-/data/docker-lnmp}}"
  while [[ ! -e "$p" && "$p" != "/" && "$p" != "." ]]; do
    p="$(dirname "$p")"
  done
  [[ -e "$p" ]] || p="/"
  df -Pk "$p" 2>/dev/null | awk '
    NR == 2 {
      v = $5
      gsub(/%/, "", v)
      if (v ~ /^[0-9]+$/) print 100 - v
    }
  '
}

_status_cli_links_ready() {
  local bin_dir="${LNMP_BIN_DIR:-/usr/local/bin}" n
  for n in lnmp-init deploy-site.sh deploy-site; do
    [[ -L "${bin_dir}/${n}" ]] || return 1
  done
  return 0
}

_status_ssh_port_str() {
  local _ssh_port=""
  if declare -F _sshd_effective_ports >/dev/null 2>&1 && [[ "$(id -u)" -eq 0 ]]; then
    _ssh_port="$(_sshd_effective_ports | paste -sd ',' - 2>/dev/null || true)"
  elif declare -F _sshd_effective >/dev/null 2>&1 && [[ "$(id -u)" -eq 0 ]]; then
    _ssh_port="$(_sshd_effective port)"
  fi
  printf '%s' "${_ssh_port:-${SSH_PORT:-22}}"
}

_status_ssh_root_str() {
  local _ssh_root=""
  if declare -F _sshd_effective >/dev/null 2>&1 && [[ "$(id -u)" -eq 0 ]]; then
    _ssh_root="$(_sshd_effective permitrootlogin)"
  fi
  printf '%s' "${_ssh_root:-${ROOT_LOGIN:-prohibit-password}}"
}

_status_container_health() {
  local cname="$1" raw=""
  [[ "$cname" = lnmp-* ]] || cname="lnmp-${cname}"
  if raw="$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cname" 2>/dev/null)"; then
    raw="${raw//[[:space:]]/}"
  else
    raw=""
  fi
  [[ -n "$raw" && "$raw" == *"|"* ]] || raw="missing|none"
  printf '%s' "$raw"
}

show_status_json() {
  local os_str kernel_str bbr_bool fw_str ssh_port_str root_login_str
  os_str="$(_status_os_pretty)"
  kernel_str="$(uname -r 2>/dev/null || echo "")"
  if is_bbr_on; then bbr_bool="true"; else bbr_bool="false"; fi

  if is_firewall_on; then
    fw_str="running"
  elif declare -F _ufw_is_active >/dev/null 2>&1 && _ufw_is_active; then
    fw_str="ufw_running"
  elif command -v firewall-cmd &>/dev/null || systemctl cat firewalld.service &>/dev/null 2>&1; then
    fw_str="stopped"
  else
    fw_str="not_installed"
  fi

  ssh_port_str="$(_status_ssh_port_str)"
  root_login_str="$(_status_ssh_root_str)"

  local dk_inst="false" dk_run="false" dk_cli="" dk_eng="" compose_bool="false"
  if command -v docker &>/dev/null; then
    dk_inst="true"
    dk_cli="$(docker version -f '{{.Client.Version}}' 2>/dev/null || true)"
  fi
  if is_docker_ok; then
    dk_run="true"
    dk_eng="$(docker version -f '{{.Server.Version}}' 2>/dev/null || true)"
  fi
  if declare -F _is_docker_compose_v2 >/dev/null 2>&1 && _is_docker_compose_v2; then
    compose_bool="true"
  fi

  local free_pct free_json="null"
  free_pct="$(_status_disk_free_pct "${DATA_DIR:-/data/docker-lnmp}")"
  [[ "$free_pct" =~ ^[0-9]+$ ]] && free_json="$free_pct"

  # lnmp_services 数组
  local svcs_json="" _item first=1
  local -a _svcs=()
  IFS=',' read -ra _svcs <<< "${LNMP_SERVICES:-}"
  for _item in ${_svcs[@]+"${_svcs[@]}"}; do
    _item="${_item//[[:space:]]/}"
    [[ -n "$_item" ]] || continue
    [[ "$first" -eq 1 ]] && first=0 || svcs_json+=","
    svcs_json+="\"$(_json_escape "$_item")\""
  done

  # containers 对象
  local ctrs_json="" c cname c_cfg c_run c_status c_health c_raw c_first=1
  local -a all_svcs=(caddy php mysql postgres redis acme phpmyadmin)
  for c in "${all_svcs[@]}"; do
    cname="lnmp-${c}"
    if has_service "$c"; then c_cfg="true"; else c_cfg="false"; fi
    c_run="false"
    c_status="not_deployed"
    c_health="none"
    if [[ "$dk_run" = "true" ]]; then
      c_raw="$(_status_container_health "$cname")"
      local st="${c_raw%%|*}" hl="${c_raw#*|}"
      c_health="$hl"
      if [[ "$st" = "running" ]]; then
        c_run="true"
        c_status="running"
      elif [[ "$st" != "missing" || "$c_cfg" = "true" ]]; then
        c_status="stopped"
      fi
    elif [[ "$c_cfg" = "true" ]]; then
      c_status="stopped"
    fi
    [[ "$c_first" -eq 1 ]] && c_first=0 || ctrs_json+=","
    ctrs_json+="\"$(_json_escape "$cname")\":{\"configured\":${c_cfg},\"running\":${c_run},\"status\":\"$(_json_escape "$c_status")\",\"health\":\"$(_json_escape "$c_health")\"}"
  done

  local _ev _ec
  if declare -F _php_extra_list >/dev/null 2>&1; then
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      _ec="$(_php_container_name "$_ev")"
      c_run="false"
      c_status="not_deployed"
      c_health="none"
      if [[ "$dk_run" = "true" ]]; then
        c_raw="$(_status_container_health "$_ec")"
        local est="${c_raw%%|*}" ehl="${c_raw#*|}"
        c_health="$ehl"
        if [[ "$est" = "running" ]]; then
          c_run="true"
          c_status="running"
        elif [[ "$est" != "missing" ]]; then
          c_status="stopped"
        fi
      fi
      ctrs_json+=",\"$(_json_escape "$_ec")\":{\"configured\":true,\"running\":${c_run},\"status\":\"$(_json_escape "$c_status")\",\"health\":\"$(_json_escape "$c_health")\"}"
    done < <(_php_extra_list)
  fi

  local node_inst="false" node_ver="" pm2_inst="false" pm2_ver=""
  if is_node_ok; then
    node_inst="true"
    node_ver="$(devops_bash_c 'node -v' 2>/dev/null || echo "")"
  fi
  if is_pm2_ok; then
    pm2_inst="true"
    pm2_ver="$(devops_bash_c 'pm2 -v' 2>/dev/null || echo "")"
  fi

  local dev_u="${DEVOPS_USER:-devops}" dev_exists="false"
  [[ -n "$dev_u" ]] && id "$dev_u" &>/dev/null && dev_exists="true"
  local whl_u="${WHEEL_USER:-}" whl_exists="false"
  [[ -n "$whl_u" ]] && id "$whl_u" &>/dev/null && whl_exists="true"

  local links_ready="false"
  _status_cli_links_ready && links_ready="true"

  printf '{'
  printf '"version":"%s",' "$(_json_escape "${VERSION:-2.0.0}")"
  printf '"os":"%s",' "$(_json_escape "$os_str")"
  printf '"kernel":"%s",' "$(_json_escape "$kernel_str")"
  printf '"bbr":%s,' "$bbr_bool"
  printf '"firewall":"%s",' "$(_json_escape "$fw_str")"
  printf '"ssh_port":"%s",' "$(_json_escape "$ssh_port_str")"
  printf '"root_login":"%s",' "$(_json_escape "$root_login_str")"
  printf '"docker":{"installed":%s,"running":%s,"engine_version":"%s","client_version":"%s","mirrors":"%s"},' \
    "$dk_inst" "$dk_run" "$(_json_escape "$dk_eng")" "$(_json_escape "$dk_cli")" "$(_json_escape "${DOCKER_MIRRORS_STR:-}")"
  printf '"compose_v2":%s,' "$compose_bool"
  printf '"data_dir":"%s",' "$(_json_escape "${DATA_DIR:-/data/docker-lnmp}")"
  printf '"disk_free_pct":%s,' "$free_json"
  printf '"lnmp_services":[%s],' "$svcs_json"
  printf '"containers":{%s},' "$ctrs_json"
  printf '"node":{"installed":%s,"version":"%s"},' "$node_inst" "$(_json_escape "$node_ver")"
  printf '"pm2":{"installed":%s,"version":"%s"},' "$pm2_inst" "$(_json_escape "$pm2_ver")"
  printf '"accounts":{"devops":{"user":"%s","exists":%s},"wheel":{"user":"%s","exists":%s}},' \
    "$(_json_escape "$dev_u")" "$dev_exists" "$(_json_escape "$whl_u")" "$whl_exists"
  printf '"cli_links":{"bin_dir":"%s","ready":%s}' \
    "$(_json_escape "${LNMP_BIN_DIR:-/usr/local/bin}")" "$links_ready"
  printf '}\n'
}

show_status() {
  if [[ "${1:-}" = "--json" || "${INIT_JSON:-0}" = "1" ]]; then
    show_status_json
    return 0
  fi

  echo ""
  hr
  info "环境状态"
  hr
  echo ""

  local _s
  _s=$(is_bbr_on && echo "已启用" || echo "未启用")
  printf "  %-20s %s\n" "BBR" "$_s"

  if is_firewall_on; then
    _s="运行中"
  elif command -v firewall-cmd &>/dev/null || systemctl cat firewalld.service &>/dev/null; then
    _s="已安装但未运行"
  else
    _s="未安装"
  fi
  printf "  %-20s %s\n" "Firewalld" "$_s"

  if is_docker_ok; then
    local _cli _eng
    _cli=$(docker version -f '{{.Client.Version}}' 2>/dev/null || true)
    _eng=$(docker version -f '{{.Server.Version}}' 2>/dev/null || true)
    if [[ -n "$_eng" && -n "$_cli" && "$_eng" != "$_cli" ]]; then
      _s="已安装 (engine ${_eng} / client ${_cli})"
    elif [[ -n "$_eng" ]]; then
      _s="已安装 (engine ${_eng})"
    elif [[ -n "$_cli" ]]; then
      _s="已安装 (${_cli})"
    else
      _s="已安装"
    fi
  else
    if command -v docker &>/dev/null; then
      _s="已安装但引擎未运行"
    else
      _s="未安装"
    fi
  fi
  printf "  %-20s %s\n" "Docker" "$_s"

  if is_zsh_ok; then
    _s="已安装"
  elif command -v zsh &>/dev/null; then
    _s="zsh 已安装，Oh-My-Zsh 未安装"
  else
    _s="未安装"
  fi
  printf "  %-20s %s\n" "Oh-My-Zsh" "$_s"

  _s=$(is_saferm_ok && echo "已安装" || echo "未安装")
  printf "  %-20s %s\n" "saferm" "$_s"

  if is_node_ok; then
    _s="已安装 ($(devops_bash_c 'node -v' 2>/dev/null || echo '?'))"
  else
    _s="未安装"
  fi
  printf "  %-20s %s\n" "Node.js" "$_s"

  if is_pm2_ok; then
    _s="已安装 ($(devops_bash_c 'pm2 -v' 2>/dev/null || echo '?'))"
  else
    _s="未安装"
  fi
  printf "  %-20s %s\n" "PM2" "$_s"

  if is_java_ok; then
    _s="已安装"
  else
    _s="未安装"
  fi
  printf "  %-20s %s\n" "Java 运行时" "$_s"

  _s=$(is_cybersec_ok && echo "已加固" || echo "未配置")
  printf "  %-20s %s\n" "等保" "$_s"

  local _ssh_port _ssh_root _free_pct
  _ssh_port="$(_status_ssh_port_str)"
  _ssh_root="$(_status_ssh_root_str)"
  printf "  %-20s %s\n" "SSH 端口" "${_ssh_port:-${SSH_PORT:-22}}"
  printf "  %-20s %s\n" "SSH Root" "${_ssh_root:-${ROOT_LOGIN:-未配置}}"
  printf "  %-20s %s\n" "Devops 用户" "${DEVOPS_USER:-未配置}"
  if [[ -n "${WHEEL_USER:-}" ]]; then printf "  %-20s %s\n" "Wheel 管理员" "$WHEEL_USER"; fi

  _free_pct="$(_status_disk_free_pct "${DATA_DIR:-/data/docker-lnmp}")"
  if [[ "$_free_pct" =~ ^[0-9]+$ ]]; then
    printf "  %-20s %s (磁盘剩余 %s%%)\n" "数据目录" "${DATA_DIR:-/data/docker-lnmp}" "$_free_pct"
  else
    printf "  %-20s %s\n" "数据目录" "${DATA_DIR:-/data/docker-lnmp}"
  fi

  if _status_cli_links_ready; then
    printf "  %-20s %s\n" "全局命令软链" "已注册 (lnmp-init / deploy-site)"
  else
    printf "  %-20s %s\n" "全局命令软链" "未注册（可执行 init.sh link）"
  fi

  echo ""
  info "LNMP 容器"
  echo ""
  for c in caddy php mysql postgres redis acme phpmyadmin; do
    if container_ok "$c"; then
      _s="运行中"
      if ! has_service "$c"; then
        _s+="（LNMP_SERVICES 未含 ${c}；请编辑 /etc/lnmp-env.conf 或通过 init「更新配置 → LNMP 组件」保存）"
      fi
    elif has_service "$c"; then
      _s="已停止"
    else
      _s="未部署"
    fi
    printf "  %-20s %s\n" "lnmp-${c}" "$_s"
  done
  local _ev _ec
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _ec="$(_php_container_name "$_ev")"
    if container_ok "$_ec"; then
      _s="运行中 (PHP ${_ev}$(_php_actual_suffix "$_ec"))"
    elif container_any "$_ec"; then _s="已停止 (PHP ${_ev})"
    else _s="未部署 (PHP ${_ev})"; fi
    printf "  %-20s %s\n" "${_ec}" "$_s"
  done < <(_php_extra_list)

  echo ""
  has_service "caddy" && ! has_service "php" && printf "  %-20s %s\n" "Caddy 镜像" "${CADDY_IMAGE:-}"
  has_service "mysql" && printf "  %-20s %s\n" "MySQL 镜像" "${MYSQL_IMAGE:-}"
  has_service "postgres" && printf "  %-20s %s\n" "PostgreSQL 镜像" "${POSTGRES_IMAGE:-}"
  has_service "redis" && printf "  %-20s %s\n" "Redis 镜像" "${REDIS_IMAGE:-}"
  has_service "acme" && printf "  %-20s %s\n" "ACME 镜像" "${ACME_IMAGE:-}"
  if has_service "phpmyadmin"; then
    printf "  %-20s %s\n" "phpMyAdmin 镜像" "${PHPMYADMIN_IMAGE:-}"
    printf "  %-20s %s\n" "phpMyAdmin 监听" "${PHPMYADMIN_BIND:-127.0.0.1}:${PHPMYADMIN_PORT:-8080}"
  fi
  if has_service "php"; then
    [[ -n "${PHP_IMAGE:-}" ]] && printf "  %-20s %s\n" "FrankenPHP 镜像" "$PHP_IMAGE"
    printf "  %-20s %s\n" "PHP 版本（默认）" "${PHP_VERSION:-未配置}$(_php_actual_suffix lnmp-php)"
    printf "  %-20s %s\n" "PHP 版本（额外）" "${EXTRA_PHP_VERSIONS:-无}"
    printf "  %-20s %s\n" "PHP 系统源" "${ALPINE_MIRROR:-官方}"
  fi
  printf "  %-20s %s\n" "GitHub 代理" "${GH_PROXY:-无}"
  is_docker_ok && printf "  %-20s %s\n" "Docker 镜像源" "${DOCKER_MIRRORS_STR:-官方}"
  if is_node_ok; then
    printf "  %-20s %s\n" "Node.js 版本" "${NODE_VERSION:-22}"
    printf "  %-20s %s\n" "Node 镜像源" "${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}"
    printf "  %-20s %s\n" "npm registry" "${NPM_REGISTRY:-官方}"
  fi
  _java_status_image "运行镜像" "${JAVA_IMAGE:-}"
  _java_status_image "构建 JDK" "${JAVA_JDK_IMAGE:-}"
  _java_status_image "Maven 镜像" "${MAVEN_IMAGE:-}"
  _java_status_image "Gradle 镜像" "${GRADLE_IMAGE:-}"
  has_service "acme" && printf "  %-20s %s\n" "ACME SSL 默认" "${ACME_SSL_DNS_DEFAULT:-webroot}"
  echo ""
}
