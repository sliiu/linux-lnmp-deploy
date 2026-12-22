# shellcheck shell=bash
_useradd_login() {
  local name="$1" shell="${2:-/bin/bash}"
  local -a args=(-m -s "$shell")
  getent group "$name" >/dev/null 2>&1 && args+=(-g "$name")
  useradd "${args[@]}" "$name"
}

# 常规及服务/管理员账户（root/devops/wheel）禁用 90 天强制过期，避免 PAM 阻断 crond 与 sudo -n
_account_passwd_ready() {
  local u="$1"
  id "$u" &>/dev/null || return 0
  chage -m 0 -M 99999 -E -1 -d "$(date +%F)" "$u" 2>/dev/null || true
}

# 仅在 setup_cyber_users 创建等保专用人工账号（且非 root/DEVOPS_USER/WHEEL_USER）时设置 90 天口令周期
_account_passwd_cyber_policy() {
  local u="$1"
  id "$u" &>/dev/null || return 0
  if [[ "$u" = "root" || "$u" = "${DEVOPS_USER:-}" || "$u" = "${WHEEL_USER:-}" ]]; then
    _account_passwd_ready "$u"
    return 0
  fi
  chage -m 0 -M 90 -W 7 -E -1 -d "$(date +%F)" "$u" 2>/dev/null || true
}

_sshd_ensure_rundir() {
  { mkdir -p /run/sshd && chmod 0755 /run/sshd; } 2>/dev/null || true
}

_write_sudoers_file() {
  local dest="$1" content="$2" tmp
  command -v visudo >/dev/null 2>&1 || die "缺少 visudo，拒绝写入 ${dest}"
  mkdir -p /etc/sudoers.d
  tmp="$(umask 077 && mktemp /etc/sudoers.d/.lnmp-sudoers.XXXXXX)"
  (
    umask 077
    printf '%s\n' "$content" > "$tmp"
  )
  chmod 440 "$tmp"
  if ! visudo -cf "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "sudoers 语法校验失败: ${dest}"
  fi
  mv -f "$tmp" "$dest"
  chmod 440 "$dest"
  if command -v restorecon >/dev/null 2>&1; then restorecon -F "$dest" 2>/dev/null || true; fi
}

# devops-deploy sudoers：同时放行 deploy-site.sh 与 deploy-site 两个 CLI 入口
LNMP_DEPLOY_SUDOERS_LINE='%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site'

# 输出用户主组名（id -gn）；取不到组名时回退数字 gid（id -g）
_ssh_user_primary_group() {
  local u="$1" g=""
  g="$(id -gn "$u" 2>/dev/null)" || g=""
  [[ -n "$g" ]] || { g="$(id -g "$u" 2>/dev/null)" || g=""; }
  [[ -n "$g" ]] || return 1
  printf '%s' "$g"
}

# 将 ~/.ssh（或 authorized_keys）递归改为 用户:主组；失败时大声告警并返回非零，绝不静默吞掉
_ssh_chown_user_ssh() {
  local u="$1" path="$2" grp
  if ! grp="$(_ssh_user_primary_group "$u")"; then
    warn "无法获取 ${u} 的主组，${path} 属主未修正；sshd StrictModes 可能拒绝其公钥登录"
    return 1
  fi
  if ! chown -R "${u}:${grp}" "$path"; then
    warn "chown -R ${u}:${grp} ${path} 失败；sshd StrictModes 可能拒绝其公钥登录"
    return 1
  fi
}

# 输出路径属主 uid（GNU stat -c，回退 BSD stat -f 供 macOS 测试）
_ssh_path_owner_uid() {
  stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null
}

# 输出路径八进制权限位（GNU stat -c %a，回退 BSD stat -f %Lp）
_ssh_path_mode() {
  stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null
}

