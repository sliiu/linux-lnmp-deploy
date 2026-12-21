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
  local is_root=0 has_devops=0 dg=""
  [[ "$(id -u)" -eq 0 ]] && is_root=1
  if _doctor_devops_exists; then
    has_devops=1
    dg="$(_doctor_devops_gid)"
  fi

  _doctor_check_shared_dir "dir_caddy_sites" "$caddy_dir" "Caddy 站点配置目录权限" "2775" "775" 1
  _doctor_check_shared_dir "dir_nginx_conf" "${NGINX_CONF}" "站点元数据目录权限" "2775" "775" 1
  if [[ "$has_devops" -eq 1 ]]; then
    _doctor_check_shared_dir "dir_logs" "${DATA_DIR}/logs" "部署日志目录权限" "2770" "770" 1
  else
    _doctor_check_shared_dir "dir_logs" "${DATA_DIR}/logs" "部署日志目录权限" "700" "700" 1
  fi
  _doctor_check_shared_dir "dir_deploy_history" "${DATA_DIR}/deploy-history" "部署历史目录权限" "700" "700" 0
  _doctor_check_shared_dir "dir_backups" "${DATA_DIR}/backups" "站点备份目录权限" "700" "700" 0

  local -a bad_caddy=() bad_secret=()
  local f bn dom mode ug
  shopt -s nullglob
  for f in "$caddy_dir"/*.caddy "$caddy_dir"/*.security; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    dom="${bn%.caddy}"
    dom="${dom%.security}"
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    mode="$(_doctor_mode_octal "$f")"
    ug="$(_doctor_uid_gid "$f")"
    if [[ "$mode" != "664" ]] || { [[ "$is_root" -eq 1 && "$has_devops" -eq 1 ]] && [[ "$ug" != "0:${dg}" ]]; }; then
      bad_caddy+=("${bn}(${mode})")
    fi
  done

  for f in "${NGINX_CONF}"/*.spring-env "${NGINX_CONF}"/*.webhook; do
    [[ -f "$f" ]] || continue
    bn="$(basename "$f")"
    dom="${bn%.spring-env}"
    dom="${dom%.webhook}"
    [[ -z "$filter_dom" || "$dom" = "$filter_dom" ]] || continue
    mode="$(_doctor_mode_octal "$f")"
    ug="$(_doctor_uid_gid "$f")"
    if [[ "$has_devops" -eq 1 ]]; then
      if [[ "$mode" != "640" ]] || { [[ "$is_root" -eq 1 ]] && [[ "$ug" != "0:${dg}" ]]; }; then
        bad_secret+=("${bn}(${mode})")
      fi
    else
      if [[ "$mode" != "640" && "$mode" != "600" ]]; then
        bad_secret+=("${bn}(${mode})")
      fi
    fi
  done
  shopt -u nullglob

  if [[ "${DOCTOR_FIX:-0}" = "1" && ( ${#bad_caddy[@]} -gt 0 || ${#bad_secret[@]} -gt 0 ) ]]; then
    _doctor_run_quiet normalize_nginx_conf_d
  fi

  if [[ ${#bad_caddy[@]} -eq 0 ]]; then
    doctor_record ok "perms_caddy_files" "Caddy 站点配置文件权限 (0664)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_caddy_files" "Caddy 站点配置文件权限 (0664)" "已修复: ${bad_caddy[*]}"
  else
    doctor_record warn "perms_caddy_files" "Caddy 站点配置文件权限漂移" "期望 0664，异常: ${bad_caddy[*]}" "deploy-site.sh doctor --fix"
  fi

  if [[ ${#bad_secret[@]} -eq 0 ]]; then
    doctor_record ok "perms_secret_meta" "敏感站点元数据权限 (.spring-env / .webhook 0640)" "全部符合预期"
  elif [[ "${DOCTOR_FIX:-0}" = "1" ]]; then
    doctor_record fixed "perms_secret_meta" "敏感站点元数据权限 (.spring-env / .webhook 0640)" "已修复为 0640: ${bad_secret[*]}"
  else
    doctor_record fail "perms_secret_meta" "敏感站点元数据权限漂移" "期望 0640，异常: ${bad_secret[*]}" "deploy-site.sh doctor --fix"
  fi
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
        _validate_domain "$d" || continue
        case "$seen" in *" $d "*) continue ;; esac
        seen+=" $d "
        ssl_doms+=("$d")
      done
      shopt -u nullglob
    fi
  fi

  for d in "${ssl_doms[@]+"${ssl_doms[@]}"}"; do
    _doctor_check_ssl_for_domain "$d"
  done
}

_doctor_laravel_dir_web_writable() {
  local dir="$1" mode acl=""
  [[ -d "$dir" ]] || return 1
  if command -v getfacl >/dev/null 2>&1; then
    acl="$(getfacl -p "$dir" 2>/dev/null || getfacl "$dir" 2>/dev/null || true)"
    if [[ "$acl" == *"user:${PHP_C_UID}:rwx"* ]]; then
      return 0
    fi
  fi
  mode="$(_doctor_mode_octal "$dir")"
  # 组写位开启（如 2775 / 2770 / 775 / 770）
  [[ "$mode" =~ ^[0-7]?[0-7][2367][0-7]$ ]]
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
        if ! command -v setfacl >/dev/null 2>&1; then
          _doctor_run_quiet _laravel_storage_group_write "$site_dir"
        fi
        doctor_record fixed "laravel_perms:${dom}" "Laravel storage / bootstrap/cache 可写权限 (${dom})" \
          "已自动补齐目录并修复 Web 可写权限"
      else
        doctor_record fail "laravel_perms:${dom}" "Laravel 运行目录权限不足 (${dom})" \
          "${site_dir}/storage 或 bootstrap/cache 缺失或无 Web 可写权限" \
          "deploy-site.sh doctor --domain=${dom} --fix"
      fi
      ;;
    pm2)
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
  done

  _doctor_check_webhook_runtime

  doctor_emit_summary "$scope"
}
