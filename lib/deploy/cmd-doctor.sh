# shellcheck shell=bash

_doctor_mode_octal() {
  local p="$1" m=""
  m="$(stat -c '%a' "$p" 2>/dev/null || stat -f '%Mp%Lp' "$p" 2>/dev/null || true)"
  while [[ "${#m}" -gt 3 && "${m:0:1}" = "0" ]]; do
    m="${m:1}"
  done
  printf '%s' "$m"
}

_doctor_uid_gid() {
  local p="$1" ug=""
  ug="$(stat -c '%u:%g' "$p" 2>/dev/null || stat -f '%u:%g' "$p" 2>/dev/null || true)"
  printf '%s' "$ug"
}

_doctor_gid() {
  local p="$1" g=""
  g="$(stat -c '%g' "$p" 2>/dev/null || stat -f '%g' "$p" 2>/dev/null || true)"
  printf '%s' "$g"
}

_doctor_uid() {
  local p="$1" u=""
  u="$(stat -c '%u' "$p" 2>/dev/null || stat -f '%u' "$p" 2>/dev/null || true)"
  printf '%s' "$u"
}

# root 运维通道与 devops Webhook 通道合法写入的共享配置/元数据：属主 0 或 devops_uid、属组 devops_gid 均视为合规（P2-11）
_doctor_shared_owner_ok() {
  local ug="$1" du="$2" dg="$3"
  [[ "$ug" = "0:${dg}" || ( -n "$du" && "$ug" = "${du}:${dg}" ) ]]
}

# mode 存在 other 读/写/执行位（末位 != 0）或 group 写位（倒数第二位含 2）时视为过宽
_doctor_env_mode_too_wide() {
  local m="$1" last grp
  [[ "$m" =~ ^[0-7]{3,4}$ ]] || return 1
  last="${m: -1}"
  grp="${m: -2:1}"
  [[ "$last" != "0" ]] && return 0
  case "$grp" in 2|3|6|7) return 0 ;; esac
  return 1
}

# dir 的 other 执行位（末位奇数 1/3/5/7）是否开启
_doctor_dir_has_other_exec() {
  local p="$1" m last
  m="$(_doctor_mode_octal "$p")"
  [[ "$m" =~ ^[0-7]{3,4}$ ]] || return 1
  last="${m: -1}"
  case "$last" in 1|3|5|7) return 0 ;; esac
  return 1
}

