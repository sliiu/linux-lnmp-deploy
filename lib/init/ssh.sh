# shellcheck shell=bash
_useradd_login() {
  local name="$1" shell="${2:-/bin/bash}"
  local -a args=(-m -s "$shell")
  getent group "$name" >/dev/null 2>&1 && args+=(-g "$name")
  useradd "${args[@]}" "$name"
}

_account_passwd_ready() {
  local u="$1"
  id "$u" &>/dev/null || return 0
  chage -m 0 -M 90 -W 7 -E -1 -d "$(date +%F)" "$u" 2>/dev/null || true
}

_ssh_src_authorized_keys() {
  local u home ak
  for u in "${SUDO_USER:-}" $(_ssh_cloud_logins); do
    [[ -n "$u" && "$u" != "root" ]] || continue
    home=$(getent passwd "$u" | cut -d: -f6 || true)
    ak="${home}/.ssh/authorized_keys"
    [[ -s "$ak" ]] && { printf '%s' "$ak"; return 0; }
  done
  [[ -s /root/.ssh/authorized_keys ]] && { printf '%s' /root/.ssh/authorized_keys; return 0; }
  return 1
}

_ssh_keep_cloud_logins() {
  local u
  [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]] && printf '%s\n' "$SUDO_USER"
  for u in $(_ssh_cloud_logins); do
    id "$u" &>/dev/null && printf '%s\n' "$u"
  done
}

_ssh_user_has_key() {
  local u="$1" home ak
  [[ "$u" = "root" ]] && { [[ -s /root/.ssh/authorized_keys ]]; return $?; }
  home="$(getent passwd "$u" | cut -d: -f6 || true)"
  ak="${home}/.ssh/authorized_keys"
  [[ -n "$home" && -s "$ak" ]]
}

_ssh_current_operator() {
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    printf '%s' "$SUDO_USER"
  else
    printf 'root'
  fi
}

_sshd_effective() {
  local key="$1" dump line k v
  dump="$(sshd -T 2>/dev/null || true)"
  [[ -n "$dump" ]] || return 0
  while IFS= read -r line; do
    k="${line%% *}"
    v="${line#* }"
    if [[ "$k" = "$key" ]]; then
      printf '%s' "$v"
      return 0
    fi
  done <<< "$dump"
  return 0
}

_ssh_password_login_disabled() {
  local v
  v="$(_sshd_effective passwordauthentication)"
  [[ "$v" = "no" ]]
}

_ssh_other_allowusers_have_key() {
  local skip="$1" u list=""
  if declare -F _ssh_config_read_allowusers >/dev/null 2>&1; then
    list="$(_ssh_config_read_allowusers)"
  fi
  [[ -n "$list" ]] || list="$(_ssh_build_allowusers_list)"
  for u in $list; do
    [[ -n "$u" && "$u" != "$skip" ]] || continue
    _ssh_user_has_key "$u" && return 0
  done
  return 1
}

_ssh_assert_operator_can_login() {
  local op
  op="$(_ssh_current_operator)"
  if [[ "$op" = "root" && "${ROOT_LOGIN:-prohibit-password}" = "no" ]]; then
    die "当前以 root 登录且 ROOT_LOGIN=no，关闭密码登录会锁死本次会话；请先创建带公钥的非 root 账户，或使用 --root-login=key"
  fi
  id "$op" &>/dev/null || die "当前登录用户 ${op} 不存在，拒绝关闭密码登录以免锁死"
  _ssh_user_has_key "$op" || die "当前登录用户 ${op} 没有 authorized_keys，拒绝关闭密码登录以免锁死"
}

_ssh_cloud_logins() {
  printf '%s\n' ec2-user ubuntu admin centos fedora debian cloud-user ecs-user
}

_ssh_hardening_dropin() {
  if [[ -f /etc/ssh/sshd_config.d/00-lnmp-hardening.conf ]]; then
    printf '%s' /etc/ssh/sshd_config.d/00-lnmp-hardening.conf
    return 0
  fi
  if [[ -f /etc/ssh/sshd_config.d/99-lnmp-hardening.conf ]]; then
    printf '%s' /etc/ssh/sshd_config.d/99-lnmp-hardening.conf
    return 0
  fi
  printf '%s' /etc/ssh/sshd_config.d/00-lnmp-hardening.conf
}

