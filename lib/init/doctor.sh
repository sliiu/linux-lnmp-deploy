# shellcheck shell=bash
# ECS 基础设施与配置漂移巡检及安全自愈（init.sh doctor [--fix] [--json]）

# ═══════════════════════════════════════════════
# 巡检辅助工具函数
# ═══════════════════════════════════════════════
_doctor_file_mode() {
  local m
  m="$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Mp%Lp' "$1" 2>/dev/null || echo "")"
  while [[ "${#m}" -gt 3 && "${m:0:1}" = "0" ]]; do
    m="${m:1}"
  done
  printf '%s' "$m"
}

_doctor_file_uid_gid() {
  stat -c '%u:%g' "$1" 2>/dev/null || stat -f '%u:%g' "$1" 2>/dev/null || echo ""
}

_doctor_existing_ancestor() {
  local p="${1:-/}"
  while [[ ! -e "$p" && "$p" != "/" && "$p" != "." ]]; do
    p="$(dirname "$p")"
  done
  [[ -e "$p" ]] || p="/"
  printf '%s' "$p"
}

_doctor_disk_free_pct() {
  if [[ -n "${LNMP_DOCTOR_DISK_FREE_PCT:-}" ]]; then
    printf '%s' "$LNMP_DOCTOR_DISK_FREE_PCT"
    return 0
  fi
  local p
  p="$(_doctor_existing_ancestor "${1:-/}")"
  df -Pk "$p" 2>/dev/null | awk '
    NR == 2 {
      v = $5
      gsub(/%/, "", v)
      if (v ~ /^[0-9]+$/) print 100 - v
    }
  '
}

_doctor_inode_free_pct() {
  if [[ -n "${LNMP_DOCTOR_INODE_FREE_PCT:-}" ]]; then
    printf '%s' "$LNMP_DOCTOR_INODE_FREE_PCT"
    return 0
  fi
  local p
  p="$(_doctor_existing_ancestor "${1:-/}")"
  df -Pi "$p" 2>/dev/null | awk '
    NR == 1 {
      for (i = 1; i <= NF; i++) {
        if ($i == "IUse%" || $i == "%iused") col = i
      }
      next
    }
    NR == 2 {
      c = (col > 0) ? col : 5
      v = $c
      gsub(/%/, "", v)
      if (v ~ /^[0-9]+$/) print 100 - v
    }
  '
}

