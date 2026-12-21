# shellcheck shell=bash
_bbr_strip_sysctl_conf() {
  local conf="${1:-/etc/sysctl.conf}" tmp
  [[ -f "$conf" ]] || return 0
  tmp="$(mktemp)"
  awk '
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*net\.core\.default_qdisc[[:space:]]*=/ { next }
    /^[[:space:]]*net\.ipv4\.tcp_congestion_control[[:space:]]*=/ { next }
    { print }
  ' "$conf" > "$tmp"
  cat "$tmp" > "$conf"
  rm -f "$tmp"
}

install_bbr() {
  hr; info "安装 BBR"; echo ""

  local kver major minor
  kver=$(uname -r | cut -d- -f1)
  major=$(echo "$kver" | cut -d. -f1)
  minor=$(echo "$kver" | cut -d. -f2)

  if [[ "$major" -gt 4 ]] || { [[ "$major" -eq 4 ]] && [[ "$minor" -ge 9 ]]; }; then
    modprobe tcp_bbr 2>/dev/null || true
    modprobe sch_fq 2>/dev/null || true
    mkdir -p /etc/sysctl.d
    _bbr_strip_sysctl_conf /etc/sysctl.conf
    cat > /etc/sysctl.d/99-lnmp-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
    chmod 644 /etc/sysctl.d/99-lnmp-bbr.conf
    sysctl --system >/dev/null 2>&1 || true
    sysctl -p /etc/sysctl.d/99-lnmp-bbr.conf >/dev/null 2>&1 || {
      sysctl -w net.core.default_qdisc=fq >/dev/null 2>&1 || true
      sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1 || true
    }
    is_bbr_on || die "BBR 未能启用"
    ok "BBR 已启用"
  else
    is_bbr_on && { ok "BBR 已启用"; return 0; }
    die "内核版本 ${kver} < 4.9，不支持 BBR，请升级内核"
  fi
}

uninstall_bbr() {
  hr; info "禁用 BBR"; echo ""
  rm -f /etc/sysctl.d/99-lnmp-bbr.conf
  _bbr_strip_sysctl_conf /etc/sysctl.conf
  # 先加载系统默认 sysctl，再将运行态拥塞算法切回 cubic，避免 /usr/lib/sysctl.d 默认 bbr 反向覆盖
  sysctl --system >/dev/null 2>&1 || true
  sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1 || true
  sysctl -w net.core.default_qdisc=fq_codel >/dev/null 2>&1 || true
  if is_bbr_on; then
    die "BBR 仍处于启用状态"
  fi
  ok "BBR 已禁用"
}