_ssh_ensure_include_first() {
  local conf="$1" tmp
  tmp="$(mktemp)"
  grep -vE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config.d/\*\.conf' "$conf" > "$tmp" || true
  {
    printf 'Include /etc/ssh/sshd_config.d/*.conf\n'
    cat "$tmp"
  } > "$conf"
  rm -f "$tmp"
}

_ssh_build_allowusers_list() {
  local -a raw=() out=()
  local x y seen
  [[ "${ROOT_LOGIN:-prohibit-password}" != "no" ]] && raw+=(root)
  [[ -n "${WHEEL_USER:-}" ]] && raw+=("$WHEEL_USER")
  [[ -n "${DEVOPS_USER:-}" ]] && raw+=("$DEVOPS_USER")
  [[ -n "${CYBER_ORDINARY:-}" ]] && raw+=("$CYBER_ORDINARY")
  [[ -n "${CYBER_AUDIT:-}" ]] && raw+=("$CYBER_AUDIT")
  [[ -n "${CYBER_SAFE:-}" ]] && raw+=("$CYBER_SAFE")
  [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]] && raw+=("$SUDO_USER")
  raw+=("$(_ssh_current_operator)")
  while IFS= read -r x; do
    [[ -n "$x" ]] && id "$x" &>/dev/null && raw+=("$x")
  done < <(_ssh_cloud_logins)
  if declare -F _ssh_config_read_allowusers &>/dev/null; then
    for x in $(_ssh_config_read_allowusers); do
      raw+=("$x")
    done
  fi
  for x in "${raw[@]}"; do
    [[ -n "$x" ]] || continue
    id "$x" &>/dev/null || continue
    _ssh_user_has_key "$x" || continue
    seen=0
    for y in "${out[@]}"; do [[ "$y" = "$x" ]] && { seen=1; break; }; done
    [[ $seen -eq 0 ]] && out+=("$x")
  done
  echo "${out[*]}"
}

_ssh_unit() {
  if systemctl list-unit-files sshd.service &>/dev/null && systemctl cat sshd.service &>/dev/null; then
    printf 'sshd'
  elif systemctl cat ssh.service &>/dev/null; then
    printf 'ssh'
  else
    printf 'sshd'
  fi
}

_ssh_ensure_selinux_port() {
  local port="$1"
  command -v getenforce >/dev/null 2>&1 || return 0
  [[ "$(getenforce 2>/dev/null || true)" = "Enforcing" ]] || return 0
  if ! command -v semanage >/dev/null 2>&1; then
    if command -v dnf >/dev/null 2>&1; then
      dnf install -y policycoreutils-python-utils || die "无法安装 semanage，拒绝在 SELinux Enforcing 下改 SSH 端口"
    elif command -v yum >/dev/null 2>&1; then
      yum install -y policycoreutils-python || die "无法安装 semanage，拒绝在 SELinux Enforcing 下改 SSH 端口"
    elif command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get update -y || die "apt-get update 失败，无法安装 semanage"
      DEBIAN_FRONTEND=noninteractive apt-get install -y policycoreutils-python-utils || die "无法安装 semanage，拒绝在 SELinux Enforcing 下改 SSH 端口"
    else
      die "SELinux Enforcing 且缺少 semanage，拒绝改 SSH 端口"
    fi
  fi
  command -v semanage >/dev/null 2>&1 || die "SELinux Enforcing 且缺少 semanage，拒绝改 SSH 端口"
  semanage port -a -t ssh_port_t -p tcp "$port" 2>/dev/null \
    || semanage port -m -t ssh_port_t -p tcp "$port" 2>/dev/null \
    || die "无法将端口 ${port} 加入 SELinux ssh_port_t"
}

