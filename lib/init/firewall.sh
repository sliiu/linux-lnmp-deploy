# shellcheck shell=bash
_firewall_active_zones() {
  local zones def
  zones="$(firewall-cmd --get-active-zones 2>/dev/null | awk '!/^[[:space:]]/ && NF >= 1 {print $1}' || true)"
  if [[ -n "$zones" ]]; then
    printf '%s\n' "$zones"
    return 0
  fi
  def="$(firewall-cmd --get-default-zone 2>/dev/null | tr -d '[:space:]' || true)"
  printf '%s\n' "${def:-public}"
}

_firewall_target_zones() {
  local iface zone
  iface="$(ip -o route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}' || true)"
  if [[ -n "$iface" && "$iface" != docker0 && "$iface" != lo ]]; then
    zone="$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ -n "$zone" && "$zone" != "nozone" ]]; then
      printf '%s\n' "$zone"
      return 0
    fi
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

# 同时汇总目标 SSH_PORT 与当前运行中的真实 sshd 监听端口，防止改端口前或向导中途失败锁死
_firewall_ssh_ports_to_allow() {
  local p seen=" "
  local -a candidates=("${SSH_PORT:-22}")
  if declare -F _ssh_current_active_ports >/dev/null 2>&1; then
    while IFS= read -r p; do
      [[ -n "$p" ]] && candidates+=("$p")
    done < <(_ssh_current_active_ports)
  else
    { mkdir -p /run/sshd && chmod 0755 /run/sshd; } 2>/dev/null || true
    while IFS= read -r p; do
      [[ -n "$p" ]] && candidates+=("$p")
    done < <(sshd -T 2>/dev/null | awk '$1 == "port" {print $2}' || true)
    if command -v ss >/dev/null 2>&1; then
      while IFS= read -r p; do
        [[ -n "$p" ]] && candidates+=("$p")
      done < <(ss -lntpn 2>/dev/null | awk '/"sshd"/ && $1 == "LISTEN" {sub(/^.*:/, "", $4); print $4}' || true)
    fi
  fi
  for p in "${candidates[@]}"; do
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 )) || continue
    case "$seen" in *" $p "*) continue ;; esac
    seen+="$p "
    printf '%s\n' "$p"
  done
}

_firewall_allow_port() {
  local port="$1" z
  [[ -n "$port" ]] || return 0
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  while IFS= read -r z; do
    [[ -n "$z" ]] || continue
    if ! firewall-cmd --permanent --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="$z" --add-port="${port}/tcp" >/dev/null || return 1
    fi
    if systemctl is-active firewalld >/dev/null 2>&1; then
      if ! firewall-cmd --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
        firewall-cmd --zone="$z" --add-port="${port}/tcp" >/dev/null || return 1
      fi
    fi
  done < <(_firewall_port_zones)
  return 0
}

_firewall_apply_host_ports() {
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  local p
  _firewall_allow_port 80 || return 1
  _firewall_allow_port 443 || return 1
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    _firewall_allow_port "$p" || return 1
  done < <(_firewall_ssh_ports_to_allow)
  if systemctl is-active firewalld >/dev/null 2>&1; then
    firewall-cmd --reload >/dev/null || return 1
  fi
}

_firewall_close_port() {
  local port="$1" z
  [[ -n "$port" && "$port" != "${SSH_PORT:-22}" ]] || return 0
  command -v firewall-cmd >/dev/null 2>&1 || return 0
  while IFS= read -r z; do
    [[ -n "$z" ]] || continue
    if firewall-cmd --permanent --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="$z" --remove-port="${port}/tcp" >/dev/null || return 1
    fi
    if [[ "$port" = "22" ]] && firewall-cmd --permanent --zone="$z" --query-service=ssh >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="$z" --remove-service=ssh >/dev/null || return 1
    fi
    if systemctl is-active firewalld >/dev/null 2>&1; then
      if firewall-cmd --zone="$z" --query-port="${port}/tcp" >/dev/null 2>&1; then
        firewall-cmd --zone="$z" --remove-port="${port}/tcp" >/dev/null || return 1
      fi
      if [[ "$port" = "22" ]] && firewall-cmd --zone="$z" --query-service=ssh >/dev/null 2>&1; then
        firewall-cmd --zone="$z" --remove-service=ssh >/dev/null || return 1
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
  local -a ssh_ports=()
  local p ports_label=""
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    ssh_ports+=("$p")
    ports_label+="${ports_label:+/}${p}"
  done < <(_firewall_ssh_ports_to_allow)
  [[ -n "$ports_label" ]] || ports_label="${SSH_PORT:-22}"

  systemctl enable firewalld
  if command -v firewall-offline-cmd >/dev/null 2>&1 && ! systemctl is-active firewalld >/dev/null 2>&1; then
    _firewall_offline_allow_port 80 || die "离线放行 80 失败"
    _firewall_offline_allow_port 443 || die "离线放行 443 失败"
    for p in ${ssh_ports[@]+"${ssh_ports[@]}"}; do
      _firewall_offline_allow_port "$p" || die "离线放行 SSH 端口 ${p} 失败"
    done
  fi
  systemctl start firewalld || die "启动 firewalld 失败"
  if ! _firewall_apply_host_ports; then
    systemctl stop firewalld 2>/dev/null || true
    die "放行 80/443/${ports_label} 失败，已停止 firewalld 以免锁死 SSH"
  fi
  systemctl enable --now firewalld || die "启动 firewalld 失败"
  if ! _firewall_apply_host_ports; then
    systemctl stop firewalld 2>/dev/null || true
    die "重载防火墙规则失败，已停止 firewalld 以免锁死 SSH"
  fi
  ok "Firewalld 已安装并放行 80/443/${ports_label}"
}

uninstall_firewall() {
  hr; info "卸载 Firewalld"; echo ""
  systemctl stop firewalld 2>/dev/null || true
  systemctl disable firewalld 2>/dev/null || true
  run_pkg remove -y firewalld 2>/dev/null || true
  ok "Firewalld 已卸载"
}