_doctor_resolve_symlink_target() {
  local link="$1" dir target
  [[ -L "$link" ]] || return 1
  if command -v readlink >/dev/null 2>&1 && target="$(readlink -f "$link" 2>/dev/null)" && [[ -n "$target" ]]; then
    printf '%s' "$target"
    return 0
  fi
  local cur="$link"
  while [[ -L "$cur" ]]; do
    dir="$(cd -P "$(dirname "$cur")" 2>/dev/null && pwd)" || return 1
    cur="$(readlink "$cur" 2>/dev/null)" || return 1
    [[ "$cur" == /* ]] || cur="${dir}/${cur}"
  done
  dir="$(cd -P "$(dirname "$cur")" 2>/dev/null && pwd)" || return 1
  printf '%s/%s' "$dir" "$(basename "$cur")"
}

_doctor_check_capacity_metric() {
  local cid="$1" title="$2" target="$3" free_pct="$4" unit_label="$5" hint="$6"
  if [[ ! "$free_pct" =~ ^[0-9]+$ ]]; then
    doctor_record ok "$cid" "$title" "${target} 当前文件系统无 ${unit_label} 百分比统计"
    return 0
  fi
  if (( free_pct < 5 )); then
    doctor_record fail "$cid" "$title" "${target} ${unit_label}仅剩余 ${free_pct}%（<5% 严重告警）" "$hint"
  elif (( free_pct < 15 )); then
    doctor_record warn "$cid" "$title" "${target} ${unit_label}剩余 ${free_pct}%（<15% 预警）" "$hint"
  else
    doctor_record ok "$cid" "$title" "${target} ${unit_label}充足（剩余 ${free_pct}%）"
  fi
}

# ═══════════════════════════════════════════════
# 1. 磁盘空间、inode 与数据目录属组权限
# ═══════════════════════════════════════════════
_doctor_check_disk_and_dirs() {
  local root_fs="$1" data_dir="$2" is_sandbox="$3"
  local is_root=0
  [[ "$(id -u)" -eq 0 ]] && is_root=1

  local root_free root_ifree data_free data_ifree
  root_free="$(_doctor_disk_free_pct "$root_fs")"
  root_ifree="$(_doctor_inode_free_pct "$root_fs")"
  _doctor_check_capacity_metric "disk_root" "根分区磁盘空间" "$root_fs" "$root_free" "可用空间" \
    "清理 /var/log、/var/trash（saferm -c）或 docker image prune"
  _doctor_check_capacity_metric "inode_root" "根分区 Inode" "$root_fs" "$root_ifree" "可用 Inode" \
    "排查小文件堆积目录（如缓存、会话或队列临时文件）"

  data_free="$(_doctor_disk_free_pct "$data_dir")"
  data_ifree="$(_doctor_inode_free_pct "$data_dir")"
  _doctor_check_capacity_metric "disk_data" "数据目录磁盘空间" "$data_dir" "$data_free" "可用空间" \
    "清理 ${data_dir}/backups 历史备份或扩容云盘"
  _doctor_check_capacity_metric "inode_data" "数据目录 Inode" "$data_dir" "$data_ifree" "可用 Inode" \
    "清理 ${data_dir}/cache 或无用构建产物"

  # 数据目录与核心子目录权限（logs: 2770，caddy/sites 与 nginx/conf.d: 2775）
  if [[ ! -d "$data_dir" && -z "${LNMP_SERVICES:-}" ]]; then
    doctor_record ok "data_dirs" "数据目录与日志权限" "${data_dir} 尚未初始化（按需在安装 LNMP/部署站点时创建）"
    return 0
  fi

  local du="${DEVOPS_USER:-devops}" has_du=0 dg="" gid_expect=""
  if id "$du" &>/dev/null; then
    has_du=1
    dg="$(id -gn "$du" 2>/dev/null || printf '%s' "$du")"
    gid_expect="$(id -g "$du" 2>/dev/null || echo "")"
  fi

  local -a issues=()
  local sub
  for sub in "$data_dir" "${data_dir}/logs" "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d"; do
    [[ -d "$sub" ]] || issues+=("缺少目录 ${sub}")
  done

  if [[ -d "${data_dir}/logs" ]]; then
    local lmode lowner lgid
    lmode="$(_doctor_file_mode "${data_dir}/logs")"
    lowner="$(_doctor_file_uid_gid "${data_dir}/logs")"
    lgid="${lowner#*:}"
    if [[ "$has_du" -eq 1 ]]; then
      if [[ "$is_root" -eq 1 ]]; then
        [[ "$lmode" = "2770" ]] || issues+=("logs 权限为 ${lmode}（应为 2770）")
        [[ -z "$gid_expect" || "$lgid" = "$gid_expect" ]] || issues+=("logs 属组 GID 为 ${lgid}（应为 ${dg}/${gid_expect}）")
      else
        [[ "$lmode" = "2770" || "$lmode" = "770" ]] || issues+=("logs 权限为 ${lmode}（应为 2770/0770）")
      fi
    else
      [[ "$lmode" = "700" ]] || issues+=("logs 权限为 ${lmode}（无 devops 用户时应为 0700）")
    fi
  fi

  if [[ "$has_du" -eq 1 ]]; then
    local sdir smode
    for sdir in "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d"; do
      [[ -d "$sdir" ]] || continue
      smode="$(_doctor_file_mode "$sdir")"
      if [[ "$is_root" -eq 1 ]]; then
        [[ "$smode" = "2775" ]] || issues+=("$(basename "$sdir") 权限为 ${smode}（应为 2775）")
      else
        [[ "$smode" = "2775" || "$smode" = "775" ]] || issues+=("$(basename "$sdir") 权限为 ${smode}（应为 2775/0775）")
      fi
    done
  fi

  if [[ -d "${data_dir}/nginx/conf.d" ]]; then
    local sf sm want_sm="640"
    [[ "$has_du" -eq 0 ]] && want_sm="600"
    shopt -s nullglob
    for sf in "${data_dir}/nginx/conf.d"/*.spring-env "${data_dir}/nginx/conf.d"/*.webhook; do
      [[ -f "$sf" ]] || continue
      sm="$(_doctor_file_mode "$sf")"
      [[ "$sm" = "$want_sm" ]] || issues+=("$(basename "$sf") 权限为 ${sm}（应为 0${want_sm}）")
    done
    shopt -u nullglob
  fi

  if [[ "${#issues[@]}" -eq 0 ]]; then
    doctor_record ok "data_dirs" "数据目录与日志权限" "${data_dir} 核心子目录及 logs 权限正常"
    return 0
  fi

  local detail
  detail="$(IFS='；'; printf '%s' "${issues[*]}")"
  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    mkdir -p "${data_dir}/logs" "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" "${data_dir}/www" 2>/dev/null || true
    if [[ "$has_du" -eq 1 ]]; then
      chown "root:${dg}" "$data_dir" "${data_dir}/logs" "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" 2>/dev/null \
        || chgrp "$dg" "$data_dir" "${data_dir}/logs" "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" 2>/dev/null || true
      chmod 0771 "$data_dir" 2>/dev/null || true
      chmod 2770 "${data_dir}/logs" 2>/dev/null || chmod 0770 "${data_dir}/logs" 2>/dev/null || true
      chmod 2775 "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" 2>/dev/null \
        || chmod 0775 "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" 2>/dev/null || true
      find "${data_dir}/caddy/sites" -maxdepth 1 -type f \( -name '*.caddy' -o -name '*.security' \) -exec chgrp "$dg" {} + 2>/dev/null || true
      find "${data_dir}/caddy/sites" -maxdepth 1 -type f \( -name '*.caddy' -o -name '*.security' \) -exec chmod 0664 {} + 2>/dev/null || true
      find "${data_dir}/nginx/conf.d" -maxdepth 1 -type f \( -name '*.spring-env' -o -name '*.webhook' \) -exec chgrp "$dg" {} + 2>/dev/null || true
      find "${data_dir}/nginx/conf.d" -maxdepth 1 -type f \( -name '*.spring-env' -o -name '*.webhook' \) -exec chmod 0640 {} + 2>/dev/null || true
    else
      chmod 0700 "${data_dir}/logs" 2>/dev/null || true
      chmod 0755 "${data_dir}/caddy/sites" "${data_dir}/nginx/conf.d" 2>/dev/null || true
      find "${data_dir}/nginx/conf.d" -maxdepth 1 -type f \( -name '*.spring-env' -o -name '*.webhook' \) -exec chmod 0600 {} + 2>/dev/null || true
    fi
    doctor_record fixed "data_dirs" "数据目录与日志权限" "已自动修复: ${detail}"
  else
    doctor_record warn "data_dirs" "数据目录与日志权限" "$detail" "执行 init.sh doctor --fix 自动修复目录与属组权限"
  fi
}

# ═══════════════════════════════════════════════
# 2. 配置文件安全性（lnmp-env.conf 与 lnmp-secrets.conf）
# ═══════════════════════════════════════════════
_doctor_check_configs() {
  local conf_file="$1" secrets_file="$2" is_sandbox="$3"
  local is_root=0
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  local du="${DEVOPS_USER:-devops}" dg="" has_du=0
  if id "$du" &>/dev/null; then
    has_du=1
    dg="$(id -gn "$du" 2>/dev/null || printf '%s' "$du")"
  fi

  if [[ ! -f "$conf_file" ]]; then
    doctor_record warn "conf_env" "主配置文件" "${conf_file} 尚未生成" "执行 init.sh 安装组件后自动生成"
  elif [[ ! -r "$conf_file" ]]; then
    doctor_record fail "conf_env" "主配置文件" "${conf_file} 当前不可读" "检查文件属主与权限（建议 root:${dg:-root} 0640）"
  else
    local cmode
    cmode="$(_doctor_file_mode "$conf_file")"
    if [[ "$cmode" =~ [2367]$ ]]; then
      if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        if [[ "$has_du" -eq 1 ]]; then
          chown "root:${dg}" "$conf_file" 2>/dev/null || chgrp "$dg" "$conf_file" 2>/dev/null || true
          chmod 0640 "$conf_file"
        else
          chown 0:0 "$conf_file" 2>/dev/null || true
          chmod 0600 "$conf_file"
        fi
        doctor_record fixed "conf_env" "主配置文件" "已收敛 ${conf_file} 过宽权限（原 ${cmode}）"
      else
        doctor_record fail "conf_env" "主配置文件" "${conf_file} 权限过宽（${cmode}，含全局写位）" "执行 init.sh doctor --fix"
      fi
    else
      doctor_record ok "conf_env" "主配置文件" "${conf_file} 可读且权限正常 (${cmode})"
    fi
  fi

  if [[ ! -f "$secrets_file" ]]; then
    if has_service "mysql" || has_service "postgres" || has_service "redis"; then
      doctor_record fail "conf_secrets" "密钥配置文件" "已启用数据库/缓存服务但缺少 ${secrets_file}" \
        "检查 /etc/lnmp-secrets.conf 或重新配置数据库口令"
    else
      doctor_record ok "conf_secrets" "密钥配置文件" "${secrets_file} 尚未创建（当前未启用本地数据库/Redis）"
    fi
    return 0
  fi

  local smode sowner bad_sec=0
  smode="$(_doctor_file_mode "$secrets_file")"
  sowner="$(_doctor_file_uid_gid "$secrets_file")"
  [[ "$smode" = "600" ]] || bad_sec=1
  if [[ "$is_root" -eq 1 && "$sowner" != "0:0" ]]; then
    bad_sec=1
  fi

  if [[ "$bad_sec" -eq 0 ]]; then
    doctor_record ok "conf_secrets" "密钥配置文件" "${secrets_file} 权限合规 (${sowner} 0${smode})"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    chown 0:0 "$secrets_file" 2>/dev/null || true
    chmod 0600 "$secrets_file"
    local after_mode after_owner
    after_mode="$(_doctor_file_mode "$secrets_file")"
    after_owner="$(_doctor_file_uid_gid "$secrets_file")"
    if [[ "$after_mode" = "600" ]] && { [[ "$is_root" -eq 0 ]] || [[ "$after_owner" = "0:0" ]]; }; then
      doctor_record fixed "conf_secrets" "密钥配置文件" "已修复 ${secrets_file} 为 0600（原 ${sowner} 0${smode}）"
    else
      doctor_record fail "conf_secrets" "密钥配置文件" "无法修复 ${secrets_file}（当前 ${after_owner} 0${after_mode}）" \
        "使用 root 执行 chown root:root ${secrets_file} && chmod 0600 ${secrets_file}"
    fi
  else
    doctor_record fail "conf_secrets" "密钥配置文件" "${secrets_file} 权限漂移为 ${sowner} 0${smode}（必须为 root:root 0600）" \
      "执行 init.sh doctor --fix 或 chmod 0600 ${secrets_file}"
  fi
}

# ═══════════════════════════════════════════════
# 3. 部署账号、口令周期、组隔离、特权包装器、全局软链与历史遗留清理
# ═══════════════════════════════════════════════
_doctor_acct_exists() {
  local u="$1" etc_dir="${2:-/etc}"
  [[ -n "$u" ]] || return 1
  if [[ "$etc_dir" != "/etc" && -r "${etc_dir}/shadow" ]]; then
    awk -F: -v usr="$u" '$1 == usr { found = 1; exit 0 } END { exit(found ? 0 : 1) }' "${etc_dir}/shadow" 2>/dev/null && return 0
  fi
  id "$u" &>/dev/null
}

_doctor_read_chage_max_days() {
  local u="$1" etc_dir="${2:-/etc}" max_days=""
  if [[ -n "${LNMP_DOCTOR_FAKE_CHAGE_MAX:-}" ]]; then
    printf '%s' "$LNMP_DOCTOR_FAKE_CHAGE_MAX"
    return 0
  fi
  if [[ "$etc_dir" != "/etc" ]]; then
    if [[ -r "${etc_dir}/shadow" ]]; then
      max_days="$(awk -F: -v usr="$u" '$1 == usr {print $5; exit}' "${etc_dir}/shadow" 2>/dev/null || true)"
      printf '%s' "$max_days"
    fi
    return 0
  fi
  if [[ "$(id -u)" -ne 0 && "${LNMP_DOCTOR_TEST_DAEMONS:-0}" != "1" ]]; then
    return 0
  fi
  if command -v getent >/dev/null 2>&1; then
    max_days="$(getent shadow "$u" 2>/dev/null | cut -d: -f5 || true)"
  fi
  if [[ -z "$max_days" ]] && command -v chage >/dev/null 2>&1; then
    max_days="$(LC_ALL=C chage -l "$u" 2>/dev/null | awk -F: '/Maximum number of days/ {gsub(/[[:space:]]/, "", $2); print $2}' || true)"
  fi
  printf '%s' "$max_days"
}

_doctor_reset_chage_account() {
  local u="$1" etc_dir="${2:-/etc}" is_sandbox="${3:-0}"
  if [[ "$etc_dir" != "/etc" && -w "${etc_dir}/shadow" ]]; then
    local smode tmp_sh
    smode="$(_doctor_file_mode "${etc_dir}/shadow")"
    tmp_sh="$(mktemp)"
    awk -F: -v OFS=: -v usr="$u" '
      $1 == usr {
        $4 = "0"
        $5 = "99999"
        if (NF >= 8) $8 = ""
      }
      { print }
    ' "${etc_dir}/shadow" > "$tmp_sh"
    cat "$tmp_sh" > "${etc_dir}/shadow"
    rm -f "$tmp_sh"
    [[ -n "$smode" ]] && chmod "0${smode}" "${etc_dir}/shadow" 2>/dev/null || true
  fi
  if [[ "$is_sandbox" -eq 0 || "$(type -t chage 2>/dev/null || true)" = "function" ]]; then
    chage -m 0 -M 99999 -E -1 -d "$(date +%F)" "$u" >/dev/null 2>&1 \
      || chage -m 0 -M 99999 -E -1 "$u" >/dev/null 2>&1 || true
  fi
}

_doctor_check_accounts_and_wrappers() {
  local libexec_dir="$1" bin_dir="$2" is_sandbox="$3" etc_dir="${4:-/etc}"
  local is_root=0
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  local du="${DEVOPS_USER:-devops}"

  # 3a. DEVOPS_USER 是否存在
  if ! id "$du" &>/dev/null && ! _doctor_acct_exists "$du" "$etc_dir"; then
    doctor_record warn "devops_account" "部署账号" "用户 ${du} 尚未创建" "执行 init.sh install devops 创建部署用户"
  else
    local du_uid=""
    du_uid="$(id -u "$du" 2>/dev/null || echo "sandbox")"
    doctor_record ok "devops_account" "部署账号" "用户 ${du} 已就绪 (uid=${du_uid})"
  fi

  # 3b. 口令过期周期 (chage)：全覆盖 root、DEVOPS_USER 与（若配置且存在的）WHEEL_USER
  local -a chage_candidates=("root" "$du" "${WHEEL_USER:-}")
  local -a expiring_labels=() expiring_users=()
  local acct seen_accts=" " max_days
  for acct in "${chage_candidates[@]}"; do
    [[ -n "$acct" ]] || continue
    case "$seen_accts" in *" $acct "*) continue ;; esac
    seen_accts+="${acct} "
    _doctor_acct_exists "$acct" "$etc_dir" || continue
    max_days="$(_doctor_read_chage_max_days "$acct" "$etc_dir")"
    if [[ "$max_days" =~ ^[0-9]+$ ]] && (( max_days > 0 && max_days <= 365 )); then
      expiring_users+=("$acct")
      expiring_labels+=("${acct}(${max_days}天)")
    fi
  done

  if [[ "${#expiring_users[@]}" -eq 0 ]]; then
    doctor_record ok "devops_chage" "核心账号口令周期" "root / 部署与管理员账号无危险短期口令过期限制"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    for acct in "${expiring_users[@]}"; do
      _doctor_reset_chage_account "$acct" "$etc_dir" "$is_sandbox"
    done
    local -a still_expiring=()
    if [[ -z "${LNMP_DOCTOR_FAKE_CHAGE_MAX:-}" ]]; then
      for acct in "${expiring_users[@]}"; do
        max_days="$(_doctor_read_chage_max_days "$acct" "$etc_dir")"
        if [[ "$max_days" =~ ^[0-9]+$ ]] && (( max_days > 0 && max_days <= 365 )); then
          still_expiring+=("${acct}(${max_days}天)")
        fi
      done
    fi
    if [[ "${#still_expiring[@]}" -eq 0 ]]; then
      doctor_record fixed "devops_chage" "核心账号口令周期" \
        "已解除短期强制口令过期周期（改为 99999）: ${expiring_labels[*]}"
    else
      doctor_record fail "devops_chage" "核心账号口令周期" \
        "未能解除以下账号的短期口令过期: ${still_expiring[*]}" \
        "以 root 执行 chage -m 0 -M 99999 -E -1 root ${du}${WHEEL_USER:+ ${WHEEL_USER}}"
    fi
  else
    doctor_record warn "devops_chage" "核心账号口令周期" \
      "核心账号存在短期口令过期限制: ${expiring_labels[*]}（到期后 PAM 将阻断定时任务与 sudo -n）" \
      "执行 lnmp-init doctor --fix 或 chage -m 0 -M 99999 -E -1 <user>"
  fi

  if id "$du" &>/dev/null || { [[ "$is_sandbox" -eq 1 && -r "${etc_dir}/group" ]] && _doctor_acct_exists "$du" "$etc_dir"; }; then
    # 3c. docker 组隔离 & GID 33 共享组
    local gnames="" gids="" in_docker=0 in_gid33=0 need_gid33=0
    if [[ "$is_sandbox" -eq 1 ]]; then
      if [[ -r "${etc_dir}/group" ]]; then
        in_docker="$(awk -F: -v u="$du" '$1 == "docker" && ("," $4 ",") ~ ("," u ",") { found = 1 } END { print (found ? 1 : 0) }' "${etc_dir}/group" 2>/dev/null || echo 0)"
        in_gid33="$(awk -F: -v u="$du" '$3 == "33" && ("," $4 ",") ~ ("," u ",") { found = 1 } END { print (found ? 1 : 0) }' "${etc_dir}/group" 2>/dev/null || echo 0)"
      fi
      if [[ "${LNMP_DOCTOR_CHECK_GID33:-0}" = "1" ]]; then
        need_gid33=1
        if [[ ! -r "${etc_dir}/group" ]]; then
          gids=" $(id -G "$du" 2>/dev/null || true) "
          [[ "$gids" == *" 33 "* ]] && in_gid33=1
        fi
      fi
    else
      gnames=" $(id -nG "$du" 2>/dev/null || true) "
      gids=" $(id -G "$du" 2>/dev/null || true) "
      [[ "$gnames" == *" docker "* ]] && in_docker=1
      [[ "$gids" == *" 33 "* ]] && in_gid33=1
      if [[ "$is_root" -eq 1 ]]; then
        if has_service "php" || getent group 33 >/dev/null 2>&1; then
          need_gid33=1
        fi
      elif [[ "${LNMP_DOCTOR_CHECK_GID33:-0}" = "1" ]]; then
        need_gid33=1
      fi
    fi

    if [[ "$in_docker" -eq 1 ]]; then
      if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        local still_in_docker=0
        if [[ "$is_sandbox" -eq 1 ]]; then
          if [[ -w "${etc_dir}/group" ]]; then
            local tmp_grp
            tmp_grp="$(mktemp)"
            awk -F: -v OFS=: -v u="$du" '
              $1 == "docker" {
                n = split($4, arr, ",")
                out = ""
                for (i = 1; i <= n; i++) {
                  if (arr[i] != "" && arr[i] != u) {
                    out = (out == "" ? arr[i] : out "," arr[i])
                  }
                }
                $4 = out
              }
              { print }
            ' "${etc_dir}/group" > "$tmp_grp"
            cat "$tmp_grp" > "${etc_dir}/group"
            rm -f "$tmp_grp"
          fi
          if [[ -r "${etc_dir}/group" ]]; then
            still_in_docker="$(awk -F: -v u="$du" '$1 == "docker" && ("," $4 ",") ~ ("," u ",") { found = 1 } END { print (found ? 1 : 0) }' "${etc_dir}/group" 2>/dev/null || echo 0)"
          fi
        else
          if declare -F _drop_devops_docker_group >/dev/null 2>&1; then
            _drop_devops_docker_group >/dev/null 2>&1 || true
          else
            gpasswd -d "$du" docker >/dev/null 2>&1 || true
          fi
          if [[ "$need_gid33" -eq 1 && "$in_gid33" -eq 0 ]]; then
            getent group 33 >/dev/null 2>&1 || groupadd -g 33 lnmp-php >/dev/null 2>&1 || true
            local php_g
            php_g="$(getent group 33 2>/dev/null | cut -d: -f1 || true)"
            [[ -n "$php_g" ]] && usermod -aG "$php_g" "$du" >/dev/null 2>&1 || true
          fi
          gnames=" $(id -nG "$du" 2>/dev/null || true) "
          [[ "$gnames" == *" docker "* ]] && still_in_docker=1
        fi
        if [[ "$still_in_docker" -eq 0 ]]; then
          doctor_record fixed "devops_groups" "部署账号组权限隔离" "已将 ${du} 移出高危 docker 组（改走特权包装器）"
        else
          doctor_record fail "devops_groups" "部署账号组权限隔离" \
            "未能移除用户 ${du} 的 docker 组关系（需 root 权限）" \
            "以 root 执行 gpasswd -d ${du} docker 或 init.sh doctor --fix"
        fi
      else
        doctor_record fail "devops_groups" "部署账号组权限隔离" \
          "用户 ${du} 处于 docker 组，存在容器挂载逃逸至宿主机 root 风险" \
          "执行 init.sh doctor --fix 移除 docker 组并启用特权包装器"
      fi
    elif [[ "$need_gid33" -eq 1 && "$in_gid33" -eq 0 ]]; then
      if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        local php_g=""
        if [[ "$is_sandbox" -eq 1 && -w "${etc_dir}/group" ]]; then
          local tmp_grp33
          tmp_grp33="$(mktemp)"
          if grep -qE '^[^:]+:[^:]*:33:' "${etc_dir}/group"; then
            awk -F: -v OFS=: -v u="$du" '
              $3 == "33" {
                $4 = ($4 == "" ? u : $4 "," u)
              }
              { print }
            ' "${etc_dir}/group" > "$tmp_grp33"
            cat "$tmp_grp33" > "${etc_dir}/group"
          else
            cat "${etc_dir}/group" > "$tmp_grp33"
            printf 'lnmp-php:x:33:%s\n' "$du" >> "$tmp_grp33"
            cat "$tmp_grp33" > "${etc_dir}/group"
          fi
          rm -f "$tmp_grp33"
          php_g="$(awk -F: '$3 == "33" {print $1; exit}' "${etc_dir}/group" 2>/dev/null || true)"
        elif [[ "$is_sandbox" -eq 0 ]]; then
          getent group 33 >/dev/null 2>&1 || groupadd -g 33 lnmp-php >/dev/null 2>&1 || true
          php_g="$(getent group 33 2>/dev/null | cut -d: -f1 || true)"
          [[ -n "$php_g" ]] && usermod -aG "$php_g" "$du" >/dev/null 2>&1 || true
        fi
        doctor_record fixed "devops_groups" "部署账号组权限隔离" "已将 ${du} 加入 GID 33 Web 共享组 (${php_g:-33}) 且不在 docker 组"
      else
        doctor_record warn "devops_groups" "部署账号组权限隔离" \
          "用户 ${du} 尚未加入 GID 33 (www-data/lnmp-php) 组，可能导致 Laravel storage 属组协作异常" \
          "执行 init.sh doctor --fix 自动补齐 GID 33 组关系"
      fi
    else
      doctor_record ok "devops_groups" "部署账号组权限隔离" "用户 ${du} 未加入 docker 组，组边界安全"
    fi
  fi

  # 3d. /usr/local/libexec/{lnmp-docker,lnmp-horizon} 同步与 root:root 0755 检查
  local -a wrap_issues=()
  local w src dst wmode wowner
  for w in lnmp-docker lnmp-horizon; do
    src="${SCRIPT_DIR}/scripts/${w}"
    dst="${libexec_dir}/${w}"
    if [[ ! -f "$dst" || -L "$dst" ]]; then
      wrap_issues+=("${dst} 未安装或为非常规文件")
      continue
    fi
    wmode="$(_doctor_file_mode "$dst")"
    wowner="$(_doctor_file_uid_gid "$dst")"
    [[ "$wmode" = "755" ]] || wrap_issues+=("${w} 权限为 0${wmode}（应为 0755）")
    if [[ "$is_root" -eq 1 && "$wowner" != "0:0" ]]; then
      wrap_issues+=("${w} 属主为 ${wowner}（应为 root:root）")
    fi
    if [[ -f "$src" ]] && ! cmp -s "$src" "$dst"; then
      wrap_issues+=("${w} 与仓库脚本版本不同步")
    fi
  done

  if [[ "${#wrap_issues[@]}" -eq 0 ]]; then
    doctor_record ok "priv_wrappers" "特权包装器" "lnmp-docker 与 lnmp-horizon 已同步且权限为 0755"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    mkdir -p "$libexec_dir"
    chmod 0755 "$libexec_dir" 2>/dev/null || true
    local fix_ok=1
    for w in lnmp-docker lnmp-horizon; do
      src="${SCRIPT_DIR}/scripts/${w}"
      dst="${libexec_dir}/${w}"
      [[ -f "$src" ]] || { fix_ok=0; continue; }
      rm -f "$dst"
      cp "$src" "$dst" || { fix_ok=0; continue; }
      chown 0:0 "$dst" 2>/dev/null || true
      chmod 0755 "$dst" || fix_ok=0
    done
    if [[ "$is_sandbox" -eq 0 && "$is_root" -eq 1 ]] && command -v visudo >/dev/null 2>&1; then
      local sudo_tmp
      sudo_tmp="$(umask 077 && mktemp /etc/sudoers.d/.lnmp-docker.XXXXXX)"
      {
        printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *\n' "$du"
        printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-horizon *\n' "$du"
      } > "$sudo_tmp"
      chmod 0440 "$sudo_tmp"
      if visudo -cf "$sudo_tmp" >/dev/null 2>&1; then
        mv -f "$sudo_tmp" /etc/sudoers.d/lnmp-docker
        chmod 0440 /etc/sudoers.d/lnmp-docker
        _lnmp_restorecon /etc/sudoers.d/lnmp-docker
      else
        rm -f "$sudo_tmp"
      fi
    fi
    if [[ "$fix_ok" -eq 1 ]]; then
      doctor_record fixed "priv_wrappers" "特权包装器" "已同步安装 lnmp-docker 与 lnmp-horizon (0755)"
    else
      doctor_record fail "priv_wrappers" "特权包装器" "同步特权包装器失败: $(IFS='；'; printf '%s' "${wrap_issues[*]}")" \
        "检查仓库 scripts/lnmp-* 与 ${libexec_dir} 写权限"
    fi
  else
    doctor_record warn "priv_wrappers" "特权包装器" "$(IFS='；'; printf '%s' "${wrap_issues[*]}")" \
      "执行 init.sh doctor --fix 同步特权包装器"
  fi

  # 3e. 全局软链 /usr/local/bin/{lnmp-init,deploy-site.sh,deploy-site}
  local -a link_issues=()
  local repo_real target_init target_deploy got_target
  repo_real="$(cd -P "$SCRIPT_DIR" && pwd)"
  target_init="${repo_real}/init.sh"
  target_deploy="${repo_real}/deploy-site.sh"

  if [[ -L "${bin_dir}/init" ]]; then
    got_target="$(_doctor_resolve_symlink_target "${bin_dir}/init" || true)"
    if [[ "$got_target" = "$target_init" ]]; then
      link_issues+=("检测到危险软链 ${bin_dir}/init（应命名为 lnmp-init）")
    fi
  fi

  if [[ ! -L "${bin_dir}/lnmp-init" ]] || [[ "$(_doctor_resolve_symlink_target "${bin_dir}/lnmp-init" || true)" != "$target_init" ]]; then
    link_issues+=("缺少或未对齐 ${bin_dir}/lnmp-init")
  fi
  if [[ ! -L "${bin_dir}/deploy-site.sh" ]] || [[ "$(_doctor_resolve_symlink_target "${bin_dir}/deploy-site.sh" || true)" != "$target_deploy" ]]; then
    link_issues+=("缺少或未对齐 ${bin_dir}/deploy-site.sh")
  fi
  if [[ ! -L "${bin_dir}/deploy-site" ]] || [[ "$(_doctor_resolve_symlink_target "${bin_dir}/deploy-site" || true)" != "$target_deploy" ]]; then
    link_issues+=("缺少或未对齐 ${bin_dir}/deploy-site")
  fi

  if [[ "${#link_issues[@]}" -eq 0 ]]; then
    doctor_record ok "cli_links" "全局命令软链" "${bin_dir}/{lnmp-init,deploy-site.sh,deploy-site} 已就绪"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    if [[ -L "${bin_dir}/init" && "$(_doctor_resolve_symlink_target "${bin_dir}/init" || true)" = "$target_init" ]]; then
      rm -f "${bin_dir}/init"
    fi
    if ( LNMP_BIN_DIR="$bin_dir" lnmp_install_cli_links "$SCRIPT_DIR" install ) >/dev/null 2>&1; then
      doctor_record fixed "cli_links" "全局命令软链" "已在 ${bin_dir} 注册 lnmp-init、deploy-site.sh、deploy-site"
    else
      doctor_record fail "cli_links" "全局命令软链" "注册全局软链失败: $(IFS='；'; printf '%s' "${link_issues[*]}")" \
        "使用 root 执行 init.sh link"
    fi
  else
    doctor_record warn "cli_links" "全局命令软链" "$(IFS='；'; printf '%s' "${link_issues[*]}")" \
      "执行 init.sh link 或 init.sh doctor --fix"
  fi
}

_doctor_strip_saferm_rc_blocks() {
  local f tmp
  for f in "$@"; do
    [[ -f "$f" ]] || continue
    grep -q '^# >>> saferm init\.sh >>>$' "$f" 2>/dev/null || continue
    tmp="$(mktemp)"
    awk '
      /^# >>> saferm init\.sh >>>$/ { skip = 1; next }
      /^# <<< saferm init\.sh <<<$/ { skip = 0; next }
      !skip { print }
    ' "$f" > "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
  done
}

_doctor_check_legacy_migration() {
  local etc_dir="$1" bin_dir="$2" is_sandbox="${3:-0}"
  local repo_real bin_real
  repo_real="$(cd -P "$SCRIPT_DIR" && pwd)"
  bin_real="$(cd -P "$bin_dir" 2>/dev/null && pwd || printf '%s' "$bin_dir")"
  local devops_sudoers="${etc_dir}/sudoers.d/devops-deploy"
  local du="${DEVOPS_USER:-devops}"
  # P2-20：sudo 先按 basename 匹配，必须同时放行 deploy-site.sh 与 deploy-site 软链
  local want_ds_line="${LNMP_DEPLOY_SUDOERS_LINE:-%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site}"
  local old_ds_line='%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh'

  local -a legacy_issues=()
  local had_lnmp_zsh=0 had_saferm_rm=0 had_bin_lib=0 had_bin_scripts=0 had_zshenv_gap=0 had_legacy_devops_sudoers=0

  if [[ -e "${etc_dir}/profile.d/lnmp-zsh.sh" || -L "${etc_dir}/profile.d/lnmp-zsh.sh" ]]; then
    had_lnmp_zsh=1
    legacy_issues+=("残留旧版 ${etc_dir}/profile.d/lnmp-zsh.sh（会劫持 bash -l）")
  fi
  if [[ -e "${etc_dir}/profile.d/saferm-rm.sh" || -L "${etc_dir}/profile.d/saferm-rm.sh" ]]; then
    had_saferm_rm=1
    legacy_issues+=("残留旧版 ${etc_dir}/profile.d/saferm-rm.sh（全局覆盖 rm 别名）")
  fi
  if [[ "$bin_real" != "$repo_real" ]]; then
    if [[ -d "${bin_dir}/lib" && ! -L "${bin_dir}/lib" ]] && [[ -f "${bin_dir}/lib/common.sh" || -f "${bin_dir}/lib/load.sh" ]]; then
      had_bin_lib=1
      legacy_issues+=("残留旧版拷贝目录 ${bin_dir}/lib")
    fi
    if [[ -d "${bin_dir}/scripts" && ! -L "${bin_dir}/scripts" ]] \
      && [[ "$had_bin_lib" -eq 1 || -f "${bin_dir}/scripts/lnmp-docker" || -f "${bin_dir}/scripts/lnmp-horizon" || -f "${bin_dir}/scripts/check-shell.sh" || -f "${bin_dir}/scripts/check-docs-consistency.sh" ]]; then
      had_bin_scripts=1
      legacy_issues+=("残留旧版拷贝目录 ${bin_dir}/scripts")
    fi
  fi
  if [[ -d "${etc_dir}/zsh" && -f "${etc_dir}/zshenv" ]] && grep -q 'fnm' "${etc_dir}/zshenv" 2>/dev/null; then
    if [[ ! -f "${etc_dir}/zsh/zshenv" ]] || ! grep -q 'fnm' "${etc_dir}/zsh/zshenv" 2>/dev/null; then
      had_zshenv_gap=1
      legacy_issues+=("存在 ${etc_dir}/zsh 且 ${etc_dir}/zshenv 含 fnm 初始化，但 ${etc_dir}/zsh/zshenv 缺失或未同步")
    fi
  fi
  if [[ -f "$devops_sudoers" && -r "$devops_sudoers" ]]; then
    if grep -vE '^[[:space:]]*(#|$)' "$devops_sudoers" 2>/dev/null \
      | grep -qvFx "$want_ds_line"; then
      had_legacy_devops_sudoers=1
      if ! grep -vE '^[[:space:]]*(#|$)' "$devops_sudoers" 2>/dev/null | grep -qvFx "$old_ds_line"; then
        legacy_issues+=("${devops_sudoers} 仅放行 deploy-site.sh（sudo deploy-site 软链会要求密码，应同时放行 /usr/local/bin/deploy-site）")
      else
        legacy_issues+=("${devops_sudoers} 仍保留旧版 %devops/${du} 免密提权规则（应收敛为 %lnmp-deploy）")
      fi
    fi
  fi

  if [[ "${#legacy_issues[@]}" -eq 0 ]]; then
    doctor_record ok "legacy_migration" "历史遗留环境迁移" "无旧版 profile.d/sudoers 残留、过时目录副本或 zshenv 断层"
    return 0
  fi

  local detail
  detail="$(IFS='；'; printf '%s' "${legacy_issues[*]}")"
  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    [[ "$had_lnmp_zsh" -eq 1 ]] && rm -f "${etc_dir}/profile.d/lnmp-zsh.sh"
    if [[ "$had_saferm_rm" -eq 1 ]]; then
      rm -f "${etc_dir}/profile.d/saferm-rm.sh"
      _doctor_strip_saferm_rc_blocks "${etc_dir}/bash.bashrc" "${etc_dir}/bashrc" "${etc_dir}/zshrc" "${etc_dir}/zsh/zshrc"
    fi
    if [[ ( "$had_bin_lib" -eq 1 || "$had_bin_scripts" -eq 1 ) && "$bin_real" != "$repo_real" && -L "${bin_dir}/deploy-site.sh" && -f "${SCRIPT_DIR}/lib/common.sh" ]]; then
      [[ "$had_bin_lib" -eq 1 ]] && rm -rf "${bin_dir:?}/lib"
      [[ "$had_bin_scripts" -eq 1 ]] && rm -rf "${bin_dir:?}/scripts"
    fi
    if [[ "$had_zshenv_gap" -eq 1 ]]; then
      if [[ ! -f "${etc_dir}/zsh/zshenv" ]]; then
        cp "${etc_dir}/zshenv" "${etc_dir}/zsh/zshenv"
      elif declare -F _node_static_zshenv_block >/dev/null 2>&1; then
        {
          [[ -s "${etc_dir}/zsh/zshenv" ]] && printf '\n'
          _node_static_zshenv_block
        } >> "${etc_dir}/zsh/zshenv"
      elif declare -F _zsh_static_fnm_block >/dev/null 2>&1; then
        {
          [[ -s "${etc_dir}/zsh/zshenv" ]] && printf '\n'
          _zsh_static_fnm_block
        } >> "${etc_dir}/zsh/zshenv"
      else
        cat "${etc_dir}/zshenv" >> "${etc_dir}/zsh/zshenv"
      fi
      chmod 0644 "${etc_dir}/zsh/zshenv" 2>/dev/null || true
    fi
    if [[ "$had_legacy_devops_sudoers" -eq 1 ]]; then
      local tmp_ds ds_ok=1
      mkdir -p "$(dirname "$devops_sudoers")" 2>/dev/null || true
      tmp_ds="$(umask 077 && mktemp "$(dirname "$devops_sudoers")/.devops-deploy.XXXXXX")"
      printf '%s\n' "$want_ds_line" > "$tmp_ds"
      chmod 0440 "$tmp_ds"
      if [[ "$is_sandbox" -eq 0 || "$(type -t visudo 2>/dev/null || true)" = "function" ]]; then
        if ! command -v visudo >/dev/null 2>&1 || ! visudo -cf "$tmp_ds" >/dev/null 2>&1; then
          ds_ok=0
        fi
      fi
      if [[ "$ds_ok" -eq 1 ]]; then
        if [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]]; then
          getent group lnmp-deploy >/dev/null 2>&1 || groupadd lnmp-deploy >/dev/null 2>&1 || true
          gpasswd -d "$du" devops >/dev/null 2>&1 || true
          gpasswd -d "$du" lnmp-deploy >/dev/null 2>&1 || true
        fi
        mv -f "$tmp_ds" "$devops_sudoers"
        chmod 0440 "$devops_sudoers" 2>/dev/null || true
        _lnmp_restorecon "$devops_sudoers"
      else
        rm -f "$tmp_ds"
      fi
    fi

    local -a remain_legacy=()
    [[ -e "${etc_dir}/profile.d/lnmp-zsh.sh" || -L "${etc_dir}/profile.d/lnmp-zsh.sh" ]] && remain_legacy+=("${etc_dir}/profile.d/lnmp-zsh.sh 未清理")
    [[ -e "${etc_dir}/profile.d/saferm-rm.sh" || -L "${etc_dir}/profile.d/saferm-rm.sh" ]] && remain_legacy+=("${etc_dir}/profile.d/saferm-rm.sh 未清理")
    if [[ "$bin_real" != "$repo_real" ]]; then
      if [[ -d "${bin_dir}/lib" && ! -L "${bin_dir}/lib" ]] && [[ -f "${bin_dir}/lib/common.sh" || -f "${bin_dir}/lib/load.sh" ]]; then
        remain_legacy+=("${bin_dir}/lib 未清理（请先确保 deploy-site.sh 为指向完整仓库的软链）")
      fi
      if [[ -d "${bin_dir}/scripts" && ! -L "${bin_dir}/scripts" ]] \
        && [[ -f "${bin_dir}/scripts/lnmp-docker" || -f "${bin_dir}/scripts/lnmp-horizon" || -f "${bin_dir}/scripts/check-shell.sh" || -f "${bin_dir}/scripts/check-docs-consistency.sh" ]]; then
        remain_legacy+=("${bin_dir}/scripts 未清理")
      fi
    fi
    if [[ -d "${etc_dir}/zsh" && -f "${etc_dir}/zshenv" ]] && grep -q 'fnm' "${etc_dir}/zshenv" 2>/dev/null; then
      if [[ ! -f "${etc_dir}/zsh/zshenv" ]] || ! grep -q 'fnm' "${etc_dir}/zsh/zshenv" 2>/dev/null; then
        remain_legacy+=("${etc_dir}/zsh/zshenv 仍未同步 fnm")
      fi
    fi
    if [[ -f "$devops_sudoers" && -r "$devops_sudoers" ]] \
      && grep -vE '^[[:space:]]*(#|$)' "$devops_sudoers" 2>/dev/null \
      | grep -qvFx "$want_ds_line"; then
      remain_legacy+=("${devops_sudoers} 仍未收敛为 %lnmp-deploy")
    fi

    if [[ "${#remain_legacy[@]}" -eq 0 ]]; then
      doctor_record fixed "legacy_migration" "历史遗留环境迁移" "已自动清理与同步: ${detail}"
    else
      doctor_record warn "legacy_migration" "历史遗留环境迁移" "$(IFS='；'; printf '%s' "${remain_legacy[*]}")" \
        "执行 lnmp-init link && lnmp-init doctor --fix"
    fi
  else
    doctor_record warn "legacy_migration" "历史遗留环境迁移" "$detail" \
      "执行 lnmp-init doctor --fix 自动清理历史残留并同步配置"
  fi
}

# ═══════════════════════════════════════════════
# 4. SSH 与防火墙一致性
# ═══════════════════════════════════════════════
_doctor_firewalld_port_open() {
  local zone="$1" port="$2"
  firewall-cmd --zone="$zone" --query-port="${port}/tcp" >/dev/null 2>&1 && return 0
  if [[ "$port" = "22" ]] && firewall-cmd --zone="$zone" --query-service=ssh >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$port" = "80" ]] && firewall-cmd --zone="$zone" --query-service=http >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$port" = "443" ]] && firewall-cmd --zone="$zone" --query-service=https >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

_doctor_ufw_port_open() {
  local status_txt="$1" port="$2"
  grep -qE "(^|[[:space:]])${port}(/tcp)?[[:space:]]+ALLOW" <<< "$status_txt" && return 0
  if [[ "$port" = "22" ]] && grep -qiE '(^|[[:space:]])(OpenSSH|ssh)[[:space:]]+ALLOW' <<< "$status_txt"; then
    return 0
  fi
  return 1
}

_doctor_read_shadow_hash() {
  local u="$1" etc_dir="${2:-/etc}" line="" h=""
  if [[ "$etc_dir" != "/etc" ]]; then
    if [[ -r "${etc_dir}/shadow" ]]; then
      h="$(awk -F: -v usr="$u" '$1 == usr {print $2; exit}' "${etc_dir}/shadow" 2>/dev/null || true)"
      printf '%s' "$h"
    fi
    return 0
  fi
  if [[ "$(id -u)" -eq 0 || "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" ]]; then
    if command -v getent >/dev/null 2>&1; then
      line="$(getent shadow "$u" 2>/dev/null || true)"
      if [[ -n "$line" ]]; then
        h="${line#*:}"
        h="${h%%:*}"
      fi
    fi
  fi
  printf '%s' "$h"
}

_doctor_check_cloud_sudoers() {
  local etc_dir="$1" is_sandbox="$2"
  local zz_file="${etc_dir}/sudoers.d/zz-cloud-nopasswd"
  [[ -f "$zz_file" ]] || return 0
  if [[ "$is_sandbox" -eq 0 && "$(id -u)" -ne 0 && "${LNMP_DOCTOR_TEST_DAEMONS:-0}" != "1" ]]; then
    return 0
  fi

  local -a bad_entries=() kept_lines=()
  local line trimmed u hash
  while IFS= read -r line || [[ -n "$line" ]]; do
    trimmed="${line#"${line%%[![:space:]]*}"}"
    if [[ -z "$trimmed" || "$trimmed" == \#* ]]; then
      kept_lines+=("$line")
      continue
    fi
    u="${trimmed%%[[:space:]]*}"
    if [[ "$u" = "root" || "$u" = "${DEVOPS_USER:-}" || "$u" = "${WHEEL_USER:-}" \
       || "$u" = "${CYBER_ORDINARY:-}" || "$u" = "${CYBER_AUDIT:-}" || "$u" = "${CYBER_SAFE:-}" ]]; then
      bad_entries+=("${u}(受管角色账号)")
      continue
    fi
    if ! _doctor_acct_exists "$u" "$etc_dir"; then
      bad_entries+=("${u}(账号不存在)")
      continue
    fi
    hash="$(_doctor_read_shadow_hash "$u" "$etc_dir")"
    case "$hash" in
      "!"|"*"|"!!")
        kept_lines+=("$line")
        ;;
      *)
        bad_entries+=("${u}(锁定!*或已设密)")
        ;;
    esac
  done < "$zz_file"

  if [[ "${#bad_entries[@]}" -eq 0 ]]; then
    doctor_record ok "cloud_sudoers_nopasswd" "云镜像初始免密 sudoers" "${zz_file} 无锁定(!*)或受管角色账号残留"
    return 0
  fi

  local detail
  detail="${zz_file} 含高危或过期免密条目: ${bad_entries[*]}"
  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    local has_active_kept=0 kl kt
    for kl in ${kept_lines[@]+"${kept_lines[@]}"}; do
      kt="${kl#"${kl%%[![:space:]]*}"}"
      [[ -n "$kt" && "$kt" != \#* ]] && { has_active_kept=1; break; }
    done
    if [[ "$has_active_kept" -eq 0 ]]; then
      rm -f "$zz_file"
      doctor_record fixed "cloud_sudoers_nopasswd" "云镜像初始免密 sudoers" \
        "已清理无有效初始账号的 ${zz_file}（剔除: ${bad_entries[*]}）"
    else
      local tmp_zz fix_zz_ok=1
      mkdir -p "$(dirname "$zz_file")" 2>/dev/null || true
      tmp_zz="$(umask 077 && mktemp "$(dirname "$zz_file")/.zz-cloud-nopasswd.XXXXXX")"
      printf '%s\n' "${kept_lines[@]}" > "$tmp_zz"
      chmod 0440 "$tmp_zz"
      if [[ "$is_sandbox" -eq 0 || "$(type -t visudo 2>/dev/null || true)" = "function" ]]; then
        if ! command -v visudo >/dev/null 2>&1 || ! visudo -cf "$tmp_zz" >/dev/null 2>&1; then
          fix_zz_ok=0
        fi
      fi
      if [[ "$fix_zz_ok" -eq 1 ]]; then
        mv -f "$tmp_zz" "$zz_file"
        chmod 0440 "$zz_file" 2>/dev/null || true
        _lnmp_restorecon "$zz_file"
        doctor_record fixed "cloud_sudoers_nopasswd" "云镜像初始免密 sudoers" \
          "已从 ${zz_file} 移除锁定/受管账号: ${bad_entries[*]}"
      else
        rm -f "$tmp_zz"
        doctor_record fail "cloud_sudoers_nopasswd" "云镜像初始免密 sudoers" \
          "更新 ${zz_file} 语法校验失败（待移除: ${bad_entries[*]}）" \
          "以 root 执行 lnmp-init install ssh 重建 sudoers"
      fi
    fi
  else
    doctor_record fail "cloud_sudoers_nopasswd" "云镜像初始免密 sudoers" "$detail" \
      "执行 lnmp-init doctor --fix 自动剔除锁定(!*)与受管角色账号"
  fi
}

_doctor_collect_sshd_file_ports() {
  local sshd_conf="$1" dropin_dir="$2" seen=" " v f
  local -a files=()
  if [[ -d "$dropin_dir" ]]; then
    shopt -s nullglob
    for f in "${dropin_dir}"/*.conf; do
      [[ -f "$f" ]] && files+=("$f")
    done
    shopt -u nullglob
  fi
  [[ -f "$sshd_conf" ]] && files+=("$sshd_conf")
  for f in ${files[@]+"${files[@]}"}; do
    while IFS= read -r v; do
      [[ "$v" =~ ^[0-9]+$ ]] || continue
      case "$seen" in *" $v "*) continue ;; esac
      seen+="${v} "
      printf '%s\n' "$v"
    done < <(awk '/^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+[0-9]+/ {print $2}' "$f" 2>/dev/null || true)
  done
}

_doctor_sshd_file_conflicts() {
  local sshd_conf="$1" dropin_dir="$2" want_port="$3"
  [[ -f "$sshd_conf" ]] || return 1
  local has_dropin=0 f
  if [[ -f "${dropin_dir}/00-lnmp-hardening.conf" || -f "${dropin_dir}/99-lnmp-hardening.conf" ]]; then
    has_dropin=1
  fi
  if [[ "$has_dropin" -eq 1 ]]; then
    [[ -f "${dropin_dir}/99-lnmp-hardening.conf" ]] && return 0
    grep -qE '^[[:space:]]*([Pp][Oo][Rr][Tt]|[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss])[[:space:]]+' "$sshd_conf" 2>/dev/null && return 0
    if [[ -d "$dropin_dir" ]]; then
      shopt -s nullglob
      for f in "${dropin_dir}"/*.conf; do
        case "$(basename "$f")" in
          00-lnmp-hardening.conf|99-lnmp-hardening.conf) continue ;;
        esac
        grep -qE '^[[:space:]]*([Pp][Oo][Rr][Tt]|[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss])[[:space:]]+' "$f" 2>/dev/null && { shopt -u nullglob; return 0; }
      done
      shopt -u nullglob
    fi
  elif grep -q '^# >>> lnmp-ssh-hardening >>>$' "$sshd_conf" 2>/dev/null; then
    awk '
      /^# >>> lnmp-ssh-hardening >>>$/ { inside = 1; next }
      /^# <<< lnmp-ssh-hardening <<<$/ { inside = 0; next }
      !inside && /^[[:space:]]*([Pp][Oo][Rr][Tt]|[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss])[[:space:]]+/ { bad = 1 }
      END { exit(bad ? 0 : 1) }
    ' "$sshd_conf" && return 0
  else
    local fp_csv
    fp_csv="$(_doctor_collect_sshd_file_ports "$sshd_conf" "$dropin_dir" | paste -sd ',' - 2>/dev/null || true)"
    [[ "$fp_csv" == *,* ]] && return 0
    [[ -n "$fp_csv" && "$fp_csv" != "$want_port" ]] && return 1
  fi
  return 1
}

_doctor_fix_sshd_legacy_conflicts() {
  local sshd_conf="$1" dropin_dir="$2" want_port="$3" is_sandbox="$4" etc_dir="$5"
  [[ -f "$sshd_conf" ]] || return 1
  local main_bak dropin_bak="" had_dropin_dir=0 tmp
  main_bak="$(mktemp)"
  cp "$sshd_conf" "$main_bak" || { rm -f "$main_bak"; return 1; }
  if [[ -d "$dropin_dir" ]]; then
    had_dropin_dir=1
    dropin_bak="$(mktemp -d)"
    cp -a "${dropin_dir}/." "$dropin_bak/" 2>/dev/null || true
  fi

  _doctor_restore_sshd_bak() {
    cp "$main_bak" "$sshd_conf"
    if [[ "$had_dropin_dir" -eq 1 && -n "$dropin_bak" && -d "$dropin_bak" ]]; then
      rm -rf "$dropin_dir"
      mkdir -p "$dropin_dir"
      cp -a "${dropin_bak}/." "$dropin_dir/" 2>/dev/null || true
    fi
    rm -f "$main_bak"
    [[ -n "$dropin_bak" ]] && rm -rf "$dropin_bak"
  }

  if [[ -f "${dropin_dir}/00-lnmp-hardening.conf" || -f "${dropin_dir}/99-lnmp-hardening.conf" ]]; then
    if [[ ! -f "${dropin_dir}/00-lnmp-hardening.conf" && -f "${dropin_dir}/99-lnmp-hardening.conf" ]]; then
      cp "${dropin_dir}/99-lnmp-hardening.conf" "${dropin_dir}/00-lnmp-hardening.conf"
      chmod 0600 "${dropin_dir}/00-lnmp-hardening.conf" 2>/dev/null || true
    fi
    rm -f "${dropin_dir}/99-lnmp-hardening.conf"
    if declare -F _ssh_set_directive >/dev/null 2>&1; then
      _ssh_set_directive "${dropin_dir}/00-lnmp-hardening.conf" "Port" "$want_port"
    fi
    if declare -F _ssh_comment_directives_in_file >/dev/null 2>&1; then
      _ssh_comment_directives_in_file "$sshd_conf" both
      _ssh_comment_other_dropins "$dropin_dir" both
    else
      tmp="$(mktemp)"
      awk '
        /^[[:space:]]*#/ { print; next }
        /^[[:space:]]*([Pp][Oo][Rr][Tt]|[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss])[[:space:]]+/ { print "# lnmp-disabled: " $0; next }
        { print }
      ' "$sshd_conf" > "$tmp"
      cat "$tmp" > "$sshd_conf"
      rm -f "$tmp"
    fi
    if [[ "$etc_dir" = "/etc" ]] && declare -F _ssh_ensure_include_first >/dev/null 2>&1; then
      _ssh_ensure_include_first "$sshd_conf"
    fi
  elif grep -q '^# >>> lnmp-ssh-hardening >>>$' "$sshd_conf" 2>/dev/null; then
    tmp="$(mktemp)"
    awk '
      /^# >>> lnmp-ssh-hardening >>>$/ { inside = 1; print; next }
      /^# <<< lnmp-ssh-hardening <<<$/ { inside = 0; print; next }
      !inside && /^[[:space:]]*([Pp][Oo][Rr][Tt]|[Aa][Ll][Ll][Oo][Ww][Uu][Ss][Ee][Rr][Ss])[[:space:]]+/ {
        print "# lnmp-disabled: " $0
        next
      }
      { print }
    ' "$sshd_conf" > "$tmp"
    cat "$tmp" > "$sshd_conf"
    rm -f "$tmp"
  else
    tmp="$(mktemp)"
    awk -v want="$want_port" '
      /^[[:space:]]*#/ { print; next }
      /^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+/ {
        if ($2 == want && !kept) { print; kept = 1; next }
        print "# lnmp-disabled: " $0
        next
      }
      { print }
      END {
        if (!kept) print "Port " want
      }
    ' "$sshd_conf" > "$tmp"
    cat "$tmp" > "$sshd_conf"
    rm -f "$tmp"
  fi
  chmod 0600 "$sshd_conf" 2>/dev/null || true

  if [[ "$is_sandbox" -eq 0 || "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" ]] && command -v sshd >/dev/null 2>&1; then
    declare -F _sshd_ensure_rundir >/dev/null 2>&1 && _sshd_ensure_rundir
    local -a sshd_t_args=(-t)
    [[ "$etc_dir" != "/etc" ]] && sshd_t_args=(-t -f "$sshd_conf")
    if ! sshd "${sshd_t_args[@]}" >/dev/null 2>&1; then
      _doctor_restore_sshd_bak
      return 1
    fi
  fi

  if { [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]] || [[ "$(type -t systemctl 2>/dev/null || true)" = "function" ]]; } \
    && command -v systemctl >/dev/null 2>&1; then
    local unit="sshd"
    declare -F _ssh_unit >/dev/null 2>&1 && unit="$(_ssh_unit)"
    if ! systemctl try-reload-or-restart "$unit" >/dev/null 2>&1 && ! systemctl reload "$unit" >/dev/null 2>&1; then
      _doctor_restore_sshd_bak
      return 1
    fi
  fi

  rm -f "$main_bak"
  [[ -n "$dropin_bak" ]] && rm -rf "$dropin_bak"
  return 0
}

_doctor_check_ssh_and_firewall() {
  local is_sandbox="$1" etc_dir="${2:-/etc}"
  local sshd_conf="${etc_dir}/ssh/sshd_config"
  local dropin_dir="${etc_dir}/ssh/sshd_config.d"
  local want_port="${SSH_PORT:-22}"

  # 4.0 云镜像初始免密 sudoers 锁定(!*)账号与受管角色账号自愈
  _doctor_check_cloud_sudoers "$etc_dir" "$is_sandbox"

  if [[ "$is_sandbox" -eq 1 && "${LNMP_DOCTOR_TEST_DAEMONS:-0}" != "1" ]]; then
    if [[ -f "$sshd_conf" ]]; then
      local sb_ports="" sb_conflict=0
      sb_ports="$(_doctor_collect_sshd_file_ports "$sshd_conf" "$dropin_dir" | paste -sd ',' - 2>/dev/null || true)"
      [[ -n "$sb_ports" ]] || sb_ports="$want_port"
      if [[ "$sb_ports" == *,* ]] || _doctor_sshd_file_conflicts "$sshd_conf" "$dropin_dir" "$want_port"; then
        sb_conflict=1
      fi
      if [[ "$sb_conflict" -eq 1 ]]; then
        if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
          if _doctor_fix_sshd_legacy_conflicts "$sshd_conf" "$dropin_dir" "$want_port" "$is_sandbox" "$etc_dir"; then
            doctor_record fixed "ssh_port_consistency" "SSH 端口与配置一致性" \
              "已注释 ${sshd_conf} 中冲突的旧 Port/AllowUsers（生效端口: ${want_port}）"
          else
            doctor_record fail "ssh_port_consistency" "SSH 端口与配置一致性" \
              "清理 ${sshd_conf} 冲突项失败（当前端口: ${sb_ports}）" \
              "执行 lnmp-init install ssh --ssh-port=${want_port}"
          fi
        else
          doctor_record fail "ssh_port_consistency" "SSH 端口与配置一致性" \
            "检测到 ${sshd_conf} 残留冲突 Port/AllowUsers 或多端口并存 (端口: ${sb_ports}，期望唯一端口: ${want_port})" \
            "执行 lnmp-init doctor --fix 自动注释冲突项"
        fi
      elif [[ "$sb_ports" != "$want_port" ]]; then
        doctor_record warn "ssh_port_consistency" "SSH 端口一致性" \
          "sshd 配置端口 (${sb_ports}) 与 lnmp-env SSH_PORT (${want_port}) 不一致" \
          "执行 lnmp-init install ssh --ssh-port=${want_port} 同步"
      else
        doctor_record ok "ssh_port_consistency" "SSH 端口一致性" "SSH 配置端口 ${want_port} 无冲突残留"
      fi
    fi
    return 0
  fi

  local is_root=0
  [[ "$(id -u)" -eq 0 || "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" ]] && is_root=1

  # 4a. sshd -t 语法校验
  if command -v sshd >/dev/null 2>&1 && [[ "$is_root" -eq 1 ]]; then
    declare -F _sshd_ensure_rundir >/dev/null 2>&1 && _sshd_ensure_rundir
    local sshd_err=""
    if sshd_err="$(sshd -t 2>&1)"; then
      doctor_record ok "sshd_syntax" "SSHD 配置语法" "sshd -t 校验通过"
    else
      doctor_record fail "sshd_syntax" "SSHD 配置语法" "sshd -t 校验失败: ${sshd_err:-未知语法错误}" \
        "检查 /etc/ssh/sshd_config 及 /etc/ssh/sshd_config.d/*.conf"
    fi

    # 4b. 当前 sshd 生效/监听端口与主配置残留冲突检查（严禁将多端口子串包含误判为 ok）
    local eff_ports="" file_ports="" has_conflict=0
    if declare -F _sshd_effective_ports >/dev/null 2>&1; then
      eff_ports="$(_sshd_effective_ports | paste -sd ',' - 2>/dev/null || true)"
    fi
    if [[ -f "$sshd_conf" ]]; then
      file_ports="$(_doctor_collect_sshd_file_ports "$sshd_conf" "$dropin_dir" | paste -sd ',' - 2>/dev/null || true)"
      if [[ -z "$eff_ports" ]]; then
        eff_ports="$file_ports"
      elif [[ "$file_ports" == *,* && "$eff_ports" != *,* ]]; then
        eff_ports="$file_ports"
      fi
      _doctor_sshd_file_conflicts "$sshd_conf" "$dropin_dir" "$want_port" && has_conflict=1
    fi
    [[ -n "$eff_ports" ]] || eff_ports="$want_port"
    [[ "$eff_ports" == *,* ]] && has_conflict=1

    if [[ "$has_conflict" -eq 1 ]]; then
      if [[ "${DOCTOR_FIX:-0}" = "1" && -f "$sshd_conf" ]]; then
        if _doctor_fix_sshd_legacy_conflicts "$sshd_conf" "$dropin_dir" "$want_port" "$is_sandbox" "$etc_dir"; then
          doctor_record fixed "ssh_port_consistency" "SSH 端口与配置一致性" \
            "已注释 ${sshd_conf} 中冲突的旧 Port/AllowUsers 并校验重载 sshd（唯一端口 ${want_port}）"
        else
          doctor_record fail "ssh_port_consistency" "SSH 端口与配置一致性" \
            "自动修复 ${sshd_conf} 冲突项或重载 sshd 失败，已安全回滚（当前端口: ${eff_ports}）" \
            "执行 lnmp-init install ssh --ssh-port=${want_port} 修复"
        fi
      else
        doctor_record fail "ssh_port_consistency" "SSH 端口与配置一致性" \
          "sshd 存在多端口或主配置残留未注释的旧 Port/AllowUsers（生效端口: ${eff_ports}，期望唯一端口: ${want_port}）" \
          "执行 lnmp-init doctor --fix 或 lnmp-init install ssh --ssh-port=${want_port}"
      fi
    elif [[ "$eff_ports" != "$want_port" ]]; then
      doctor_record warn "ssh_port_consistency" "SSH 端口一致性" \
        "sshd 配置生效端口 (${eff_ports}) 与 lnmp-env SSH_PORT (${want_port}) 不一致" \
        "执行 init.sh install ssh --ssh-port=${want_port} 同步"
    elif declare -F _ssh_port_is_listening >/dev/null 2>&1 && ( command -v ss >/dev/null 2>&1 || command -v netstat >/dev/null 2>&1 || [[ -r /proc/net/tcp ]] ); then
      if _ssh_port_is_listening "$want_port"; then
        doctor_record ok "ssh_port_consistency" "SSH 端口一致性" "SSH 端口 ${want_port} 配置与实际监听一致"
      else
        doctor_record warn "ssh_port_consistency" "SSH 端口一致性" \
          "SSH_PORT=${want_port} 已写入配置，但未检测到端口处于 LISTEN 状态（可能使用 systemd ssh.socket 按需激活）" \
          "核查 systemctl status sshd / ssh.socket"
      fi
    else
      doctor_record ok "ssh_port_consistency" "SSH 端口一致性" "SSH 生效端口 ${eff_ports} 与配置一致"
    fi
  fi

  # 4c. 激活态 firewalld / ufw 端口放行检查（严格仅检查/放行目标 SSH_PORT，绝不将残留 Port 22 重新放行）
  local need_web=0
  if has_service "php" || has_service "caddy" || container_ok "php" || container_ok "caddy"; then
    need_web=1
  fi

  local -a check_ports=("${SSH_PORT:-22}")
  local p
  if [[ "$need_web" -eq 1 ]]; then
    check_ports+=(80 443)
  fi

  if is_firewall_on; then
    local zone missing_fw=()
    zone="$(_firewall_target_zones | head -n 1 || echo "public")"
    [[ -n "$zone" ]] || zone="public"
    for p in ${check_ports[@]+"${check_ports[@]}"}; do
      _doctor_firewalld_port_open "$zone" "$p" || missing_fw+=("${p}/tcp")
    done
    if [[ "${#missing_fw[@]}" -eq 0 ]]; then
      doctor_record ok "firewall_ports" "防火墙端口放行" "firewalld (${zone}) 已放行必需端口: ${check_ports[*]-}"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      local fw_ok=1
      for p in ${check_ports[@]+"${check_ports[@]}"}; do
        _firewall_allow_port "$p" >/dev/null 2>&1 || fw_ok=0
      done
      firewall-cmd --reload >/dev/null 2>&1 || fw_ok=0
      if [[ "$fw_ok" -eq 1 ]]; then
        doctor_record fixed "firewall_ports" "防火墙端口放行" "已在 firewalld 放行缺失端口: ${missing_fw[*]}"
      else
        doctor_record fail "firewall_ports" "防火墙端口放行" "firewalld 自动放行失败: ${missing_fw[*]}" \
          "手工执行 firewall-cmd --permanent --add-port=... && firewall-cmd --reload"
      fi
    else
      doctor_record fail "firewall_ports" "防火墙端口放行" \
        "firewalld (${zone}) 未放行端口: ${missing_fw[*]}（可能导致 SSH 锁死或 Web 不通）" \
        "执行 init.sh doctor --fix 自动补齐放行规则"
    fi
  elif declare -F _ufw_is_active >/dev/null 2>&1 && _ufw_is_active; then
    local ufw_txt missing_ufw=()
    ufw_txt="$(ufw status 2>/dev/null || true)"
    for p in ${check_ports[@]+"${check_ports[@]}"}; do
      _doctor_ufw_port_open "$ufw_txt" "$p" || missing_ufw+=("${p}/tcp")
    done
    if [[ "${#missing_ufw[@]}" -eq 0 ]]; then
      doctor_record ok "firewall_ports" "防火墙端口放行" "ufw 已放行必需端口: ${check_ports[*]-}"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      for p in ${check_ports[@]+"${check_ports[@]}"}; do
        _ufw_allow_port "$p" >/dev/null 2>&1 || true
      done
      doctor_record fixed "firewall_ports" "防火墙端口放行" "已在 ufw 放行缺失端口: ${missing_ufw[*]}"
    else
      doctor_record fail "firewall_ports" "防火墙端口放行" "ufw 未放行端口: ${missing_ufw[*]}" \
        "执行 init.sh doctor --fix 或 ufw allow <port>/tcp"
    fi
  fi
}

# ═══════════════════════════════════════════════
# 5. Docker、daemon.json、LNMP 容器栈、php-confd 卷与 ACME 定时任务
# ═══════════════════════════════════════════════
_doctor_is_tencent_cloud() {
  if [[ -n "${LNMP_DOCTOR_CLOUD_VENDOR:-}" ]]; then
    [[ "${LNMP_DOCTOR_CLOUD_VENDOR}" = "tencent" ]]
    return $?
  fi
  local f
  for f in /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name /etc/os-release; do
    [[ -r "$f" ]] || continue
    if grep -qi 'tencent' "$f" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

_doctor_detect_legacy_broken_mirrors() {
  local file="$1" is_tencent="${2:-0}"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" "$is_tencent" <<'PY'
import json, sys
from urllib.parse import urlparse
path, is_tc = sys.argv[1], sys.argv[2] == "1"
try:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(0)
mirrors = data.get("registry-mirrors") if isinstance(data, dict) else None
if not isinstance(mirrors, list):
    sys.exit(0)
has_1hdd = False
has_tc = False
for m in mirrors:
    if not isinstance(m, str):
        continue
    host = (urlparse(m.strip()).hostname or "").lower()
    if host == "1hdd0hae.mirror.aliyuncs.com":
        has_1hdd = True
    elif host == "ccr.ccs.tencentyun.com" and not is_tc:
        has_tc = True
flags = []
if has_1hdd:
    flags.append("1hdd0hae")
if has_tc:
    flags.append("tencentyun")
print(",".join(flags))
PY
    return 0
  fi
  local flags=""
  grep -qi '1hdd0hae\.mirror\.aliyuncs\.com' "$file" 2>/dev/null && flags="1hdd0hae"
  if [[ "$is_tencent" != "1" ]] && grep -qi 'ccr\.ccs\.tencentyun\.com' "$file" 2>/dev/null; then
    flags="${flags:+${flags},}tencentyun"
  fi
  printf '%s' "$flags"
}

_doctor_remove_dead_1hdd0hae_mirror() {
  local file="$1"
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$file" <<'PY'
import json, os, sys
from urllib.parse import urlparse
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
if not isinstance(data, dict):
    sys.exit(1)
mirrors = data.get("registry-mirrors")
if isinstance(mirrors, list):
    kept = []
    for m in mirrors:
        if not isinstance(m, str):
            continue
        host = (urlparse(m.strip()).hostname or "").lower()
        if host == "1hdd0hae.mirror.aliyuncs.com":
            continue
        kept.append(m.rstrip("/"))
    if kept:
        data["registry-mirrors"] = kept
    else:
        data.pop("registry-mirrors", None)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, path)
PY
}

_doctor_validate_daemon_json() {
  local file="$1"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" <<'PY'
import json, re, sys
path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception as e:
    print(f"INVALID_JSON:{e}")
    sys.exit(2)
if not isinstance(data, dict):
    print("INVALID_JSON:root must be JSON object")
    sys.exit(2)
re_url = re.compile(r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$")
mirrors = data.get("registry-mirrors")
if mirrors is not None:
    if not isinstance(mirrors, list):
        print("BAD_MIRRORS:registry-mirrors must be array")
        sys.exit(3)
    bad = [str(m) for m in mirrors if not isinstance(m, str) or m == "-" or not re_url.match(m)]
    if bad:
        print("BAD_MIRRORS:" + ",".join(bad))
        sys.exit(3)
print("OK")
PY
    return $?
  fi
  return 0
}

_doctor_sanitize_daemon_json_mirrors() {
  local file="$1"
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$file" <<'PY'
import json, os, re, sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
if not isinstance(data, dict):
    sys.exit(1)
re_url = re.compile(r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$")
mirrors = data.get("registry-mirrors")
if isinstance(mirrors, list):
    valid = [m.rstrip("/") for m in mirrors if isinstance(m, str) and m != "-" and re_url.match(m)]
    if valid:
        data["registry-mirrors"] = valid
    else:
        data.pop("registry-mirrors", None)
else:
    data.pop("registry-mirrors", None)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, path)
PY
}

_doctor_acme_script_is_legacy() {
  local script_file="$1"
  [[ -f "$script_file" ]] || return 1
  grep -qE 'lib/common\.sh|(^|[[:space:]])(source|\.)[[:space:]]+.*common\.sh' "$script_file" 2>/dev/null
}

# P1-3：旧版 acme-renew.sh 的 _fix_ssl_perms 对整个 ssl 目录 ! -name '*.key' -exec chmod 0644，会把 account.conf 改为全局可读
_doctor_acme_script_ssl_perms_legacy() {
  local script_file="$1"
  [[ -f "$script_file" ]] || return 1
  grep -q '_lnmp_ssl_perms_apply' "$script_file" 2>/dev/null && return 1
  grep -q '_fix_ssl_perms' "$script_file" 2>/dev/null
}

_doctor_acme_script_notify_legacy() {
  local script_file="$1"
  [[ -f "$script_file" ]] || return 1
  grep -q '_notify_err' "$script_file" 2>/dev/null || return 1
  if ! grep -q '主机:' "$script_file" 2>/dev/null || ! grep -q '级别:' "$script_file" 2>/dev/null; then
    return 0
  fi
  return 1
}

_doctor_acme_cron_is_legacy() {
  local cron_txt="$1"
  grep -qE '^[[:space:]]*0[[:space:]]+3[[:space:]]+1[[:space:]]+\*[[:space:]]+\*.*acme-renew\.sh' <<< "$cron_txt" && return 0
  if grep -q 'acme-renew\.sh' <<< "$cron_txt"; then
    if ! grep -qE '^[[:space:]]*[0-9*/,-]+[[:space:]]+[0-9*/,-]+[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+.*acme-renew\.sh' <<< "$cron_txt"; then
      return 0
    fi
  fi
  return 1
}

_doctor_check_docker_and_lnmp() {
  local daemon_json="$1" data_dir="$2" acme_bin="$3" is_sandbox="$4" conf_file="${5:-${CONF_FILE:-/etc/lnmp-env.conf}}"
  local compose_file="${data_dir}/docker-compose.yml"

  # 5a. daemon.json 文件合法性、registry-mirrors URL 格式及旧版失效镜像源检查（沙箱与真实环境均可测）
  if [[ -f "$daemon_json" ]]; then
    local dj_out="" dj_rc=0 is_tc=0 legacy_m=""
    _doctor_is_tencent_cloud && is_tc=1
    dj_out="$(_doctor_validate_daemon_json "$daemon_json" 2>&1)" || dj_rc=$?
    if [[ "$dj_rc" -eq 0 ]]; then
      legacy_m="$(_doctor_detect_legacy_broken_mirrors "$daemon_json" "$is_tc")"
      if [[ -z "$legacy_m" ]]; then
        doctor_record ok "docker_daemon_json" "Docker daemon.json" "${daemon_json} JSON 语法与镜像源格式合法"
      elif [[ "$legacy_m" == *"1hdd0hae"* && "${DOCTOR_FIX:-0}" = "1" ]]; then
        if _doctor_remove_dead_1hdd0hae_mirror "$daemon_json" >/dev/null 2>&1; then
          if [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]]; then
            systemctl restart docker >/dev/null 2>&1 || true
          fi
          if [[ "$legacy_m" == *"tencentyun"* ]]; then
            doctor_record warn "docker_daemon_json" "Docker daemon.json" \
              "已从 ${daemon_json} 剔除失效旧源 1hdd0hae.mirror.aliyuncs.com(403)，但仍保留非腾讯云环境不可用的 ccr.ccs.tencentyun.com（对 dunglas/frankenphp 返回 404 not found）" \
              "执行 lnmp-init install docker --docker-mirrors=- 清空失效源，或通过 --php-image=<自建ACR镜像> / lnmp-init update lnmp --no-pull 升级"
          else
            doctor_record fixed "docker_daemon_json" "Docker daemon.json" \
              "已从 ${daemon_json} 安全剔除旧版硬编码失效镜像源 1hdd0hae.mirror.aliyuncs.com（保留其余有效配置与自定义源）"
          fi
        else
          doctor_record warn "docker_daemon_json" "Docker daemon.json" \
            "${daemon_json} 残留旧版硬编码失效源 1hdd0hae.mirror.aliyuncs.com（对 dunglas/frankenphp 返回 403）" \
            "手工编辑 ${daemon_json} 移除 1hdd0hae.mirror.aliyuncs.com 后重启 docker"
        fi
      elif [[ "$legacy_m" = "1hdd0hae,tencentyun" ]]; then
        doctor_record warn "docker_daemon_json" "Docker daemon.json" \
          "${daemon_json} 残留旧版失效镜像源 1hdd0hae.mirror.aliyuncs.com(403) 与非腾讯云环境下的 ccr.ccs.tencentyun.com(对 dunglas/frankenphp 返回 404 not found)" \
          "执行 lnmp-init doctor --fix 剔除 1hdd0hae.mirror.aliyuncs.com，或用 lnmp-init install docker --docker-mirrors=- / --php-image=<自建ACR镜像> / lnmp-init update lnmp --no-pull"
      elif [[ "$legacy_m" = "1hdd0hae" ]]; then
        doctor_record warn "docker_daemon_json" "Docker daemon.json" \
          "${daemon_json} 残留旧版脚本硬编码的失效个人加速源 1hdd0hae.mirror.aliyuncs.com（对 dunglas/frankenphp 返回 HTTP 403）" \
          "执行 lnmp-init doctor --fix 自动安全剔除该失效源（不会清空其他自定义有效私有源）"
      else
        doctor_record warn "docker_daemon_json" "Docker daemon.json" \
          "${daemon_json} 在非腾讯云环境配置了 ccr.ccs.tencentyun.com（对 dunglas/frankenphp 等第三方镜像返回 HTTP 404 not found）" \
          "执行 lnmp-init install docker --docker-mirrors=- 清理失效源，或通过 --php-image=<自建ACR镜像> / lnmp-init update lnmp --no-pull 升级"
      fi
    elif [[ "$dj_rc" -eq 3 && "${DOCTOR_FIX:-0}" = "1" ]]; then
      if _doctor_sanitize_daemon_json_mirrors "$daemon_json" >/dev/null 2>&1; then
        _doctor_remove_dead_1hdd0hae_mirror "$daemon_json" >/dev/null 2>&1 || true
        if [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]]; then
          systemctl restart docker >/dev/null 2>&1 || true
        fi
        doctor_record fixed "docker_daemon_json" "Docker daemon.json" "已剔除 ${daemon_json} 中非法的 registry-mirrors 条目 (${dj_out#BAD_MIRRORS:})"
      else
        doctor_record fail "docker_daemon_json" "Docker daemon.json" "${daemon_json} 包含非法镜像源: ${dj_out#BAD_MIRRORS:}" \
          "修正 ${daemon_json} 中的 registry-mirrors URL"
      fi
    elif [[ "$dj_rc" -eq 3 ]]; then
      doctor_record fail "docker_daemon_json" "Docker daemon.json" "${daemon_json} 包含非法镜像源: ${dj_out#BAD_MIRRORS:}" \
        "执行 init.sh doctor --fix 自动清理非法镜像源"
    else
      doctor_record fail "docker_daemon_json" "Docker daemon.json" "${daemon_json} JSON 语法损坏 (${dj_out#INVALID_JSON:})" \
        "手工修复 ${daemon_json} JSON 语法后重启 docker"
    fi
  fi

  # 5b. PHP php-confd 编排卷检查（当配置了 php 且存在 docker-compose.yml 时）
  if has_service "php" && [[ -f "$compose_file" ]]; then
    if grep -q 'php-confd:/usr/local/etc/php/conf.d' "$compose_file" 2>/dev/null; then
      doctor_record ok "php_confd_volume" "PHP 扩展配置持久化卷" "${compose_file} 已挂载 php-confd 持久化卷"
    else
      doctor_record warn "php_confd_volume" "PHP 扩展配置持久化卷" \
        "${compose_file} 缺少 php-confd:/usr/local/etc/php/conf.d 卷挂载，重建容器将丢失扩展 ini" \
        "执行 init.sh update lnmp php 重新生成编排并同步扩展卷"
    fi
  fi

  # 5c. ACME 每日续期脚本与定时任务检查（含旧版 lib/common.sh 依赖与每月 0 3 1 * * cron 升级）
  if has_service "acme" || [[ -f "$acme_bin" ]]; then
    local acme_issues=() check_acme_cron=0
    if { [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]] || [[ "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" && "$(type -t crontab 2>/dev/null || true)" = "function" ]]; } \
      && command -v crontab >/dev/null 2>&1; then
      check_acme_cron=1
    fi
    if [[ ! -f "$acme_bin" ]]; then
      acme_issues+=("缺少 ${acme_bin}")
    else
      if [[ ! -x "$acme_bin" ]]; then
        acme_issues+=("${acme_bin} 缺少可执行权限")
      fi
      if _doctor_acme_script_is_legacy "$acme_bin"; then
        acme_issues+=("${acme_bin} 仍依赖旧版外部 lib/common.sh（需升级为自包含版本）")
      fi
      if _doctor_acme_script_ssl_perms_legacy "$acme_bin"; then
        acme_issues+=("${acme_bin} 仍含旧版宽泛 SSL 权限 find（每日续期会把 ssl/account.conf 等 DNS 凭据改为 0644）")
      fi
      if _doctor_acme_script_notify_legacy "$acme_bin"; then
        acme_issues+=("${acme_bin} 通知模板缺少主机名或严重级别标记")
      fi
    fi
    if [[ "$check_acme_cron" -eq 1 ]]; then
      local root_cron
      root_cron="$(crontab -l 2>/dev/null || true)"
      if [[ "$root_cron" != *"acme-renew.sh"* ]]; then
        acme_issues+=("root crontab 缺少 acme-renew.sh 每日任务")
      elif _doctor_acme_cron_is_legacy "$root_cron"; then
        acme_issues+=("root crontab 中 acme-renew.sh 仍为旧版非每日周期（如 0 3 1 * *，应升级为每日 15 3 * * *）")
      fi
    fi

    if [[ "${#acme_issues[@]}" -eq 0 ]]; then
      doctor_record ok "acme_cron" "ACME 自动续期任务" "${acme_bin} 与每日续期配置完整"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      if declare -F _setup_acme_cron >/dev/null 2>&1; then
        local skip_ct=1
        [[ "$check_acme_cron" -eq 1 ]] && skip_ct=0
        DATA_DIR="$data_dir" CONF_FILE="$conf_file" LNMP_ACME_RENEW_BIN="$acme_bin" LNMP_ACME_SKIP_CRONTAB="$skip_ct" \
          _setup_acme_cron >/dev/null 2>&1 || true
      elif [[ -f "$acme_bin" ]]; then
        chmod 0755 "$acme_bin" 2>/dev/null || true
      fi
      local -a acme_remain=()
      [[ -x "$acme_bin" ]] || acme_remain+=("${acme_bin} 未就绪或不可执行")
      _doctor_acme_script_is_legacy "$acme_bin" && acme_remain+=("${acme_bin} 仍含旧版 lib/common.sh 依赖")
      _doctor_acme_script_ssl_perms_legacy "$acme_bin" && acme_remain+=("${acme_bin} 仍含旧版宽泛 SSL 权限 find")
      _doctor_acme_script_notify_legacy "$acme_bin" && acme_remain+=("${acme_bin} 通知模板仍缺少主机名或严重级别标记")
      if [[ "$check_acme_cron" -eq 1 ]]; then
        local after_cron
        after_cron="$(crontab -l 2>/dev/null || true)"
        if [[ "$after_cron" != *"acme-renew.sh"* ]] || _doctor_acme_cron_is_legacy "$after_cron"; then
          acme_remain+=("root crontab 尚未升级为每日续期")
        fi
      fi
      if [[ "${#acme_remain[@]}" -eq 0 ]]; then
        doctor_record fixed "acme_cron" "ACME 自动续期任务" "已升级自包含 ACME 续期脚本与每日 (15 3 * * *) 定时任务"
      else
        doctor_record warn "acme_cron" "ACME 自动续期任务" "$(IFS='；'; printf '%s' "${acme_remain[*]}")" \
          "执行 lnmp-init install acme 重建续期脚本与 cron"
      fi
    else
      doctor_record warn "acme_cron" "ACME 自动续期任务" "$(IFS='；'; printf '%s' "${acme_issues[*]}")" \
        "执行 lnmp-init doctor --fix 或 lnmp-init install acme"
    fi
  fi

  # 5c-2. 服务器异常/崩溃巡检守护（配置了 WEBHOOK_NOTIFY_URL 或已安装 server-watchdog.sh 时纳管）
  local wd_bin="${LNMP_WATCHDOG_BIN:-/usr/local/bin/server-watchdog.sh}"
  local wd_notify_url=""
  wd_notify_url="$(_conf_get "$conf_file" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  [[ -n "$wd_notify_url" ]] || wd_notify_url="$(_conf_get "${data_dir}/webhook/listener.env" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  if [[ -n "$wd_notify_url" || -f "$wd_bin" ]]; then
    local -a wd_issues=()
    local check_wd_cron=0
    if { [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]] || [[ "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" && "$(type -t crontab 2>/dev/null || true)" = "function" ]]; } \
      && command -v crontab >/dev/null 2>&1; then
      check_wd_cron=1
    fi
    if [[ ! -f "$wd_bin" ]]; then
      wd_issues+=("已配置 webhook 通知但未安装 ${wd_bin}（服务器崩溃/OOM/容器宕机不会告警）")
    elif [[ ! -x "$wd_bin" ]]; then
      wd_issues+=("${wd_bin} 缺少可执行权限")
    elif ! grep -q 'Watchdog v2' "$wd_bin" 2>/dev/null; then
      wd_issues+=("${wd_bin} 为旧版模板（缺少二次复核防抖与正常停服区分，需升级）")
    fi
    if [[ "$check_wd_cron" -eq 1 ]]; then
      local wd_cron
      wd_cron="$(crontab -l 2>/dev/null || true)"
      if [[ "$wd_cron" != *"server-watchdog"* ]]; then
        wd_issues+=("root crontab 缺少 server-watchdog.sh 巡检任务")
      fi
    fi
    if [[ "${#wd_issues[@]}" -eq 0 ]]; then
      doctor_record ok "server_watchdog" "服务器异常巡检守护" "${wd_bin} 与定时巡检配置完整"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      if declare -F _setup_watchdog_cron >/dev/null 2>&1; then
        local wd_skip_ct=1
        [[ "$check_wd_cron" -eq 1 ]] && wd_skip_ct=0
        DATA_DIR="$data_dir" CONF_FILE="$conf_file" LNMP_WATCHDOG_BIN="$wd_bin" LNMP_WATCHDOG_SKIP_CRONTAB="$wd_skip_ct" \
          _setup_watchdog_cron >/dev/null 2>&1 || true
      fi
      if [[ -x "$wd_bin" ]]; then
        doctor_record fixed "server_watchdog" "服务器异常巡检守护" "已安装/修复 ${wd_bin}（每 2 分钟巡检重启/OOM/容器/服务/资源）"
      else
        doctor_record warn "server_watchdog" "服务器异常巡检守护" "自动安装 ${wd_bin} 失败" \
          "执行 lnmp-init install watchdog"
      fi
    else
      doctor_record warn "server_watchdog" "服务器异常巡检守护" "$(IFS='；'; printf '%s' "${wd_issues[*]}")" \
        "执行 lnmp-init doctor --fix 或 lnmp-init install watchdog"
    fi
  fi

  # 以下运行态容器检查仅在非沙箱或显式开启守护进程测试时执行
  if [[ "$is_sandbox" -eq 1 && "${LNMP_DOCTOR_TEST_DAEMONS:-0}" != "1" ]]; then
    return 0
  fi

  local need_docker=0
  if [[ -n "${LNMP_SERVICES:-}" || -f "$daemon_json" ]] || command -v docker >/dev/null 2>&1; then
    need_docker=1
  fi
  [[ "$need_docker" -eq 1 ]] || return 0

  if is_docker_ok; then
    doctor_record ok "docker_service" "Docker 引擎状态" "Docker 守护进程运行正常"
  elif command -v docker >/dev/null 2>&1 && [[ "${DOCTOR_FIX:-0}" = "1" && "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]]; then
    systemctl start docker >/dev/null 2>&1 || true
    if is_docker_ok; then
      doctor_record fixed "docker_service" "Docker 引擎状态" "已启动停止的 Docker 守护进程"
    else
      doctor_record fail "docker_service" "Docker 引擎状态" "Docker 已安装但守护进程无法启动" \
        "检查 journalctl -u docker.service"
    fi
  elif [[ -n "${LNMP_SERVICES:-}" ]]; then
    doctor_record fail "docker_service" "Docker 引擎状态" "已配置 LNMP_SERVICES (${LNMP_SERVICES}) 但 Docker 未就绪" \
      "执行 systemctl start docker 或 init.sh install docker"
  else
    doctor_record warn "docker_service" "Docker 引擎状态" "Docker 未运行或当前用户无权访问 docker.sock" \
      "使用 root 执行巡检或启动 docker 服务"
  fi

  if declare -F _is_docker_compose_v2 >/dev/null 2>&1 && _is_docker_compose_v2; then
    doctor_record ok "compose_v2" "Docker Compose v2" "Compose v2 可用"
  elif [[ -n "${LNMP_SERVICES:-}" ]]; then
    doctor_record fail "compose_v2" "Docker Compose v2" "未检测到可用的 Docker Compose v2" \
      "执行 init.sh install docker 自动补装 Compose v2"
  fi

  is_docker_ok || return 0

  # 检查已配置 LNMP_SERVICES 容器及额外 PHP 容器的 running/healthy 状态
  local -a cnames=()
  local svc _ev
  for svc in caddy php mysql postgres redis acme phpmyadmin; do
    has_service "$svc" && cnames+=("lnmp-${svc}")
  done
  if has_service "php" && declare -F _php_extra_list >/dev/null 2>&1; then
    while IFS= read -r _ev; do
      [[ -n "$_ev" ]] && cnames+=("$(_php_container_name "$_ev")")
    done < <(_php_extra_list)
  fi

  local cname cstate status_part health_part
  for cname in ${cnames[@]+"${cnames[@]}"}; do
    if cstate="$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cname" 2>/dev/null)"; then
      cstate="${cstate//[[:space:]]/}"
    else
      cstate=""
    fi
    [[ -n "$cstate" && "$cstate" == *"|"* ]] || cstate="missing|none"
    status_part="${cstate%%|*}"
    health_part="${cstate#*|}"
    if [[ "$status_part" = "running" && "$health_part" != "unhealthy" ]]; then
      if [[ "$health_part" = "starting" ]]; then
        doctor_record warn "container_${cname}" "容器 ${cname}" "运行中，健康检查仍在启动 (starting)" \
          "稍后复查 docker ps 或查看 docker logs ${cname}"
      else
        doctor_record ok "container_${cname}" "容器 ${cname}" "运行正常 (status=${status_part}, health=${health_part})"
      fi
    elif [[ "$status_part" != "missing" && "${DOCTOR_FIX:-0}" = "1" ]]; then
      docker start "$cname" >/dev/null 2>&1 || true
      if cstate="$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cname" 2>/dev/null)"; then
        cstate="${cstate//[[:space:]]/}"
      else
        cstate=""
      fi
      [[ -n "$cstate" && "$cstate" == *"|"* ]] || cstate="missing|none"
      status_part="${cstate%%|*}"
      health_part="${cstate#*|}"
      if [[ "$status_part" = "running" && "$health_part" != "unhealthy" ]]; then
        doctor_record fixed "container_${cname}" "容器 ${cname}" "已自动恢复启动容器 ${cname}"
      else
        doctor_record fail "container_${cname}" "容器 ${cname}" "容器异常且自动拉起未就绪 (status=${status_part}, health=${health_part})" \
          "检查 docker logs ${cname}"
      fi
    else
      doctor_record fail "container_${cname}" "容器 ${cname}" "容器未正常运行 (status=${status_part}, health=${health_part})" \
        "执行 init.sh doctor --fix 或 init.sh install ${cname#lnmp-}"
    fi
  done

  # 检查运行态 PHP 容器（lnmp-php 及额外 lnmp-php*）内 composer 是否可执行，--fix 时自动多级回退补齐
  local -a php_cnames=()
  local pc _running_name _seen_php=" "
  if has_service "php"; then
    php_cnames+=("lnmp-php")
    _seen_php+="lnmp-php "
    if declare -F _php_extra_list >/dev/null 2>&1; then
      while IFS= read -r _ev; do
        [[ -n "$_ev" ]] || continue
        pc="$(_php_container_name "$_ev")"
        case "$_seen_php" in *" ${pc} "*) continue ;; esac
        php_cnames+=("$pc")
        _seen_php+="${pc} "
      done < <(_php_extra_list)
    fi
  fi
  while IFS= read -r _running_name; do
    [[ "$_running_name" =~ ^lnmp-php([0-9]+)?$ ]] || continue
    case "$_seen_php" in *" ${_running_name} "*) continue ;; esac
    php_cnames+=("$_running_name")
    _seen_php+="${_running_name} "
  done < <(docker ps --format '{{.Names}}' 2>/dev/null || true)

  for pc in ${php_cnames[@]+"${php_cnames[@]}"}; do
    _docker_name_running "$pc" || continue
    if docker exec "$pc" sh -c 'test -x /usr/local/bin/composer || command -v composer >/dev/null 2>&1' >/dev/null 2>&1; then
      doctor_record ok "composer_${pc}" "容器 ${pc} Composer" "${pc} 内 composer 可执行"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      if _install_composer_in_php_container "$pc" 2 "${GH_PROXY:-}" >/dev/null 2>&1; then
        doctor_record fixed "composer_${pc}" "容器 ${pc} Composer" "已在 ${pc} 内自动恢复安装 Composer 2.x"
      else
        doctor_record warn "composer_${pc}" "容器 ${pc} Composer" \
          "${pc} 内缺少 composer 且自动恢复未完成（请检查容器网络连通性或配置 GH_PROXY）" \
          "网络恢复后执行 lnmp-init doctor --fix 或 deploy-site update"
      fi
    else
      doctor_record warn "composer_${pc}" "容器 ${pc} Composer" \
        "${pc} 运行中但缺少可执行的 composer（重建容器后未完成恢复，会导致 Laravel 部署中断）" \
        "执行 lnmp-init doctor --fix 自动补齐 Composer"
    fi
  done

  if has_service "php" && declare -F _php_confd_vol_docker >/dev/null 2>&1; then
    local confd_vol
    confd_vol="$(DATA_DIR="$data_dir" _php_confd_vol_docker "${PHP_VERSION:-8.3}")"
    if docker volume inspect "$confd_vol" >/dev/null 2>&1; then
      doctor_record ok "php_confd_docker_vol" "PHP conf.d 数据卷" "Docker 数据卷 ${confd_vol} 已存在"
    else
      doctor_record warn "php_confd_docker_vol" "PHP conf.d 数据卷" "Docker 数据卷 ${confd_vol} 不存在" \
        "执行 init.sh update lnmp php 初始化扩展与配置卷"
    fi
  fi
}

