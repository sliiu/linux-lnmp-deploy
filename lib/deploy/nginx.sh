# shellcheck shell=bash

site_caddy_file() {
  printf '%s/%s.caddy' "${CADDY_SITES:-${DATA_DIR}/caddy/sites}" "$1"
}

site_custom_caddy_dir() {
  printf '%s/custom' "${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
}

site_custom_caddy_file() {
  printf '%s/custom/%s.caddy' "${CADDY_SITES:-${DATA_DIR}/caddy/sites}" "$1"
}

_caddy_custom_import_line() {
  local domain="$1" cf
  cf="$(site_custom_caddy_file "$domain")"
  if [[ -f "$cf" && -s "$cf" ]]; then
    printf '\timport /etc/caddy/sites/custom/%s.caddy' "$domain"
  fi
}

_caddy_extract_inline_custom() {
  local src="$1"
  [[ -f "$src" ]] || return 0
  awk '
    /^[[:space:]]*#[[:space:]]*USER CUSTOM BEGIN([[:space:]]|$)/ {
      in_blk = 1
      buf = $0 ORS
      next
    }
    in_blk {
      buf = buf $0 ORS
      if ($0 ~ /^[[:space:]]*#[[:space:]]*USER CUSTOM END([[:space:]]|$)/) {
        printf "%s", buf
        buf = ""
        in_blk = 0
      }
    }
  ' "$src" 2>/dev/null || true
}

site_maintenance_file() {
  printf '%s/%s.maintenance' "$NGINX_CONF" "$1"
}

site_is_in_maintenance() {
  [[ -f "$(site_maintenance_file "$1")" ]]
}

_caddy_maintenance_webhook_path() {
  local conf="${1:-}" line
  if [[ -n "$conf" && -f "$conf" ]]; then
    line="$(awk '/^[[:space:]]*@deploy_site_webhook[[:space:]]+path[[:space:]]+/ { print $3; exit }' "$conf" 2>/dev/null || true)"
    if [[ -n "$line" ]]; then
      printf '%s' "${line%/}"
      return 0
    fi
  fi
  return 1
}

_caddy_maintenance_block() {
  local hook_path="${1:-}" has_hook=0
  if [[ -n "$hook_path" ]] && declare -F _webhook_validate_path >/dev/null 2>&1 && _webhook_validate_path "$hook_path"; then
    has_hook=1
  fi
  printf '\t# deploy-site maintenance BEGIN\n'
  printf '\t# 放行 @deploy_site_webhook 与 ACME HTTP-01 验证路径，其余请求返回 503 维护响应\n'
  printf '\t@lnmp_maint_json {\n'
  printf '\t\tnot path /.well-known/acme-challenge/*\n'
  if [[ "$has_hook" -eq 1 ]]; then
    printf '\t\tnot path %s %s/*\n' "$hook_path" "$hook_path"
  fi
  printf '\t\theader Accept *application/json*\n'
  printf '\t}\n'
  cat <<'CADDY'
	handle @lnmp_maint_json {
		header Retry-After "60"
		header Content-Type "application/json; charset=utf-8"
		respond `{"error":"Service Temporarily Unavailable","maintenance":true}` 503
	}
CADDY
  printf '\t@lnmp_maintenance {\n'
  printf '\t\tnot path /.well-known/acme-challenge/*\n'
  if [[ "$has_hook" -eq 1 ]]; then
    printf '\t\tnot path %s %s/*\n' "$hook_path" "$hook_path"
  fi
  printf '\t}\n'
  cat <<'CADDY'
	handle @lnmp_maintenance {
		header Retry-After "60"
		header Content-Type "text/html; charset=utf-8"
		respond `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>503 站点维护中</title><style>body{font-family:system-ui,-apple-system,sans-serif;background:#f8fafc;color:#0f172a;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0;padding:24px}main{max-width:460px;background:#fff;border:1px solid #e2e8f0;border-radius:12px;padding:32px;box-shadow:0 4px 16px rgba(15,23,42,.06);text-align:center}h1{font-size:20px;margin:0 0 12px}p{font-size:14px;line-height:1.6;color:#475569;margin:0}</style></head><body><main><h1>站点正在维护升级</h1><p>系统正在进行例行维护与版本升级，请稍后再试。</p></main></body></html>` 503
	}
	# deploy-site maintenance END
CADDY
}

_caddy_strip_maintenance() {
  local conf="$1" dir tmp
  [[ -f "$conf" ]] || return 0
  dir="$(dirname "$conf")"
  tmp="$(mktemp "${dir}/.$(basename "$conf").mstrip.XXXXXX")"
  awk '
    /# deploy-site maintenance BEGIN/ { skip = 1; next }
    /# deploy-site maintenance END/   { skip = 0; next }
    !skip { print }
  ' "$conf" > "$tmp"
  fix_nginx_conf_d_file "$tmp"
  mv "$tmp" "$conf"
  fix_nginx_conf_d_file "$conf"
}

_caddy_merge_maintenance() {
  local conf="$1"
  local dir stripped_tmp blk_file out_tmp hook_path="" has_wh_block=0
  [[ -f "$conf" ]] || return 1
  dir="$(dirname "$conf")"
  _ensure_shared_conf_dir "$dir"
  blk_file="$(mktemp "${dir}/.maint-blk.XXXXXX")"
  stripped_tmp="$(mktemp "${dir}/.maint-stripped.XXXXXX")"
  out_tmp="$(mktemp "${dir}/.$(basename "$conf").mmerge.XXXXXX")"
  awk '
    /# deploy-site maintenance BEGIN/ { skip = 1; next }
    /# deploy-site maintenance END/   { skip = 0; next }
    !skip { print }
  ' "$conf" > "$stripped_tmp"
  if grep -Fq "# deploy-site webhook-proxy END" "$stripped_tmp" 2>/dev/null; then
    has_wh_block=1
  fi
  hook_path="$(_caddy_maintenance_webhook_path "$stripped_tmp" || true)"
  _caddy_maintenance_block "$hook_path" > "$blk_file"
  if ! awk -v bf="$blk_file" -v after_wh="$has_wh_block" '
    BEGIN { inserted = 0 }
    after_wh == 1 && /# deploy-site webhook-proxy END/ && !inserted {
      print
      while ((getline bline < bf) > 0) {
        print bline
      }
      close(bf)
      inserted = 1
      next
    }
    after_wh == 0 && /^[^#{\n]+ \{[[:space:]]*$/ && !inserted {
      print
      while ((getline bline < bf) > 0) {
        print bline
      }
      close(bf)
      inserted = 1
      next
    }
    { print }
    END { if (!inserted) exit 1 }
  ' "$stripped_tmp" > "$out_tmp"; then
    rm -f "$blk_file" "$stripped_tmp" "$out_tmp"
    die "无法向 ${conf} 注入维护模式响应块（未找到合法的 Caddy 站点块起始行）"
  fi
  rm -f "$blk_file" "$stripped_tmp"
  fix_nginx_conf_d_file "$out_tmp"
  mv "$out_tmp" "$conf"
  fix_nginx_conf_d_file "$conf"
}

