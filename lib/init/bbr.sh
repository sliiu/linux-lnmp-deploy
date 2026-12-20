# shellcheck shell=bash
install_bbr() {
  hr; info "安装 BBR"; echo ""
  if is_bbr_on; then ok "BBR 已启用"; return 0; fi

  local kver
  kver=$(uname -r | cut -d- -f1)
  local major minor
  major=$(echo "$kver" | cut -d. -f1)
  minor=$(echo "$kver" | cut -d. -f2)

  if [[ "$major" -gt 4 ]] || { [[ "$major" -eq 4 ]] && [[ "$minor" -ge 9 ]]; }; then
    mkdir -p /etc/sysctl.d
    cat > /etc/sysctl.d/99-lnmp-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
    modprobe tcp_bbr 2>/dev/null || true
    sysctl --system >/dev/null 2>&1 || sysctl -p /etc/sysctl.d/99-lnmp-bbr.conf >/dev/null
    is_bbr_on || die "BBR 未能启用"
    ok "BBR 已启用"
  else
    die "内核版本 ${kver} < 4.9，不支持 BBR，请升级内核"
  fi
}

uninstall_bbr() {
  hr; info "禁用 BBR"; echo ""
  rm -f /etc/sysctl.d/99-lnmp-bbr.conf
  sed -i '/net.core.default_qdisc/d' /etc/sysctl.conf 2>/dev/null || true
  sed -i '/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf 2>/dev/null || true
  sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1 || true
  sysctl -w net.core.default_qdisc=fq_codel >/dev/null 2>&1 || true
  sysctl --system >/dev/null 2>&1 || true
  if is_bbr_on; then
    die "BBR 仍处于启用状态"
  fi
  ok "BBR 已禁用"
}