# ═══════════════════════════════════════════════
# 5d. LNMP 数据目录权限：Caddy /data 嵌套挂载穿透、logrotate/日志保留、acme.sh 凭据
# ═══════════════════════════════════════════════
_doctor_logrotate_is_legacy() {
  local f="$1"
  [[ -f "$f" ]] || return 1
  grep -qE '/logs/\*/\*\.log|/logs/_global/|/webhook/logs/' "$f" 2>/dev/null && return 0
  grep -qE '^[[:space:]]*su[[:space:]]+' "$f" 2>/dev/null || return 0
  return 1
}

_doctor_ssl_secret_leaks() {
  local ssl="$1" d
  [[ -d "$ssl" ]] || return 0
  find "$ssl" -mindepth 1 -maxdepth 1 -type f \( -perm -0004 -o -perm -0040 -o -perm -0002 -o -perm -0020 \) -print 2>/dev/null
  for d in "$ssl"/* "$ssl"/.[!.]*; do
    [[ -d "$d" && ! -L "$d" ]] || continue
    case "${d##*/}" in
      ca|*_ecc|.*) ;;
      *) continue ;;
    esac
    find "$d" \( -type f -o -type d \) \( -perm -0004 -o -perm -0040 -o -perm -0002 -o -perm -0020 \) -print 2>/dev/null
  done
}

