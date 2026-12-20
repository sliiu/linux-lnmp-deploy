# shellcheck shell=bash

site_caddy_file() {
  printf '%s/%s.caddy' "${CADDY_SITES:-${DATA_DIR}/caddy/sites}" "$1"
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
    [[ -n "$acc" ]] && printf '%s' "$acc" && return
  fi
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
  local cname="lnmp-php$(_php_ver_no_dot "$v")"
  container_ok "$cname" || die "未发现容器 ${cname}；请先在 init.sh「更新配置 → PHP 版本（额外，多版本共存）」加入 ${v} 并重建"
  printf '%s\n' "$v" > "$f"
  chmod 644 "$f" 2>/dev/null || true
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
  mkdir -p "${NGINX_CONF}"
  local f="${NGINX_CONF}/${domain}.sse-prefixes"
  if [[ -n "${SITE_SSE_PREFIXES}" ]]; then
    local norm
    norm=$(printf '%s' "$SITE_SSE_PREFIXES" | tr ',' ' ' | tr -s '[:space:]' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)
    printf '%s\n' "$norm" > "$f"
    fix_nginx_conf_d_file "$f"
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
  local domain="$1" sub="${2:-}" base="${WWW_ROOT}/${domain}"
  [[ -n "$sub" && -f "${base}/${sub}/_nginx_security.conf" ]] && { printf '%s' "${base}/${sub}/_nginx_security.conf"; return 0; }
  [[ -f "${base}/_nginx_security.conf" ]] && { printf '%s' "${base}/_nginx_security.conf"; return 0; }
  return 1
}

_write_frontend_security_snippet() {
  local domain="$1" sub="${2:-}" dest conf="" converted=""
  dest="$(site_security_file "$domain")"
  mkdir -p "$(dirname "$dest")"
  conf="$(_frontend_security_conf "$domain" "$sub")" || conf=""
  if [[ -n "$conf" ]]; then
    converted="$(_caddy_headers_from_nginx_security "$conf")" || converted=""
  fi
  if [[ -n "$converted" ]]; then
    printf '%s\n' "$converted" > "$dest"
    info "已 include _nginx_security.conf（${domain}）"
  else
    _caddy_security_headers > "$dest"
  fi
  chmod 644 "$dest" 2>/dev/null || true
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

_caddy_write_site() {
  local domain="$1" body="$2" headers="${3:-}"
  local dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  mkdir -p "$dir"
  local tls
  tls="$(_caddy_tls_block "$domain")"
  [[ -n "$headers" ]] || headers="$(_caddy_security_headers)"
  cat > "$(site_caddy_file "$domain")" <<CADDY
${domain} {
${tls}
${headers}
${body}
}
CADDY
  chmod 644 "$(site_caddy_file "$domain")" 2>/dev/null || true
  if declare -F _caddy_restore_webhook_proxy >/dev/null 2>&1; then
    _caddy_restore_webhook_proxy "$domain"
  fi
}

gen_caddy_laravel() {
  local domain="$1"
  local svc; svc="$(_php_service_for_site "$domain")"
  local body sse
  sse="$(_caddy_laravel_sse_handles "$domain" "$svc")"
  body="${sse}"$'\n'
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
  local u="${1:-}"
  u="${u#"${u%%[![:space:]]*}"}"
  u="${u%"${u##*[![:space:]]}"}"
  [[ -n "$u" ]] || return 1
  [[ "$u" != *://* ]] && u="http://${u}"
  case "$u" in
    http://*|https://*) ;;
    *) return 1 ;;
  esac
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
  _write_frontend_security_snippet "$domain" "$sub"
  local headers body
  headers=$(printf '\timport /etc/caddy/sites/%s.security' "$domain")
  body=$(cat <<CADDY
	root * ${root_path}
	encode zstd gzip
	try_files {path} {path}.html {path}/index.html /index.html
	file_server
	@html path /index.html
	header @html Cache-Control "no-cache"
	@assets path *.js *.css *.woff2 *.png *.jpg *.jpeg *.gif *.ico *.svg *.woff *.ttf *.eot
	header @assets Cache-Control "public, immutable"
CADDY
)
  _caddy_write_site "$domain" "$body" "$headers"
}

gen_nginx_frontend() { gen_caddy_frontend "$@"; }

effective_frontend_subdir() {
  local domain="$1"
  local site="${WWW_ROOT}/${domain}"
  local fe="${FRONTEND_ROOT:-}"
  [[ "$fe" = "." ]] && fe=""
  if [[ -n "$fe" ]]; then
    _validate_rel_subdir "$fe" || die "无效前端子目录: ${fe}"
    printf '%s\n' "$fe"
    return
  fi
  [[ -f "${site}/index.html" ]] && { printf '%s\n' ""; return; }
  local d
  for d in dist out .output/public build output; do
    [[ -f "${site}/${d}/index.html" ]] || continue
    printf '%s\n' "$d"
    return
  done
  if [[ -d "${site}/dist" ]]; then
    printf '%s\n' "dist"
    return
  fi
  printf '%s\n' ""
}