_caddy_restore_maintenance() {
  local domain="$1" conf
  [[ -n "$domain" ]] || return 0
  site_is_in_maintenance "$domain" || return 0
  conf="$(site_caddy_file "$domain")"
  [[ -f "$conf" ]] || return 0
  _caddy_merge_maintenance "$conf"
}

_laravel_sse_prefixes_resolve() {
  local domain="$1"
  local f="${NGINX_CONF}/${domain}.sse-prefixes"
  local line acc=""
  if [[ -f "$f" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [[ -z "$line" ]] && continue
      acc+="${line}"$'\n'
    done < "$f"
    [[ -n "$acc" ]] && {
      local _trimmed_sse
      _trimmed_sse="$(printf '%s' "$acc" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
      case "$_trimmed_sse" in
        -|none|off) return 0 ;;
      esac
      printf '%s' "$acc"
      return
    }
  fi
  local _env_sse
  _env_sse="$(printf '%s' "${LARAVEL_SSE_PREFIXES:-wave}" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  case "$_env_sse" in
    -|none|off) return 0 ;;
  esac
  printf '%s' "${LARAVEL_SSE_PREFIXES:-wave}"
}

_laravel_sse_escape_static_for_re() {
  local s="$1" out="" i c
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      .|\^|\$|\*|\+|\?|\(|\)|\{|\}|\||\[|\]|\\) out+="\\${c}" ;;
      *) out+="$c" ;;
    esac
  done
  printf '%s' "$out"
}