_doctor_check_lnmp_perms() {
  local data_dir="$1" etc_dir="$2" is_sandbox="${3:-0}"
  [[ -d "$data_dir" ]] || return 0
  local cw="${CONTAINER_WWW:-${data_dir}/www}"

  # P0-1：caddy/data、php*/caddy-data 顶层及 CONTAINER_WWW 挂载桩祖先必须具备 other x（0711）
  if declare -F _lnmp_caddy_mount_traverse_issues >/dev/null 2>&1; then
    local -a tv_issues=()
    local tv
    while IFS= read -r tv; do
      [[ -n "$tv" ]] && tv_issues+=("$tv")
    done < <(DATA_DIR="$data_dir" CONTAINER_WWW="$cw" _lnmp_caddy_mount_traverse_issues)
    if [[ "${#tv_issues[@]}" -eq 0 ]]; then
      if [[ -n "$(DATA_DIR="$data_dir" _lnmp_caddy_store_list)" ]]; then
        doctor_record ok "caddy_mount_traverse" "Caddy /data 嵌套挂载穿透" "caddy-data/config 顶层与挂载桩祖先均可穿透 (0711)"
      fi
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      DATA_DIR="$data_dir" CONTAINER_WWW="$cw" _lnmp_fix_caddy_mount_traverse
      local -a tv_remain=()
      while IFS= read -r tv; do
        [[ -n "$tv" ]] && tv_remain+=("$tv")
      done < <(DATA_DIR="$data_dir" CONTAINER_WWW="$cw" _lnmp_caddy_mount_traverse_issues)
      if [[ "${#tv_remain[@]}" -eq 0 ]]; then
        doctor_record fixed "caddy_mount_traverse" "Caddy /data 嵌套挂载穿透" \
          "已将 $(IFS=' '; printf '%s' "${tv_issues[*]}") 设为 0711（内部 caddy/ 存储保持 0700）"
      else
        doctor_record fail "caddy_mount_traverse" "Caddy /data 嵌套挂载穿透" \
          "仍缺少穿透权限: $(IFS=' '; printf '%s' "${tv_remain[*]}")" "以 root 执行 chmod 0711 上述目录"
      fi
    else
      doctor_record fail "caddy_mount_traverse" "Caddy /data 嵌套挂载穿透" \
        "以下目录缺 other x 位，容器内 devops 无法进入 ${cw}（artisan/composer/Horizon 报 permission denied）: $(IFS=' '; printf '%s' "${tv_issues[*]}")" \
        "执行 lnmp-init doctor --fix"
    fi
  fi

  # P1-1：logrotate 只管固定文件名日志并配 su；带日期的部署/webhook 日志由 cron.d 按 mtime 保留
  local lr_file="${LNMP_LOGROTATE_FILE:-${etc_dir}/logrotate.d/lnmp}"
  local ret_cron="${LNMP_LOG_RETENTION_CRON:-${etc_dir}/cron.d/lnmp-log-retention}"
  if [[ -f "$lr_file" ]] || [[ -f "$ret_cron" ]]; then
    local -a lr_issues=()
    _doctor_logrotate_is_legacy "$lr_file" && lr_issues+=("${lr_file} 为旧版（logs/*/*.log 与 logs/_global/*.log 重复或缺 su，整块被跳过）")
    [[ -f "$ret_cron" ]] || lr_issues+=("缺少 ${ret_cron}（带日期日志永不清理）")
    if [[ "${#lr_issues[@]}" -eq 0 ]]; then
      doctor_record ok "log_retention" "日志轮转与保留" "${lr_file} 已配 su 且无重复条目，${ret_cron} 已就绪"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]] && declare -F _setup_logrotate >/dev/null 2>&1; then
      local lr_force=0
      [[ -f "$lr_file" ]] && lr_force=1
      DATA_DIR="$data_dir" LNMP_LOGROTATE_FILE="$lr_file" LNMP_LOG_RETENTION_CRON="$ret_cron" LNMP_LOGROTATE_FORCE="$lr_force" \
        _setup_logrotate >/dev/null 2>&1 || true
      if ! _doctor_logrotate_is_legacy "$lr_file" && [[ -f "$ret_cron" ]]; then
        doctor_record fixed "log_retention" "日志轮转与保留" "已重写 ${lr_file}（su root root）并生成 ${ret_cron}（14 天保留）"
      else
        doctor_record fail "log_retention" "日志轮转与保留" "$(IFS='；'; printf '%s' "${lr_issues[*]}")" \
          "以 root 执行 lnmp-init update lnmp"
      fi
    else
      doctor_record fail "log_retention" "日志轮转与保留" "$(IFS='；'; printf '%s' "${lr_issues[*]}")" \
        "执行 lnmp-init doctor --fix"
    fi
  fi

  # P1-3：ssl/account.conf、ca、*_ecc 等 acme.sh 内部数据必须 root 0600/0700
  if [[ -d "${data_dir}/ssl" ]]; then
    local -a ssl_leaks=()
    local sl
    while IFS= read -r sl; do
      [[ -n "$sl" ]] && ssl_leaks+=("$sl")
    done < <(_doctor_ssl_secret_leaks "${data_dir}/ssl")
    if [[ "${#ssl_leaks[@]}" -eq 0 ]]; then
      doctor_record ok "ssl_secret_perms" "acme.sh 凭据权限" "${data_dir}/ssl 顶层配置与 acme.sh 内部目录仅 root 可读"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]] && declare -F _lnmp_ssl_perms_apply >/dev/null 2>&1; then
      DATA_DIR="$data_dir" _lnmp_ssl_perms_apply
      local -a ssl_remain=()
      while IFS= read -r sl; do
        [[ -n "$sl" ]] && ssl_remain+=("$sl")
      done < <(_doctor_ssl_secret_leaks "${data_dir}/ssl")
      if [[ "${#ssl_remain[@]}" -eq 0 ]]; then
        doctor_record fixed "ssl_secret_perms" "acme.sh 凭据权限" \
          "已收紧 ${#ssl_leaks[@]} 个 acme.sh 配置/内部文件为 root 0600/0700（如怀疑已泄露请轮换 DNS API Token）"
      else
        doctor_record fail "ssl_secret_perms" "acme.sh 凭据权限" "仍对其他用户可读: $(IFS=' '; printf '%s' "${ssl_remain[*]}")" \
          "以 root 执行 chmod 600 上述文件"
      fi
    else
      doctor_record fail "ssl_secret_perms" "acme.sh 凭据权限" \
        "acme.sh 配置/内部文件对其他用户可读（account.conf 可能含 DNS API 凭据）: $(IFS=' '; printf '%s' "${ssl_leaks[*]}")" \
        "执行 lnmp-init doctor --fix，并视情况轮换 DNS API Token"
    fi
  fi
  # mercure.env 含 Mercure JWT 密钥，存在时必须为 root:root 0600
  local mercure_env="${data_dir}/mercure.env"
  if [[ -f "$mercure_env" ]]; then
    local mmode mowner bad_m=0 is_root=0
    [[ "$(id -u)" -eq 0 ]] && is_root=1
    mmode="$(_doctor_file_mode "$mercure_env")"
    mowner="$(_doctor_file_uid_gid "$mercure_env")"
    [[ "$mmode" = "600" ]] || bad_m=1
    if [[ "$is_root" -eq 1 && "$mowner" != "0:0" ]]; then
      bad_m=1
    fi
    if [[ "$bad_m" -eq 0 ]]; then
      doctor_record ok "mercure_env_perms" "Mercure 密钥文件权限" "${mercure_env} 权限合规 (${mowner} 0${mmode})"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      chown 0:0 "$mercure_env" 2>/dev/null || true
      chmod 0600 "$mercure_env"
      local after_mmode after_mowner
      after_mmode="$(_doctor_file_mode "$mercure_env")"
      after_mowner="$(_doctor_file_uid_gid "$mercure_env")"
      if [[ "$after_mmode" = "600" ]] && { [[ "$is_root" -eq 0 ]] || [[ "$after_mowner" = "0:0" ]]; }; then
        doctor_record fixed "mercure_env_perms" "Mercure 密钥文件权限" "已修复 ${mercure_env} 为 0600（原 ${mowner} 0${mmode}）"
      else
        doctor_record fail "mercure_env_perms" "Mercure 密钥文件权限" "无法修复 ${mercure_env}（当前 ${after_mowner} 0${after_mmode}）" \
          "使用 root 执行 chown root:root ${mercure_env} && chmod 0600 ${mercure_env}"
      fi
    else
      doctor_record fail "mercure_env_perms" "Mercure 密钥文件权限" "${mercure_env} 权限漂移为 ${mowner} 0${mmode}（必须为 root:root 0600）" \
        "执行 lnmp-init doctor --fix 或 chmod 0600 ${mercure_env}"
    fi
  fi
  : "$is_sandbox"
}