_ssh_set_directive() {
  local file="$1" key="$2" value="$3"
  if grep -qE "^#*${key}[[:space:]]" "$file" 2>/dev/null; then
    sed -i "s/^#*${key}[[:space:]].*/${key} ${value}/" "$file"
  else
    printf '%s %s\n' "$key" "$value" >> "$file"
  fi
}

_sudo_keep_cloud_nopasswd() {
  local u hash hash_line f=/etc/sudoers.d/zz-cloud-nopasswd lines=""
  for u in "${SUDO_USER:-}" $(_ssh_cloud_logins); do
    [[ -n "$u" && "$u" != "root" ]] || continue
    id "$u" &>/dev/null || continue
    hash_line="$(getent shadow "$u" 2>/dev/null || true)"
    [[ -n "$hash_line" ]] || continue
    hash="${hash_line#*:}"
    hash="${hash%%:*}"
    case "$hash" in
      "!"|"*"|"!!"|!*) ;;
      *) continue ;;
    esac
    lines+="${u} ALL=(ALL) NOPASSWD:ALL"$'\n'
  done
  [[ -n "$lines" ]] || return 0
  printf '%s' "$lines" > "$f"
  chmod 440 "$f"
  command -v visudo >/dev/null || { rm -f "$f"; return 1; }
  if ! visudo -cf "$f" &>/dev/null; then
    rm -f "$f"
    return 1
  fi
}

install_ssh() {
  hr; info "SSH 安全配置"; echo ""

  local sshd_conf="/etc/ssh/sshd_config"
  local dropin_dir="/etc/ssh/sshd_config.d"
  local dropin="${dropin_dir}/00-lnmp-hardening.conf"
  local unit bak allow old_port
  [[ -f "$sshd_conf" ]] || die "sshd_config 不存在"
  [[ "${SSH_PORT:-}" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || die "无效 SSH 端口: ${SSH_PORT:-}"

  bak="${sshd_conf}.bak.$(date +%s)"
  cp "$sshd_conf" "$bak" || die "无法备份 sshd_config"
  [[ -f "${sshd_conf}.pristine" ]] || cp "$sshd_conf" "${sshd_conf}.pristine" || die "无法保存初始 sshd_config"

  _ssh_assert_operator_can_login
  allow="$(_ssh_build_allowusers_list)"
  [[ -n "$allow" ]] || die "没有已存在且配置了公钥的 AllowUsers 账户，拒绝关闭密码登录以免锁死"
  case " ${allow} " in
    *" $(_ssh_current_operator) "*) ;;
    *) die "当前登录用户 $(_ssh_current_operator) 不在 AllowUsers 中，拒绝关闭密码登录以免锁死" ;;
  esac

  # 必须在写入新 Port 之前读取，否则 sshd -T 会返回新端口，旧端口关不掉
  old_port="$(_sshd_effective port)"
  if [[ -z "$old_port" ]]; then
    old_port="$(awk '/^[[:space:]]*Port[[:space:]]+[0-9]+/ {print $2; exit}' "$sshd_conf" 2>/dev/null || true)"
  fi
  [[ -n "$old_port" ]] || old_port=22

  # 先放行新端口并登记 SELinux，再写 drop-in，避免失败后下次 sshd 启动锁死
  if [[ "${SSH_PORT}" != "22" ]]; then
    _ssh_ensure_selinux_port "${SSH_PORT}"
  fi

  if declare -F _firewall_apply_host_ports &>/dev/null; then
    if is_firewall_on || systemctl is-enabled firewalld &>/dev/null; then
      _firewall_apply_host_ports || die "放行 SSH 端口失败"
    fi
  fi

  mkdir -p "$dropin_dir"
  _ssh_ensure_include_first "$sshd_conf"
  rm -f "${dropin_dir}/99-lnmp-hardening.conf"
  {
    if [[ "$ROOT_LOGIN" = "no" ]]; then
      echo "PermitRootLogin no"
    else
      echo "PermitRootLogin prohibit-password"
    fi
    echo "PasswordAuthentication no"
    echo "KbdInteractiveAuthentication no"
    echo "ChallengeResponseAuthentication no"
    echo "PubkeyAuthentication yes"
    echo "Port ${SSH_PORT}"
    echo "AllowUsers ${allow}"
  } > "$dropin"
  chmod 600 "$dropin"

  chmod 600 "$sshd_conf"
  sshd -t || { cp "$bak" "$sshd_conf"; rm -f "$dropin"; die "sshd 配置校验失败，已回滚"; }
  unit="$(_ssh_unit)"
  systemctl restart "$unit" || { cp "$bak" "$sshd_conf"; rm -f "$dropin"; systemctl restart "$unit" || true; die "sshd 重启失败，已回滚"; }
  systemctl is-active "$unit" &>/dev/null || { cp "$bak" "$sshd_conf"; rm -f "$dropin"; systemctl restart "$unit" || true; die "sshd 未运行，已回滚"; }
  if [[ -n "$old_port" && "$old_port" != "$SSH_PORT" ]] && declare -F _firewall_close_port &>/dev/null; then
    _firewall_close_port "$old_port" || die "关闭旧 SSH 端口 ${old_port} 失败"
  fi
  _sudo_keep_cloud_nopasswd
  ok "SSH 配置完成 (端口 ${SSH_PORT})"
}