# authorized_keys 及其父目录 .ssh 必须属于该用户且不可被组/其他用户写，否则 sshd StrictModes 会拒绝
_ssh_user_key_perms_ok() {
  local u="$1" ak="$2" uid p o m
  uid="$(id -u "$u" 2>/dev/null)" || return 1
  [[ "$uid" =~ ^[0-9]+$ ]] || return 1
  for p in "${ak%/*}" "$ak"; do
    o="$(_ssh_path_owner_uid "$p")" || return 1
    [[ "$o" = "$uid" ]] || return 1
    m="$(_ssh_path_mode "$p")" || return 1
    [[ "$m" =~ ^[0-7]+$ ]] || return 1
    (( (8#$m & 8#022) == 0 )) || return 1
  done
}

_ssh_file_has_pubkey() {
  local ak="$1"
  [[ -f "$ak" && -s "$ak" ]] || return 1
  grep -qE '^[[:space:]]*[^#[:space:]]' "$ak" 2>/dev/null
}

_ssh_src_authorized_keys() {
  local u home ak
  for u in "${SUDO_USER:-}" $(_ssh_cloud_logins); do
    [[ -n "$u" && "$u" != "root" ]] || continue
    home=$(getent passwd "$u" | cut -d: -f6 || true)
    ak="${home}/.ssh/authorized_keys"
    _ssh_file_has_pubkey "$ak" && { printf '%s' "$ak"; return 0; }
  done
  _ssh_file_has_pubkey /root/.ssh/authorized_keys && { printf '%s' /root/.ssh/authorized_keys; return 0; }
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
  if [[ "$u" = "root" ]]; then
    ak=/root/.ssh/authorized_keys
  else
    home="$(getent passwd "$u" | cut -d: -f6 || true)"
    [[ -n "$home" ]] || return 1
    ak="${home}/.ssh/authorized_keys"
  fi
  _ssh_file_has_pubkey "$ak" || return 1
  _ssh_user_key_perms_ok "$u" "$ak"
}

_ssh_user_has_sudo() {
  local u="$1"
  [[ -n "$u" && "$u" != "root" ]] || return 1
  id "$u" &>/dev/null || return 1
  if [[ -n "${WHEEL_USER:-}" && "$u" = "$WHEEL_USER" ]] && id -nG "$u" 2>/dev/null | grep -qw wheel; then
    return 0
  fi
  if id -nG "$u" 2>/dev/null | grep -qwE '(wheel|sudo)'; then
    if grep -qE '^[[:space:]]*%(wheel|sudo)[[:space:]]+ALL=' /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
      return 0
    fi
  fi
  if grep -qE "^[[:space:]]*${u}[[:space:]]+ALL=\\(ALL(:ALL)?\\)" /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
    return 0
  fi
  if command -v sudo >/dev/null 2>&1 && sudo -l -U "$u" 2>/dev/null | grep -qE '\(ALL([[:space:]]*:[^)]*)?\)[[:space:]]*(NOPASSWD:[[:space:]]*)?ALL'; then
    return 0
  fi
  return 1
}

_ssh_find_sudo_admin_in_allowusers() {
  local allow="$1" u
  for u in $allow; do
    [[ -n "$u" && "$u" != "root" ]] || continue
    if _ssh_user_has_key "$u" && _ssh_user_has_sudo "$u"; then
      printf '%s' "$u"
      return 0
    fi
  done
  return 1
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
  _sshd_ensure_rundir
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

_sshd_effective_ports() {
  local dump line k v seen=" "
  _sshd_ensure_rundir
  dump="$(sshd -T 2>/dev/null || true)"
  if [[ -n "$dump" ]]; then
    while IFS= read -r line; do
      k="${line%% *}"
      v="${line#* }"
      if [[ "$k" = "port" && "$v" =~ ^[0-9]+$ ]]; then
        case "$seen" in *" $v "*) continue ;; esac
        seen+="$v "
        printf '%s\n' "$v"
      fi
    done <<< "$dump"
  fi
  if [[ "$seen" = " " ]]; then
    while IFS= read -r v; do
      [[ "$v" =~ ^[0-9]+$ ]] || continue
      case "$seen" in *" $v "*) continue ;; esac
      seen+="$v "
      printf '%s\n' "$v"
    done < <(awk '/^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+[0-9]+/ {print $2}' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null || true)
  fi
}

_ssh_current_active_ports() {
  local p seen=" "
  local -a found=()
  while IFS= read -r p; do
    [[ -n "$p" ]] && found+=("$p")
  done < <(_sshd_effective_ports)
  if command -v ss >/dev/null 2>&1; then
    while IFS= read -r p; do
      [[ -n "$p" ]] && found+=("$p")
    done < <(ss -lntpn 2>/dev/null | awk '/"sshd"/ && $1 == "LISTEN" {sub(/^.*:/, "", $4); print $4}' || true)
  fi
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active ssh.socket &>/dev/null; then
    while IFS= read -r p; do
      [[ -n "$p" ]] && found+=("$p")
    done < <(systemctl show -p Listen ssh.socket 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /:[0-9]+$/) {sub(/^.*:/, "", $i); print $i}}' || true)
  fi
  for p in ${found[@]+"${found[@]}"}; do
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 )) || continue
    case "$seen" in *" $p "*) continue ;; esac
    seen+="$p "
    printf '%s\n' "$p"
  done
  [[ "$seen" != " " ]] || printf '22\n'
}

_ssh_port_is_listening() {
  local want="$1" hex
  [[ "$want" =~ ^[0-9]+$ ]] || return 1
  if command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null | awk -v p=":${want}$" '$1 == "LISTEN" && $4 ~ p { found = 1; exit 0 } END { exit(found ? 0 : 1) }'
    return $?
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null | awk -v p=":${want}$" '$6 == "LISTEN" && $4 ~ p { found = 1; exit 0 } END { exit(found ? 0 : 1) }'
    return $?
  fi
  if [[ -r /proc/net/tcp || -r /proc/net/tcp6 ]]; then
    printf -v hex '%04X' "$want"
    awk -v h=":${hex}$" '$4 == "0A" && $2 ~ h { found = 1; exit 0 } END { exit(found ? 0 : 1) }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
    return $?
  fi
  return 1
}