# ═══════════════════════════════════════════════
# 6. Node / fnm / Corepack / PM2 systemd override
# ═══════════════════════════════════════════════
_doctor_check_node_and_pm2() {
  local fnm_dir="$1" node_marker="$2" pm2_marker="$3" systemd_dir="$4" is_sandbox="$5"
  local du="${DEVOPS_USER:-devops}"

  # 6a. /usr/local/fnm 目录与二进制权限（防止 0700 导致 devops 无法执行）
  if [[ -d "$fnm_dir" || -f "$node_marker" ]]; then
    if [[ ! -d "$fnm_dir" ]]; then
      doctor_record fail "node_fnm_perms" "fnm 目录权限" "已存在 Node 标记但缺少 ${fnm_dir}" \
        "执行 init.sh install node 重新安装 fnm"
    else
      local dmode bmode="755" fnm_bad=0
      dmode="$(_doctor_file_mode "$fnm_dir")"
      [[ "$dmode" = "755" ]] || fnm_bad=1
      if [[ -f "${fnm_dir}/fnm" ]]; then
        bmode="$(_doctor_file_mode "${fnm_dir}/fnm")"
        [[ "$bmode" = "755" ]] || fnm_bad=1
      fi

      if [[ "$fnm_bad" -eq 0 ]]; then
        doctor_record ok "node_fnm_perms" "fnm 目录权限" "${fnm_dir} 权限合规 (0755)"
      elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        chmod 0755 "$fnm_dir"
        [[ -f "${fnm_dir}/fnm" ]] && chmod 0755 "${fnm_dir}/fnm"
        doctor_record fixed "node_fnm_perms" "fnm 目录权限" \
          "已修复 ${fnm_dir} 权限为 0755（原目录 0${dmode}，二进制 0${bmode}）"
      else
        doctor_record fail "node_fnm_perms" "fnm 目录权限" \
          "${fnm_dir} 权限漂移（目录 0${dmode}，二进制 0${bmode}；非 0755 会阻断 ${du} 调用 Node/PM2）" \
          "执行 init.sh doctor --fix 或 chmod 0755 ${fnm_dir}"
      fi
    fi
  fi

  # 6b. corepack (pnpm / yarn) 可用性（真实环境已装 Node 或显式开启测试时检查）
  if [[ "$is_sandbox" -eq 0 || "${LNMP_DOCTOR_TEST_DAEMONS:-0}" = "1" ]]; then
    if declare -F is_node_ok >/dev/null 2>&1 && is_node_ok; then
      if devops_bash_c 'command -v pnpm >/dev/null 2>&1 && command -v yarn >/dev/null 2>&1' >/dev/null 2>&1; then
        doctor_record ok "node_corepack" "Node 包管理器 (pnpm/yarn)" "pnpm 与 yarn 在 ${du} 环境可用"
      elif [[ "${DOCTOR_FIX:-0}" = "1" ]] && declare -F _node_enable_corepack >/dev/null 2>&1; then
        if ( _node_enable_corepack ) >/dev/null 2>&1 \
          && devops_bash_c 'command -v pnpm >/dev/null 2>&1 && command -v yarn >/dev/null 2>&1' >/dev/null 2>&1; then
          doctor_record fixed "node_corepack" "Node 包管理器 (pnpm/yarn)" "已通过 corepack 为 ${du} 启用 pnpm 与 yarn"
        else
          doctor_record warn "node_corepack" "Node 包管理器 (pnpm/yarn)" "自动启用 pnpm/yarn 失败" \
            "执行 lnmp-init install node 修复包管理器"
        fi
      else
        doctor_record warn "node_corepack" "Node 包管理器 (pnpm/yarn)" "${du} 环境下缺少 pnpm 或 yarn" \
          "执行 lnmp-init doctor --fix 或 lnmp-init install node"
      fi
    fi
  fi

  # 6c. pm2-${DEVOPS_USER}.service 是否具备 After=docker.service override 及稳定路径（清理后二次复检）
  local unit="pm2-${du}"
  local unit_file="${systemd_dir}/${unit}.service"
  local dropin_dir="${systemd_dir}/${unit}.service.d"
  local override_file="${dropin_dir}/override.conf"
  local pm2_present=0
  if [[ -f "$pm2_marker" || -f "$unit_file" ]]; then
    pm2_present=1
  elif [[ "$is_sandbox" -eq 0 ]] && declare -F is_pm2_ok >/dev/null 2>&1 && is_pm2_ok; then
    pm2_present=1
  fi

  if [[ "$pm2_present" -eq 1 ]]; then
    local -a pm2_issues=()
    if [[ ! -f "$override_file" ]] || ! grep -qE '^After=.*docker\.service' "$override_file" 2>/dev/null; then
      pm2_issues+=("缺少 ${override_file} 的 After=docker.service 依赖声明")
    fi
    if [[ -f "$unit_file" ]] && grep -qE 'fnm_multishells|node-versions/v[0-9]+' "$unit_file" 2>/dev/null; then
      pm2_issues+=("${unit_file} 引用了临时 fnm_multishells 或固定小版本路径")
    fi

    if [[ "${#pm2_issues[@]}" -eq 0 ]]; then
      doctor_record ok "pm2_systemd_override" "PM2 开机自启依赖" "${unit}.service 已配置 After=docker.service 且路径稳定"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      mkdir -p "$dropin_dir"
      chmod 0755 "$dropin_dir" 2>/dev/null || true
      cat > "$override_file" <<'EOF'
[Unit]
Wants=network-online.target docker.service
After=network-online.target docker.service
EOF
      chmod 0644 "$override_file" 2>/dev/null || true
      _lnmp_restorecon "$dropin_dir" "$override_file"
      if [[ -f "$unit_file" ]] && declare -F _pm2_sanitize_unit_file >/dev/null 2>&1; then
        local dhome=""
        dhome="$(_lookup_user_home "$du" 2>/dev/null || echo "/home/${du}")"
        _pm2_sanitize_unit_file "$unit_file" "$dhome"
      fi
      if [[ "$is_sandbox" -eq 0 && "$(id -u)" -eq 0 ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
      fi
      local -a pm2_remain=()
      if [[ ! -f "$override_file" ]] || ! grep -qE '^After=.*docker\.service' "$override_file" 2>/dev/null; then
        pm2_remain+=("缺少 ${override_file} 的 After=docker.service 依赖声明")
      fi
      if [[ -f "$unit_file" ]] && grep -qE 'fnm_multishells|node-versions/v[0-9]+' "$unit_file" 2>/dev/null; then
        pm2_remain+=("${unit_file} 仍残留临时 fnm_multishells 或固定小版本路径")
      fi
      if [[ "${#pm2_remain[@]}" -eq 0 ]]; then
        doctor_record fixed "pm2_systemd_override" "PM2 开机自启依赖" \
          "已写入 ${override_file} (After=docker.service) 并净化复检单元路径"
      else
        doctor_record fail "pm2_systemd_override" "PM2 开机自启依赖" \
          "$(IFS='；'; printf '%s' "${pm2_remain[*]}")" \
          "执行 lnmp-init install pm2 重建 PM2 systemd 单元"
      fi
    else
      doctor_record warn "pm2_systemd_override" "PM2 开机自启依赖" "$(IFS='；'; printf '%s' "${pm2_issues[*]}")" \
        "执行 lnmp-init doctor --fix 自动写入 systemd override 并净化路径"
    fi
  fi
}

# ═══════════════════════════════════════════════
# 巡检主入口
# ═══════════════════════════════════════════════
run_init_doctor() {
  local root_prefix="${LNMP_DOCTOR_ROOT:-}"
  root_prefix="${root_prefix%/}"
  local is_sandbox=0
  [[ -n "$root_prefix" ]] && is_sandbox=1

  if [[ "${DOCTOR_FIX:-0}" = "1" && "$is_sandbox" -eq 0 && "$(id -u)" -ne 0 ]]; then
    die "doctor --fix 需要 root 权限执行"
  fi

  local doc_root="${root_prefix:-/}"
  local doc_etc doc_conf doc_secrets doc_data doc_libexec doc_bin doc_fnm doc_daemon_json doc_systemd doc_node_marker doc_pm2_marker doc_acme_bin

  if [[ "$is_sandbox" -eq 1 ]]; then
    doc_etc="${LNMP_ETC_DIR:-${root_prefix}/etc}"
    doc_conf="${LNMP_CONF_FILE:-${doc_etc}/lnmp-env.conf}"
    doc_secrets="${LNMP_SECRETS_FILE:-${doc_etc}/lnmp-secrets.conf}"
    if [[ -f "$doc_conf" && -r "$doc_conf" && -z "${LNMP_CONF_FILE:-}" ]]; then
      # 加载沙箱内的环境配置
      CONF_FILE="$doc_conf" LNMP_SECRETS_FILE="$doc_secrets" conf_load
    fi
    doc_data="${_CALLER_LNMP_DATA_DIR:-${LNMP_DATA_DIR:-${root_prefix}/data/docker-lnmp}}"
    doc_libexec="${LNMP_LIBEXEC_DIR:-${root_prefix}/usr/local/libexec}"
    doc_bin="${LNMP_BIN_DIR:-${root_prefix}/usr/local/bin}"
    doc_fnm="${LNMP_FNM_DIR:-${root_prefix}/usr/local/fnm}"
    doc_daemon_json="${LNMP_DOCKER_DAEMON_JSON:-${doc_etc}/docker/daemon.json}"
    doc_systemd="${LNMP_SYSTEMD_DIR:-${doc_etc}/systemd/system}"
    doc_node_marker="${LNMP_NODE_MARKER:-${doc_etc}/node-init.done}"
    doc_pm2_marker="${LNMP_PM2_MARKER:-${doc_etc}/pm2-init.done}"
    doc_acme_bin="${LNMP_ACME_RENEW_BIN:-${doc_bin}/acme-renew.sh}"
  else
    doc_etc="${LNMP_ETC_DIR:-/etc}"
    doc_conf="${CONF_FILE:-/etc/lnmp-env.conf}"
    doc_secrets="${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
    doc_data="${DATA_DIR:-/data/docker-lnmp}"
    doc_libexec="${LNMP_LIBEXEC_DIR:-/usr/local/libexec}"
    doc_bin="${LNMP_BIN_DIR:-/usr/local/bin}"
    doc_fnm="${LNMP_FNM_DIR:-${FNM_BIN_DIR:-/usr/local/fnm}}"
    doc_daemon_json="${LNMP_DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
    doc_systemd="${LNMP_SYSTEMD_DIR:-/etc/systemd/system}"
    doc_node_marker="${LNMP_NODE_MARKER:-${NODE_MARKER:-/etc/node-init.done}}"
    doc_pm2_marker="${LNMP_PM2_MARKER:-${PM2_MARKER:-/etc/pm2-init.done}}"
    doc_acme_bin="${LNMP_ACME_RENEW_BIN:-/usr/local/bin/acme-renew.sh}"
  fi

  doctor_reset

  if [[ "${DOCTOR_JSON:-0}" != "1" ]]; then
    echo ""
    hr
    if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      info "ECS 基础设施巡检与安全自愈 (doctor --fix)"
    else
      info "ECS 基础设施与配置漂移巡检 (doctor)"
    fi
    hr
    echo ""
  fi

  _doctor_check_disk_and_dirs "$doc_root" "$doc_data" "$is_sandbox"
  _doctor_check_configs "$doc_conf" "$doc_secrets" "$is_sandbox"
  _doctor_check_accounts_and_wrappers "$doc_libexec" "$doc_bin" "$is_sandbox" "$doc_etc"
  _doctor_check_legacy_migration "$doc_etc" "$doc_bin" "$is_sandbox"
  _doctor_check_ssh_and_firewall "$is_sandbox" "$doc_etc"
  _doctor_check_docker_and_lnmp "$doc_daemon_json" "$doc_data" "$doc_acme_bin" "$is_sandbox" "$doc_conf"
  _doctor_check_lnmp_perms "$doc_data" "$doc_etc" "$is_sandbox"
  _doctor_check_node_and_pm2 "$doc_fnm" "$doc_node_marker" "$doc_pm2_marker" "$doc_systemd" "$is_sandbox"

  doctor_emit_summary "init"
}
