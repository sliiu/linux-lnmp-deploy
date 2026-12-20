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

compose_cmd() {
  if docker compose version &>/dev/null; then
    docker compose "$@"
  elif command -v docker-compose &>/dev/null; then
    docker-compose "$@"
  else
    die "Docker Compose 未安装"
  fi
}

has_service() {
  [[ ",$LNMP_SERVICES," = *",$1,"* ]]
}

