# shellcheck shell=bash
_firewall_active_zones() {
  local zones
  zones="$(firewall-cmd --get-active-zones 2>/dev/null | awk 'NF==1 && $1 !~ /^[[:space:]]/' || true)"
  if [[ -n "$zones" ]]; then
    printf '%s\n' "$zones"
  else
    echo public
  fi
}

_firewall_target_zones() {
  local iface zone
  iface=$(ip -o route get 1.1.1.1 2>/dev/null | awk '{print $5; exit}' || true)
  if [[ -n "$iface" && "$iface" != docker0 && "$iface" != lo ]]; then
    zone="$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null || true)"
    [[ -n "$zone" && "$zone" != "no zone" ]] && { printf '%s\n' "$zone"; return 0; }
  fi
  _firewall_active_zones
}

_firewall_zone_exists() {
  local want="$1" z
  for z in $(firewall-cmd --get-zones 2>/dev/null); do
    [[ "$z" = "$want" ]] && return 0
  done
  return 1
}

_firewall_port_zones() {
  local z seen=" "
  for z in $(_firewall_target_zones); do
    [[ -n "$z" ]] || continue
    case "$seen" in *" $z "*) continue ;; esac
    seen+="$z "
    printf '%s\n' "$z"
  done
  if _firewall_zone_exists docker; then
    case "$seen" in *" docker "*) ;; *) printf 'docker\n' ;; esac
  fi
}

_firewall_allow_port() {
  local port="$1" z
  [[ -n "$port" ]] || return 0
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  while IFS= read -r z; do
    [[ -n "$z" ]] || continue
    firewall-cmd --permanent --zone="$z" --add-port="${port}/tcp" || return 1
    if systemctl is-active firewalld >/dev/null 2>&1; then
      firewall-cmd --zone="$z" --add-port="${port}/tcp" || return 1
    fi
  done < <(_firewall_port_zones)
}

_firewall_apply_host_ports() {
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  _firewall_allow_port 80 || return 1
  _firewall_allow_port 443 || return 1
  _firewall_allow_port "${SSH_PORT:-22}" || return 1
  if systemctl is-active firewalld >/dev/null 2>&1; then
    firewall-cmd --reload || return 1
  fi
}

_firewall_close_port() {
  local port="$1" z
  [[ -n "$port" && "$port" != "${SSH_PORT:-22}" ]] || return 0
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  while IFS= read -r z; do
    [[ -n "$z" ]] || continue
    if firewall-cmd --permanent --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="$z" --remove-port="${port}/tcp" || return 1
    fi
    if [[ "$port" = "22" ]] && firewall-cmd --permanent --zone="$z" --query-service=ssh >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="$z" --remove-service=ssh || return 1
    fi
    if systemctl is-active firewalld >/dev/null 2>&1; then
      if firewall-cmd --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
        firewall-cmd --zone="$z" --remove-port="${port}/tcp" || return 1
      fi
      if [[ "$port" = "22" ]] && firewall-cmd --zone="$z" --query-service=ssh >/dev/null 2>&1; then
        firewall-cmd --zone="$z" --remove-service=ssh || return 1
      fi
    fi
  done < <(_firewall_port_zones)
  return 0
}

_firewall_offline_allow_port() {
  local port="$1"
  command -v firewall-offline-cmd >/dev/null 2>&1 || return 1
  firewall-offline-cmd --add-port="${port}/tcp" >/dev/null
}

install_firewall() {
  hr; info "安装 Firewalld"; echo ""
  run_pkg install -y firewalld
  systemctl enable firewalld
  if command -v firewall-offline-cmd >/dev/null 2>&1 && ! systemctl is-active firewalld >/dev/null 2>&1; then
    _firewall_offline_allow_port 80 || die "离线放行 80 失败"
    _firewall_offline_allow_port 443 || die "离线放行 443 失败"
    _firewall_offline_allow_port "${SSH_PORT:-22}" || die "离线放行 SSH 失败"
  fi
  systemctl start firewalld || die "启动 firewalld 失败"
  if ! _firewall_apply_host_ports; then
    systemctl stop firewalld 2>/dev/null || true
    die "放行 80/443/${SSH_PORT:-22} 失败，已停止 firewalld 以免锁死 SSH"
  fi
  systemctl enable --now firewalld || die "启动 firewalld 失败"
  if ! _firewall_apply_host_ports; then
    systemctl stop firewalld 2>/dev/null || true
    die "重载防火墙规则失败，已停止 firewalld 以免锁死 SSH"
  fi
  ok "Firewalld 已安装并放行 80/443/${SSH_PORT:-22}"
}

uninstall_firewall() {
  hr; info "卸载 Firewalld"; echo ""
  systemctl stop firewalld 2>/dev/null || true
  systemctl disable firewalld 2>/dev/null || true
  run_pkg remove -y firewalld 2>/dev/null || true
  ok "Firewalld 已卸载"
}

