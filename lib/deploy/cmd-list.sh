# shellcheck shell=bash

# 仅保留 3 位状态码（避免终端/旧 curl 异常拼接）
_status_http_code_normalize() {
  local c="${1:-}"
  c="${c//[^0-9]/}"
  [[ ${#c} -ge 3 ]] && printf '%s' "${c:0:3}" || printf '000'
}

# Laravel 11+ 用 /up 探活；老 Laravel 与前端用 /；可由调用方传入 path 覆盖
_status_http_code() {
  local host="$1" use_https="$2" site_type="${3:-frontend}" probe_path="${4:-}"
  local path raw=""
  if [[ -n "$probe_path" ]]; then
    path="$probe_path"
  else
    path="/"; [[ "$site_type" = "laravel" ]] && path="/up"
  fi
  if [[ "$use_https" = 1 ]]; then
    raw=$(curl -sk -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time "${_STATUS_HTTP_MAX:-25}" \
      --resolve "${host}:443:127.0.0.1" \
      "https://${host}${path}" 2>/dev/null) || raw=""
    _status_http_code_normalize "${raw:-000}"
  else
    raw=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time "${_STATUS_HTTP_MAX:-25}" \
      --resolve "${host}:80:127.0.0.1" \
      "http://${host}${path}" 2>/dev/null) || raw=""
    _status_http_code_normalize "${raw:-000}"
  fi
}

_status_laravel_fpm_tail_hints() {
  local dom="$1" c
  echo ""
  info "本站相关容器日志:"
  c="$(_web_container)"
  docker logs --tail 20 "$c" 2>&1 | grep -F "${dom}" | tail -n 20 | sed 's/^/  /' || true
}

_status_print_hints() {
  local d="$1" code_http="$2" code_https="$3" site_type="$4" fe_sub="$5"
  local issues=()
  container_ok "$(_web_container)" || issues+=("$(_web_container) 未运行，本机 80/443 无服务")
  if [[ "$site_type" = "laravel" ]]; then
    local _spc; _spc="$(_php_container_for_site "$d")"
    container_ok "$_spc" || issues+=("${_spc} 未运行，Laravel 将出现 502")
  fi
  local _cf; _cf="$(site_caddy_file "$d")"
  [[ ! -f "$_cf" && ! -f "${NGINX_CONF}/${d}.conf" ]] && issues+=("无 Caddy 配置 ${_cf}，请求可能落到默认站点")
  [[ "$code_http" = "000" ]] && issues+=("HTTP 无响应：检查 docker 端口映射、本机防火墙、阿里云安全组是否放行 80")
  [[ "$code_https" = "000" ]] && container_ok "$(_web_container)" && [[ "$site_type" = "laravel" ]] \
    && issues+=("HTTPS 无响应或超时：Laravel 探测为 GET /up（已放宽至 25s）；另查 storage/logs/laravel.log、MySQL/Redis")
  [[ "$code_https" = "000" ]] && container_ok "$(_web_container)" && [[ "$site_type" != "laravel" ]] \
    && issues+=("HTTPS 无响应：检查 443 与 Caddy 自动 HTTPS / tls 文件")
  [[ "$code_https" = "502" ]] && [[ "$site_type" = "laravel" ]] && issues+=("502：多为 FrankenPHP 异常，查看 docker logs $(_web_container)")
  [[ "$code_https" = "502" ]] && [[ "$site_type" = "pm2" ]] && issues+=("502：多为 PM2 进程未运行或端口不匹配，检查 pm2 status 与 ${NGINX_CONF}/${d}.pm2-port")
  [[ "$code_https" = "502" ]] && [[ "$site_type" = "spring" ]] && issues+=("502：多为 Spring 容器未运行或端口不匹配。查看: docker logs $(spring_container_name "$d")")
  [[ "$code_https" = "502" ]] && [[ "$site_type" = "proxy" ]] && issues+=("502：上游不可达，检查 ${NGINX_CONF}/${d}.proxy-pass 与目标服务")
  [[ "$code_https" = "404" ]] && [[ "$site_type" = "frontend" ]] && issues+=("404：确认构建产物在 ${WWW_ROOT}/${d}${fe_sub:+/}${fe_sub} 且含 index.html")
  [[ "$code_https" = "404" ]] && [[ "$site_type" = "laravel" ]] && issues+=("404：确认 ${WWW_ROOT}/${d}/public 存在且含 index.php")
  if [[ ${#issues[@]} -gt 0 ]]; then
    echo ""
    info "可能原因（按项排查）:"
    local x
    for x in "${issues[@]+"${issues[@]}"}"; do
      echo "    - $x"
    done
  fi
}

_status_tls_mode() {
  local dom="$1" mode="" cf
  local modef="${NGINX_CONF}/${dom}.tls-mode"
  [[ -f "$modef" ]] && mode="$(head -n1 "$modef" | tr -d '[:space:]' || true)"
  case "$mode" in
    file|auto) printf '%s' "$mode"; return 0 ;;
  esac
  cf="$(site_caddy_file "$dom" 2>/dev/null || true)"
  if [[ -n "$cf" && -f "$cf" ]] && grep -Eq '^[[:space:]]*tls[[:space:]]+/ssl/' "$cf"; then
    printf 'file'
  else
    printf 'auto'
  fi
}

_status_presented_pem() {
  local dom="$1" raw pem="" line in_cert=0
  if command -v timeout &>/dev/null; then
    raw="$(timeout 5 openssl s_client -connect 127.0.0.1:443 -servername "$dom" </dev/null 2>/dev/null || true)"
  else
    raw="$(openssl s_client -connect 127.0.0.1:443 -servername "$dom" </dev/null 2>/dev/null || true)"
  fi
  while IFS= read -r line; do
    if [[ "$line" = *"BEGIN CERTIFICATE"* ]]; then
      in_cert=1
    fi
    if [[ "$in_cert" -eq 1 ]]; then
      pem+="${line}"$'\n'
    fi
    if [[ "$line" = *"END CERTIFICATE"* ]]; then
      break
    fi
  done <<< "$raw"
  [[ -n "$pem" ]] || return 1
  printf '%s' "$pem"
}

_status_presented_notafter() {
  local pem
  pem="$(_status_presented_pem "$1")" || return 1
  printf '%s\n' "$pem" | openssl x509 -noout -enddate 2>/dev/null | sed 's/^notAfter=//' || true
}

_list_ssl_label() {
  local name="$1" mode cert pem subj
  mode="$(_status_tls_mode "$name")"
  if [[ "$mode" = "auto" ]] && command -v openssl >/dev/null 2>&1; then
    pem="$(_status_presented_pem "$name" || true)"
    if [[ -n "$pem" ]]; then
      subj="$(printf '%s\n' "$pem" | openssl x509 -noout -subject 2>/dev/null || true)"
      if [[ -n "$subj" && "$subj" != *[Pp]laceholder* ]]; then
        printf '有'
        return 0
      fi
    fi
  fi
  cert="${SSL_DIR}/${name}/fullchain.cer"
  if [[ -f "$cert" ]]; then
    subj="$(openssl x509 -in "$cert" -noout -subject 2>/dev/null || true)"
    if [[ "$subj" =~ CN[[:space:]]*=[[:space:]]*[Pp]laceholder ]]; then
      printf '占位'
    else
      printf '有'
    fi
    return 0
  fi
  printf '无'
}

_status_report_notafter() {
  local label="$1" notafter="$2" recover="$3"
  local enddate_epoch now_epoch days_left
  [[ -n "$notafter" ]] || { warn "无法解析证书到期时间: ${label}"; return 0; }
  enddate_epoch="$(date -d "$notafter" +%s 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$notafter" +%s 2>/dev/null || echo 0)"
  now_epoch="$(date +%s)"
  if [[ "$enddate_epoch" -gt 0 && "$now_epoch" -gt "$enddate_epoch" ]]; then
    warn "✗ 证书已过期: ${label}，notAfter=${notafter}。恢复: ${recover}"
    status_exit_code=1
  elif [[ "$enddate_epoch" -gt 0 ]]; then
    days_left=$(( (enddate_epoch - now_epoch) / 86400 ))
    if [[ "$days_left" -le 7 ]]; then
      warn "证书将在 ${days_left} 天后过期: ${label}，notAfter=${notafter}。建议续期: ${recover}"
      [[ "$days_left" -le 2 ]] && status_exit_code=1
    else
      info "${label} notAfter=${notafter}（${days_left} 天后过期）"
    fi
  else
    info "${label} notAfter=${notafter}"
  fi
}

cmd_status() {
  local status_exit_code=0
  
  if [[ "${STATUS_ALL:-0}" -ne 1 && -z "${DOMAIN:-}" ]]; then
    local -a _doms=()
    while IFS= read -r d; do _doms+=("$d"); done < <(_list_deployed_domains)
    if [[ ${#_doms[@]} -eq 0 ]]; then
      STATUS_ALL=1
    else
      local _items=("全部站点（简略概览）" "${_doms[@]}")
      local _i; menu_select "选择要查看状态的站点" "${_items[@]}"
      _i=$MENU_SELECT_RESULT
      if [[ "$_i" -eq 0 ]]; then
        STATUS_ALL=1; DOMAIN=""
      else
        DOMAIN="${_doms[$((_i - 1))]}"
      fi
    fi
  fi
  [[ "${STATUS_ALL:-0}" -ne 1 && -z "$DOMAIN" ]] && STATUS_ALL=1
  [[ "${STATUS_ALL:-0}" -eq 1 || -z "${DOMAIN:-}" ]] || require_domain "$DOMAIN"
  if [[ "${STATUS_ALL:-0}" -eq 1 ]]; then
    _STATUS_HTTP_MAX=8
  else
    _STATUS_HTTP_MAX=25
  fi

  echo ""
  hr; info "运行环境（Docker）"; echo ""
  local c _st
  local _stack=(lnmp-caddy lnmp-php lnmp-redis lnmp-mysql lnmp-postgres)
  while IFS= read -r c; do
    [[ -z "$c" || "$c" = "lnmp-php" ]] && continue
    _stack+=("$c")
  done < <(_iter_php_containers)
  for c in "${_stack[@]}"; do
    if container_ok "$c"; then
      _st=$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null || echo "?")
      ok "${c}: ${_st}"
    else
      warn "${c}: 未运行"
    fi
  done

  if ! container_ok "$(_web_container)"; then
    echo ""
    warn "$(_web_container) 未运行，无法在本机 curl 检测站点；请先启动 LNMP 栈"
    echo ""
    return 0
  fi

  echo ""
  info "Caddy 配置校验:"
  caddy_validate 2>&1 | sed 's/^/  /' || true

  local _domains=()
  if [[ "${STATUS_ALL:-0}" -eq 1 ]]; then
    while IFS= read -r bn; do
      [[ -n "$bn" ]] && _domains+=("$bn")
    done < <(_list_deployed_domains)
    [[ ${#_domains[@]} -eq 0 ]] && { menu_fail "未发现站点配置" || return 0; }
  else
    _domains=("$DOMAIN")
  fi

  local _status_probe_dir=""
  if [[ "${STATUS_ALL:-0}" -eq 1 ]]; then
    local _pd _pp _st
    _status_probe_dir="$(mktemp -d)"
    for _pd in "${_domains[@]}"; do
      _st="$(_site_type_for_domain "$_pd")"
      _pp="$(_status_probe_path_for_site "$_pd" "$_st")"
      (
        printf '%s' "$(_status_http_code "$_pd" 0 "$_st" "$_pp")" > "${_status_probe_dir}/${_pd}.http"
        printf '%s' "$(_status_http_code "$_pd" 1 "$_st" "$_pp")" > "${_status_probe_dir}/${_pd}.https"
      ) &
    done
    wait
  fi

  local dom
  for dom in "${_domains[@]}"; do
    echo ""
    hr; info "站点: ${dom}"; echo ""

    local site_dir="${WWW_ROOT}/${dom}"
    local site_type fe_sub="" doc_host code_http code_https
    site_type="$(_site_type_for_domain "$dom")"
    if [[ "$site_type" = "frontend" ]]; then
      fe_sub=$(effective_frontend_subdir "$dom")
      doc_host="${site_dir}${fe_sub:+/}${fe_sub}"
    else
      doc_host="${site_dir}/public"
    fi

    if [[ -f "$(site_caddy_file "$dom")" ]]; then
      ok "Caddy 配置: $(site_caddy_file "$dom")"
    elif [[ -f "${NGINX_CONF}/${dom}.conf" ]]; then
      warn "仍为旧 Nginx 配置: ${NGINX_CONF}/${dom}.conf（请 update 该站以生成 Caddyfile）"
    else
      warn "缺少 Caddy 配置: $(site_caddy_file "$dom")"
    fi

    if [[ -d "$site_dir" ]]; then
      ok "代码目录: ${site_dir}（类型: ${site_type}）"
    else
      warn "代码目录不存在: ${site_dir}"
    fi

    if [[ "$site_type" = "laravel" ]]; then
      [[ -f "${site_dir}/public/index.php" ]] && ok "Laravel public/index.php 存在" || warn "缺少 public/index.php"
    elif [[ "$site_type" = "pm2" ]]; then
      [[ -f "${site_dir}/package.json" ]] && ok "Node package.json 存在" || warn "缺少 package.json"
      local _pport _papp _pm2_status
      _pport="$(pm2_port_for_site "$dom" 2>/dev/null || echo '?')"
      _papp="$(pm2_app_name "$dom")"
      info "PM2 应用: ${_papp}  端口: ${_pport}"
      if devops_bash_c "pm2 describe '${_papp}' &>/dev/null"; then
        _pm2_status="$(_pm2_get_app_status "$_papp" || true)"
        if [[ "$_pm2_status" = "online" ]]; then
          ok "PM2 进程在线（状态: ${_pm2_status}）"
          devops_bash_c "pm2 describe '${_papp}' 2>/dev/null" | sed -n '1,12p' | sed 's/^/  /' || true
        elif [[ -n "$_pm2_status" ]]; then
          warn "✗ PM2 进程异常（状态: ${_pm2_status}）。恢复: su - ${DEVOPS_USER} -c 'pm2 restart ${_papp}' 或: $0 update --domain=${dom}"
          status_exit_code=1
        else
          warn "✗ PM2 进程状态未知（jq/python3 缺失？）。检查: su - ${DEVOPS_USER} -c 'pm2 status'"
          status_exit_code=1
        fi
      else
        warn "✗ PM2 进程未运行（${_papp}）。恢复: su - ${DEVOPS_USER} -c 'cd ${site_dir} && pm2 start <启动命令>' 或: $0 update --domain=${dom}"
        status_exit_code=1
      fi
    elif [[ "$site_type" = "proxy" ]]; then
      info "反代上游: $(proxy_pass_for_site "$dom")"
    elif [[ "$site_type" = "webhook" ]]; then
      _webhook_load_listener_env 2>/dev/null || true
      info "独立 Webhook 反代域名（路径: ${WEBHOOK_PATH:-/hooks} → 端口 ${WEBHOOK_PORT:-9080}）"
    elif [[ "$site_type" = "spring" ]]; then
      local _sport _scname _sactive _sjar
      _sport="$(spring_listen_port "$dom")"
      _scname="$(spring_container_name "$dom")"
      _sjar="$(spring_jar_for_site "$dom" 2>/dev/null || echo '?')"
      info "Spring 容器: ${_scname}  端口: ${_sport}（容器内）  jar: ${_sjar}"
      _sactive="$(spring_container_state "$dom")"
      if [[ "$_sactive" = "running" ]]; then
        ok "Spring 容器运行中（${_sactive}）"
      else
        warn "✗ Spring 容器未运行（${_sactive}）。查看: docker logs ${_scname}"
        status_exit_code=1
      fi
    else
      [[ -f "${doc_host}/index.html" ]] && ok "前端 index.html: ${doc_host}/index.html" || warn "缺少 index.html（文档根: ${doc_host}）"
    fi

    local tls_mode cert notafter recover
    tls_mode="$(_status_tls_mode "$dom")"
    if [[ "$tls_mode" = "file" ]]; then
      cert="${SSL_DIR}/${dom}/fullchain.cer"
      recover="$0 ssl --domain=${dom} --force-ssl"
      if [[ -f "$cert" ]] && command -v openssl &>/dev/null; then
        notafter="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | sed 's/^notAfter=//' || true)"
        _status_report_notafter "$cert" "$notafter" "$recover"
      elif [[ -f "$cert" ]]; then
        ok "证书文件存在: ${cert}"
      else
        warn "未找到证书: ${cert}"
      fi
    elif command -v openssl &>/dev/null; then
      notafter="$(_status_presented_notafter "$dom" || true)"
      recover="docker restart $(_web_container)"
      if [[ -n "$notafter" ]]; then
        _status_report_notafter "Caddy 自动 HTTPS ${dom}" "$notafter" "$recover"
      else
        warn "无法读取 Caddy 当前证书: ${dom}"
      fi
    else
      info "Caddy 自动 HTTPS（未安装 openssl，跳过证书到期检查）"
    fi

    local _probe_path
    _probe_path="$(_status_probe_path_for_site "$dom" "$site_type")"
    if [[ "${STATUS_ALL:-0}" -eq 1 && -n "${_status_probe_dir}" && -f "${_status_probe_dir}/${dom}.http" ]]; then
      code_http="$(cat "${_status_probe_dir}/${dom}.http")"
      code_https="$(cat "${_status_probe_dir}/${dom}.https")"
    else
      code_http=$(_status_http_code "$dom" 0 "$site_type" "$_probe_path")
      code_https=$(_status_http_code "$dom" 1 "$site_type" "$_probe_path")
    fi
    info "本机探测（127.0.0.1 + --resolve，路径: ${_probe_path}） HTTP=${code_http}  HTTPS=${code_https}"
    [[ "$code_http" =~ ^(301|302|307|308|200)$ ]] || [[ "$code_http" = "000" ]] || warn "HTTP 状态非预期（常见为 301 跳转 HTTPS）"
    if [[ "$code_https" =~ ^(200|301|302|304)$ ]]; then
      :
    else
      warn "HTTPS 状态异常: ${code_https}"
      status_exit_code=1
    fi

    if [[ "${STATUS_ALL:-0}" -ne 1 ]] && [[ "$site_type" = "laravel" ]] \
      && { [[ "$code_https" = "000" ]] || [[ "$code_https" = "502" ]] || [[ "$code_https" = "504" ]]; }; then
      _status_laravel_fpm_tail_hints "$dom"
    fi

    if container_ok "$(_web_container)" && [[ "$site_type" != "proxy" && "$site_type" != "webhook" && "$site_type" != "pm2" && "$site_type" != "spring" ]]; then
      echo ""
      info "容器内可读性:"
      if [[ "$site_type" = "laravel" ]]; then
        docker exec "$(_web_container)" sh -c "test -r '${CONTAINER_WWW}/${dom}/public/index.php'" 2>/dev/null && ok "可读 public/index.php" || warn "不可读 public/index.php（权限/属主，可执行: $0 update --domain=${dom}）"
      else
        docker exec "$(_web_container)" sh -c "test -r '${CONTAINER_WWW}/${dom}${fe_sub:+/}${fe_sub}/index.html'" 2>/dev/null && ok "可读 index.html" || warn "不可读 index.html（文档根同上，可 update 修复权限）"
      fi
    fi

    if [[ "$site_type" = "laravel" ]]; then
      local _scn _sver
      _scn="$(_php_container_for_site "$dom")"
      _sver="$(_php_ver_for_site "$dom")"
      if container_ok "$_scn"; then
        echo ""
        info "Laravel / PHP（容器: ${_scn}${_sver:+，版本声明 ${_sver}}）:"
        if docker exec -u "$(id -u "${DEVOPS_USER}")":"$(id -g "${DEVOPS_USER}")" -w "${CONTAINER_WWW}/${dom}" "$_scn" php artisan --version &>/dev/null; then
          docker exec -u "$(id -u "${DEVOPS_USER}")":"$(id -g "${DEVOPS_USER}")" -w "${CONTAINER_WWW}/${dom}" "$_scn" php artisan --version 2>&1 | sed 's/^/  /' || warn "artisan 版本输出失败"
        else
          warn "artisan 执行失败（依赖、.env、权限等，查看完整错误请手动: docker exec -u ... ${_scn} ... php artisan --version）"
        fi
      else
        warn "${_scn} 未运行（站点声明 PHP ${_sver:-默认}）"
      fi
    fi

    if [[ "${STATUS_ALL:-0}" -ne 1 ]]; then
      echo ""
      info "$(_web_container) 最近日志:"
      docker logs --tail 25 "$(_web_container)" 2>&1 | sed 's/^/  /' || warn "无法读取容器日志"
    fi

    if [[ "${STATUS_ALL:-0}" -ne 1 ]]; then
      _status_print_hints "$dom" "$code_http" "$code_https" "$site_type" "$fe_sub"
    fi
  done
  [[ -n "${_status_probe_dir}" ]] && rm -rf "$_status_probe_dir"

  if [[ "${STATUS_ALL:-0}" -eq 1 ]]; then
    echo ""
    info "单站详细诊断与「可能原因」说明请执行: $0 status --domain=<域名>"
  fi
  echo ""
  
  if [[ "$status_exit_code" -ne 0 ]]; then
    if interactive_tty_ok; then
      warn "状态检查发现问题（见上方 ✗ 标记），需要人工修复"
      return 1
    else
      die "状态检查失败（见上方 ✗ 标记）：证书过期、PM2 进程未运行或 Spring 容器未运行"
    fi
  fi
}

# ═══════════════════════════════════════════════
#  子命令: list
# ═══════════════════════════════════════════════
cmd_list() {
  echo ""
  hr; info "已部署站点"; hr; echo ""

  local found=0 name
  local _cr_all
  _cr_all=$(_devops_crontab -l 2>/dev/null || true)
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    found=1
    local type="unknown" status="无代码"
    local site_dir="${WWW_ROOT}/${name}"

    type="$(_site_type_for_domain "$name")"
    [[ "$type" = "frontend" && ! -d "${site_dir}" ]] && type="unknown"

    if [[ "$type" = "proxy" ]]; then
      status="已部署"
    elif [[ "$type" = "webhook" ]]; then
      status="监听反代"
    elif [[ -d "${site_dir}/.git" ]] || [[ -f "${site_dir}/artisan" ]] \
      || { [[ -d "${site_dir}" ]] && [[ -n "$(ls -A "${site_dir}" 2>/dev/null)" ]]; }; then
      status="已部署"
    fi

    local ssl
    ssl="$(_list_ssl_label "$name")"

    local cron="无"
    if _cron_text_has_site "$_cr_all" "$name" "${WWW_ROOT}/${name}/storage/logs/cron.log" "${CONTAINER_WWW}/${name}/artisan"; then
      cron="有"
    fi

    local php_v="default" _vv lv_v="-" pm2_p="-"
    _vv="$(_php_ver_for_site "$name")"
    [[ -n "$_vv" ]] && php_v="$_vv"
    if [[ "$type" = "laravel" ]]; then
      local _lvv; _lvv="$(_laravel_min_for_site "$name")"
      [[ -n "$_lvv" ]] && lv_v="$_lvv"
    elif [[ "$type" = "pm2" ]]; then
      pm2_p="$(pm2_port_for_site "$name" 2>/dev/null || echo '-')"
      lv_v="-"
      php_v="-"
    elif [[ "$type" = "spring" ]]; then
      lv_v="-"
      php_v="-"
    elif [[ "$type" = "proxy" ]]; then
      lv_v="-"
      php_v="-"
    fi
    if [[ "$type" = "pm2" ]]; then
      printf "  %-30s 类型:%-10s 端口:%-6s 状态:%-8s SSL:%-4s Cron:%-4s\n" \
        "$name" "$type" "$pm2_p" "$status" "$ssl" "$cron"
    elif [[ "$type" = "spring" ]]; then
      local spring_p spring_state
      spring_p="$(spring_listen_port "$name")"
      spring_state="$(spring_container_state "$name")"
      printf "  %-30s 类型:%-10s 端口:%-6s 容器:%-10s 状态:%-8s SSL:%-4s\n" \
        "$name" "$type" "$spring_p" "$spring_state" "$status" "$ssl"
    elif [[ "$type" = "proxy" ]]; then
      printf "  %-30s 类型:%-10s 上游:%-40s 状态:%-8s SSL:%-4s\n" \
        "$name" "$type" "$(proxy_pass_for_site "$name")" "$status" "$ssl"
    elif [[ "$type" = "webhook" ]]; then
      _webhook_load_listener_env 2>/dev/null || true
      printf "  %-30s 类型:%-10s 路径:%-40s 状态:%-8s SSL:%-4s\n" \
        "$name" "$type" "${WEBHOOK_PATH:-/hooks}" "$status" "$ssl"
    else
      printf "  %-30s 类型:%-10s Laravel:%-6s PHP:%-8s 状态:%-8s SSL:%-4s Cron:%-4s\n" \
        "$name" "$type" "$lv_v" "$php_v" "$status" "$ssl" "$cron"
    fi
  done < <(_list_deployed_domains)

  [[ $found -eq 0 ]] && info "暂无站点"
  echo ""
}