_laravel_sse_brace_path_to_regex() {
  local s="$1" out="" post inner
  [[ "$s" == /* ]] || s="/$s"
  s="${s#/}"
  while [[ "$s" == *'{'* ]]; do
    [[ "$s" == *'{'*'}'* ]] || return 1
    post="${s#*\{}"
    inner="${post%%\}*}"
    [[ -n "$inner" ]] || return 1
    [[ "$inner" == *'{'* ]] && return 1
    post="${post#"$inner"\}}"
    out+="$(_laravel_sse_escape_static_for_re "${s%%\{*}")"
    out+='[^/]+'
    s="$post"
  done
  out+="$(_laravel_sse_escape_static_for_re "$s")"
  printf '^/%s$' "$out"
}

_caddy_quote() {
  local v="$1"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}

_laravel_sse_caddy_matcher_body() {
  local tok="$1" rx prefix
  [[ "$tok" != *$'\n'* && "$tok" != *$'\r'* ]] || return 1
  if [[ "$tok" =~ ^~\*(.+)$ ]]; then
    rx="${BASH_REMATCH[1]}"
    [[ "$rx" != *'"'* && "$rx" != *'{'* && "$rx" != *'}'* ]] || return 1
    printf '\t\tpath_regexp %s\n' "$(_caddy_quote "(?i)${rx}")"
    return 0
  fi
  if [[ "$tok" =~ ^~(.+)$ ]]; then
    rx="${BASH_REMATCH[1]}"
    [[ "$rx" != *'"'* && "$rx" != *'{'* && "$rx" != *'}'* ]] || return 1
    printf '\t\tpath_regexp %s\n' "$(_caddy_quote "$rx")"
    return 0
  fi
  if [[ "$tok" == *'{'*'}'* ]]; then
    tok="${tok#/}"
    [[ "$tok" == /* ]] || tok="/$tok"
    rx="$(_laravel_sse_brace_path_to_regex "$tok")" || return 1
    printf '\t\tpath_regexp %s\n' "$(_caddy_quote "$rx")"
    return 0
  fi
  tok="${tok#/}"
  tok="${tok%/}"
  [[ -z "$tok" || "$tok" == '~' ]] && return 1
  [[ "$tok" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  prefix="/${tok}"
  printf '\t\tpath %s*\n' "$prefix"
}

_caddy_indent_block() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '\t%s\n' "$line"
  done <<< "$1"
}

_laravel_sse_tokens() {
  local raw="${1:-}" line tok seen=" "
  local -a parts
  [[ -z "$raw" ]] && raw="${LARAVEL_SSE_PREFIXES:-wave}"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue
    read -ra parts <<< "$(printf '%s' "$line" | tr ',' ' ')"
    for tok in "${parts[@]}"; do
      tok="${tok#"${tok%%[![:space:]]*}"}"
      tok="${tok%"${tok##*[![:space:]]}"}"
      [[ -z "$tok" ]] && continue
      case "${seen}" in *"|${tok}|"*) continue ;; esac
      seen+="|${tok}| "
      printf '%s\n' "$tok"
    done
  done < <(printf '%s\n' "$raw")
}

_caddy_laravel_app_handler() {
  local domain="$1" svc="$2" encode="${3:-1}"
  if [[ "$svc" = "php" ]]; then
    printf '\troot * %s/%s/public\n' "${CONTAINER_WWW}" "$domain"
    [[ "$encode" = "1" ]] && printf '\tencode zstd gzip\n'
    cat <<'CADDY'
	php_server {
		try_files {path} index.php
	}
	@static path *.js *.css *.png *.jpg *.jpeg *.gif *.ico *.svg *.woff *.woff2 *.ttf *.eot
	header @static Cache-Control "public, immutable"
CADDY
  else
    [[ "$encode" = "1" ]] && printf '\tencode zstd gzip\n'
    cat <<CADDY
	reverse_proxy ${svc}:8080 {
		flush_interval -1
		header_up Host {host}
		header_up X-Forwarded-Proto {scheme}
		header_up X-Forwarded-Host {host}
	}
CADDY
  fi
}

# SSE 路径关闭压缩并立即 flush，避免长连接被缓冲。
_caddy_laravel_sse_handles() {
  local domain="$1" svc="$2" raw tok idx=0 body
  raw="$(_laravel_sse_prefixes_resolve "$domain")"
  [[ -n "$raw" ]] || return 0
  while IFS= read -r tok || [[ -n "$tok" ]]; do
    [[ -z "$tok" ]] && continue
    body="$(_laravel_sse_caddy_matcher_body "$tok")" || continue
    printf '\t@lnmp_sse%d {\n' "$idx"
    printf '%s\n' "$body"
    printf '\t}\n'
    printf '\thandle @lnmp_sse%d {\n' "$idx"
    if [[ "$svc" = "php" ]]; then
      printf '\t\troot * %s/%s/public\n' "${CONTAINER_WWW}" "$domain"
      cat <<'CADDY'
		header Cache-Control "no-cache"
		header X-Accel-Buffering "no"
		php_server {
			try_files {path} index.php
		}
CADDY
    else
      cat <<CADDY
		header Cache-Control "no-cache"
		header X-Accel-Buffering "no"
		reverse_proxy ${svc}:8080 {
			flush_interval -1
			header_up Host {host}
			header_up X-Forwarded-Proto {scheme}
			header_up X-Forwarded-Host {host}
		}
CADDY
    fi
    printf '\t}\n'
    idx=$((idx + 1))
  done < <(_laravel_sse_tokens "$raw")
}

site_mercure_file() {
  printf '%s/%s.mercure' "$NGINX_CONF" "$1"
}

_mercure_read_kv() {
  local f="$1" key="$2" line
  [[ -f "$f" && -r "$f" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" == "${key}="* ]] || continue
    printf '%s' "${line#*=}"
    return 0
  done < "$f"
  return 1
}

_validate_mercure_cors_origins() {
  local raw="${1:-}" norm tok
  [[ -z "$raw" || "$raw" = "-" ]] && return 0
  [[ "$raw" != *$'\n'* && "$raw" != *$'\r'* ]] || return 1
  norm="$(printf '%s' "$raw" | tr ',' ' ')"
  local -a parts=()
  read -ra parts <<< "$norm"
  local _origin_re='^https?://[A-Za-z0-9._-]+(:([0-9]{1,5}))?$'
  for tok in ${parts[@]+"${parts[@]}"}; do
    [[ -n "$tok" ]] || continue
    [[ "$tok" =~ $_origin_re ]] || return 1
    if [[ -n "${BASH_REMATCH[2]:-}" ]]; then
      (( 10#${BASH_REMATCH[2]} >= 1 && 10#${BASH_REMATCH[2]} <= 65535 )) || return 1
    fi
  done
  return 0
}

_normalize_mercure_cors_origins() {
  local raw="${1:-}" norm tok seen=" " out=""
  [[ -z "$raw" || "$raw" = "-" ]] && return 0
  _validate_mercure_cors_origins "$raw" || return 1
  norm="$(printf '%s' "$raw" | tr ',' ' ')"
  local -a parts=()
  read -ra parts <<< "$norm"
  for tok in ${parts[@]+"${parts[@]}"}; do
    [[ -n "$tok" ]] || continue
    case "$seen" in *"|${tok}|"*) continue ;; esac
    seen+="|${tok}| "
    out="${out:+${out} }${tok}"
  done
  printf '%s' "$out"
}

_site_mercure_enabled() {
  local f v
  f="$(site_mercure_file "$1")"
  [[ -f "$f" ]] || return 1
  v="$(_mercure_read_kv "$f" enabled 2>/dev/null || true)"
  [[ "$v" = "1" ]]
}

_site_mercure_cors_origins() {
  local f raw=""
  f="$(site_mercure_file "$1")"
  [[ -f "$f" ]] || return 0
  raw="$(_mercure_read_kv "$f" cors_origins 2>/dev/null || true)"
  [[ -n "$raw" ]] || return 0
  _normalize_mercure_cors_origins "$raw" 2>/dev/null || true
}

_site_mercure_compat() {
  local f v=""
  f="$(site_mercure_file "$1")"
  if [[ -f "$f" ]]; then
    v="$(_mercure_read_kv "$f" compat 2>/dev/null || true)"
  fi
  if [[ "$v" =~ ^[1-9][0-9]?$ ]]; then
    printf '%s' "$v"
  else
    printf '8'
  fi
}

persist_site_mercure_config() {
  local domain="$1"
  [[ "${SITE_MERCURE_CLI:-0}" -eq 1 || "${SITE_MERCURE_CORS_CLI:-0}" -eq 1 || "${SITE_MERCURE_COMPAT_CLI:-0}" -eq 1 ]] || return 0
  local f was_enabled=0 cors="" compat="" content=""
  f="$(site_mercure_file "$domain")"
  _site_mercure_enabled "$domain" && was_enabled=1

  if [[ "${SITE_MERCURE_CLI:-0}" -eq 1 ]]; then
    case "${SITE_MERCURE:-}" in
      n)
        rm -f "$f" 2>/dev/null || true
        return 0
        ;;
      y) ;;
      *) die "无效 --mercure: ${SITE_MERCURE:-}（仅支持 y|n）" ;;
    esac
  fi

  if [[ "${SITE_MERCURE_CORS_CLI:-0}" -eq 1 ]]; then
    if [[ -z "${SITE_MERCURE_CORS:-}" || "${SITE_MERCURE_CORS}" = "-" ]]; then
      cors=""
    else
      cors="$(_normalize_mercure_cors_origins "$SITE_MERCURE_CORS")" \
        || die "无效 --mercure-cors: ${SITE_MERCURE_CORS}（须为 http(s)://host[:port]，逗号或空格分隔）"
    fi
  else
    cors="$(_site_mercure_cors_origins "$domain")"
  fi

  if [[ "${SITE_MERCURE_COMPAT_CLI:-0}" -eq 1 ]]; then
    if [[ -z "${SITE_MERCURE_COMPAT:-}" || "${SITE_MERCURE_COMPAT}" = "-" ]]; then
      compat="8"
    else
      [[ "${SITE_MERCURE_COMPAT}" =~ ^[1-9][0-9]?$ ]] \
        || die "无效 --mercure-compat: ${SITE_MERCURE_COMPAT}（须为 1..99 的正整数）"
      compat="${SITE_MERCURE_COMPAT}"
    fi
  else
    compat="$(_site_mercure_compat "$domain")"
  fi

  if [[ "${SITE_MERCURE_CLI:-0}" -ne 1 && "$was_enabled" -ne 1 ]]; then
    warn "站点 ${domain} 尚未启用 Mercure；如需启用请同时指定 --mercure=y"
    return 0
  fi

  _ensure_shared_conf_dir "${NGINX_CONF}"
  content="$(printf 'enabled=1\ncors_origins=%s\ncompat=%s' "$cors" "$compat")"
  _write_site_meta_atomic "$f" "$content" 664
}

_caddy_laravel_mercure_handle() {
  local domain="$1"
  _site_mercure_enabled "$domain" || return 0
  local compat cors
  compat="$(_site_mercure_compat "$domain")"
  cors="$(_site_mercure_cors_origins "$domain")"
  printf '\thandle /.well-known/mercure {\n'
  printf '\t\tmercure {\n'
  printf '\t\t\ttransport local\n'
  printf '\t\t\tprotocol_version_compatibility %s\n' "$compat"
  printf '\t\t\tpublisher_jwt {env.MERCURE_PUBLISHER_JWT_KEY} HS256\n'
  printf '\t\t\tsubscriber_jwt {env.MERCURE_SUBSCRIBER_JWT_KEY} HS256\n'
  if [[ -n "$cors" ]]; then
    printf '\t\t\tcors_origins %s\n' "$cors"
  fi
  printf '\t\t}\n'
  printf '\t}\n'
}

_caddy_reverse_proxy_body() {
  local upstream="$1" max_size="${2:-110MB}" with_host="${3:-1}"
  cat <<CADDY
	request_body {
		max_size ${max_size}
	}
	reverse_proxy ${upstream} {
		flush_interval -1
CADDY
  if [[ "$with_host" = "1" ]]; then
    printf '\t\theader_up Host {host}\n'
  fi
  cat <<'CADDY'
		header_up X-Real-IP {remote_host}
		header_up X-Forwarded-For {remote_host}
		header_up X-Forwarded-Proto {scheme}
	}
CADDY
}

apply_site_php_version_cli() {
  local domain="$1"
  [[ "${SITE_PHP_VERSION_CLI:-0}" -ne 1 ]] && return 0
  mkdir -p "${NGINX_CONF}"
  local f; f="$(site_php_version_file "$domain")"
  local v="${SITE_PHP_VERSION// /}"
  if [[ -z "$v" || "$v" = "-" ]]; then
    rm -f "$f" 2>/dev/null || true
    info "站点 ${domain} PHP 版本：清除 → 走默认 lnmp-php"
    return 0
  fi
  [[ "$v" =~ ^[0-9]+\.[0-9]+$ ]] || die "无效 --php-version: $v（应为 8.2 / 8.3）"
  _php_franken_ok "$v" || die "FrankenPHP 仅支持 PHP 8.2–8.5（当前: ${v}）"
  local _default_ver; _default_ver="$(_default_php_ver)"
  if [[ -n "$_default_ver" && "$v" = "$_default_ver" ]]; then
    rm -f "$f" 2>/dev/null || true
    container_ok "lnmp-php" || die "默认 lnmp-php 未运行"
    info "站点 ${domain} PHP 版本：${v}（=默认）→ 使用 lnmp-php"
    return 0
  fi
  local cname
  cname="lnmp-php$(_php_ver_no_dot "$v")"
  container_ok "$cname" || die "未发现容器 ${cname}；请先在 init.sh「更新配置 → PHP 版本（额外，多版本共存）」加入 ${v} 并重建"
  _write_site_meta_atomic "$f" "$v" 664
  info "站点 ${domain} PHP 版本：${v} → ${cname}"
}

ensure_site_php_container() {
  local domain="$1" v cname
  v="$(_php_ver_for_site "$domain")"
  cname="$(_php_container_for_site "$domain")"
  if container_ok "$cname"; then return 0; fi
  if [[ -z "$v" ]]; then
    die "${cname} 未运行；请先执行 init.sh 部署 LNMP"
  fi
  local _default_ver; _default_ver="$(_default_php_ver)"
  if [[ -n "$_default_ver" && "$v" = "$_default_ver" ]]; then
    warn "站点 ${domain} 声明 PHP ${v} = 当前默认；清理 .php-version 改用 lnmp-php"
    rm -f "$(site_php_version_file "$domain")" 2>/dev/null || true
    container_ok "lnmp-php" || die "lnmp-php 未运行"
    return 0
  fi
  die "站点 ${domain} 声明 PHP ${v} 但容器 ${cname} 未运行；请检查 init.sh EXTRA_PHP_VERSIONS 与 docker compose"
}

apply_site_sse_prefixes_cli() {
  local domain="$1"
  [[ "${SITE_SSE_PREFIXES_CLI:-0}" -ne 1 ]] && return 0
  _ensure_shared_conf_dir "${NGINX_CONF}"
  local f="${NGINX_CONF}/${domain}.sse-prefixes"
  if [[ -n "${SITE_SSE_PREFIXES}" ]]; then
    local norm
    norm=$(printf '%s' "$SITE_SSE_PREFIXES" | tr ',' ' ' | tr -s '[:space:]' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)
    _write_site_meta_atomic "$f" "$norm" 664
  else
    rm -f "$f"
  fi
}

interactive_sse_prefixes_maybe_for_update() {
  local domain="$1"
  [[ "${YES:-0}" -eq 1 ]] && return 0
  [[ "${SITE_SSE_PREFIXES_CLI:-0}" -eq 1 ]] && return 0

  local f="${NGINX_CONF}/${domain}.sse-prefixes"
  local cur_resolved cur_one src
  if [[ -f "$f" ]]; then
    src="站点文件"
  else
    src="全局 LARAVEL_SSE_PREFIXES"
  fi
  cur_resolved=$(_laravel_sse_prefixes_resolve "$domain")
  cur_one=$(printf '%s' "$cur_resolved" | tr '\n' ' ' | tr -s '[:space:]' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)
  echo ""
  info "SSE 来源:${src}  当前规则: ${cur_one:-<空>}（写入 Caddy：匹配路径关闭压缩并立即 flush；改用 --sse-prefixes）"
}

site_security_file() {
  printf '%s/%s.security' "${CADDY_SITES:-${DATA_DIR}/caddy/sites}" "$1"
}

_frontend_security_conf() {
  local domain="$1" sub="${2:-}"
  local base="${WWW_ROOT}/${domain}"
  [[ -n "$sub" && -f "${base}/${sub}/_nginx_security.conf" ]] && { printf '%s' "${base}/${sub}/_nginx_security.conf"; return 0; }
  [[ -f "${base}/_nginx_security.conf" ]] && { printf '%s' "${base}/_nginx_security.conf"; return 0; }
  return 1
}

_write_frontend_security_snippet() {
  local domain="$1" sub="${2:-}" dest conf="" converted="" content=""
  dest="$(site_security_file "$domain")"
  conf="$(_frontend_security_conf "$domain" "$sub")" || conf=""
  if [[ -n "$conf" ]]; then
    converted="$(_caddy_headers_from_nginx_security "$conf")" || converted=""
  fi
  if [[ -n "$converted" ]]; then
    content="$converted"
    info "已 include _nginx_security.conf（${domain}）"
  else
    content="$(_caddy_security_headers)"
  fi
  _write_site_meta_atomic "$dest" "$content" 664
}

_caddy_headers_from_nginx_security() {
  local conf="$1"
  [[ -f "$conf" ]] || return 1
  command -v python3 &>/dev/null || return 1
  python3 - "$conf" <<'PY' 2>/dev/null
import re, sys
path = sys.argv[1]
order = ["X-Frame-Options", "X-Content-Type-Options", "Referrer-Policy"]
vals = {
    "X-Frame-Options": "SAMEORIGIN",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "strict-origin-when-cross-origin",
}
pat = re.compile(
    r"""^\s*add_header\s+(\S+)\s+("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s;]+)(?:\s+always)?\s*;?\s*$""",
    re.I,
)
with open(path, encoding="utf-8") as f:
    for raw in f:
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        m = pat.match(s)
        if not m:
            continue
        name, val = m.group(1), m.group(2)
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        if name not in order:
            order.append(name)
        vals[name] = val
def q(v):
    if re.search(r"""[\s"'{}]""", v):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return v
for n in order:
    print(f"\theader {n} {q(vals[n])}")
PY
}

_caddy_security_headers() {
  cat <<'CADDY'
	header X-Frame-Options SAMEORIGIN
	header X-Content-Type-Options nosniff
	header Referrer-Policy strict-origin-when-cross-origin
CADDY
}

_caddy_tls_block() {
  local domain="$1"
  local modef="${NGINX_CONF}/${domain}.tls-mode"
  local mode=""
  [[ -f "$modef" ]] && mode="$(head -n1 "$modef" | tr -d '[:space:]' || true)"
  if [[ "$mode" = "file" ]]; then
    ensure_placeholder_cert "$domain"
    printf '\ttls /ssl/%s/fullchain.cer /ssl/%s/%s.key\n' "$domain" "$domain" "$domain"
  elif [[ "${SSL_STAGING:-0}" = "1" ]]; then
    printf '\ttls {\n\t\tca https://acme-staging-v02.api.letsencrypt.org/directory\n\t}\n'
  fi
}

_CADDY_BAK_DOMAIN=""
_CADDY_BAK_FILE=""
_CADDY_BAK_HAD_ORIG=0
_CADDY_SEC_BAK_FILE=""
_CADDY_SEC_HAD_ORIG=0

_caddy_backup_commit() {
  [[ -n "${_CADDY_BAK_FILE:-}" ]] && rm -f "$_CADDY_BAK_FILE"
  [[ -n "${_CADDY_SEC_BAK_FILE:-}" ]] && rm -f "$_CADDY_SEC_BAK_FILE"
  _CADDY_BAK_DOMAIN=""
  _CADDY_BAK_FILE=""
  _CADDY_BAK_HAD_ORIG=0
  _CADDY_SEC_BAK_FILE=""
  _CADDY_SEC_HAD_ORIG=0
}

_caddy_backup_begin() {
  local domain="$1" dir cf sf
  [[ -n "$domain" ]] || return 0
  [[ "${_CADDY_BAK_DOMAIN:-}" = "$domain" ]] && return 0
  _caddy_backup_commit
  dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  _ensure_shared_conf_dir "$dir"
  _CADDY_BAK_DOMAIN="$domain"
  cf="$(site_caddy_file "$domain")"
  sf="$(site_security_file "$domain")"
  if [[ -f "$cf" ]]; then
    _CADDY_BAK_FILE="$(mktemp "${dir}/.${domain}.caddy.bak.XXXXXX")"
    cp -p "$cf" "$_CADDY_BAK_FILE" 2>/dev/null || cp "$cf" "$_CADDY_BAK_FILE"
    _CADDY_BAK_HAD_ORIG=1
  else
    _CADDY_BAK_HAD_ORIG=0
  fi
  if [[ -f "$sf" ]]; then
    _CADDY_SEC_BAK_FILE="$(mktemp "${dir}/.${domain}.sec.bak.XXXXXX")"
    cp -p "$sf" "$_CADDY_SEC_BAK_FILE" 2>/dev/null || cp "$sf" "$_CADDY_SEC_BAK_FILE"
    _CADDY_SEC_HAD_ORIG=1
  else
    _CADDY_SEC_HAD_ORIG=0
  fi
}

_caddy_backup_rollback() {
  local domain="$1" cf sf
  if [[ "${_CADDY_BAK_DOMAIN:-}" = "$domain" ]]; then
    cf="$(site_caddy_file "$domain")"
    sf="$(site_security_file "$domain")"
    if [[ "${_CADDY_BAK_HAD_ORIG:-0}" -eq 1 && -n "${_CADDY_BAK_FILE:-}" && -f "$_CADDY_BAK_FILE" ]]; then
      mv "$_CADDY_BAK_FILE" "$cf"
      fix_nginx_conf_d_file "$cf"
      _CADDY_BAK_FILE=""
    else
      rm -f "$cf" "${_CADDY_BAK_FILE:-}"
      _CADDY_BAK_FILE=""
    fi
    if [[ "${_CADDY_SEC_HAD_ORIG:-0}" -eq 1 && -n "${_CADDY_SEC_BAK_FILE:-}" && -f "$_CADDY_SEC_BAK_FILE" ]]; then
      mv "$_CADDY_SEC_BAK_FILE" "$sf"
      fix_nginx_conf_d_file "$sf"
      _CADDY_SEC_BAK_FILE=""
    else
      rm -f "$sf" "${_CADDY_SEC_BAK_FILE:-}"
      _CADDY_SEC_BAK_FILE=""
    fi
  fi
  _caddy_backup_commit
}

_caddy_validate_and_reload_or_die() {
  local domain="$1"
  wait_container_running "$(_web_container)" 45
  if ! caddy_validate; then
    _caddy_backup_rollback "$domain"
    die "Caddy 配置校验失败，已回滚站点 ${domain} 的 Caddy 配置"
  fi
  _caddy_backup_commit
  caddy_reload || die "Caddy reload 失败（${domain}）"
}

_caddy_validate_and_reload_soft() {
  local domain="$1" msg="${2:-Caddy 已 reload}" c
  c="$(_web_container)"
  if _docker_name_running "$c"; then
    if ! caddy_validate "$c"; then
      _caddy_backup_rollback "$domain"
      die "Caddy 配置校验失败，已回滚站点 ${domain} 的 Caddy 配置"
    fi
    _caddy_backup_commit
    caddy_reload "$c" && ok "$msg" || die "Caddy reload 失败（${domain}）"
  else
    _caddy_backup_commit
  fi
}

_caddy_write_site() {
  local domain="$1" body="$2" headers="${3:-}"
  local dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}" tmp dest custom_imp="" inline_blk=""
  _caddy_backup_begin "$domain"
  _ensure_shared_conf_dir "$dir"
  local tls
  tls="$(_caddy_tls_block "$domain")"
  [[ -n "$headers" ]] || headers="$(_caddy_security_headers)"
  dest="$(site_caddy_file "$domain")"
  custom_imp="$(_caddy_custom_import_line "$domain")"
  if [[ -f "$dest" ]]; then
    inline_blk="$(_caddy_extract_inline_custom "$dest")"
  fi
  if [[ -z "$inline_blk" && "${_CADDY_BAK_DOMAIN:-}" = "$domain" && "${_CADDY_BAK_HAD_ORIG:-0}" -eq 1 && -n "${_CADDY_BAK_FILE:-}" && -f "$_CADDY_BAK_FILE" ]]; then
    inline_blk="$(_caddy_extract_inline_custom "$_CADDY_BAK_FILE")"
  fi
  tmp="$(mktemp "${dir}/.${domain}.caddy.tmp.XXXXXX")"
  {
    printf '%s {\n' "$domain"
    printf '%s\n' "$tls"
    printf '%s\n' "$headers"
    [[ -n "$custom_imp" ]] && printf '%s\n' "$custom_imp"
    [[ -n "$inline_blk" ]] && printf '%s\n' "$inline_blk"
    printf '%s\n' "$body"
    printf '}\n'
  } > "$tmp"
  fix_nginx_conf_d_file "$tmp"
  mv "$tmp" "$dest"
  fix_nginx_conf_d_file "$dest"
  if declare -F _caddy_restore_webhook_proxy >/dev/null 2>&1; then
    _caddy_restore_webhook_proxy "$domain"
  fi
  if declare -F _caddy_restore_maintenance >/dev/null 2>&1; then
    _caddy_restore_maintenance "$domain"
  fi
}

gen_caddy_laravel() {
  local domain="$1"
  local svc; svc="$(_php_service_for_site "$domain")"
  local body="" sse mercure_blk
  sse="$(_caddy_laravel_sse_handles "$domain" "$svc")"
  mercure_blk="$(_caddy_laravel_mercure_handle "$domain")"
  [[ -n "$sse" ]] && body+="${sse}"$'\n'
  [[ -n "$mercure_blk" ]] && body+="${mercure_blk}"$'\n'
  body+="	handle {"$'\n'
  body+="$(_caddy_indent_block "$(_caddy_laravel_app_handler "$domain" "$svc" 1)")"$'\n'
  body+=$'\t}\n'
  body+=$(cat <<'CADDY'
	request_body {
		max_size 64MB
	}
CADDY
)
  _caddy_write_site "$domain" "$body"
}

gen_nginx_laravel() { gen_caddy_laravel "$@"; }

gen_caddy_pm2() {
  local domain="$1" port="${2:-}"
  [[ -n "$port" ]] || port="$(pm2_port_for_site "$domain" || true)"
  [[ "$port" =~ ^[0-9]+$ ]] || die "gen_caddy_pm2: 无效端口（${domain}）"
  local upstream_host
  upstream_host="$(_docker_host_gateway)"
  local body
  body="$(_caddy_reverse_proxy_body "${upstream_host}:${port}" "110MB" 1)"
  _caddy_write_site "$domain" "$body"
}

gen_nginx_pm2() { gen_caddy_pm2 "$@"; }

gen_caddy_spring() {
  local domain="$1" port="${2:-}" cname
  [[ -n "$port" ]] || port="$(spring_listen_port "$domain")"
  [[ "$port" =~ ^[0-9]+$ ]] || die "gen_caddy_spring: 无效端口（${domain}）"
  cname="$(spring_container_name "$domain")"
  local body
  body="$(_caddy_reverse_proxy_body "${cname}:${port}" "110MB" 1)"
  _caddy_write_site "$domain" "$body"
}

gen_nginx_spring() { gen_caddy_spring "$@"; }

_normalize_proxy_pass() {
  local u="${1:-}" rest hostport path="" host port=""
  u="${u#"${u%%[![:space:]]*}"}"
  u="${u%"${u##*[![:space:]]}"}"
  [[ -n "$u" ]] || return 1
  if [[ "$u" == *[[:space:]]* || "$u" == *$'\n'* || "$u" == *$'\r'* \
    || "$u" == *'"'* || "$u" == *"'"* || "$u" == *'`'* || "$u" == *'$'* \
    || "$u" == *';'* || "$u" == *'{'* || "$u" == *'}'* || "$u" == *'#'* || "$u" == *'\'* ]]; then
    return 1
  fi
  [[ "$u" != *://* ]] && u="http://${u}"
  case "$u" in
    http://*|https://*) ;;
    *) return 1 ;;
  esac
  rest="${u#*://}"
  [[ -n "$rest" ]] || return 1
  if [[ "$rest" == */* ]]; then
    hostport="${rest%%/*}"
    path="/${rest#*/}"
  else
    hostport="$rest"
  fi
  [[ -n "$hostport" ]] || return 1
  if [[ "$hostport" == \[* ]]; then
    if [[ "$hostport" =~ ^\[([0-9A-Fa-f:]+)\](:([0-9]+))?$ ]]; then
      port="${BASH_REMATCH[3]:-}"
    else
      return 1
    fi
  else
    if [[ "$hostport" =~ ^([A-Za-z0-9._-]+)(:([0-9]+))?$ ]]; then
      host="${BASH_REMATCH[1]}"
      port="${BASH_REMATCH[3]:-}"
      [[ "$host" != *..* && "$host" != .* && "$host" != -* ]] || return 1
    else
      return 1
    fi
  fi
  if [[ -n "$port" ]]; then
    _validate_port "$port" || return 1
  fi
  if [[ -n "$path" ]]; then
    local _path_re='^/[A-Za-z0-9._~:/?@!$&()*+,=%-]*$'
    [[ "$path" =~ $_path_re ]] || return 1
  fi
  printf '%s' "$u"
}

_proxy_pass_for_caddy() {
  local u="$1" scheme rest hostport path host port
  scheme="${u%%://*}"
  rest="${u#*://}"
  if [[ "$rest" == */* ]]; then
    hostport="${rest%%/*}"
    path="/${rest#*/}"
  else
    hostport="$rest"
    path=""
  fi
  if [[ "$hostport" == \[* ]]; then
    printf '%s' "$u"
    return 0
  fi
  host="${hostport%%:*}"
  if [[ "$hostport" == *:* ]]; then
    port="${hostport#*:}"
  else
    port=""
  fi
  if [[ "$host" = "127.0.0.1" || "$host" = "localhost" ]]; then
    host="$(_docker_host_gateway)"
  fi
  if [[ -n "$port" ]]; then
    printf '%s://%s:%s%s' "$scheme" "$host" "$port" "$path"
  else
    printf '%s://%s%s' "$scheme" "$host" "$path"
  fi
}

gen_caddy_proxy() {
  local domain="$1" raw="${2:-}" nginx_url
  [[ -n "$raw" ]] || raw="$(proxy_pass_for_site "$domain")"
  raw="$(_normalize_proxy_pass "$raw")" || die "gen_caddy_proxy: 无效上游（${domain}）"
  nginx_url="$(_proxy_pass_for_caddy "$raw")"
  local body
  body="$(_caddy_reverse_proxy_body "${nginx_url}" "100MB" 0)"
  _caddy_write_site "$domain" "$body"
}

gen_nginx_proxy() { gen_caddy_proxy "$@"; }

gen_caddy_frontend() {
  local domain="$1" sub="$2"
  local root_path="${CONTAINER_WWW}/${domain}"
  [[ -n "$sub" ]] && root_path="${CONTAINER_WWW}/${domain}/${sub}"
  _caddy_backup_begin "$domain"
  _write_frontend_security_snippet "$domain" "$sub"
  local headers body
  headers=$(printf '\timport /etc/caddy/sites/%s.security' "$domain")
  body=$(cat <<CADDY
	handle {
		root * ${root_path}
		encode zstd gzip
		# 拦截隐藏敏感路径（.git / .env* / 其他点文件），放行 ACME HTTP-01 的 /.well-known/*
		@lnmp_hidden {
			path /.git /.git/* /.env /.env.* */.*
			not path /.well-known/*
		}
		respond @lnmp_hidden 404
		try_files {path} {path}.html {path}/index.html /index.html
		file_server
		@html path /index.html
		header @html Cache-Control "no-cache"
		@assets path *.js *.css *.woff2 *.png *.jpg *.jpeg *.gif *.ico *.svg *.woff *.ttf *.eot
		header @assets Cache-Control "public, immutable"
	}
CADDY
)
  _caddy_write_site "$domain" "$body" "$headers"
}

gen_nginx_frontend() { gen_caddy_frontend "$@"; }

site_frontend_root_file() {
  printf '%s/%s.frontend-root' "$NGINX_CONF" "$1"
}

_extract_frontend_subdir_from_caddy() {
  local domain="$1" cf root_val="" pfx cand=""
  cf="$(site_caddy_file "$domain" 2>/dev/null || true)"
  [[ -n "$cf" && -f "$cf" ]] || return 1
  root_val="$(awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*root[[:space:]]+\*[[:space:]]+/ {
      sub(/^[[:space:]]*root[[:space:]]+\*[[:space:]]+/, "", $0)
      sub(/[[:space:]]*#.*/, "", $0)
      sub(/[[:space:]]+$/, "", $0)
      print $0
      exit
    }
  ' "$cf" 2>/dev/null || true)"
  root_val="${root_val#\"}"
  root_val="${root_val%\"}"
  root_val="${root_val%/}"
  [[ -n "$root_val" ]] || return 1
  for pfx in "${CONTAINER_WWW}/${domain}" "${WWW_ROOT}/${domain}"; do
    pfx="${pfx%/}"
    if [[ "$root_val" = "$pfx" ]]; then
      printf '.'
      return 0
    elif [[ "$root_val" == "${pfx}/"* ]]; then
      cand="${root_val#"${pfx}/"}"
      cand="${cand%/}"
      if [[ -n "$cand" ]] && _validate_rel_subdir "$cand"; then
        printf '%s' "$cand"
        return 0
      fi
    fi
  done
  return 1
}

apply_site_frontend_root_cli() {
  local domain="$1" f fe="${FRONTEND_ROOT:-}"
  f="$(site_frontend_root_file "$domain")"
  if [[ "${FRONTEND_ROOT_CLI:-0}" -ne 1 && -z "$fe" ]]; then
    return 0
  fi
  if [[ -z "$fe" || "$fe" = "-" ]]; then
    rm -f "$f" 2>/dev/null || true
    return 0
  fi
  if [[ "$fe" = "." ]]; then
    _write_site_meta_atomic "$f" "." 664
    return 0
  fi
  fe="${fe%/}"
  _validate_rel_subdir "$fe" || die "无效前端子目录: ${fe}"
  _write_site_meta_atomic "$f" "$fe" 664
}

effective_frontend_subdir() {
  local domain="$1"
  local site="${WWW_ROOT}/${domain}"
  local fe="${FRONTEND_ROOT:-}" f saved="" csub=""
  if [[ "${FRONTEND_ROOT_CLI:-0}" -eq 1 ]]; then
    if [[ "$fe" = "." ]]; then
      printf '%s\n' ""
      return
    elif [[ -n "$fe" && "$fe" != "-" ]]; then
      fe="${fe%/}"
      _validate_rel_subdir "$fe" || die "无效前端子目录: ${fe}"
      printf '%s\n' "$fe"
      return
    fi
  elif [[ -n "$fe" ]]; then
    if [[ "$fe" = "." ]]; then
      printf '%s\n' ""
      return
    fi
    fe="${fe%/}"
    _validate_rel_subdir "$fe" || die "无效前端子目录: ${fe}"
    printf '%s\n' "$fe"
    return
  fi
  if [[ "${FRONTEND_ROOT_CLI:-0}" -ne 1 ]]; then
    f="$(site_frontend_root_file "$domain")"
    if [[ -f "$f" ]]; then
      saved="$(head -n1 "$f" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      if [[ "$saved" = "." ]]; then
        printf '%s\n' ""
        return
      elif [[ -n "$saved" ]] && _validate_rel_subdir "$saved"; then
        printf '%s\n' "${saved%/}"
        return
      fi
    fi
  fi
  [[ -f "${site}/index.html" ]] && { printf '%s\n' ""; return; }
  local d
  for d in dist out .output/public build output; do
    [[ -f "${site}/${d}/index.html" ]] || continue
    printf '%s\n' "$d"
    return
  done
  csub="$(_extract_frontend_subdir_from_caddy "$domain" 2>/dev/null || true)"
  if [[ -n "$csub" && "$csub" != "." && -d "${site}/${csub}" ]]; then
    printf '%s\n' "$csub"
    return
  fi
  if [[ -d "${site}/dist" ]]; then
    printf '%s\n' "dist"
    return
  fi
  printf '%s\n' ""
}

site_frontend_build_file() {
  printf '%s/%s.frontend-build' "$NGINX_CONF" "$1"
}

site_frontend_build_cmd_file() {
  printf '%s/%s.frontend-build-cmd' "$NGINX_CONF" "$1"
}

apply_site_frontend_build_cli() {
  local domain="$1" bf cf
  bf="$(site_frontend_build_file "$domain")"
  cf="$(site_frontend_build_cmd_file "$domain")"
  if [[ "${FRONTEND_BUILD_CLI:-0}" -eq 1 || -n "${FRONTEND_BUILD:-}" ]]; then
    if [[ -z "${FRONTEND_BUILD:-}" || "${FRONTEND_BUILD}" = "-" ]]; then
      rm -f "$bf" 2>/dev/null || true
    else
      case "${FRONTEND_BUILD}" in
        y|n) _write_site_meta_atomic "$bf" "${FRONTEND_BUILD}" 664 ;;
        *) die "无效 --frontend-build: ${FRONTEND_BUILD}（y|n）" ;;
      esac
    fi
  fi
  if [[ "${FRONTEND_BUILD_CMD_CLI:-0}" -eq 1 ]]; then
    if [[ -z "${FRONTEND_BUILD_CMD:-}" || "${FRONTEND_BUILD_CMD}" = "-" ]]; then
      rm -f "$cf" 2>/dev/null || true
    else
      _pm2_cmd_ok "${FRONTEND_BUILD_CMD}" || die "无效 --frontend-build-cmd"
      _write_site_meta_atomic "$cf" "${FRONTEND_BUILD_CMD}" 664
    fi
  fi
}

effective_frontend_build() {
  local domain="$1" f v
  if [[ "${FRONTEND_BUILD_CLI:-0}" -eq 1 || -n "${FRONTEND_BUILD:-}" ]]; then
    case "${FRONTEND_BUILD:-}" in
      y|n) printf '%s' "$FRONTEND_BUILD"; return 0 ;;
    esac
  fi
  f="$(site_frontend_build_file "$domain")"
  if [[ -f "$f" ]]; then
    v="$(head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true)"
    case "$v" in
      y|n) printf '%s' "$v"; return 0 ;;
    esac
  fi
  printf 'n'
}