_ssh_wait_port_listening() {
  local want="$1" tries="${2:-10}" i
  for ((i = 0; i < tries; i++)); do
    _ssh_port_is_listening "$want" && return 0
    sleep 0.5 2>/dev/null || sleep 1
  done
  return 1
}

_ufw_is_active() {
  command -v ufw >/dev/null 2>&1 || return 1
  ufw status 2>/dev/null | head -1 | grep -qi '^Status:[[:space:]]*active'
}

_ufw_allow_port() {
  local port="$1"
  [[ -n "$port" ]] || return 0
  _ufw_is_active || return 0
  ufw allow "${port}/tcp" >/dev/null 2>&1
}

_ufw_close_port() {
  local port="$1"
  [[ -n "$port" && "$port" != "${SSH_PORT:-22}" ]] || return 0
  _ufw_is_active || return 0
  ufw --force delete allow "${port}/tcp" >/dev/null 2>&1 || true
  if [[ "$port" = "22" ]]; then
    ufw --force delete allow OpenSSH >/dev/null 2>&1 || true
    ufw --force delete allow ssh >/dev/null 2>&1 || true
  fi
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
  local allow="${1:-}" op admin_u=""
  [[ -n "$allow" ]] || allow="$(_ssh_build_allowusers_list)"
  op="$(_ssh_current_operator)"
  if [[ "$op" = "root" && "${ROOT_LOGIN:-prohibit-password}" = "no" ]]; then
    admin_u="$(_ssh_find_sudo_admin_in_allowusers "$allow" || true)"
    if [[ -n "$admin_u" ]]; then
      warn "当前以 root 执行且 ROOT_LOGIN=no：生效后禁止 root 新建 SSH 连接，请改用管理员账户 ${admin_u}（端口 ${SSH_PORT:-22}）登录"
      return 0
    fi
    die "当前以 root 登录且 ROOT_LOGIN=no，但尚无带 SSH 公钥的 wheel/sudo 管理员账户；请先执行 install wheel 配置公钥，或使用 --root-login=key"
  fi
  id "$op" &>/dev/null || die "当前登录用户 ${op} 不存在，拒绝关闭密码登录以免锁死"
  _ssh_user_has_key "$op" || die "当前登录用户 ${op} 没有有效的 authorized_keys 公钥，拒绝关闭密码登录以免锁死"
  case " ${allow} " in
    *" ${op} "*) ;;
    *) die "当前登录用户 ${op} 不在 AllowUsers 中，拒绝关闭密码登录以免锁死" ;;
  esac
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

_ssh_supports_include() {
  local conf="${1:-/etc/ssh/sshd_config}" probe
  [[ -f "$conf" ]] || return 1
  if [[ "${LNMP_SSH_FORCE_NO_INCLUDE:-0}" = "1" ]]; then
    return 1
  fi
  _sshd_ensure_rundir
  probe="$(mktemp)"
  {
    printf 'Include /etc/ssh/sshd_config.d/*.conf\n'
    grep -vE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$conf" 2>/dev/null || true
  } > "$probe"
  if sshd -t -f "$probe" >/dev/null 2>&1; then
    rm -f "$probe"
    return 0
  fi
  rm -f "$probe"
  return 1
}

_ssh_strip_inline_block() {
  local conf="$1" tmp
  [[ -f "$conf" ]] || return 0
  tmp="$(mktemp)"
  awk '
    /^# >>> lnmp-ssh-hardening >>>$/ { skip = 1; next }
    /^# <<< lnmp-ssh-hardening <<<$/ { skip = 0; next }
    !skip { print }
  ' "$conf" > "$tmp"
  cat "$tmp" > "$conf"
  rm -f "$tmp"
}

