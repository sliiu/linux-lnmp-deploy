# shellcheck shell=bash

PM2_MARKER="/etc/pm2-init.done"

is_pm2_ok() {
  is_node_ok || return 1
  devops_bash_c 'command -v pm2 &>/dev/null'
}

# 将 pm2 生成的 systemd 单元中可能引用的临时 fnm_multishells 或固定小版本路径统一改写为稳定的 aliases/default
_pm2_sanitize_unit_file() {
  local unit_file="$1" home="${2%/}"
  [[ -f "$unit_file" && -n "$home" ]] || return 0
  local stable_dir="${home}/.local/share/fnm/aliases/default"
  local stable_esc="${stable_dir//\\/\\\\}"
  stable_esc="${stable_esc//&/\\&}"
  stable_esc="${stable_esc//#/\\#}"
  local home_re
  home_re="$(printf '%s' "$home" | sed -e 's/[.[\\*^$()+?{|#]/\\&/g')"
  local tmp_unit
  # 同目录 mktemp + mv，避免 /tmp 的 user_tmp_t SELinux 标签随 mv 带入 /etc/systemd（P2-18）
  tmp_unit="$(mktemp "$(dirname "$unit_file")/.$(basename "$unit_file").XXXXXX")"
  sed -E \
    -e "s#${home_re}/\\.local/state/fnm_multishells/[^/:[:space:]\"']+#${stable_esc}#g" \
    -e "s#${home_re}/\\.local/share/fnm/node-versions/v[^/:[:space:]\"']+/installation#${stable_esc}#g" \
    -e "s#/([^/:[:space:]=\"']+/)*fnm_multishells/[^/:[:space:]\"']+#${stable_esc}#g" \
    -e "s#/([^/:[:space:]=\"']+/)*node-versions/v[^/:[:space:]\"']+/installation#${stable_esc}#g" \
    "$unit_file" > "$tmp_unit"
  chmod 0644 "$tmp_unit" 2>/dev/null || true
  mv -f "$tmp_unit" "$unit_file"
  chmod 0644 "$unit_file" 2>/dev/null || true
  if declare -F _lnmp_restorecon >/dev/null 2>&1; then
    _lnmp_restorecon "$unit_file"
  elif command -v restorecon >/dev/null 2>&1; then
    restorecon -F "$unit_file" >/dev/null 2>&1 || true
  fi
}

# 写入 systemd override drop-in，确保 PM2 在 Docker 网桥就绪后再恢复监听网关 IP 的站点
_pm2_write_systemd_override() {
  local unit="$1"
  local dropin_dir="/etc/systemd/system/${unit}.service.d"
  mkdir -p "$dropin_dir"
  chmod 0755 "$dropin_dir"
  cat > "${dropin_dir}/override.conf" <<'EOF'
[Unit]
Wants=network-online.target docker.service
After=network-online.target docker.service
EOF
  chmod 0644 "${dropin_dir}/override.conf"
  if declare -F _lnmp_restorecon >/dev/null 2>&1; then
    _lnmp_restorecon "$dropin_dir" "${dropin_dir}/override.conf"
  fi
}

# P2-17：pm2 startup 以 root 调用时可能在 ~/.pm2 下留下 root 属主文件，统一归还给 DEVOPS_USER
_pm2_fix_home_owner() {
  local home="${1:-}" grp
  [[ -n "$home" && -d "${home}/.pm2" && ! -L "${home}/.pm2" ]] || return 0
  grp="$(id -gn "${DEVOPS_USER}" 2>/dev/null || true)"
  [[ -n "$grp" ]] || return 0
  chown -R "${DEVOPS_USER}:${grp}" "${home}/.pm2" 2>/dev/null || warn "未能将 ${home}/.pm2 归还给 ${DEVOPS_USER}:${grp}"
}

_pm2_setup_startup() {
  local home unit unit_file default_bin pm2_bin
  home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
  [[ -n "$home" && -d "$home" ]] || { warn "无法获取 ${DEVOPS_USER} 家目录"; return 1; }
  unit="pm2-${DEVOPS_USER}"
  unit_file="/etc/systemd/system/${unit}.service"
  default_bin="${home}/.local/share/fnm/aliases/default/bin"
  pm2_bin="${default_bin}/pm2"

  if [[ ! -x "$pm2_bin" ]]; then
    devops_bash_c "fnm default \"\${NODE_VERSION:-22}\" >/dev/null 2>&1 || true" || true
  fi
  if [[ ! -x "$pm2_bin" ]]; then
    pm2_bin="$(devops_bash_c 'realpath "$(command -v pm2)" 2>/dev/null || command -v pm2' 2>/dev/null || true)"
  fi
  [[ -n "$pm2_bin" && -x "$pm2_bin" ]] || {
    warn "未找到可执行的 pm2 二进制: ${default_bin}/pm2"
    return 1
  }

  env PATH="${default_bin}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    HOME="$home" \
    PM2_HOME="${home}/.pm2" \
    "$pm2_bin" startup systemd -u "${DEVOPS_USER}" --hp "$home" >/dev/null 2>&1 \
    || { warn "PM2 startup systemd 生成失败"; return 1; }

  _pm2_sanitize_unit_file "$unit_file" "$home"
  _pm2_write_systemd_override "$unit"
  _pm2_fix_home_owner "$home"

  systemctl daemon-reload 2>/dev/null || true
  systemctl enable "$unit" 2>/dev/null || true
  systemctl is-enabled "$unit" &>/dev/null || { warn "PM2 systemd 单元未启用: ${unit}"; return 1; }
  ok "PM2 systemd 开机自启已配置（含 After=docker.service）"
}

install_pm2() {
  hr; info "安装 PM2"; echo ""

  if ! is_node_ok; then
    info "PM2 依赖 Node.js，先安装 Node.js"
    install_node
  fi

  info "安装 pm2 ..."
  _node_run_devops "npm install -g pm2@6.0.8"
  local pm2_ver
  pm2_ver="$(devops_bash_c 'pm2 -v' 2>/dev/null || echo '?')"
  ok "pm2: ${pm2_ver}"

  _pm2_setup_startup || die "PM2 systemd 开机自启配置失败"
  devops_bash_c "pm2 save" >/dev/null 2>&1 || true
  _pm2_fix_home_owner "$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"

  printf 'pm2=%s\n' "$pm2_ver" > "$PM2_MARKER"
  chmod 0644 "$PM2_MARKER" 2>/dev/null || true
  ok "PM2 就绪（deploy-site.sh --type=pm2 可用）"
}

uninstall_pm2() {
  hr; info "卸载 PM2"; echo ""

  if id "${DEVOPS_USER}" &>/dev/null; then
    devops_bash_c "pm2 kill" 2>/dev/null || true
    devops_bash_c "pm2 unstartup systemd" 2>/dev/null || true
    devops_bash_c "npm uninstall -g pm2" 2>/dev/null || true
  fi

  systemctl disable "pm2-${DEVOPS_USER}" 2>/dev/null || true
  rm -f "/etc/systemd/system/pm2-${DEVOPS_USER}.service" 2>/dev/null || true
  rm -rf "/etc/systemd/system/pm2-${DEVOPS_USER}.service.d" 2>/dev/null || true
  systemctl daemon-reload 2>/dev/null || true

  rm -f "$PM2_MARKER" 2>/dev/null || true
  ok "PM2 已卸载（Node.js / fnm 保留）"
}