uninstall_ssh() {
  hr; info "恢复 SSH 默认配置"; echo ""
  local sshd_conf="/etc/ssh/sshd_config"
  local unit restored_port custom_port
  unit="$(_ssh_unit)"
  custom_port="${SSH_PORT:-22}"
  rm -f /etc/ssh/sshd_config.d/00-lnmp-hardening.conf /etc/ssh/sshd_config.d/99-lnmp-hardening.conf
  if [[ -f "${sshd_conf}.pristine" ]]; then
    cp "${sshd_conf}.pristine" "$sshd_conf"
    sshd -t || die "恢复后的 sshd 配置无效"
    restored_port="$(_sshd_effective port)"
    [[ -n "$restored_port" ]] || restored_port=22
    if declare -F _firewall_allow_port &>/dev/null; then
      if is_firewall_on || systemctl is-enabled firewalld &>/dev/null; then
        _firewall_allow_port "$restored_port" || die "恢复 SSH 端口 ${restored_port} 失败"
        if [[ "$restored_port" = "22" ]] && command -v firewall-cmd >/dev/null 2>&1; then
          local _z
          while IFS= read -r _z; do
            [[ -n "$_z" ]] || continue
            firewall-cmd --permanent --zone="$_z" --add-service=ssh >/dev/null 2>&1 || true
            if systemctl is-active firewalld >/dev/null 2>&1; then
              firewall-cmd --zone="$_z" --add-service=ssh >/dev/null 2>&1 || true
            fi
          done < <(_firewall_port_zones)
        fi
      fi
    fi
    systemctl restart "$unit" || die "恢复后 sshd 重启失败，未关闭自定义端口 ${custom_port}"
    systemctl is-active "$unit" &>/dev/null || die "恢复后 sshd 未运行，未关闭自定义端口 ${custom_port}"
    SSH_PORT="$restored_port"
    if [[ -n "$custom_port" && "$custom_port" != "$restored_port" ]] && declare -F _firewall_close_port &>/dev/null; then
      _firewall_close_port "$custom_port" || warn "关闭自定义 SSH 端口 ${custom_port} 失败"
    fi
    declare -F conf_save >/dev/null 2>&1 && conf_save || true
    ok "已恢复初始 SSH 配置"
  else
    warn "未找到初始备份，请手动恢复"
  fi
}