# 注释主配置及非本工具 drop-in 中已激活的累加型指令（Port / AllowUsers），避免与 drop-in 多值并存
_ssh_comment_directives_in_file() {
  local file="$1" mode="${2:-both}" tmp
  [[ -f "$file" ]] || return 0
  tmp="$(mktemp)"
  awk -v mode="$mode" '
    /^[[:space:]]*#/ { print; next }
    (mode == "both" || mode == "port") && /^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+/ {
      print "# lnmp-disabled: " $0
      next
    }
    (mode == "both" || mode == "allowusers") && /^[[:space:]]*[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss][[:space:]]+/ {
      print "# lnmp-disabled: " $0
      next
    }
    { print }
  ' "$file" > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}

_ssh_comment_other_dropins() {
  local dropin_dir="${1:-/etc/ssh/sshd_config.d}" mode="${2:-both}" f
  [[ -d "$dropin_dir" ]] || return 0
  for f in "${dropin_dir}"/*.conf; do
    [[ -f "$f" ]] || continue
    case "$(basename "$f")" in
      00-lnmp-hardening.conf|99-lnmp-hardening.conf) continue ;;
    esac
    _ssh_comment_directives_in_file "$f" "$mode"
  done
}

_ssh_ensure_include_first() {
  local conf="$1" tmp
  _ssh_strip_inline_block "$conf"
  tmp="$(mktemp)"
  grep -vE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$conf" > "$tmp" || true
  {
    printf 'Include /etc/ssh/sshd_config.d/*.conf\n'
    cat "$tmp"
  } > "$conf"
  rm -f "$tmp"
}

_ssh_write_inline_hardening_block() {
  local conf="$1" block="$2" tmp
  _ssh_strip_inline_block "$conf"
  tmp="$(mktemp)"
  grep -vE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$conf" > "$tmp" || true
  {
    printf '# >>> lnmp-ssh-hardening >>>\n'
    printf '%s\n' "$block"
    printf '# <<< lnmp-ssh-hardening <<<\n'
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
  local _op
  _op="$(_ssh_current_operator)"
  if [[ "$_op" != "root" || "${ROOT_LOGIN:-prohibit-password}" != "no" ]]; then
    raw+=("$_op")
  fi
  while IFS= read -r x; do
    [[ -n "$x" ]] && id "$x" &>/dev/null && raw+=("$x")
  done < <(_ssh_cloud_logins)
  if declare -F _ssh_config_read_allowusers &>/dev/null; then
    for x in $(_ssh_config_read_allowusers); do
      [[ "$x" = "root" && "${ROOT_LOGIN:-prohibit-password}" = "no" ]] && continue
      raw+=("$x")
    done
  fi
  for x in ${raw[@]+"${raw[@]}"}; do
    [[ -n "$x" ]] || continue
    id "$x" &>/dev/null || continue
    _ssh_user_has_key "$x" || continue
    seen=0
    for y in ${out[@]+"${out[@]}"}; do
      [[ "$y" = "$x" ]] && { seen=1; break; }
    done
    [[ $seen -eq 0 ]] && out+=("$x")
  done
  echo "${out[*]+"${out[*]}"}"
}

_ssh_unit() {
  if systemctl cat ssh.service &>/dev/null && ! [[ -f /usr/lib/systemd/system/sshd.service || -f /lib/systemd/system/sshd.service ]]; then
    printf 'ssh'
  elif systemctl cat sshd.service &>/dev/null; then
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
    local tmp
    tmp="$(mktemp)"
    awk -v k="$key" -v v="$value" '
      !done && $0 ~ "^#*" k "[[:space:]]" { print k " " v; done = 1; next }
      { print }
    ' "$file" > "$tmp"
    cat "$tmp" > "$file"
    rm -f "$tmp"
  else
    printf '%s %s\n' "$key" "$value" >> "$file"
  fi
}

# 仅保留真正无密码占位的云镜像初始免密账号，排除 usermod -L 已锁定账号（!*）与受管角色账号
_sudo_keep_cloud_nopasswd() {
  local u hash hash_line f=/etc/sudoers.d/zz-cloud-nopasswd lines="" seen=" "
  for u in "${SUDO_USER:-}" $(_ssh_cloud_logins); do
    [[ -n "$u" && "$u" != "root" ]] || continue
    case "$seen" in *" $u "*) continue ;; esac
    seen+="$u "
    if [[ "$u" = "${DEVOPS_USER:-}" || "$u" = "${WHEEL_USER:-}" \
       || "$u" = "${CYBER_ORDINARY:-}" || "$u" = "${CYBER_AUDIT:-}" || "$u" = "${CYBER_SAFE:-}" ]]; then
      continue
    fi
    id "$u" &>/dev/null || continue
    hash_line="$(getent shadow "$u" 2>/dev/null || true)"
    [[ -n "$hash_line" ]] || continue
    hash="${hash_line#*:}"
    hash="${hash%%:*}"
    case "$hash" in
      "!"|"*"|"!!") ;;
      *) continue ;;
    esac
    lines+="${u} ALL=(ALL) NOPASSWD:ALL"$'\n'
  done
  if [[ -z "$lines" ]]; then
    rm -f "$f" 2>/dev/null || true
    return 0
  fi
  _write_sudoers_file "$f" "${lines%$'\n'}"
}

_ssh_rollback_install() {
  local bak="$1" sshd_conf="$2" dropin_bak="$3" dropin="$4" unit="$5" had_socket="${6:-0}" had_socket_masked="${7:-0}"
  [[ -f "$bak" ]] && cp "$bak" "$sshd_conf"
  if [[ -n "$dropin_bak" && -f "$dropin_bak" ]]; then
    cp "$dropin_bak" "$dropin"
    chmod 600 "$dropin" 2>/dev/null || true
  else
    rm -f "$dropin"
  fi
  rm -f "$dropin_bak"
  systemctl daemon-reload 2>/dev/null || true
  if [[ "$had_socket" -eq 1 ]]; then
    [[ "$had_socket_masked" -eq 1 ]] || systemctl unmask ssh.socket 2>/dev/null || true
    systemctl enable --now ssh.socket 2>/dev/null || true
  fi
  systemctl restart "$unit" 2>/dev/null || true
}

install_ssh() {
  hr; info "SSH 安全配置"; echo ""

  local sshd_conf="/etc/ssh/sshd_config"
  local dropin_dir="/etc/ssh/sshd_config.d"
  local dropin="${dropin_dir}/00-lnmp-hardening.conf"
  local unit bak dropin_bak="" allow hardening_body op_port
  local had_ssh_socket=0 had_socket_masked=0
  local -a old_ports=()
  [[ -f "$sshd_conf" ]] || die "sshd_config 不存在"
  [[ "${SSH_PORT:-}" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || die "无效 SSH 端口: ${SSH_PORT:-}"

  _sshd_ensure_rundir

  allow="$(_ssh_build_allowusers_list)"
  [[ -n "$allow" ]] || die "没有已存在且配置了公钥的 AllowUsers 账户，拒绝关闭密码登录以免锁死"
  _ssh_assert_operator_can_login "$allow"

  # 在修改配置前收集全部当前有效/监听中的 SSH 端口
  while IFS= read -r op_port; do
    [[ -n "$op_port" ]] && old_ports+=("$op_port")
  done < <(_ssh_current_active_ports)

  bak="${sshd_conf}.bak.$(date +%s)"
  cp "$sshd_conf" "$bak" || die "无法备份 sshd_config"
  [[ -f "${sshd_conf}.pristine" ]] || cp "$sshd_conf" "${sshd_conf}.pristine" || die "无法保存初始 sshd_config"
  if [[ -f "$dropin" ]]; then
    dropin_bak="$(mktemp)"
    cp "$dropin" "$dropin_bak"
  fi

  # 先登记 SELinux 并放行防火墙（firewalld + ufw），确保新旧端口在切换窗口同时可达
  if [[ "${SSH_PORT}" != "22" ]]; then
    _ssh_ensure_selinux_port "${SSH_PORT}"
  fi

  if declare -F _firewall_apply_host_ports &>/dev/null; then
    if is_firewall_on || systemctl is-enabled firewalld &>/dev/null; then
      _firewall_apply_host_ports || die "Firewalld 放行 SSH 端口失败"
    fi
  fi
  if _ufw_is_active; then
    _ufw_allow_port "${SSH_PORT}" || die "UFW 放行 SSH 端口 ${SSH_PORT} 失败"
  fi

  hardening_body="$(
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
  )"

  if _ssh_supports_include "$sshd_conf"; then
    mkdir -p "$dropin_dir"
    _ssh_comment_directives_in_file "$sshd_conf" both
    _ssh_comment_other_dropins "$dropin_dir" both
    _ssh_ensure_include_first "$sshd_conf"
    rm -f "${dropin_dir}/99-lnmp-hardening.conf"
    (
      umask 077
      printf '%s\n' "$hardening_body" > "$dropin"
    )
    chmod 600 "$dropin"
  else
    rm -f "$dropin" "${dropin_dir}/99-lnmp-hardening.conf" 2>/dev/null || true
    _ssh_comment_directives_in_file "$sshd_conf" both
    _ssh_write_inline_hardening_block "$sshd_conf" "$hardening_body"
  fi

  chmod 600 "$sshd_conf"
  unit="$(_ssh_unit)"

  if systemctl is-active ssh.socket &>/dev/null || systemctl is-enabled ssh.socket &>/dev/null; then
    had_ssh_socket=1
    [[ "$(systemctl is-enabled ssh.socket 2>/dev/null || true)" = "masked" ]] && had_socket_masked=1
  fi

  if ! sshd -t; then
    _ssh_rollback_install "$bak" "$sshd_conf" "$dropin_bak" "$dropin" "$unit" 0 0
    die "sshd 配置校验失败，已回滚"
  fi

  systemctl daemon-reload 2>/dev/null || true
  if [[ "$had_ssh_socket" -eq 1 ]]; then
    # Ubuntu 22.10+/24.04 默认启用 ssh.socket 抢占 22 端口，停用并屏蔽 socket 后切回独立 ssh.service
    systemctl disable --now ssh.socket 2>/dev/null || systemctl stop ssh.socket 2>/dev/null || true
    systemctl mask ssh.socket 2>/dev/null || true
    systemctl daemon-reload 2>/dev/null || true
    systemctl unmask "${unit}.service" 2>/dev/null || true
    systemctl enable "${unit}.service" 2>/dev/null || true
  fi

  if ! systemctl restart "$unit"; then
    _ssh_rollback_install "$bak" "$sshd_conf" "$dropin_bak" "$dropin" "$unit" "$had_ssh_socket" "$had_socket_masked"
    die "sshd 重启失败，已回滚（旧端口未关闭）"
  fi
  if ! systemctl is-active "$unit" &>/dev/null; then
    _ssh_rollback_install "$bak" "$sshd_conf" "$dropin_bak" "$dropin" "$unit" "$had_ssh_socket" "$had_socket_masked"
    die "sshd 未运行，已回滚（旧端口未关闭）"
  fi
  if ! _ssh_wait_port_listening "${SSH_PORT}" 12; then
    _ssh_rollback_install "$bak" "$sshd_conf" "$dropin_bak" "$dropin" "$unit" "$had_ssh_socket" "$had_socket_masked"
    die "未检测到 sshd 在新端口 ${SSH_PORT} 处于 LISTEN 状态，已回滚配置（旧端口未关闭）"
  fi
  rm -f "$dropin_bak"

  for op_port in ${old_ports[@]+"${old_ports[@]}"}; do
    [[ -n "$op_port" && "$op_port" != "$SSH_PORT" ]] || continue
    if declare -F _firewall_close_port &>/dev/null; then
      _firewall_close_port "$op_port" || die "关闭旧 SSH 端口 ${op_port} 失败"
    fi
    _ufw_close_port "$op_port"
  done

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
    _sshd_ensure_rundir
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
    if _ufw_is_active; then
      _ufw_allow_port "$restored_port" || die "UFW 恢复放行 SSH 端口 ${restored_port} 失败"
    fi
    systemctl daemon-reload 2>/dev/null || true
    systemctl restart "$unit" || die "恢复后 sshd 重启失败，未关闭自定义端口 ${custom_port}"
    systemctl is-active "$unit" &>/dev/null || die "恢复后 sshd 未运行，未关闭自定义端口 ${custom_port}"
    _ssh_wait_port_listening "$restored_port" 10 || die "恢复后端口 ${restored_port} 未处于 LISTEN 状态，未关闭自定义端口 ${custom_port}"
    SSH_PORT="$restored_port"
    if [[ -n "$custom_port" && "$custom_port" != "$restored_port" ]]; then
      if declare -F _firewall_close_port &>/dev/null; then
        _firewall_close_port "$custom_port" || warn "关闭自定义 SSH 端口 ${custom_port} 失败"
      fi
      _ufw_close_port "$custom_port"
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
  if _ssh_file_has_pubkey "$ak"; then
    _ssh_chown_user_ssh "$u" "${home}/.ssh" || return 1
    return 0
  fi
  case " ${_SSH_ACCESS_ASKED:-} " in
    *" $u "*) return 0 ;;
  esac

  if [[ "$mode" = "interactive" ]] && { [[ "${YES:-0}" -eq 1 ]] || ! interactive_tty_ok; }; then
    mode="root"
  fi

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
    _ssh_chown_user_ssh "$u" "${home}/.ssh" || return 1
    return 0
  else
    _SSH_ACCESS_ASKED="${_SSH_ACCESS_ASKED:-} $u"
    local src=""
    src="$(_ssh_src_authorized_keys)" || src=""
    if [[ -n "$src" ]] && confirm "将 ${src} 复制到 ${u}？" "y"; then
      cp "$src" "$ak" || true
    fi
    if ! _ssh_file_has_pubkey "$ak" && interactive_tty_ok; then
      local pk=""
      read -rp "  ${u} 的 SSH 公钥一行（留空须控制台手工写入 ~/.ssh/authorized_keys）: " pk </dev/tty || pk=""
      printf '\n' >/dev/tty 2>/dev/null || true
      [[ -n "$pk" ]] && printf '%s\n' "$pk" >> "$ak"
    fi
  fi

  if _ssh_file_has_pubkey "$ak"; then
    chmod 600 "$ak" 2>/dev/null || true
    ok "${u} 已写入 authorized_keys"
  else
    warn "${u} 未配置 SSH 公钥；仅密钥登录时须从控制台登录后补充"
  fi
  _ssh_chown_user_ssh "$u" "${home}/.ssh" || return 1
}

collect_user_ssh_access_into() {
  local u="$1" modevar="$2" linevar="$3"
  local mode="skip" line="" home ak
  home=$(getent passwd "$u" | cut -d: -f6 || true)
  ak="${home}/.ssh/authorized_keys"
  if [[ -n "$home" ]] && _ssh_file_has_pubkey "$ak"; then
    printf -v "$modevar" '%s' skip
    printf -v "$linevar" '%s' ""
    return 0
  fi
  local src=""
  src="$(_ssh_src_authorized_keys)" || src=""
  if [[ -n "$src" ]] && confirm "将 ${src} 复制到 ${u}？" "y"; then
    mode="root"
  elif interactive_tty_ok; then
    local pk=""
    read -rp "  ${u} 的 SSH 公钥一行（留空须控制台手工写入 ~/.ssh/authorized_keys）: " pk </dev/tty || pk=""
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
    if [[ -z "$pwd" ]] && [[ "${YES:-0}" -ne 1 ]] && interactive_tty_ok; then
      prompt_secret_confirm_into "${DEVOPS_USER} 密码" pwd
    fi
    _useradd_login "${DEVOPS_USER}" || die "创建用户失败"
    if [[ -n "$pwd" ]]; then
      printf '%s:%s\n' "${DEVOPS_USER}" "$pwd" | chpasswd || die "设置密码失败"
    else
      passwd -l "${DEVOPS_USER}" >/dev/null 2>&1 || usermod -L "${DEVOPS_USER}" >/dev/null 2>&1 || true
    fi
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
    else
      _account_passwd_ready "${DEVOPS_USER}"
    fi
  fi

  gpasswd -d "${DEVOPS_USER}" devops >/dev/null 2>&1 || true
  gpasswd -d "${DEVOPS_USER}" lnmp-deploy >/dev/null 2>&1 || true
  _account_maybe_docker_group "${DEVOPS_USER}"

  mkdir -p /usr/local/bin
  _write_sudoers_file /etc/sudoers.d/devops-deploy "$LNMP_DEPLOY_SUDOERS_LINE"
  # P2-19：配置 devops 用户阶段即同步受限 helper lnmp-docker / lnmp-horizon，不等首次配置 cron/webhook
  if declare -F _ensure_lnmp_docker_helper_root >/dev/null 2>&1; then
    _ensure_lnmp_docker_helper_root || true
  fi

  if [[ -n "${DATA_DIR:-}" && -d "${DATA_DIR}/logs" ]]; then
    local _dgrp
    _dgrp="$(id -gn "${DEVOPS_USER}" 2>/dev/null || printf '%s' "${DEVOPS_USER}")"
    chown "root:${_dgrp}" "${DATA_DIR}/logs" 2>/dev/null || true
    chmod 2770 "${DATA_DIR}/logs" 2>/dev/null || true
  fi

  ensure_user_ssh_access "${DEVOPS_USER}" "${DEVOPS_SSH_MODE:-interactive}" "${DEVOPS_SSH_LINE:-}" \
    || die "${DEVOPS_USER} 的 ~/.ssh 属主修正失败，中止以免后续关闭密码登录导致锁死"
  _ssh_allowusers_add_user "${DEVOPS_USER}"
  _sudo_keep_cloud_nopasswd
}

setup_wheel_user() {
  hr; info "配置 wheel 管理员: ${WHEEL_USER}"; echo ""
  if [[ -z "$WHEEL_USER" ]]; then return 0; fi
  [[ "$WHEEL_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 WHEEL_USER: ${WHEEL_USER}"

  getent group wheel >/dev/null 2>&1 || groupadd wheel
  rm -f /etc/sudoers.d/wheel
  _write_sudoers_file /etc/sudoers.d/10-wheel '%wheel ALL=(ALL) ALL'

  if ! id "${WHEEL_USER}" &>/dev/null; then
    local pwd="${WHEEL_PWD:-}"
    if [[ -z "$pwd" ]]; then
      if [[ "${YES:-0}" -eq 1 ]] || ! interactive_tty_ok; then
        die "非交互创建 wheel 管理员 ${WHEEL_USER} 需要传入 --wheel-pwd="
      fi
      prompt_secret_confirm_into "${WHEEL_USER} 密码" pwd
    fi
    _useradd_login "${WHEEL_USER}" || die "创建用户 ${WHEEL_USER} 失败"
    printf '%s:%s\n' "${WHEEL_USER}" "$pwd" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 创建完成"
  elif [[ -n "${WHEEL_PWD:-}" ]]; then
    printf '%s:%s\n' "${WHEEL_USER}" "${WHEEL_PWD}" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 密码已更新"
  elif [[ "${WHEEL_SKIP_PASSWD_PROMPT:-0}" != 1 && "${YES:-0}" -ne 1 ]] && interactive_tty_ok && confirm "${WHEEL_USER} 已存在，是否修改密码？" "n"; then
    local pwd
    prompt_secret_confirm_into "新密码" pwd
    printf '%s:%s\n' "${WHEEL_USER}" "$pwd" | chpasswd || die "设置密码失败"
    _account_passwd_ready "${WHEEL_USER}"
    ok "${WHEEL_USER} 密码已更新"
  else
    _account_passwd_ready "${WHEEL_USER}"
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
  _ssh_chown_user_ssh "${WHEEL_USER}" "${_whome}/.ssh" \
    || die "${WHEEL_USER} 的 ~/.ssh 属主修正失败，中止以免后续关闭密码登录导致锁死"

  ensure_user_ssh_access "${WHEEL_USER}" "${WHEEL_SSH_MODE:-interactive}" "${WHEEL_SSH_LINE:-}" \
    || die "${WHEEL_USER} 的 ~/.ssh 属主修正失败，中止以免后续关闭密码登录导致锁死"
  _ssh_allowusers_add_user "${WHEEL_USER}"
  _sudo_keep_cloud_nopasswd
}

setup_cyber_users() {
  hr; info "等保加固 - 三权分立用户"; echo ""
  interactive_tty_ok || die "等保三权账户配置需要交互终端（请使用 ssh -t）"

  local -A roles=([ordinary]="普通用户" [audit]="审计员" [safe]="安全员")
  local -A defaults=([ordinary]="user" [audit]="audit" [safe]="safe")
  local -A vars=([ordinary]="CYBER_ORDINARY" [audit]="CYBER_AUDIT" [safe]="CYBER_SAFE")

  local cyber_ssh_mode="skip" cyber_ssh_line="" cyber_ssh_src=""
  cyber_ssh_src="$(_ssh_src_authorized_keys)" || cyber_ssh_src=""
  if confirm "为三权账户配置 SSH 公钥（禁用口令登录后远程必需）？" "y"; then
    if [[ -n "$cyber_ssh_src" ]] && confirm "各账户从 ${cyber_ssh_src} 复制 authorized_keys？" "y"; then
      cyber_ssh_mode="root"
    else
      read -rp "  统一公钥一行（写入全部三权账户；留空则每个账户分别询问）: " cyber_ssh_line </dev/tty || cyber_ssh_line=""
      printf '\n' >/dev/tty 2>/dev/null || true
      if [[ -n "$cyber_ssh_line" ]]; then
        cyber_ssh_mode="line"
      else
        cyber_ssh_mode="each"
      fi
    fi
  fi

  for role in ordinary audit safe; do
    local name=""
    local _var="${vars[$role]}" _def="${defaults[$role]}"
    [[ -n "${!_var:-}" ]] && _def="${!_var}"
    while true; do
      prompt "${roles[$role]}用户名" "$_def"
      name="$PROMPT_RESULT"
      [[ -z "$name" ]] && name="${defaults[$role]}"
      if _account_valid_login "$name"; then
        break
      fi
      warn "用户名无效: ${name}（仅允许字母/下划线开头，含字母、数字、下划线、连字符，不超过32位）"
      interactive_tty_ok || die "无效等保用户名: ${name}"
    done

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
        _account_passwd_cyber_policy "$name"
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
      _account_passwd_cyber_policy "$name"
      ok "${name} 创建完成"
    fi

    printf -v "${vars[$role]}" '%s' "$name"

    if [[ "$cyber_ssh_mode" = "root" ]]; then
      ensure_user_ssh_access "$name" root || die "${name} 的 ~/.ssh 属主修正失败，中止以免锁死"
    elif [[ "$cyber_ssh_mode" = "line" ]]; then
      ensure_user_ssh_access "$name" line "$cyber_ssh_line" || die "${name} 的 ~/.ssh 属主修正失败，中止以免锁死"
    elif [[ "$cyber_ssh_mode" = "each" ]]; then
      ensure_user_ssh_access "$name" || die "${name} 的 ~/.ssh 属主修正失败，中止以免锁死"
    fi
    _ssh_allowusers_add_user "$name"
  done

  if [[ "$cyber_ssh_mode" = "skip" ]]; then
    warn "三权账户未配置公钥；若 SSH 已仅允许密钥登录，请从控制台为各账号写入 authorized_keys"
  fi

  if [[ -n "${CYBER_ORDINARY:-}" ]]; then
    if confirm "将 ${CYBER_ORDINARY} 设为 devops 部署用户？" "y"; then
      DEVOPS_USER="$CYBER_ORDINARY"
      _account_passwd_ready "$DEVOPS_USER"
      [[ "${1:-}" = "skip-devops" ]] || setup_devops_user
    fi
  fi

  local _cu _ch
  for _cu in "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
    [[ -n "$_cu" ]] || continue
    _ch="$(getent passwd "$_cu" | cut -d: -f6 || true)"
    [[ -n "$_ch" && -d "$_ch" ]] && chmod 750 "$_ch" 2>/dev/null || true
  done
  # 不对 root 设置 90 天过期，避免锁死应急控制与定时任务
  _account_passwd_ready root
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
  if [[ "${YES:-0}" -ne 1 ]]; then
    confirm "删除部署用户 ${DEVOPS_USER:-devops} 及其家目录？" "n" || { warn "已取消"; return 0; }
  fi
  rm -f /etc/sudoers.d/devops-deploy
  _lock_and_remove_login "${DEVOPS_USER:-devops}"
  ok "devops 用户已卸载"
}

uninstall_wheel() {
  hr; info "卸载 wheel 管理员"; echo ""
  if [[ -z "${WHEEL_USER:-}" ]]; then
    rm -f /etc/sudoers.d/10-wheel /etc/sudoers.d/wheel 2>/dev/null || true
    warn "未配置 WHEEL_USER"
    return 0
  fi
  if [[ "${YES:-0}" -ne 1 ]]; then
    confirm "删除 wheel 用户 ${WHEEL_USER} 及其家目录？" "n" || { warn "已取消"; return 0; }
  fi
  _lock_and_remove_login "${WHEEL_USER}" || return 1
  rm -f /etc/sudoers.d/10-wheel /etc/sudoers.d/wheel 2>/dev/null || true
  WHEEL_USER=""
  ok "wheel 用户已卸载"
}

uninstall_cyber() {
  hr; info "卸载等保三权账户"; echo ""
  if [[ "${YES:-0}" -ne 1 ]]; then
    confirm "删除 ordinary/audit/safe 三权账户？" "n" || { warn "已取消"; return 0; }
  fi
  local u
  for u in "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
    _lock_and_remove_login "$u"
  done
  rm -f "$CYBERSEC_MARKER"
  CYBER_ORDINARY=""; CYBER_AUDIT=""; CYBER_SAFE=""
  ok "等保账户已卸载"
}