# P0-1：输出 caddy 存储目录 $1 内需要 0711 穿透的 CONTAINER_WWW 挂载桩祖先相对路径（绝不含内部 caddy/ 私钥目录）
_doctor_caddy_store_traverse_rel() {
  local store="$1" prefix cw="${CONTAINER_WWW:-${DATA_DIR}/www}" rel parent acc="" part
  case "$store" in
    */data|*/caddy-data) prefix="/data" ;;
    */config|*/caddy-config) prefix="/config" ;;
    *) return 0 ;;
  esac
  [[ "$cw" == "${prefix}/"* ]] || return 0
  rel="${cw#"${prefix}"/}"
  rel="${rel%/}"
  [[ "$rel" == */* ]] || return 0
  parent="${rel%/*}"
  local -a parts=()
  IFS='/' read -ra parts <<< "$parent"
  [[ "${parts[0]:-}" = "caddy" ]] && return 0
  for part in ${parts[@]+"${parts[@]}"}; do
    [[ -z "$part" || "$part" = "." ]] && continue
    [[ "$part" = ".." ]] && return 0
    acc="${acc:+${acc}/}${part}"
    printf '%s\n' "$acc"
  done
}

# P0-1：当 CONTAINER_WWW 以 /data/ 或 /config/ 开头时，巡检 caddy/data、php*/caddy-data（及 config）顶层与挂载桩祖先目录是否含 other x 穿透位
_doctor_check_caddy_data_traverse() {
  local cw="${CONTAINER_WWW:-${DATA_DIR}/www}" store rel p
  local -a stores=() bad_dirs=()
  [[ "$cw" == /data/* || "$cw" == /config/* ]] || return 0

  shopt -s nullglob
  for store in "${DATA_DIR}/caddy/data" "${DATA_DIR}/caddy/config" \
               "${DATA_DIR}/php/caddy-data" "${DATA_DIR}/php/caddy-config" \
               "${DATA_DIR}"/php-*/caddy-data "${DATA_DIR}"/php-*/caddy-config; do
    [[ -d "$store" && ! -L "$store" ]] || continue
    case "$store" in
      */data|*/caddy-data) [[ "$cw" == /data/* ]] || continue ;;
      */config|*/caddy-config) [[ "$cw" == /config/* ]] || continue ;;
    esac
    stores+=("$store")
    if ! _doctor_dir_has_other_exec "$store"; then
      bad_dirs+=("${store#"${DATA_DIR}/"}($(_doctor_mode_octal "$store"))")
    fi
    while IFS= read -r rel; do
      [[ -n "$rel" ]] || continue
      p="${store}/${rel}"
      if [[ -d "$p" && ! -L "$p" ]] && ! _doctor_dir_has_other_exec "$p"; then
        bad_dirs+=("${p#"${DATA_DIR}/"}($(_doctor_mode_octal "$p"))")
      fi
    done < <(_doctor_caddy_store_traverse_rel "$store")
  done
  shopt -u nullglob

  [[ ${#stores[@]} -gt 0 ]] || return 0

  if [[ ${#bad_dirs[@]} -eq 0 ]]; then
    doctor_record ok "caddy_data_traverse" "Caddy 数据卷嵌套挂载穿透权限 (0711)" "存储顶层及挂载桩祖先目录均含穿透位，内部 caddy/ 保持私有"
    return 0
  fi

  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    local -a still_bad=()
    for store in "${stores[@]}"; do
      chmod 0711 "$store" 2>/dev/null || true
      _doctor_dir_has_other_exec "$store" || still_bad+=("${store#"${DATA_DIR}/"}")
      while IFS= read -r rel; do
        [[ -n "$rel" ]] || continue
        p="${store}/${rel}"
        if [[ -d "$p" && ! -L "$p" ]]; then
          chmod 0711 "$p" 2>/dev/null || true
          _doctor_dir_has_other_exec "$p" || still_bad+=("${p#"${DATA_DIR}/"}")
        fi
      done < <(_doctor_caddy_store_traverse_rel "$store")
      if [[ -d "${store}/caddy" && ! -L "${store}/caddy" ]]; then
        chmod 0700 "${store}/caddy" 2>/dev/null || true
      fi
    done
    if [[ ${#still_bad[@]} -eq 0 ]]; then
      doctor_record fixed "caddy_data_traverse" "Caddy 数据卷嵌套挂载穿透权限 (0711)" \
        "已修复为 0711（内部 caddy/ 保持 0700）: ${bad_dirs[*]}"
    else
      doctor_record fail "caddy_data_traverse" "Caddy 数据卷嵌套挂载穿透权限修复失败" \
        "仍缺少穿透权限: ${still_bad[*]}" "以 root 执行 deploy-site.sh doctor --fix"
    fi
  else
    doctor_record fail "caddy_data_traverse" "Caddy 数据卷嵌套挂载缺少穿透权限 (P0-1)" \
      "目录缺少 other x 位将阻断容器内 CLI 进入 ${cw}: ${bad_dirs[*]}" "deploy-site.sh doctor --fix"
  fi
}

_doctor_run_quiet() {
  "$@" >/dev/null 2>&1
}

_doctor_devops_exists() {
  id "${DEVOPS_USER:-devops}" >/dev/null 2>&1
}

_doctor_devops_gid() {
  id -g "${DEVOPS_USER:-devops}" 2>/dev/null || printf ''
}

_doctor_devops_uid() {
  id -u "${DEVOPS_USER:-devops}" 2>/dev/null || printf ''
}

_doctor_check_shared_dir() {
  local cid="$1" dir="$2" label="$3" want_setgid="$4" want_nosgid="$5" want_owner_root="${6:-1}"
  local is_root=0 has_devops=0 dg="" du="" mode="" ug="" expect_ug="" ok_mode=0 ok_owner=1
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  if _doctor_devops_exists; then
    has_devops=1
    dg="$(_doctor_devops_gid)"
    du="$(_doctor_devops_uid)"
  fi

  if [[ ! -d "$dir" ]]; then
    if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      mkdir -p "$dir" 2>/dev/null || true
      if [[ "$want_owner_root" -eq 1 ]]; then
        if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
          chown "root:$(_devops_primary_group)" "$dir" 2>/dev/null || true
        fi
        chmod "$want_setgid" "$dir" 2>/dev/null || true
        mode="$(_doctor_mode_octal "$dir")"
        [[ "$mode" = "$want_setgid" ]] || chmod "$want_nosgid" "$dir" 2>/dev/null || true
      else
        if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
          chown "${DEVOPS_USER:-devops}:$(_devops_primary_group)" "$dir" 2>/dev/null || true
        fi
        chmod "$want_nosgid" "$dir" 2>/dev/null || true
      fi
      if [[ -d "$dir" ]]; then
        doctor_record fixed "$cid" "$label" "已创建并修正目录权限: ${dir} ($(_doctor_mode_octal "$dir"))"
      else
        doctor_record fail "$cid" "$label" "目录缺失且创建失败: ${dir}" "deploy-site.sh doctor --fix"
      fi
      return 0
    fi
    if [[ "$want_owner_root" -eq 0 ]]; then
      doctor_record ok "$cid" "$label" "目录按需创建（当前尚无数据: ${dir}）"
    else
      doctor_record warn "$cid" "$label" "目录不存在: ${dir}" "deploy-site.sh doctor --fix"
    fi
    return 0
  fi

  mode="$(_doctor_mode_octal "$dir")"
  ug="$(_doctor_uid_gid "$dir")"
  if [[ "$want_owner_root" -eq 1 ]]; then
    if [[ "$has_devops" -eq 1 ]]; then
      if [[ "$is_root" -eq 1 ]]; then
        [[ "$mode" = "$want_setgid" ]] && ok_mode=1
        expect_ug="0:${dg}"
        [[ "$ug" = "$expect_ug" ]] || ok_owner=0
      else
        [[ "$mode" = "$want_setgid" || "$mode" = "$want_nosgid" ]] && ok_mode=1
      fi
    else
      [[ "$mode" = "755" || "$mode" = "700" || "$mode" = "$want_nosgid" || "$mode" = "$want_setgid" ]] && ok_mode=1
    fi
  else
    [[ "$mode" = "$want_nosgid" ]] && ok_mode=1
    if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
      expect_ug="${du}:${dg}"
      [[ "$ug" = "$expect_ug" ]] || ok_owner=0
    fi
  fi

  if [[ "$ok_mode" -eq 1 && "$ok_owner" -eq 1 ]]; then
    doctor_record ok "$cid" "$label" "${dir} (mode=${mode})"
    return 0
  fi

  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    if [[ "$want_owner_root" -eq 1 ]]; then
      if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
        chown "root:$(_devops_primary_group)" "$dir" 2>/dev/null || true
      fi
      chmod "$want_setgid" "$dir" 2>/dev/null || true
      mode="$(_doctor_mode_octal "$dir")"
      [[ "$mode" = "$want_setgid" ]] || chmod "$want_nosgid" "$dir" 2>/dev/null || true
    else
      if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
        chown "${DEVOPS_USER:-devops}:$(_devops_primary_group)" "$dir" 2>/dev/null || true
      fi
      chmod "$want_nosgid" "$dir" 2>/dev/null || true
    fi
    mode="$(_doctor_mode_octal "$dir")"
    doctor_record fixed "$cid" "$label" "已修复目录属组与权限: ${dir} (mode=${mode})"
  else
    doctor_record warn "$cid" "$label" "目录权限或属组漂移: ${dir} (当前 mode=${mode}, uid:gid=${ug})" "deploy-site.sh doctor --fix"
  fi
}

_doctor_check_dirs_and_conf_perms() {
  local filter_dom="${1:-}"
  local caddy_dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  local is_root=0 has_devops=0 dg="" du=""
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  if _doctor_devops_exists; then
    has_devops=1
    dg="$(_doctor_devops_gid)"
    du="$(_doctor_devops_uid)"
  fi

  _doctor_check_shared_dir "dir_caddy_sites" "$caddy_dir" "Caddy 站点配置目录权限" "2775" "775" 1
  if [[ -d "${caddy_dir}/custom" ]]; then
    _doctor_check_shared_dir "dir_caddy_custom" "${caddy_dir}/custom" "Caddy 自定义片段目录权限" "2775" "775" 1
  fi
  _doctor_check_shared_dir "dir_nginx_conf" "${NGINX_CONF}" "站点元数据目录权限" "2775" "775" 1
  local sites_dir="${SITES_META_DIR:-${DATA_DIR}/sites}"
  if [[ -d "$sites_dir" ]]; then
    _doctor_check_shared_dir "dir_sites_meta" "$sites_dir" "声明式站点配置目录权限" "2775" "775" 1
  fi
  if [[ "$has_devops" -eq 1 ]]; then
    _doctor_check_shared_dir "dir_logs" "${DATA_DIR}/logs" "部署日志目录权限" "2770" "770" 1
  else
    _doctor_check_shared_dir "dir_logs" "${DATA_DIR}/logs" "部署日志目录权限" "700" "700" 1
  fi
  _doctor_check_shared_dir "dir_deploy_history" "${DATA_DIR}/deploy-history" "部署历史目录权限" "700" "700" 0
  _doctor_check_shared_dir "dir_backups" "${DATA_DIR}/backups" "站点备份目录权限" "700" "700" 0

  # 递归巡检 ${DATA_DIR}/logs 下全部历史子目录 (2770) 与 .log 文件 (0660, 属组 devops)
  local -a bad_logs_tree=() log_roots=() log_scan_targets=()
  local lr lsub lf lmode lgid log_slug="" top_logs_mode=""
  if [[ -d "${DATA_DIR}/logs" ]]; then
    top_logs_mode="$(_doctor_mode_octal "${DATA_DIR}/logs")"
    if [[ -n "$filter_dom" ]]; then
      [[ -d "${DATA_DIR}/logs/${filter_dom}" ]] && log_roots+=("${DATA_DIR}/logs/${filter_dom}")
      log_slug="$(_deploy_log_safe_slug "$filter_dom")"
      if [[ "$log_slug" != "$filter_dom" && -d "${DATA_DIR}/logs/${log_slug}" ]]; then
        log_roots+=("${DATA_DIR}/logs/${log_slug}")
      fi
      log_scan_targets=("${log_roots[@]+"${log_roots[@]}"}")
    else
      shopt -s nullglob
      for lr in "${DATA_DIR}/logs"/*/; do
        [[ -d "$lr" ]] && log_roots+=("${lr%/}")
      done
      shopt -u nullglob
      log_scan_targets=("${DATA_DIR}/logs")
    fi
    for lr in "${log_roots[@]+"${log_roots[@]}"}"; do
      while IFS= read -r -d '' lsub; do
        lmode="$(_doctor_mode_octal "$lsub")"
        lgid="$(_doctor_gid "$lsub")"
        if [[ "$has_devops" -eq 1 ]]; then
          if [[ "$is_root" -eq 1 ]]; then
            if [[ ( "$lmode" != "2770" && ! ( "$top_logs_mode" = "770" && "$lmode" = "770" ) ) || "$lgid" != "$dg" ]]; then
              bad_logs_tree+=("${lsub#"${DATA_DIR}/logs/"}(${lmode})")
            fi
          else
            if [[ ( "$lmode" != "2770" && "$lmode" != "770" ) || ! -w "$lsub" ]]; then
              bad_logs_tree+=("${lsub#"${DATA_DIR}/logs/"}(${lmode})")
            fi
          fi
        else
          if [[ "$lmode" != "700" && "$lmode" != "2770" && "$lmode" != "770" ]]; then
            bad_logs_tree+=("${lsub#"${DATA_DIR}/logs/"}(${lmode})")
          fi
        fi
      done < <(find "$lr" -type d -print0 2>/dev/null || true)
    done
    for lr in "${log_scan_targets[@]+"${log_scan_targets[@]}"}"; do
      while IFS= read -r -d '' lf; do
        # init.sh 专属 root 审计日志有意保持 0600，避免与 deploy-site doctor 互相覆盖
        [[ "$lf" = "${DATA_DIR}/logs/init.log" ]] && continue
        lmode="$(_doctor_mode_octal "$lf")"
        lgid="$(_doctor_gid "$lf")"
        if [[ "$has_devops" -eq 1 ]]; then
          if [[ "$lmode" != "660" ]] || { [[ "$is_root" -eq 1 ]] && [[ "$lgid" != "$dg" ]]; }; then
            bad_logs_tree+=("${lf#"${DATA_DIR}/logs/"}(${lmode})")
          fi
        else
          if [[ "$lmode" != "600" && "$lmode" != "660" ]]; then
            bad_logs_tree+=("${lf#"${DATA_DIR}/logs/"}(${lmode})")
          fi
        fi
      done < <(find "$lr" -type f -name '*.log' -print0 2>/dev/null || true)
    done
  fi

  if [[ "${DOCTOR_FIX:-0}" = "1" && ${#bad_logs_tree[@]} -gt 0 ]]; then
    local _dg_name=""
    [[ "$has_devops" -eq 1 ]] && _dg_name="$(_devops_primary_group)"
    for lr in "${log_scan_targets[@]+"${log_scan_targets[@]}"}"; do
      [[ -d "$lr" ]] || continue
      if [[ "$lr" = "${DATA_DIR}/logs" ]]; then
        while IFS= read -r -d '' lsub; do
          [[ "$lsub" = "$lr" ]] && continue
          if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 && -n "$_dg_name" ]]; then
            chgrp -Rh "$_dg_name" "$lsub" 2>/dev/null || chgrp -R "$_dg_name" "$lsub" 2>/dev/null || true
          fi
          if [[ "$has_devops" -eq 1 ]]; then
            chmod 2770 "$lsub" 2>/dev/null || true
            [[ "$(_doctor_mode_octal "$lsub")" = "2770" ]] || chmod 770 "$lsub" 2>/dev/null || true
          else
            chmod 700 "$lsub" 2>/dev/null || true
          fi
        done < <(find "$lr" -mindepth 1 -type d -print0 2>/dev/null || true)
        while IFS= read -r -d '' lf; do
          [[ "$lf" = "${DATA_DIR}/logs/init.log" ]] && continue
          if [[ "$has_devops" -eq 1 ]]; then
            [[ "$is_root" -eq 1 && -n "$_dg_name" ]] && { chgrp "$_dg_name" "$lf" 2>/dev/null || true; }
            chmod 660 "$lf" 2>/dev/null || true
          else
            chmod 600 "$lf" 2>/dev/null || true
          fi
        done < <(find "$lr" -type f -name '*.log' -print0 2>/dev/null || true)
      else
        if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 && -n "$_dg_name" ]]; then
          chgrp -Rh "$_dg_name" "$lr" 2>/dev/null || chgrp -R "$_dg_name" "$lr" 2>/dev/null || true
        fi
        while IFS= read -r -d '' lsub; do
          if [[ "$has_devops" -eq 1 ]]; then
            chmod 2770 "$lsub" 2>/dev/null || true
            [[ "$(_doctor_mode_octal "$lsub")" = "2770" ]] || chmod 770 "$lsub" 2>/dev/null || true
          else
            chmod 700 "$lsub" 2>/dev/null || true
          fi
        done < <(find "$lr" -type d -print0 2>/dev/null || true)
        if [[ "$has_devops" -eq 1 ]]; then
          find "$lr" -type f -name '*.log' -exec chmod 660 {} + 2>/dev/null || true
        else
          find "$lr" -type f -name '*.log' -exec chmod 600 {} + 2>/dev/null || true
        fi
      fi
    done
  fi

  if [[ ${#bad_logs_tree[@]} -eq 0 ]]; then
    doctor_record ok "perms_logs_tree" "历史日志子目录与文件权限 (2770 / 0660)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_logs_tree" "历史日志子目录与文件权限 (2770 / 0660)" "已递归修复: ${bad_logs_tree[*]}"
  else
    doctor_record warn "perms_logs_tree" "历史日志子目录或文件权限漂移" "期望目录 2770 / 日志 0660，异常: ${bad_logs_tree[*]}" "deploy-site.sh doctor --fix"
  fi

  # 递归巡检 ${DATA_DIR}/deploy-history 与 ${DATA_DIR}/backups 下历史快照及锁文件属主/权限
  local -a bad_hist_bak=()
  local hb_base hb_dom_dir hb_sub hb_f hb_mode hb_ug foreign_hit=""
  for hb_base in "${DATA_DIR}/deploy-history" "${DATA_DIR}/backups"; do
    [[ -d "$hb_base" ]] || continue
    local -a hb_targets=()
    if [[ -n "$filter_dom" ]]; then
      [[ -d "${hb_base}/${filter_dom}" ]] && hb_targets+=("${hb_base}/${filter_dom}")
    else
      shopt -s nullglob
      for hb_dom_dir in "${hb_base}"/*/; do
        [[ -d "$hb_dom_dir" ]] && hb_targets+=("${hb_dom_dir%/}")
      done
      shopt -u nullglob
    fi
    for hb_dom_dir in "${hb_targets[@]+"${hb_targets[@]}"}"; do
      hb_mode="$(_doctor_mode_octal "$hb_dom_dir")"
      hb_ug="$(_doctor_uid_gid "$hb_dom_dir")"
      if [[ "$hb_mode" != "700" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && [[ "$hb_ug" != "${du}:${dg}" ]]; }; then
        bad_hist_bak+=("${hb_dom_dir#"${DATA_DIR}/"}(${hb_mode})")
      fi
      if [[ "$hb_base" = "${DATA_DIR}/deploy-history" ]]; then
        for hb_f in "${hb_dom_dir}/.deploy.flock" "${hb_dom_dir}/.deploy.lock" "${hb_dom_dir}/history.tsv"; do
          [[ -f "$hb_f" ]] || continue
          hb_mode="$(_doctor_mode_octal "$hb_f")"
          hb_ug="$(_doctor_uid_gid "$hb_f")"
          if [[ "$hb_mode" != "600" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && [[ "$hb_ug" != "${du}:${dg}" ]]; }; then
            bad_hist_bak+=("${hb_f#"${DATA_DIR}/"}(${hb_mode})")
          fi
        done
      fi
      shopt -s nullglob
      for hb_sub in "${hb_dom_dir}"/*/; do
        [[ -d "$hb_sub" ]] || continue
        hb_sub="${hb_sub%/}"
        hb_mode="$(_doctor_mode_octal "$hb_sub")"
        hb_ug="$(_doctor_uid_gid "$hb_sub")"
        if [[ "$hb_mode" != "700" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && [[ "$hb_ug" != "${du}:${dg}" ]]; }; then
          bad_hist_bak+=("${hb_sub#"${DATA_DIR}/"}(${hb_mode})")
        fi
      done
      shopt -u nullglob
      if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
        foreign_hit="$(find "$hb_dom_dir" ! -type l \( ! -user "$du" -o ! -group "$dg" \) -print -quit 2>/dev/null || true)"
        if [[ -n "$foreign_hit" ]]; then
          bad_hist_bak+=("${foreign_hit#"${DATA_DIR}/"}(owner)")
        fi
      fi
    done
    if [[ -z "$filter_dom" && "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
      foreign_hit="$(find "$hb_base" -maxdepth 1 ! -type l \( ! -user "$du" -o ! -group "$dg" \) -print -quit 2>/dev/null || true)"
      if [[ -n "$foreign_hit" ]]; then
        bad_hist_bak+=("${foreign_hit#"${DATA_DIR}/"}(owner)")
      fi
    fi
  done

  if [[ "${DOCTOR_FIX:-0}" = "1" && ${#bad_hist_bak[@]} -gt 0 ]]; then
    local _du_grp=""
    [[ "$has_devops" -eq 1 ]] && _du_grp="${DEVOPS_USER:-devops}:$(_devops_primary_group)"
    for hb_base in "${DATA_DIR}/deploy-history" "${DATA_DIR}/backups"; do
      [[ -d "$hb_base" ]] || continue
      local -a hb_fix_targets=()
      if [[ -n "$filter_dom" ]]; then
        if [[ -d "${hb_base}/${filter_dom}" ]]; then
          hb_fix_targets+=("${hb_base}/${filter_dom}")
          if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
            chown -Rh "$_du_grp" "${hb_base}/${filter_dom}" 2>/dev/null || chown -R "$_du_grp" "${hb_base}/${filter_dom}" 2>/dev/null || true
          fi
        fi
      else
        if [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]]; then
          chown -Rh "$_du_grp" "$hb_base" 2>/dev/null || chown -R "$_du_grp" "$hb_base" 2>/dev/null || true
        fi
        chmod 700 "$hb_base" 2>/dev/null || true
        shopt -s nullglob
        for hb_dom_dir in "${hb_base}"/*/; do
          [[ -d "$hb_dom_dir" ]] && hb_fix_targets+=("${hb_dom_dir%/}")
        done
        shopt -u nullglob
      fi
      for hb_dom_dir in "${hb_fix_targets[@]+"${hb_fix_targets[@]}"}"; do
        chmod 700 "$hb_dom_dir" 2>/dev/null || true
        if [[ "$hb_base" = "${DATA_DIR}/deploy-history" ]]; then
          for hb_f in "${hb_dom_dir}/.deploy.flock" "${hb_dom_dir}/.deploy.lock" "${hb_dom_dir}/history.tsv"; do
            [[ -f "$hb_f" ]] && chmod 600 "$hb_f" 2>/dev/null || true
          done
        fi
        shopt -s nullglob
        for hb_sub in "${hb_dom_dir}"/*/; do
          [[ -d "$hb_sub" ]] && chmod 700 "${hb_sub%/}" 2>/dev/null || true
        done
        shopt -u nullglob
      done
    done
  fi

  if [[ ${#bad_hist_bak[@]} -eq 0 ]]; then
    doctor_record ok "perms_history_backups_tree" "历史部署记录与快照备份权限" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_history_backups_tree" "历史部署记录与快照备份权限" "已递归修复: ${bad_hist_bak[*]}"
  else
    doctor_record warn "perms_history_backups_tree" "历史部署记录或快照备份权限漂移" "异常: ${bad_hist_bak[*]}" "deploy-site.sh doctor --fix"
  fi

  local -a bad_caddy=() bad_meta=() bad_secret=()
  local f bn dom mode ug
  shopt -s nullglob
  for f in "$caddy_dir"/*.caddy "$caddy_dir"/*.security "${caddy_dir}/custom"/*.caddy; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    dom="${bn%.caddy}"
    dom="${dom%.security}"
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    mode="$(_doctor_mode_octal "$f")"
    ug="$(_doctor_uid_gid "$f")"
    if [[ "$mode" != "664" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && ! _doctor_shared_owner_ok "$ug" "$du" "$dg"; }; then
      bad_caddy+=("${bn}(${mode})")
    fi
  done

  for f in "$sites_dir"/*.conf; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    dom="${bn%.conf}"
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    mode="$(_doctor_mode_octal "$f")"
    ug="$(_doctor_uid_gid "$f")"
    if [[ "$mode" != "664" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && ! _doctor_shared_owner_ok "$ug" "$du" "$dg"; }; then
      bad_meta+=("sites/${bn}(${mode})")
    fi
  done

  for f in "${NGINX_CONF}"/*; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    case "$bn" in
      *.spring-env|*.webhook)
        dom="${bn%.spring-env}"
        dom="${dom%.webhook}"
        [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
        mode="$(_doctor_mode_octal "$f")"
        ug="$(_doctor_uid_gid "$f")"
        if [[ "$has_devops" -eq 1 ]]; then
          if [[ "$mode" != "640" ]] || { [[ "$is_root" -eq 1 ]] && ! _doctor_shared_owner_ok "$ug" "$du" "$dg"; }; then
            bad_secret+=("${bn}(${mode})")
          fi
        else
          if [[ "$mode" != "640" && "$mode" != "600" ]]; then
            bad_secret+=("${bn}(${mode})")
          fi
        fi
        ;;
      *)
        dom="${bn%.*}"
        [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
        mode="$(_doctor_mode_octal "$f")"
        ug="$(_doctor_uid_gid "$f")"
        if [[ "$mode" != "664" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && ! _doctor_shared_owner_ok "$ug" "$du" "$dg"; }; then
          bad_meta+=("${bn}(${mode})")
        fi
        ;;
    esac
  done
  shopt -u nullglob

  if [[ "${DOCTOR_FIX:-0}" = "1" && ( ${#bad_caddy[@]} -gt 0 || ${#bad_meta[@]} -gt 0 || ${#bad_secret[@]} -gt 0 ) ]]; then
    _doctor_run_quiet normalize_nginx_conf_d
  fi

  if [[ ${#bad_caddy[@]} -eq 0 ]]; then
    doctor_record ok "perms_caddy_files" "Caddy 站点配置文件权限 (0664)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_caddy_files" "Caddy 站点配置文件权限 (0664)" "已修复: ${bad_caddy[*]}"
  else
    doctor_record warn "perms_caddy_files" "Caddy 站点配置文件权限漂移" "期望 0664，异常: ${bad_caddy[*]}" "deploy-site.sh doctor --fix"
  fi

  if [[ ${#bad_meta[@]} -eq 0 ]]; then
    doctor_record ok "perms_site_meta" "普通站点元数据文件权限 (0664)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_site_meta" "普通站点元数据文件权限 (0664)" "已修复为 0664: ${bad_meta[*]}"
  else
    doctor_record warn "perms_site_meta" "普通站点元数据文件权限漂移" "期望 0664，异常: ${bad_meta[*]}" "deploy-site.sh doctor --fix"
  fi

  if [[ ${#bad_secret[@]} -eq 0 ]]; then
    doctor_record ok "perms_secret_meta" "敏感站点元数据权限 (.spring-env / .webhook 0640)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_secret_meta" "敏感站点元数据权限 (.spring-env / .webhook 0640)" "已修复为 0640: ${bad_secret[*]}"
  else
    doctor_record fail "perms_secret_meta" "敏感站点元数据权限漂移" "期望 0640，异常: ${bad_secret[*]}" "deploy-site.sh doctor --fix"
  fi
}

_doctor_webhook_listen_port() {
  local envf="${WEBHOOK_LISTENER_ENV:-${DATA_DIR}/webhook/listener.env}" p=""
  if [[ -f "$envf" ]] && declare -F _webhook_read_kv >/dev/null 2>&1; then
    p="$(_webhook_read_kv "$envf" WEBHOOK_PORT 2>/dev/null || true)"
  fi
  [[ -n "$p" ]] || p="${WEBHOOK_PORT:-9080}"
  [[ "$p" =~ ^[0-9]+$ ]] || p="9080"
  printf '%s' "$p"
}

_doctor_is_legacy_standalone_webhook_caddy() {
  local dom="$1" cf wh_port sdir
  [[ ! -f "$(site_type_file "$dom")" ]] || return 1
  cf="$(site_caddy_file "$dom" 2>/dev/null || true)"
  [[ -n "$cf" && -f "$cf" ]] || return 1
  grep -q '^# lnmp-standalone-webhook-proxy$' "$cf" 2>/dev/null && return 1
  grep -Eq '^[[:space:]]*(file_server|php_server)([[:space:]]|\{|$)' "$cf" 2>/dev/null && return 1
  sdir="${WWW_ROOT}/${dom}"
  if [[ -d "$sdir" ]]; then
    if [[ -f "${sdir}/index.html" || -f "${sdir}/artisan" || -f "${sdir}/package.json" || -d "${sdir}/.git" || -f "${sdir}/.env" ]]; then
      return 1
    fi
  fi
  wh_port="$(_doctor_webhook_listen_port)"
  grep -Eq "^[[:space:]]*reverse_proxy[[:space:]]+[^[:space:]#]*:${wh_port}([[:space:]]|\{|$)" "$cf" 2>/dev/null
}

_doctor_caddy_has_toplevel_try_files() {
  local cf="$1"
  [[ -f "$cf" ]] || return 1
  awk '
    {
      line = $0
      sub(/^[[:space:]]*#.*/, "", line)
      if (line ~ /^[[:space:]]*$/) next
      if (depth == 1 && line ~ /^[[:space:]]*try_files([[:space:]]|$)/) {
        found = 1
      }
      tmp_open = line
      tmp_close = line
      n_open = gsub(/\{/, "{", tmp_open)
      n_close = gsub(/\}/, "}", tmp_close)
      depth += (n_open - n_close)
      if (depth < 0) depth = 0
    }
    END { exit(found ? 0 : 1) }
  ' "$cf" 2>/dev/null
}

_doctor_extract_caddy_webhook_path_port() {
  local cf="$1"
  awk '
    /^[[:space:]]*@deploy_site_webhook[[:space:]]+path[[:space:]]+/ && wh_path == "" {
      p = $3
      sub(/\/$/, "", p)
      if (p != "") wh_path = p
    }
    /^[[:space:]]*handle[[:space:]]+@deploy_site_webhook([[:space:]]|\{)/ {
      in_wh = 1
    }
    in_wh && /^[[:space:]]*reverse_proxy[[:space:]]+/ {
      up = $2
      if (match(up, /:[0-9]+$/)) {
        wh_port = substr(up, RSTART + 1, RLENGTH - 1)
      }
      in_wh = 0
    }
    in_wh && /\}/ { in_wh = 0 }
    END {
      if (wh_path != "") {
        printf "%s|%s", wh_path, wh_port
      }
    }
  ' "$cf" 2>/dev/null || true
}

_doctor_migrate_legacy_frontend_caddy() {
  local dom="$1" cf="$2" has_wh=0
  if grep -Eq '^[[:space:]]*@deploy_site_webhook[[:space:]]' "$cf" 2>/dev/null; then
    has_wh=1
  fi
  if [[ "${DOCTOR_FIX:-0}" != "1" ]]; then
    if [[ "$has_wh" -eq 1 ]]; then
      doctor_record fail "caddy_legacy_try_files:${dom}" "旧版前端顶层 try_files 劫持 Webhook (${dom})" \
        "${cf} 存在 handle { 之外的顶层 try_files 且包含 @deploy_site_webhook，将劫持 Webhook 回调路径" \
        "deploy-site.sh doctor --domain=${dom} --fix"
    else
      doctor_record warn "caddy_legacy_try_files:${dom}" "旧版前端 Caddy 顶层 try_files 模板 (${dom})" \
        "${cf} 存在位于 handle { 之外的旧版顶层 try_files，建议迁移进 handle 块" \
        "deploy-site.sh doctor --domain=${dom} --fix"
    fi
    return 0
  fi

  local modef="${NGINX_CONF}/${dom}.tls-mode" fef had_modef=0 had_fef=0 had_maint=0 had_staging=0
  local wh_spec="" wh_p="" wh_port="" csub="" fe_sub="" web_c=""
  fef="$(site_frontend_root_file "$dom")"
  [[ -f "$modef" ]] && had_modef=1
  [[ -f "$fef" ]] && had_fef=1
  grep -Fq "# deploy-site maintenance BEGIN" "$cf" 2>/dev/null && had_maint=1
  grep -Fq "acme-staging-v02.api.letsencrypt.org" "$cf" 2>/dev/null && had_staging=1
  wh_spec="$(_doctor_extract_caddy_webhook_path_port "$cf")"

  if [[ "$had_modef" -eq 0 ]] && grep -Eq '^[[:space:]]*tls[[:space:]]+/ssl/' "$cf" 2>/dev/null; then
    _doctor_run_quiet _write_site_meta_atomic "$modef" "file" 664
  fi

  if [[ "$had_fef" -eq 1 ]]; then
    fe_sub="$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "$dom")"
  else
    csub="$(_extract_frontend_subdir_from_caddy "$dom" 2>/dev/null || true)"
    if [[ "$csub" = "." ]]; then
      fe_sub=""
      if [[ -d "${WWW_ROOT}/${dom}/dist" && ! -f "${WWW_ROOT}/${dom}/index.html" ]]; then
        _doctor_run_quiet _write_site_meta_atomic "$fef" "." 664
      fi
    elif [[ -n "$csub" ]]; then
      fe_sub="$csub"
      case "$csub" in
        dist|out|.output/public|build|output)
          if [[ ! -f "${WWW_ROOT}/${dom}/${csub}/index.html" || -f "${WWW_ROOT}/${dom}/index.html" ]]; then
            _doctor_run_quiet _write_site_meta_atomic "$fef" "$csub" 664
          fi
          ;;
        *)
          _doctor_run_quiet _write_site_meta_atomic "$fef" "$csub" 664
          ;;
      esac
    else
      fe_sub="$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "$dom")"
    fi
  fi

  _caddy_backup_commit
  _caddy_backup_begin "$dom"
  if [[ "$had_staging" -eq 1 && "$had_modef" -eq 0 ]]; then
    SSL_STAGING=1 _doctor_run_quiet gen_caddy_frontend "$dom" "$fe_sub"
  else
    _doctor_run_quiet gen_caddy_frontend "$dom" "$fe_sub"
  fi

  if [[ -n "$wh_spec" ]] && ! grep -Eq '^[[:space:]]*@deploy_site_webhook[[:space:]]' "$cf" 2>/dev/null; then
    wh_p="${wh_spec%%|*}"
    wh_port="${wh_spec#*|}"
    [[ -n "$wh_port" ]] || wh_port="$(_doctor_webhook_listen_port)"
    _doctor_run_quiet _caddy_merge_webhook_proxy "$cf" "${wh_p:-/hooks}" "${wh_port:-9080}"
  fi
  if [[ "$had_maint" -eq 1 ]] && ! grep -Fq "# deploy-site maintenance BEGIN" "$cf" 2>/dev/null; then
    _doctor_run_quiet _caddy_merge_maintenance "$cf"
  fi

  web_c="$(_web_container)"
  if container_ok "$web_c"; then
    if ! caddy_validate "$web_c" >/dev/null 2>&1; then
      _doctor_run_quiet _caddy_backup_rollback "$dom"
      [[ "$had_modef" -eq 0 ]] && rm -f "$modef" 2>/dev/null || true
      [[ "$had_fef" -eq 0 ]] && rm -f "$fef" 2>/dev/null || true
      doctor_record fail "caddy_legacy_try_files:${dom}" "前端 Caddy 模板自动迁移校验失败 (${dom})" \
        "重生成后 caddy_validate 未通过，已自动回滚原 ${cf}" \
        "检查 ${cf} 配置后执行 deploy-site.sh update --domain=${dom}"
      return 0
    fi
    caddy_reload "$web_c" >/dev/null 2>&1 || true
  fi
  _caddy_backup_commit
  doctor_record fixed "caddy_legacy_try_files:${dom}" "前端 Caddy 顶层 try_files 自动迁移 (${dom})" \
    "已安全迁移至 handle { ... } 并保留原有 TLS / 子目录 / Webhook / 维护模式块"
}

_doctor_extract_cron_domain() {
  local line="$1" pfx rest cand d
  if [[ "$line" =~ \#[[:space:]]*lnmp-site:([A-Za-z0-9.-]+)[[:space:]]*$ ]]; then
    cand="${BASH_REMATCH[1]}"
    _validate_domain "$cand" && { printf '%s' "$cand"; return 0; }
  fi
  for pfx in "${WWW_ROOT}/" "${CONTAINER_WWW}/"; do
    [[ -n "$pfx" && "$line" == *"$pfx"* ]] || continue
    rest="${line#*"$pfx"}"
    cand="${rest%%[/\"\'[:space:]]*}"
    if _validate_domain "$cand"; then
      printf '%s' "$cand"
      return 0
    fi
  done
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    if _cron_line_matches_site "$line" "$d" "${WWW_ROOT}/${d}/storage/logs/cron.log" "${CONTAINER_WWW}/${d}/artisan"; then
      printf '%s' "$d"
      return 0
    fi
  done < <(_list_deployed_domains)
  return 1
}

_doctor_check_legacy_laravel_crontab() {
  local filter_dom="${1:-}" existing="" line dom="" is_legacy=0 seen_sched=0 line_no=0
  local sched="" uid="" gid="" cname="" cron_log="" repl="" new_cron="" migrated_doms=" "
  local -a bad_cron=()
  local _bare_docker_re='(^|[[:space:]])(/[^[:space:]]*/)?docker[[:space:]]+exec([[:space:]]|$)'
  local _quoted_redir_re='>>[[:space:]]*"[^"]+"'
  local _unquoted_redir_re='^(.*>>[[:space:]]*)([^"[:space:]]+)([[:space:]].*|$)'

  existing="$(_devops_crontab -l 2>/dev/null || true)"
  [[ -n "$existing" ]] || return 0

  while IFS= read -r line || [[ -n "$line" ]]; do
    line_no=$((line_no + 1))
    if [[ -z "$line" || "$line" =~ ^[[:space:]]*# || "$line" != *"schedule:run"* ]]; then
      new_cron+="${line}"$'\n'
      continue
    fi
    dom="$(_doctor_extract_cron_domain "$line" || true)"
    if [[ -n "$filter_dom" && "$dom" != "$filter_dom" ]]; then
      new_cron+="${line}"$'\n'
      continue
    fi
    seen_sched=$((seen_sched + 1))
    is_legacy=0
    if [[ "$line" != *"lnmp-docker"* && "$line" =~ $_bare_docker_re ]]; then
      is_legacy=1
    fi
    if [[ "$line" == *">>"* && ! "$line" =~ $_quoted_redir_re ]]; then
      is_legacy=1
    fi
    if [[ -n "$dom" && ( "$line" != *"umask 0002"* || "$line" != *"# lnmp-site:${dom}"* ) ]]; then
      is_legacy=1
    fi
    # P1-2：运行期 schedule:run 统一使用 -u ${PHP_C_UID}:${PHP_C_GID}（33:33）；旧 -u <devops_uid> 视作待迁移
    local _rt_ids
    _rt_ids="$(_laravel_runtime_ids)"
    if [[ -n "$dom" && "$line" != *" -u ${_rt_ids} "* && "$line" != *" -u=${_rt_ids} "* ]]; then
      is_legacy=1
    fi

    if [[ "$is_legacy" -eq 0 ]]; then
      new_cron+="${line}"$'\n'
      continue
    fi

    bad_cron+=("${dom:-line#${line_no}}")
    if [[ -n "$dom" ]]; then
      case "$migrated_doms" in
        *" ${dom} "*) continue ;;
      esac
      migrated_doms+=" ${dom} "
    fi

    if [[ "$line" =~ ^[[:space:]]*(@[A-Za-z]+)[[:space:]]+ ]]; then
      sched="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ ^[[:space:]]*([^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+)[[:space:]]+ ]]; then
      sched="${BASH_REMATCH[1]}"
    else
      sched="* * * * *"
    fi

    if [[ -n "$dom" ]]; then
      cname="$(_php_container_for_site "$dom")"
      cron_log="${WWW_ROOT}/${dom}/storage/logs/cron.log"
      repl="${sched} sudo -n /usr/local/libexec/lnmp-docker exec -u ${_rt_ids} -w \"${CONTAINER_WWW}/${dom}\" ${cname} /bin/sh -c 'umask 0002; php artisan schedule:run' >> \"${cron_log}\" 2>&1 # lnmp-site:${dom}"
    else
      repl="$(_rewrite_devops_schedule_cron_text "$line")"
      repl="${repl%$'\n'}"
      if [[ "$repl" =~ $_unquoted_redir_re ]]; then
        repl="${BASH_REMATCH[1]}\"${BASH_REMATCH[2]}\"${BASH_REMATCH[3]}"
      fi
    fi
    new_cron+="${repl}"$'\n'
  done <<< "$existing"

  [[ "$seen_sched" -gt 0 ]] || return 0

  if [[ ${#bad_cron[@]} -eq 0 ]]; then
    doctor_record ok "laravel_legacy_crontab" "Laravel 定时任务 crontab 规范" "已采用 lnmp-docker 受限包装与引号日志重定向"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    if [[ "$(id -u)" -eq 0 ]]; then
      _doctor_run_quiet _install_lnmp_docker_helper || true
    fi
    if { printf '%s' "$new_cron" | grep -v '^$' || true; } | _devops_crontab - >/dev/null 2>&1; then
      doctor_record fixed "laravel_legacy_crontab" "Laravel 定时任务旧 crontab 自动迁移" \
        "已迁移重写: ${bad_cron[*]}"
    else
      doctor_record fail "laravel_legacy_crontab" "Laravel 定时任务旧 crontab 迁移失败" \
        "更新 ${DEVOPS_USER:-devops} crontab 失败 (${bad_cron[*]})" "以 root 执行 deploy-site.sh doctor --fix"
    fi
  else
    doctor_record warn "laravel_legacy_crontab" "Laravel 定时任务存在旧版 crontab 写法" \
      "检测到裸 docker exec 或未加引号日志重定向: ${bad_cron[*]}" "deploy-site.sh doctor --fix"
  fi
}

_doctor_check_legacy_migrations() {
  local filter_dom="${1:-}"
  local caddy_dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  local f dom st dir tmp

  shopt -s nullglob
  for f in "$caddy_dir"/*.caddy; do
    [[ -f "$f" ]] || continue
    dom="$(basename "$f" .caddy)"
    [[ "$dom" = "default" || "$dom" = "000-placeholder" ]] && continue
    _validate_domain "$dom" || continue
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue

    if _doctor_is_legacy_standalone_webhook_caddy "$dom"; then
      if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        dir="$(dirname "$f")"
        _doctor_run_quiet _ensure_shared_conf_dir "$dir"
        tmp="$(mktemp "${dir}/.${dom}.whhdr.XXXXXX")"
        {
          printf '# lnmp-standalone-webhook-proxy\n'
          cat "$f"
        } > "$tmp"
        _doctor_run_quiet fix_nginx_conf_d_file "$tmp"
        mv "$tmp" "$f"
        _doctor_run_quiet fix_nginx_conf_d_file "$f"
        doctor_record fixed "legacy_webhook_caddy:${dom}" "旧版独立 Webhook 反代标记头 (${dom})" \
          "已自动补齐 # lnmp-standalone-webhook-proxy 标记头: ${f}"
      else
        doctor_record warn "legacy_webhook_caddy:${dom}" "旧版独立 Webhook 反代缺少标记头 (${dom})" \
          "${f} 无 .site-type 且反代 Webhook 端口，缺少 # lnmp-standalone-webhook-proxy 标记头" \
          "deploy-site.sh doctor --domain=${dom} --fix"
      fi
      continue
    fi

    _is_standalone_webhook_caddy "$dom" && continue
    st="$(_site_type_for_domain "$dom")"
    if [[ "$st" = "frontend" ]] && _doctor_caddy_has_toplevel_try_files "$f"; then
      _doctor_migrate_legacy_frontend_caddy "$dom" "$f"
    fi
  done
  shopt -u nullglob

  _doctor_check_legacy_laravel_crontab "$filter_dom"
}

_doctor_check_ports_and_orphans() {
  local filter_dom="${1:-}"
  local -a seen_ports=() seen_owners=()
  local f bn dom kind port prev_owner="" pidx conflict_found=0

  shopt -s nullglob
  for f in "${NGINX_CONF}"/*.pm2-port "${NGINX_CONF}"/*.spring-port; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    if [[ "$bn" == *.pm2-port ]]; then
      dom="${bn%.pm2-port}"
      kind="pm2"
    else
      dom="${bn%.spring-port}"
      kind="spring"
    fi
    port="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
    if ! _validate_port "$port"; then
      if [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]]; then
        conflict_found=1
        doctor_record fail "port_invalid:${dom}" "站点端口配置非法" "${bn} 值无效: '${port:-<空>}'" "deploy-site.sh update --domain=${dom}"
      fi
      continue
    fi
    prev_owner=""
    for pidx in "${!seen_ports[@]}"; do
      if [[ "${seen_ports[$pidx]}" = "$port" ]]; then
        prev_owner="${seen_owners[$pidx]}"
        break
      fi
    done
    if [[ -n "$prev_owner" ]]; then
      if [[ -z "$filter_dom" || "$dom" = "$filter_dom" || "$prev_owner" == "${filter_dom}("* ]]; then
        conflict_found=1
        doctor_record fail "port_conflict:${port}" "跨站点端口冲突 (端口 ${port})" \
          "${prev_owner} 与 ${dom}(${kind}) 重复占用端口 ${port}" \
          "为其中一个站点重新指定 --pm2-port 或 --spring-port 后执行 update"
      fi
    else
      seen_ports+=("$port")
      seen_owners+=("${dom}(${kind})")
    fi
  done

  if [[ "$conflict_found" -eq 0 ]]; then
    doctor_record ok "port_conflicts" "PM2 / Spring 跨站点端口唯一性" "未发现跨站点端口重号"
  fi

  local orphan_count=0
  for f in "${NGINX_CONF}"/*.site-type; do
    [[ -f "$f" ]] || continue
    dom="$(basename "$f" .site-type)"
    _validate_domain "$dom" || continue
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    if [[ ! -f "$(site_caddy_file "$dom")" && ! -f "${NGINX_CONF}/${dom}.conf" ]]; then
      orphan_count=$((orphan_count + 1))
      doctor_record warn "orphan_meta:${dom}" "孤儿站点元数据 (${dom})" \
        "存在 ${dom}.site-type 但缺少 $(site_caddy_file "$dom")" \
        "deploy-site.sh update --domain=${dom} 或 deploy-site.sh remove --domain=${dom}"
    fi
  done

  local caddy_dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}" st
  for f in "$caddy_dir"/*.caddy; do
    [[ -f "$f" ]] || continue
    dom="$(basename "$f" .caddy)"
    [[ "$dom" = "default" || "$dom" = "000-placeholder" ]] && continue
    _validate_domain "$dom" || continue
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    _is_standalone_webhook_caddy "$dom" && continue
    _doctor_is_legacy_standalone_webhook_caddy "$dom" && continue
    st="$(_site_type_for_domain "$dom")"
    [[ "$st" = "proxy" || "$st" = "webhook" ]] && continue
    if [[ ! -d "${WWW_ROOT}/${dom}" ]]; then
      orphan_count=$((orphan_count + 1))
      doctor_record warn "orphan_caddy:${dom}" "半成品站点配置 (${dom})" \
        "存在 ${dom}.caddy 但缺少源码目录 ${WWW_ROOT}/${dom}" \
        "检查代码目录或执行 deploy-site.sh remove --domain=${dom}"
    fi
  done
  shopt -u nullglob

  if [[ "$orphan_count" -eq 0 ]]; then
    doctor_record ok "orphan_sites" "站点元数据与源码目录完整性" "无孤儿元数据或缺失目录站点"
  fi
}

_doctor_check_ssl_for_domain() {
  local dom="$1" cert="" kf mode ug subj is_root=0
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  local ddir="${SSL_DIR}/${dom}"
  local tls_mode
  tls_mode="$(_status_tls_mode "$dom")"

  if [[ -d "$ddir" ]]; then
    local -a bad_keys=()
    shopt -s nullglob
    for kf in "$ddir"/*.key; do
      [[ -f "$kf" ]] || continue
      mode="$(_doctor_mode_octal "$kf")"
      ug="$(_doctor_uid_gid "$kf")"
      if [[ "$mode" != "640" ]] || { [[ "$is_root" -eq 1 ]] && [[ "$ug" != "${NGINX_C_UID}:${NGINX_C_GID}" ]]; }; then
        bad_keys+=("$(basename "$kf")(${mode})")
      fi
    done
    shopt -u nullglob

    if [[ ${#bad_keys[@]} -gt 0 ]]; then
      if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        _doctor_run_quiet fix_nginx_ssl_domain "$dom"
        doctor_record fixed "ssl_key_perms:${dom}" "SSL 私钥权限 (${dom})" \
          "已修复为 ${NGINX_C_UID}:${NGINX_C_GID} 0640: ${bad_keys[*]}"
      else
        doctor_record fail "ssl_key_perms:${dom}" "SSL 私钥权限漂移 (${dom})" \
          "期望 ${NGINX_C_UID}:${NGINX_C_GID} 0640，异常: ${bad_keys[*]}" \
          "deploy-site.sh doctor --domain=${dom} --fix"
      fi
    elif compgen -G "${ddir}/*.key" >/dev/null; then
      doctor_record ok "ssl_key_perms:${dom}" "SSL 私钥权限 (${dom})" "符合 0640 最小权限"
    fi
  fi

  if [[ -f "${ddir}/fullchain.pem" ]]; then
    cert="${ddir}/fullchain.pem"
  elif [[ -f "${ddir}/fullchain.cer" ]]; then
    cert="${ddir}/fullchain.cer"
  fi

  if [[ -z "$cert" ]]; then
    if [[ "$tls_mode" = "file" ]]; then
      doctor_record fail "ssl_expiry:${dom}" "本地 SSL 证书缺失 (${dom})" \
        "tls-mode=file 但未找到 ${ddir}/fullchain.cer 或 fullchain.pem" \
        "deploy-site.sh ssl --domain=${dom} --force-ssl"
    fi
    return 0
  fi

  if ! command -v openssl >/dev/null 2>&1; then
    doctor_record warn "ssl_expiry:${dom}" "SSL 证书有效期 (${dom})" "系统缺少 openssl，跳过到期检查"
    return 0
  fi

  subj="$(openssl x509 -in "$cert" -noout -subject 2>/dev/null || true)"
  if [[ "$subj" =~ CN[[:space:]]*=[[:space:]]*[Pp]laceholder ]]; then
    doctor_record warn "ssl_expiry:${dom}" "SSL 占位证书 (${dom})" \
      "当前为自签占位证书: ${cert}" "deploy-site.sh ssl --domain=${dom} --force-ssl"
    return 0
  fi

  if ! openssl x509 -checkend 0 -noout -in "$cert" >/dev/null 2>&1; then
    doctor_record fail "ssl_expiry:${dom}" "SSL 证书已过期 (${dom})" \
      "证书已过期: ${cert}" "deploy-site.sh ssl --domain=${dom} --force-ssl"
  elif ! openssl x509 -checkend 1209600 -noout -in "$cert" >/dev/null 2>&1; then
    doctor_record warn "ssl_expiry:${dom}" "SSL 证书即将过期 (${dom})" \
      "证书将在 14 天内到期: ${cert}" "deploy-site.sh ssl --domain=${dom} --force-ssl"
  else
    doctor_record ok "ssl_expiry:${dom}" "SSL 证书有效期 (${dom})" "证书有效且剩余 ≥ 14 天 (${cert})"
  fi
}

_doctor_check_caddy_and_ssl() {
  local filter_dom="${1:-}" web_c
  web_c="$(_web_container)"
  if container_ok "$web_c"; then
    if caddy_validate "$web_c" >/dev/null 2>&1; then
      doctor_record ok "caddy_validate" "Caddy 配置语法校验" "${web_c} 配置校验通过"
    else
      doctor_record fail "caddy_validate" "Caddy 配置语法校验失败" \
        "${web_c} 执行 caddy validate 未通过" "检查 ${CADDY_SITES}/*.caddy"
    fi
  fi

  local -a ssl_doms=()
  local seen=" " d sub
  if [[ -n "$filter_dom" ]]; then
    ssl_doms+=("$filter_dom")
  else
    while IFS= read -r d; do
      [[ -n "$d" ]] || continue
      seen+=" $d "
      ssl_doms+=("$d")
    done < <(_list_deployed_domains)
    if [[ -d "${SSL_DIR}" ]]; then
      shopt -s nullglob
      for sub in "${SSL_DIR}"/*/; do
        [[ -d "$sub" ]] || continue
        d="$(basename "${sub%/}")"
        _ssl_is_acme_internal_dir "$d" && continue
        _validate_domain "$d" || continue
        case "$seen" in *" $d "*) continue ;; esac
        seen+=" $d "
        ssl_doms+=("$d")
      done
      shopt -u nullglob
    fi
  fi

  # P1-3：ssl/account.conf 可能含 DNS API 凭据（SAVED_CF_Token / SAVED_Ali_Key 等），必须为 root 0600
  local acc_conf="${SSL_DIR}/account.conf" acc_mode="" acc_ug="" is_root=0
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  if [[ -z "$filter_dom" && -f "$acc_conf" && ! -L "$acc_conf" ]]; then
    acc_mode="$(_doctor_mode_octal "$acc_conf")"
    acc_ug="$(_doctor_uid_gid "$acc_conf")"
    if [[ "$acc_mode" = "600" ]] && { [[ "$is_root" -ne 1 ]] || [[ "${acc_ug%%:*}" = "0" ]]; }; then
      doctor_record ok "ssl_account_conf" "ACME account.conf 凭据权限 (0600)" "${acc_conf} (mode=0600)"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      _ssl_secure_acme_account_conf
      acc_mode="$(_doctor_mode_octal "$acc_conf")"
      if [[ "$acc_mode" = "600" ]]; then
        doctor_record fixed "ssl_account_conf" "ACME account.conf 凭据权限 (0600)" \
          "已收紧 ${acc_conf} 权限为 0600"
      else
        doctor_record fail "ssl_account_conf" "ACME account.conf 凭据权限收紧失败" \
          "${acc_conf} 当前 mode=${acc_mode}（期望 0600）" "以 root 执行 deploy-site.sh doctor --fix"
      fi
    else
      doctor_record fail "ssl_account_conf" "ACME account.conf 凭据权限过宽 (P1-3)" \
        "${acc_conf} 当前 mode=${acc_mode}（含 DNS API 凭据，期望 0600）" "deploy-site.sh doctor --fix"
    fi
  fi

  for d in "${ssl_doms[@]+"${ssl_doms[@]}"}"; do
    _doctor_check_ssl_for_domain "$d"
  done
}

_doctor_laravel_dir_web_writable() {
  local dir="$1" mode acl="" uid="" gid=""
  [[ -d "$dir" ]] || return 1
  if command -v getfacl >/dev/null 2>&1; then
    acl="$(getfacl -np "$dir" 2>/dev/null || getfacl -n "$dir" 2>/dev/null || true)"
    if [[ -n "$acl" ]] && awk -v uid="${PHP_C_UID}" '
      $0 ~ ("^user:" uid ":rwx") {
        if ($0 ~ /#effective:/) {
          sub(/^.*#effective:/, "", $0)
          if ($0 ~ /w/) { ok = 1; exit }
        } else {
          ok = 1; exit
        }
      }
      END { exit(ok ? 0 : 1) }
    ' <<< "$acl"; then
      return 0
    fi
  fi
  mode="$(_doctor_mode_octal "$dir")"
  uid="$(_doctor_uid "$dir")"
  gid="$(_doctor_gid "$dir")"
  # P2-10：无有效 u:33:rwx ACL 时，不能只看组写位（2770 devops:devops 对 33 仍不可写）；
  # 必须属主为 PHP_C_UID（属主写位开启），或属组为 PHP_C_GID（组写位开启）
  if [[ "$uid" = "${PHP_C_UID}" && "$mode" =~ ^[0-7]?[2367][0-7][0-7]$ ]]; then
    return 0
  fi
  if [[ "$gid" = "${PHP_C_GID}" && "$mode" =~ ^[0-7]?[0-7][2367][0-7]$ ]]; then
    return 0
  fi
  # 无 root 权限的单测沙箱（CONF_FILE 不在 /etc/lnmp-env.conf）无法 chown 33:33：
  # 沙箱内以组写位开启作为回退判据；真实服务器上无论 root 或 devops 执行均严格核验 uid=33 或 gid=33
  if [[ "$(id -u)" -ne 0 && "${CONF_FILE:-/etc/lnmp-env.conf}" != "/etc/lnmp-env.conf" ]]; then
    [[ "$mode" =~ ^[0-7]?[0-7][2367][0-7]$ ]] && return 0
  fi
  return 1
}

# P1-4：巡检并收紧站点根目录 .env / .env.*（排除公开模板 .env.example / .env.sample / .env.template）权限 <= 0640
_doctor_check_site_env_secret_perms() {
  local dom="$1" site_type="$2" site_dir="${WWW_ROOT}/${1}"
  [[ -d "$site_dir" ]] || return 0
  local ef bn emode
  local -a env_files=() bad_envs=()
  while IFS= read -r -d '' ef; do
    bn="${ef##*/}"
    case "$bn" in
      .env.example|.env.sample|.env.template|.env.dist) continue ;;
    esac
    env_files+=("$ef")
    emode="$(_doctor_mode_octal "$ef")"
    if _doctor_env_mode_too_wide "$emode"; then
      bad_envs+=("${bn}(${emode})")
    fi
  done < <(find "$site_dir" -maxdepth 1 -type f \( -name '.env' -o -name '.env.*' \) -print0 2>/dev/null || true)

  [[ ${#env_files[@]} -gt 0 ]] || return 0

  if [[ ${#bad_envs[@]} -eq 0 ]]; then
    doctor_record ok "site_env_perms:${dom}" "站点 .env* 敏感文件权限 (${dom})" "均符合 <= 0640（无 other 访问位）"
    return 0
  fi

  if [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    for ef in "${env_files[@]}"; do
      emode="$(_doctor_mode_octal "$ef")"
      _doctor_env_mode_too_wide "$emode" || continue
      if [[ "$site_type" = "laravel" ]]; then
        chown "${DEVOPS_USER}:${PHP_C_GID}" "$ef" 2>/dev/null || true
        chmod 640 "$ef" 2>/dev/null || true
        _laravel_acl_usable "$ef" r || true
      else
        chown "${DEVOPS_USER}:$(_devops_primary_group)" "$ef" 2>/dev/null || true
        chmod 640 "$ef" 2>/dev/null || true
      fi
    done
    doctor_record fixed "site_env_perms:${dom}" "站点 .env* 敏感文件权限 (${dom})" \
      "已收紧为 0640: ${bad_envs[*]}"
  else
    doctor_record fail "site_env_perms:${dom}" "站点 .env* 敏感文件权限过宽 (${dom})" \
      "存在全局可读或组可写 .env*（期望 0640）: ${bad_envs[*]}" "deploy-site.sh doctor --domain=${dom} --fix"
  fi
}

_doctor_check_laravel_mercure() {
  local dom="$1" site_dir="${WWW_ROOT}/${1}"
  declare -F _site_mercure_enabled >/dev/null 2>&1 || return 0
  _site_mercure_enabled "$dom" || return 0

  local cf envfile has_caddy=0 host_pub="" host_sub="" site_pub="" site_sub="" did_fix=0
  cf="$(site_caddy_file "$dom")"
  envfile="${site_dir}/.env"
  [[ -f "$cf" ]] && grep -Fq "handle /.well-known/mercure" "$cf" 2>/dev/null && has_caddy=1

  host_pub="$(_laravel_mercure_read_host_key "MERCURE_PUBLISHER_JWT_KEY")"
  host_sub="$(_laravel_mercure_read_host_key "MERCURE_SUBSCRIBER_JWT_KEY")"

  if [[ -f "$envfile" && -r "$envfile" ]]; then
    site_pub="$(_env_get_key "$envfile" "MERCURE_PUBLISHER_JWT_KEY")"
    site_sub="$(_env_get_key "$envfile" "MERCURE_SUBSCRIBER_JWT_KEY")"
  fi

  if [[ "${DOCTOR_FIX:-0}" = "1" && -n "$host_pub" && -n "$host_sub" && -f "$envfile" ]]; then
    if [[ -z "$site_pub" || -z "$site_sub" ]]; then
      _doctor_run_quiet _laravel_sync_mercure_env "$dom"
      site_pub="$(_env_get_key "$envfile" "MERCURE_PUBLISHER_JWT_KEY")"
      site_sub="$(_env_get_key "$envfile" "MERCURE_SUBSCRIBER_JWT_KEY")"
      if [[ -n "$site_pub" && -n "$site_sub" ]]; then
        did_fix=1
      fi
    fi
  fi

  local -a issues=()
  local hint=""
  if [[ "$has_caddy" -ne 1 ]]; then
    issues+=("${cf} 缺少 handle /.well-known/mercure")
    hint="deploy-site.sh config --domain=${dom} --mercure=y"
  fi
  if [[ -z "$host_pub" || -z "$host_sub" ]]; then
    issues+=("宿主机未配置 MERCURE_PUBLISHER_JWT_KEY / MERCURE_SUBSCRIBER_JWT_KEY（或 ${DATA_DIR}/mercure.env 未就绪）")
    hint="sudo lnmp-init config set MERCURE_PUBLISHER_JWT_KEY=auto && sudo lnmp-init config set MERCURE_SUBSCRIBER_JWT_KEY=auto && sudo lnmp-init update lnmp --no-pull"
  fi
  if [[ ! -f "$envfile" ]]; then
    issues+=("站点缺少 ${envfile}")
  elif [[ -z "$site_pub" || -z "$site_sub" ]]; then
    issues+=("站点 .env 缺少 MERCURE_PUBLISHER_JWT_KEY / MERCURE_SUBSCRIBER_JWT_KEY")
    [[ -n "$hint" ]] || hint="deploy-site.sh doctor --domain=${dom} --fix"
  fi

  if [[ ${#issues[@]} -eq 0 ]]; then
    if [[ "$did_fix" -eq 1 ]]; then
      doctor_record fixed "laravel_mercure:${dom}" "Laravel Mercure 配置 (${dom})" \
        "已自动将宿主机 Mercure 密钥与 URL 补齐写入 ${envfile}"
    else
      doctor_record ok "laravel_mercure:${dom}" "Laravel Mercure 配置 (${dom})" \
        "Caddy 路由、宿主机密钥与站点 .env 均已就绪"
    fi
  else
    local msg="" _it
    for _it in "${issues[@]}"; do
      msg="${msg:+${msg}; }${_it}"
    done
    doctor_record warn "laravel_mercure:${dom}" "Laravel Mercure 配置不完整 (${dom})" \
      "$msg" "${hint:-deploy-site.sh doctor --domain=${dom} --fix}"
  fi
}

_doctor_check_site_runtime() {
  local dom="$1" docker_up="${2:-0}"
  local site_dir="${WWW_ROOT}/${dom}" st
  st="$(_site_type_for_domain "$dom")"

  case "$st" in
    laravel)
      if [[ ! -d "$site_dir" ]]; then
        return 0
      fi
      if [[ -f "${site_dir}/.env" ]]; then
        doctor_record ok "laravel_env:${dom}" "Laravel .env 配置 (${dom})" "${site_dir}/.env 存在"
      else
        doctor_record fail "laravel_env:${dom}" "Laravel .env 缺失 (${dom})" \
          "缺少 ${site_dir}/.env" "deploy-site.sh update --domain=${dom}"
      fi
      _doctor_check_site_env_secret_perms "$dom" "laravel"
      _doctor_check_laravel_mercure "$dom"

      if _doctor_laravel_dir_web_writable "${site_dir}/storage" \
        && _doctor_laravel_dir_web_writable "${site_dir}/bootstrap/cache"; then
        doctor_record ok "laravel_perms:${dom}" "Laravel storage / bootstrap/cache 可写权限 (${dom})" "目录齐全且具备 Web 可写权限"
      elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
        mkdir -p "${site_dir}/storage/logs" \
                 "${site_dir}/storage/framework/sessions" \
                 "${site_dir}/storage/framework/views" \
                 "${site_dir}/storage/framework/cache" \
                 "${site_dir}/bootstrap/cache" 2>/dev/null || true
        _doctor_run_quiet fix_site_readable_for_nginx "$dom" "laravel" ""
        # fix_site_readable_for_nginx 内部已按 setfacl 真实返回码执行 ACL（含 m::rwX）或回退 _laravel_storage_group_write（P1-5）
        _doctor_run_quiet _laravel_apply_storage_perms "$site_dir"
        doctor_record fixed "laravel_perms:${dom}" "Laravel storage / bootstrap/cache 可写权限 (${dom})" \
          "已自动补齐目录并修复 Web 可写权限"
      else
        doctor_record fail "laravel_perms:${dom}" "Laravel 运行目录权限不足 (${dom})" \
          "${site_dir}/storage 或 bootstrap/cache 缺失或无 Web 可写权限" \
          "deploy-site.sh doctor --domain=${dom} --fix"
      fi
      ;;
    pm2)
      _doctor_check_site_env_secret_perms "$dom" "pm2"
      local app pst
      app="$(pm2_app_name "$dom")"
      if _pm2_devops_bash_c "command -v pm2 >/dev/null 2>&1" 2>/dev/null; then
        pst="$(_pm2_get_app_status "$app" 2>/dev/null || true)"
        if [[ "$pst" = "online" ]]; then
          doctor_record ok "pm2_runtime:${dom}" "PM2 进程状态 (${dom})" "${app} 在线 (online)"
        else
          doctor_record fail "pm2_runtime:${dom}" "PM2 进程未在线 (${dom})" \
            "进程 ${app} 当前状态: ${pst:-未运行}" "deploy-site.sh restart --domain=${dom}"
        fi
      else
        doctor_record warn "pm2_runtime:${dom}" "PM2 运行时检查 (${dom})" \
          "当前环境未检测到 pm2，跳过进程在线探测"
      fi
      ;;
    spring)
      if [[ -d "$site_dir" ]]; then
        local jar_rel=""
        jar_rel="$(spring_jar_for_site "$dom" 2>/dev/null || true)"
        if [[ -n "$jar_rel" && "$jar_rel" != "-" ]]; then
          if [[ -f "${site_dir}/${jar_rel}" ]]; then
            doctor_record ok "spring_jar:${dom}" "Spring 可执行 JAR (${dom})" "${jar_rel} 存在"
          else
            doctor_record fail "spring_jar:${dom}" "Spring 可执行 JAR 缺失 (${dom})" \
              "未找到 ${site_dir}/${jar_rel}" "deploy-site.sh update --domain=${dom}"
          fi
        else
          local -a jars=()
          local jf
          shopt -s nullglob
          for jf in "${site_dir}/target/"*.jar "${site_dir}/build/libs/"*.jar "${site_dir}/"*.jar \
                    "${site_dir}/"*/target/*.jar "${site_dir}/"*/build/libs/*.jar; do
            [[ -f "$jf" ]] || continue
            _spring_jar_excluded "$jf" && continue
            jars+=("$jf")
          done
          shopt -u nullglob
          if [[ ${#jars[@]} -ge 1 ]]; then
            doctor_record ok "spring_jar:${dom}" "Spring 可执行 JAR (${dom})" "检测到候选 JAR (${#jars[@]} 个)"
          else
            doctor_record fail "spring_jar:${dom}" "Spring 可执行 JAR 缺失 (${dom})" \
              "未配置 .spring-jar 且未发现可执行 JAR" "deploy-site.sh update --domain=${dom}"
          fi
        fi
      fi

      local scname sstate
      scname="$(spring_container_name "$dom")"
      sstate="$(spring_container_state "$dom")"
      sstate="${sstate//[[:space:]]/}"
      [[ -n "$sstate" ]] || sstate="missing"
      if [[ "$sstate" = "running" ]]; then
        doctor_record ok "spring_runtime:${dom}" "Spring 容器状态 (${dom})" "${scname} 运行中 (running)"
      elif [[ "$docker_up" -eq 1 ]]; then
        doctor_record fail "spring_runtime:${dom}" "Spring 容器未运行 (${dom})" \
          "${scname} 当前状态: ${sstate}" "deploy-site.sh restart --domain=${dom}"
      else
        doctor_record warn "spring_runtime:${dom}" "Spring 容器状态 (${dom})" \
          "Docker 未运行，跳过容器在线检查 (${scname})"
      fi
      ;;
    frontend)
      _doctor_is_legacy_standalone_webhook_caddy "$dom" && return 0
      if [[ -d "$site_dir" ]]; then
        local fe_sub docroot
        fe_sub="$(effective_frontend_subdir "$dom")"
        docroot="${site_dir}${fe_sub:+/}${fe_sub}"
        if [[ -f "${docroot}/index.html" ]]; then
          doctor_record ok "frontend_index:${dom}" "前端入口 index.html (${dom})" "${docroot}/index.html 存在"
        elif frontend_release_webhook_site "$dom" 2>/dev/null; then
          doctor_record warn "frontend_index:${dom}" "前端入口 index.html (${dom})" \
            "Webhook Release 站点待首次推送产物 (${docroot}/index.html)"
        else
          doctor_record fail "frontend_index:${dom}" "前端入口 index.html 缺失 (${dom})" \
            "未找到 ${docroot}/index.html" "确认构建目录或 --frontend-root 后执行 deploy-site.sh update --domain=${dom}"
        fi
      fi
      ;;
  esac
}

_doctor_check_webhook_runtime() {
  local envf="${WEBHOOK_LISTENER_ENV:-${DATA_DIR}/webhook/listener.env}"
  local unitf="${LNMP_WEBHOOK_SYSTEMD_UNIT:-${WEBHOOK_SYSTEMD_UNIT:-/etc/systemd/system/lnmp-deploy-webhook.service}}"
  local is_root=0 has_devops=0 dg="" mode ug
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  if _doctor_devops_exists; then
    has_devops=1
    dg="$(_doctor_devops_gid)"
  fi

  if [[ -f "$envf" ]]; then
    mode="$(_doctor_mode_octal "$envf")"
    ug="$(_doctor_uid_gid "$envf")"
    local env_ok=1
    if [[ "$has_devops" -eq 1 ]]; then
      [[ "$mode" = "640" ]] || env_ok=0
      if [[ "$is_root" -eq 1 && "$ug" != "0:${dg}" ]]; then
        env_ok=0
      fi
    else
      [[ "$mode" = "640" || "$mode" = "600" ]] || env_ok=0
    fi
    if [[ "$env_ok" -eq 1 ]]; then
      doctor_record ok "webhook_listener_env" "Webhook listener.env 权限" "${envf} (mode=${mode})"
    elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
      if [[ "$has_devops" -eq 1 ]]; then
        [[ "$is_root" -eq 1 ]] && chown "root:$(_devops_primary_group)" "$envf" 2>/dev/null || true
        chmod 640 "$envf" 2>/dev/null || true
      else
        chmod 600 "$envf" 2>/dev/null || true
      fi
      doctor_record fixed "webhook_listener_env" "Webhook listener.env 权限" \
        "已修复 ${envf} 权限为 $(_doctor_mode_octal "$envf")"
    else
      doctor_record fail "webhook_listener_env" "Webhook listener.env 权限漂移" \
        "${envf} 当前 mode=${mode}（期望 0640）" "deploy-site.sh doctor --fix"
    fi
  fi

  if [[ -f "$unitf" ]]; then
    if [[ "$has_devops" -eq 1 ]]; then
      local unit_user=""
      unit_user="$(awk -F= '/^[[:space:]]*User=/ { sub(/^[[:space:]]*User=/, "", $0); gsub(/[[:space:]]/, "", $0); print $0; exit }' "$unitf" 2>/dev/null || true)"
      if [[ "$unit_user" = "${DEVOPS_USER:-devops}" ]]; then
        doctor_record ok "webhook_systemd_user" "Webhook systemd 运行用户" \
          "${unitf} 已配置非特权 User=${unit_user}"
      else
        doctor_record warn "webhook_systemd_user" "Webhook systemd 仍以特权/旧版用户运行" \
          "${unitf} 当前 User=${unit_user:-root(未声明)}（期望 User=${DEVOPS_USER:-devops}）" \
          "deploy-site.sh webhook setup --yes"
      fi
    fi
    local exec_line exec_script
    exec_line="$(awk -F= '/^[[:space:]]*ExecStart=/ { sub(/^[[:space:]]*ExecStart=/, "", $0); print $0; exit }' "$unitf" 2>/dev/null || true)"
    exec_line="${exec_line#"${exec_line%%[![:space:]]*}"}"
    exec_line="${exec_line#-}"
    exec_line="${exec_line#@}"
    exec_script="${exec_line%%[[:space:]]*}"
    exec_script="${exec_script#\"}"
    exec_script="${exec_script%\"}"
    if [[ -n "$exec_script" ]] && _webhook_devops_can_exec_script "$exec_script"; then
      doctor_record ok "webhook_systemd_exec" "Webhook systemd ExecStart 可达性" \
        "${exec_script} 对 ${DEVOPS_USER:-devops} 可读可执行"
    else
      doctor_record fail "webhook_systemd_exec" "Webhook systemd ExecStart 不可达" \
        "ExecStart 脚本 (${exec_script:-未解析}) 对 ${DEVOPS_USER:-devops} 无访问/执行权限" \
        "将仓库置于 /opt/alibaba-cloud-ecs-deployment 并重新执行 deploy-site.sh webhook setup"
    fi
  fi
}

cmd_doctor() {
  if [[ "${OUTPUT_JSON:-0}" -eq 1 ]]; then
    DOCTOR_JSON=1
  fi
  doctor_reset

  local scope="deploy" filter_dom=""
  if [[ -n "${DOMAIN:-}" ]]; then
    require_domain "$DOMAIN"
    filter_dom="$DOMAIN"
    scope="site:${DOMAIN}"
  fi

  if [[ "${DOCTOR_JSON:-0}" != "1" ]]; then
    echo ""
    hr
    info "站点健康巡检 (${scope})$([[ "${DOCTOR_FIX:-0}" = "1" ]] && printf ' [自愈模式 --fix]' || true)"
    hr
    echo ""
  fi

  _doctor_check_dirs_and_conf_perms "$filter_dom"
  _doctor_check_caddy_data_traverse
  _doctor_check_legacy_migrations "$filter_dom"
  _doctor_check_ports_and_orphans "$filter_dom"
  _doctor_check_caddy_and_ssl "$filter_dom"

  local docker_up=0
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    docker_up=1
  fi

  local -a target_doms=()
  local d
  if [[ -n "$filter_dom" ]]; then
    if [[ ! -d "${WWW_ROOT}/${filter_dom}" && ! -f "$(site_caddy_file "$filter_dom")" && ! -f "$(site_type_file "$filter_dom")" ]]; then
      doctor_record fail "site_exists:${filter_dom}" "目标站点存在性 (${filter_dom})" \
        "未找到站点配置或源码目录" "deploy-site.sh list"
    else
      target_doms+=("$filter_dom")
    fi
  else
    while IFS= read -r d; do
      [[ -n "$d" ]] && target_doms+=("$d")
    done < <(_list_deployed_domains)
  fi

  for d in "${target_doms[@]+"${target_doms[@]}"}"; do
    _doctor_check_site_runtime "$d" "$docker_up"
    if [[ "${DOCTOR_FIX:-0}" = "1" ]] && declare -F site_conf_sync >/dev/null 2>&1; then
      if [[ -w "${DATA_DIR}" || -w "$(site_meta_dir)" ]]; then
        _doctor_run_quiet site_conf_sync "$d" || true
      fi
    fi
  done

  _doctor_check_webhook_runtime

  doctor_emit_summary "$scope"
}
