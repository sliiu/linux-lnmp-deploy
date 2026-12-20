# shellcheck shell=bash
_php_actual_suffix() {
  local v
  container_ok "$1" || return 0
  v=$(docker exec "$1" php -r 'echo PHP_VERSION;' 2>/dev/null) || true
  [[ -n "$v" ]] && printf '，实际 %s' "$v"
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

show_status() {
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
  elif command -v firewall-cmd &>/dev/null || systemctl list-unit-files firewalld.service &>/dev/null; then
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

  local _ssh_port _ssh_root
  _ssh_port="$(sshd -T 2>/dev/null | awk '/^port / {print $2; exit}')"
  _ssh_root="$(sshd -T 2>/dev/null | awk '/^permitrootlogin / {print $2; exit}')"
  printf "  %-20s %s\n" "SSH 端口" "${_ssh_port:-${SSH_PORT:-22}}"
  printf "  %-20s %s\n" "SSH Root" "${_ssh_root:-${ROOT_LOGIN:-未配置}}"
  printf "  %-20s %s\n" "Devops 用户" "${DEVOPS_USER:-未配置}"
  if [[ -n "${WHEEL_USER:-}" ]]; then printf "  %-20s %s\n" "Wheel 管理员" "$WHEEL_USER"; fi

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
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${_ec}$"; then
      _s="运行中 (PHP ${_ev}$(_php_actual_suffix "$_ec"))"
    elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${_ec}$"; then _s="已停止 (PHP ${_ev})"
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