effective_frontend_build_cmd() {
  local domain="$1" f v
  if [[ "${FRONTEND_BUILD_CMD_CLI:-0}" -eq 1 ]]; then
    v="${FRONTEND_BUILD_CMD:-}"
    [[ "$v" = "-" ]] && v=""
    printf '%s' "$v"
    return 0
  fi
  f="$(site_frontend_build_cmd_file "$domain")"
  if [[ -f "$f" ]]; then
    v="$(head -n1 "$f" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
    [[ "$v" = "-" ]] && v=""
    printf '%s' "$v"
    return 0
  fi
  printf ''
}

run_frontend_build_if_enabled() {
  local domain="$1"
  local site_dir="${WWW_ROOT}/${domain}" build_flag custom_cmd pm node_v
  build_flag="$(effective_frontend_build "$domain")"
  [[ "$build_flag" = "y" ]] || return 0
  [[ -d "$site_dir" ]] || die "前端站点目录不存在: ${site_dir}"
  node_v="$(devops_bash_c 'node -v' 2>/dev/null || true)"
  if [[ -z "$node_v" ]] && declare -F _ensure_or_auto_install_component >/dev/null 2>&1; then
    _ensure_or_auto_install_component "node" "前端服务端构建需要 Node 运行时（用户 ${DEVOPS_USER}）" || true
    node_v="$(devops_bash_c 'node -v' 2>/dev/null || true)"
  fi
  [[ -n "$node_v" ]] || die "前端服务端构建需要 Node 运行时（用户 ${DEVOPS_USER}）；请先执行 init.sh install node"
  custom_cmd="$(effective_frontend_build_cmd "$domain")"
  if [[ -f "${site_dir}/package.json" ]]; then
    pm="$(_pm2_detect_pkg_manager "$site_dir")" || die "无法检测前端包管理器"
    info "前端构建依赖安装 (${pm})..."
    case "$pm" in
      pnpm) _pm2_run_as_devops "$site_dir" "pnpm install --frozen-lockfile || pnpm install" ;;
      yarn) _pm2_run_as_devops "$site_dir" "yarn install --frozen-lockfile || yarn install" ;;
      npm)  _pm2_run_as_devops "$site_dir" "npm ci || npm install" ;;
    esac
  fi
  if [[ -n "$custom_cmd" ]]; then
    _pm2_cmd_ok "$custom_cmd" || die "无效前端构建命令: ${custom_cmd}"
    info "执行前端自定义构建: ${custom_cmd}..."
    _pm2_run_as_devops "$site_dir" "$custom_cmd"
    ok "前端自定义构建完成"
  else
    [[ -f "${site_dir}/package.json" ]] || die "前端站点启用了服务端构建，但缺少 ${site_dir}/package.json 且未指定 --frontend-build-cmd"
    grep -q '"build"' "${site_dir}/package.json" 2>/dev/null \
      || die "前端 ${site_dir}/package.json 缺少 scripts.build，请添加 build 脚本或指定 --frontend-build-cmd"
    pm="$(_pm2_detect_pkg_manager "$site_dir")"
    info "执行前端构建 (${pm} run build)..."
    _pm2_run_as_devops "$site_dir" "${pm} run build"
    ok "前端构建完成"
  fi
}