# $1 用户名；$2 模式 interactive（默认）| root（复制 root）| line；$3 line 模式下一行公钥
ensure_user_ssh_access() {
  local u="$1"
  local mode="${2:-interactive}"
  local key_line="${3:-}"
  local home
  home=$(getent passwd "$u" | cut -d: -f6 || true)
  [[ -n "$home" && -d "$home" ]] || { warn "跳过 ${u}：家目录无效"; return 0; }

  mkdir -p "${home}/.ssh"
  chmod 700 "${home}/.ssh"

  local ak="${home}/.ssh/authorized_keys"
  if [[ -s "$ak" ]]; then
    chown -R "${u}:${u}" "${home}/.ssh" 2>/dev/null || true
    return 0
  fi
  case " ${_SSH_ACCESS_ASKED:-} " in
    *" $u "*) return 0 ;;
  esac

  if [[ "$mode" = "root" ]]; then
    local src=""
    src="$(_ssh_src_authorized_keys)" || src=""
    if [[ -n "$src" ]]; then
      cp "$src" "$ak" || true
    else
      warn "${u}：无可用 authorized_keys 可复制"
    fi
  elif [[ "$mode" = "line" && -n "$key_line" ]]; then
    printf '%s\n' "$key_line" >> "$ak"
  elif [[ "$mode" = "skip" ]]; then
    _SSH_ACCESS_ASKED="${_SSH_ACCESS_ASKED:-} $u"
    chown -R "${u}:${u}" "${home}/.ssh" 2>/dev/null || true
    return 0
  else
    _SSH_ACCESS_ASKED="${_SSH_ACCESS_ASKED:-} $u"
    local src=""
    src="$(_ssh_src_authorized_keys)" || src=""
    if [[ -n "$src" ]] && confirm "将 ${src} 复制到 ${u}？" "y"; then
      cp "$src" "$ak" || true
    fi
    if [[ ! -s "$ak" ]]; then
      local pk=""
      read -rp "  ${u} 的 SSH 公钥一行（留空须控制台手工写入 ~/.ssh/authorized_keys）: " pk </dev/tty
      [[ -n "$pk" ]] && printf '%s\n' "$pk" >> "$ak"
    fi
  fi

  if [[ -s "$ak" ]]; then
    chmod 600 "$ak" 2>/dev/null || true
    ok "${u} 已写入 authorized_keys"
  else
    warn "${u} 未配置 SSH 公钥；仅密钥登录时须从控制台登录后补充"
  fi
  chown -R "${u}:${u}" "${home}/.ssh" 2>/dev/null || true
}

collect_user_ssh_access_into() {
  local u="$1" modevar="$2" linevar="$3"
  local mode="skip" line="" home ak
  home=$(getent passwd "$u" | cut -d: -f6 || true)
  ak="${home}/.ssh/authorized_keys"
  if [[ -n "$home" && -s "$ak" ]]; then
    printf -v "$modevar" '%s' skip
    printf -v "$linevar" '%s' ""
    return 0
  fi
  local src=""
  src="$(_ssh_src_authorized_keys)" || src=""
  if [[ -n "$src" ]] && confirm "将 ${src} 复制到 ${u}？" "y"; then
    mode="root"
  else
    local pk=""
    read -rp "  ${u} 的 SSH 公钥一行（留空须控制台手工写入 ~/.ssh/authorized_keys）: " pk </dev/tty
    printf '\n' >/dev/tty 2>/dev/null || true
    if [[ -n "$pk" ]]; then
      mode="line"
      line="$pk"
    else
      warn "${u} 未配置 SSH 公钥；仅密钥登录时须从控制台登录后补充"
    fi
  fi
  printf -v "$modevar" '%s' "$mode"
  printf -v "$linevar" '%s' "$line"
}

collect_account_password_into() {
  local u="$1" pwdvar="$2" skipvar="$3"
  if id "$u" &>/dev/null; then
    if confirm "${u} 已存在，是否修改密码？" "n"; then
      prompt_secret_confirm_into "新密码" "$pwdvar"
    else
      printf -v "$skipvar" '%s' 1
    fi
  else
    prompt_secret_confirm_into "${u} 密码" "$pwdvar"
  fi
}

