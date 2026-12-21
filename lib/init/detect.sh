# shellcheck shell=bash
is_bbr_on() {
  local cc
  cc="$(sysctl net.ipv4.tcp_congestion_control 2>/dev/null || true)"
  [[ "$cc" = *bbr* ]]
}
is_firewall_on()  { systemctl is-active firewalld &>/dev/null; }
is_docker_ok()    { command -v docker &>/dev/null && docker info &>/dev/null; }
is_zsh_ok()       { [[ -d /usr/local/share/ohmyzsh ]]; }
is_cybersec_ok()  {
  [[ -f "$CYBERSEC_MARKER" ]] || return 1
  [[ -n "${CYBER_ORDINARY:-}" ]] && id "$CYBER_ORDINARY" &>/dev/null || return 1
  [[ -n "${CYBER_AUDIT:-}" ]] && id "$CYBER_AUDIT" &>/dev/null || return 1
  [[ -n "${CYBER_SAFE:-}" ]] && id "$CYBER_SAFE" &>/dev/null || return 1
}
is_saferm_ok()     { [[ -x /usr/local/bin/saferm ]]; }
_container_name_listed() {
  local names="$1" want="$2"
  [[ $'\n'"${names}"$'\n' == *$'\n'"${want}"$'\n'* ]]
}
container_ok() {
  local n="$1" names
  [[ "$n" = lnmp-* ]] || n="lnmp-${n}"
  names="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  _container_name_listed "$names" "$n"
}
container_any() {
  local n="$1" names
  [[ "$n" = lnmp-* ]] || n="lnmp-${n}"
  names="$(docker ps -a --format '{{.Names}}' 2>/dev/null || true)"
  _container_name_listed "$names" "$n"
}

_docker_compose_v2_standalone_ok() {
  command -v docker-compose &>/dev/null || return 1
  local ver
  ver="$(docker-compose version --short 2>/dev/null || docker-compose version 2>/dev/null || true)"
  [[ "$ver" =~ (^|[[:space:]])v?2\. ]]
}

compose_cmd() {
  if docker compose version &>/dev/null; then
    docker compose "$@"
  elif _docker_compose_v2_standalone_ok; then
    docker-compose "$@"
  else
    die "Docker Compose v2 未安装（不支持旧版 docker-compose v1）"
  fi
}

has_service() {
  [[ ",${LNMP_SERVICES:-}," = *",$1,"* ]]
}

_php_service_deployed() {
  if container_any "php"; then
    return 0
  fi
  if has_service "php" && [[ -n "${COMPOSE_FILE:-}" && -f "${COMPOSE_FILE}" ]] \
     && grep -q 'container_name:[[:space:]]*lnmp-php' "${COMPOSE_FILE}" 2>/dev/null; then
    return 0
  fi
  return 1
}