# ═══════════════════════════════════════════════
#  用户管理
# ═══════════════════════════════════════════════
setup_devops_user() {
  hr; info "配置 devops 用户: ${DEVOPS_USER}"; echo ""
  [[ -n "${DEVOPS_USER:-}" ]] || { warn "DEVOPS_USER 为空"; return 0; }
  [[ "$DEVOPS_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 DEVOPS_USER: ${DEVOPS_USER}"

  getent group devops >/dev/null 2>&1 || groupadd devops
  getent group lnmp-deploy >/dev/null 2>&1 || groupadd lnmp-deploy

  if ! id "${DEVOPS_USER}" &>/dev/null; then
    local pwd="${DEVOPS_PWD:-}"
    [[ -n "$pwd" ]] || prompt_secret_confirm_into "${DEVOPS_USER} 密码" pwd
    _useradd_login "${DEVOPS_USER}" || die "创建用户失败"
    printf '%s:%s\n' "${DEVOPS_USER}" "$pwd" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${DEVOPS_USER}"
    local _dhome
    _dhome="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
    [[ -n "$_dhome" && -d "$_dhome" ]] || die "无法读取 ${DEVOPS_USER} 家目录"
    chmod 700 "$_dhome"
    ok "${DEVOPS_USER} 创建完成"
  else
    ok "${DEVOPS_USER} 已存在"
    if [[ -n "${DEVOPS_PWD:-}" ]]; then
      printf '%s:%s\n' "${DEVOPS_USER}" "${DEVOPS_PWD}" | chpasswd || die "设置密码失败"
      _account_passwd_ready "${DEVOPS_USER}"
      ok "${DEVOPS_USER} 密码已更新"
    fi
  fi

  gpasswd -d "${DEVOPS_USER}" devops >/dev/null 2>&1 || true
  gpasswd -d "${DEVOPS_USER}" lnmp-deploy >/dev/null 2>&1 || true
  _account_maybe_docker_group "${DEVOPS_USER}"

  mkdir -p /usr/local/bin
  local _sudo_tmp
  _sudo_tmp="$(mktemp)"
  echo "%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh" > "$_sudo_tmp"
  chmod 440 "$_sudo_tmp"
  command -v visudo >/dev/null || { rm -f "$_sudo_tmp"; die "缺少 visudo，拒绝写入 devops sudoers"; }
  if ! visudo -cf "$_sudo_tmp" &>/dev/null; then
    rm -f "$_sudo_tmp"
    die "写入 devops sudoers 失败"
  fi
  mv "$_sudo_tmp" /etc/sudoers.d/devops-deploy
  chmod 440 /etc/sudoers.d/devops-deploy

  ensure_user_ssh_access "${DEVOPS_USER}" "${DEVOPS_SSH_MODE:-interactive}" "${DEVOPS_SSH_LINE:-}"
  _ssh_allowusers_add_user "${DEVOPS_USER}"
  _sudo_keep_cloud_nopasswd
}

setup_wheel_user() {
  hr; info "配置 wheel 管理员: ${WHEEL_USER}"; echo ""
  if [[ -z "$WHEEL_USER" ]]; then return 0; fi
  [[ "$WHEEL_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 WHEEL_USER: ${WHEEL_USER}"

  getent group wheel >/dev/null 2>&1 || groupadd wheel
  command -v visudo >/dev/null || die "缺少 visudo，拒绝写入 wheel sudoers"
  rm -f /etc/sudoers.d/wheel
  printf '%s\n' '%wheel ALL=(ALL) ALL' > /etc/sudoers.d/10-wheel
  chmod 440 /etc/sudoers.d/10-wheel
  if ! visudo -cf /etc/sudoers.d/10-wheel &>/dev/null; then
    rm -f /etc/sudoers.d/10-wheel
    die "写入 wheel sudoers 失败"
  fi

  if ! id "${WHEEL_USER}" &>/dev/null; then
    local pwd="${WHEEL_PWD:-}"
    [[ -n "$pwd" ]] || prompt_secret_confirm_into "${WHEEL_USER} 密码" pwd
    _useradd_login "${WHEEL_USER}" || die "创建用户 ${WHEEL_USER} 失败"
    printf '%s:%s\n' "${WHEEL_USER}" "$pwd" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 创建完成"
  elif [[ -n "${WHEEL_PWD:-}" ]]; then
    printf '%s:%s\n' "${WHEEL_USER}" "${WHEEL_PWD}" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 密码已更新"
  elif [[ "${WHEEL_SKIP_PASSWD_PROMPT:-0}" != 1 ]] && confirm "${WHEEL_USER} 已存在，是否修改密码？" "n"; then
    local pwd
    prompt_secret_confirm_into "新密码" pwd
    printf '%s:%s\n' "${WHEEL_USER}" "$pwd" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 密码已更新"
  fi

  usermod -aG wheel "${WHEEL_USER}" || die "添加 wheel 组失败"
  getent group lnmp-deploy >/dev/null 2>&1 || groupadd lnmp-deploy
  usermod -aG lnmp-deploy "${WHEEL_USER}" 2>/dev/null || true
  _account_maybe_docker_group "${WHEEL_USER}"
  local _whome
  _whome="$(getent passwd "${WHEEL_USER}" | cut -d: -f6 || true)"
  [[ -n "$_whome" && -d "$_whome" ]] || die "无法读取 ${WHEEL_USER} 家目录"
  mkdir -p "${_whome}/.ssh"
  chmod 700 "${_whome}/.ssh"
  chown -R "${WHEEL_USER}:${WHEEL_USER}" "${_whome}/.ssh"

  ensure_user_ssh_access "${WHEEL_USER}" "${WHEEL_SSH_MODE:-interactive}" "${WHEEL_SSH_LINE:-}"
  _ssh_allowusers_add_user "${WHEEL_USER}"
  _sudo_keep_cloud_nopasswd
}

setup_cyber_users() {
  hr; info "等保加固 - 三权分立用户"; echo ""

  local -A roles=([ordinary]="普通用户" [audit]="审计员" [safe]="安全员")
  local -A defaults=([ordinary]="user" [audit]="audit" [safe]="safe")
  local -A vars=([ordinary]="CYBER_ORDINARY" [audit]="CYBER_AUDIT" [safe]="CYBER_SAFE")

  local cyber_ssh_mode="skip" cyber_ssh_line="" cyber_ssh_src=""
  cyber_ssh_src="$(_ssh_src_authorized_keys)" || cyber_ssh_src=""
  if confirm "为三权账户配置 SSH 公钥（禁用口令登录后远程必需）？" "y"; then
    if [[ -n "$cyber_ssh_src" ]] && confirm "各账户从 ${cyber_ssh_src} 复制 authorized_keys？" "y"; then
      cyber_ssh_mode="root"
    else
      read -rp "  统一公钥一行（写入全部三权账户；留空则每个账户分别询问）: " cyber_ssh_line </dev/tty
      if [[ -n "$cyber_ssh_line" ]]; then
        cyber_ssh_mode="line"
      else
        cyber_ssh_mode="each"
      fi
    fi
  fi

  for role in ordinary audit safe; do
    local name
    local _var="${vars[$role]}" _def="${defaults[$role]}"
    [[ -n "${!_var:-}" ]] && _def="${!_var}"
    prompt "${roles[$role]}用户名" "$_def"
    name=$PROMPT_RESULT
    name=$(echo -n "$name" | tr -cd '[:alnum:]_')
    if [[ -z "$name" ]]; then name="${defaults[$role]}"; fi
    [[ "$name" =~ ^[a-zA-Z_][a-zA-Z0-9_]{0,31}$ ]] || { warn "用户名无效: $name"; continue; }

    if id "$name" &>/dev/null; then
      info "${name} 已存在"
      if confirm "是否修改密码？" "n"; then
        local pw
        while true; do
          prompt_secret_confirm_into "新密码 (>=10位，大小写/数字/特殊符至少3类)" pw
          check_passwd_strength "$pw" && break
          warn "复杂度不足"
        done
        printf '%s:%s\n' "${name}" "$pw" | chpasswd || die "设置密码失败"
        _account_passwd_ready "$name"
        ok "${name} 密码已更新"
      fi
    else
      _useradd_login "$name" || { warn "创建 ${name} 失败"; continue; }
      local pw
      while true; do
        prompt_secret_confirm_into "${name} 密码 (>=10位，大小写/数字/特殊符至少3类)" pw
        check_passwd_strength "$pw" && break
        warn "复杂度不足"
      done
      printf '%s:%s\n' "${name}" "$pw" | chpasswd || die "设置密码失败"
      _account_passwd_ready "$name"
      ok "${name} 创建完成"
    fi

    eval "${vars[$role]}='$name'"

    if [[ "$cyber_ssh_mode" = "root" ]]; then
      ensure_user_ssh_access "$name" root
    elif [[ "$cyber_ssh_mode" = "line" ]]; then
      ensure_user_ssh_access "$name" line "$cyber_ssh_line"
    elif [[ "$cyber_ssh_mode" = "each" ]]; then
      ensure_user_ssh_access "$name"
    fi
    _ssh_allowusers_add_user "$name"
  done

  if [[ "$cyber_ssh_mode" = "skip" ]]; then
    warn "三权账户未配置公钥；若 SSH 已仅允许密钥登录，请从控制台为各账号写入 authorized_keys"
  fi

  if [[ -n "${CYBER_ORDINARY:-}" ]]; then
    if confirm "将 ${CYBER_ORDINARY} 设为 devops 部署用户？" "y"; then
      DEVOPS_USER="$CYBER_ORDINARY"
      [[ "${1:-}" = "skip-devops" ]] || setup_devops_user
    fi
  fi

  local _cu _ch
  for _cu in "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
    [[ -n "$_cu" ]] || continue
    _ch="$(getent passwd "$_cu" | cut -d: -f6 || true)"
    [[ -n "$_ch" && -d "$_ch" ]] && chmod 750 "$_ch" 2>/dev/null || true
  done
  if grep -q '^root:[^!*:]' /etc/shadow 2>/dev/null; then
    _account_passwd_ready root
  else
    chage -m 0 -M -1 -E -1 root 2>/dev/null || true
  fi
  chmod 600 /etc/ssh/sshd_config 2>/dev/null || true
  if id "${CYBER_ORDINARY:-}" &>/dev/null && id "${CYBER_AUDIT:-}" &>/dev/null && id "${CYBER_SAFE:-}" &>/dev/null; then
    touch "$CYBERSEC_MARKER"
    ok "等保加固完成"
  else
    rm -f "$CYBERSEC_MARKER"
    die "等保三权账户未全部创建"
  fi
}

_lock_and_remove_login() {
  local u="$1"
  [[ -n "$u" ]] || return 0
  id "$u" &>/dev/null || return 0
  if ! _ssh_allowusers_remove_user "$u"; then
    warn "拒绝删除最后一个 AllowUsers 账户 ${u}，以免锁死 SSH"
    return 1
  fi
  usermod -L "$u" 2>/dev/null || true
  userdel -r "$u" 2>/dev/null || userdel "$u" 2>/dev/null || warn "无法删除用户 ${u}"
}

uninstall_devops() {
  hr; info "卸载 devops 用户"; echo ""
  confirm "删除部署用户 ${DEVOPS_USER:-devops} 及其家目录？" "n" || { warn "已取消"; return 0; }
  rm -f /etc/sudoers.d/devops-deploy
  _lock_and_remove_login "${DEVOPS_USER:-devops}"
  ok "devops 用户已卸载"
}

uninstall_wheel() {
  hr; info "卸载 wheel 管理员"; echo ""
  [[ -n "${WHEEL_USER:-}" ]] || { warn "未配置 WHEEL_USER"; return 0; }
  confirm "删除 wheel 用户 ${WHEEL_USER} 及其家目录？" "n" || { warn "已取消"; return 0; }
  _lock_and_remove_login "${WHEEL_USER}"
  WHEEL_USER=""
  ok "wheel 用户已卸载"
}

uninstall_cyber() {
  hr; info "卸载等保三权账户"; echo ""
  confirm "删除 ordinary/audit/safe 三权账户？" "n" || { warn "已取消"; return 0; }
  local u
  for u in "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
    _lock_and_remove_login "$u"
  done
  rm -f "$CYBERSEC_MARKER"
  CYBER_ORDINARY=""; CYBER_AUDIT=""; CYBER_SAFE=""
  ok "等保账户已卸载"
}

