# shellcheck shell=bash

WEBHOOK_DIR="${DATA_DIR}/webhook"
WEBHOOK_HISTORY_DIR="${DATA_DIR}/deploy-history"
WEBHOOK_LISTENER_ENV="${WEBHOOK_DIR}/listener.env"
WEBHOOK_SYSTEMD_UNIT="/etc/systemd/system/lnmp-deploy-webhook.service"

site_webhook_file() { printf '%s/%s.webhook' "$NGINX_CONF" "$1"; }

# 静态站点 + webhook release：产物直接解压到站点根，不用 dist/子目录
frontend_release_webhook_site() {
  local domain="$1" mode
  [[ -f "$(site_webhook_file "$domain")" ]] || return 1
  mode="$(_webhook_read_kv "$(site_webhook_file "$domain")" mode)" || return 1
  [[ "$mode" = "release" ]]
}

_adding_frontend_release_webhook() {
  [[ "${SITE_TYPE:-}" = "frontend" && "${WEBHOOK_MODE:-}" = "release" && "${WEBHOOK_ENABLE:-0}" -eq 1 ]]
}

_adding_pm2_release_webhook() {
  [[ "${SITE_TYPE:-}" = "pm2" && "${WEBHOOK_MODE:-}" = "release" && "${WEBHOOK_ENABLE:-0}" -eq 1 ]]
}

_adding_webhook_release_site() {
  _adding_frontend_release_webhook || _adding_pm2_release_webhook
}

_webhook_history_file() { printf '%s/%s/history.tsv' "$WEBHOOK_HISTORY_DIR" "$1"; }
_webhook_lock_file()    { printf '%s/%s/.deploy.lock' "$WEBHOOK_HISTORY_DIR" "$1"; }
_webhook_flock_file()   { printf '%s/%s/.deploy.flock' "$WEBHOOK_HISTORY_DIR" "$1"; }
_webhook_delivery_dir() { printf '%s/deliveries' "$WEBHOOK_DIR"; }
_webhook_incoming_dir() { printf '%s/incoming' "$WEBHOOK_DIR"; }

_webhook_realpath() {
  local p="$1"
  if command -v realpath >/dev/null 2>&1; then
    realpath "$p"
  elif readlink -f "$p" >/dev/null 2>&1; then
    readlink -f "$p"
  else
    python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$p"
  fi
}

_webhook_incoming_file_ok() {
  local f="$1" dir real incoming expected
  [[ -n "$f" && -f "$f" && ! -L "$f" ]] || return 1
  incoming="$(_webhook_incoming_dir)"
  [[ -d "$incoming" && ! -L "$incoming" && ! -L "${WEBHOOK_DIR}" ]] || return 1
  dir="$(_webhook_realpath "$incoming")" || return 1
  expected="$(_webhook_realpath "${DATA_DIR}")/webhook/incoming" || return 1
  [[ "$dir" = "$expected" ]] || return 1
  real="$(_webhook_realpath "$f")" || return 1
  case "$real" in
    "$dir"/*) return 0 ;;
  esac
  return 1
}

_webhook_assert_incoming_file() {
  _webhook_incoming_file_ok "$1" || die "webhook 文件必须位于 $(_webhook_incoming_dir)"
}

_webhook_handle_tmp_dir() {
  printf '%s/handle-tmp' "$WEBHOOK_DIR"
}

_webhook_snapshot_incoming() {
  local src="$1" dest_dir incoming
  _webhook_assert_incoming_file "$src"
  dest_dir="$(_webhook_handle_tmp_dir)"
  incoming="$(_webhook_incoming_dir)"
  mkdir -p "$dest_dir"
  chmod 700 "$dest_dir"
  python3 - "$src" "$incoming" "$dest_dir" <<'PY'
import os, stat, sys, tempfile
src, incoming, dest_dir = sys.argv[1], sys.argv[2], sys.argv[3]
name = os.path.basename(src)
if name in ("", ".", "..") or "/" in name:
    raise SystemExit(1)
dir_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
file_flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
dirfd = os.open(incoming, dir_flags)
try:
    fd = os.open(name, file_flags, dir_fd=dirfd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise SystemExit(1)
        out = tempfile.NamedTemporaryFile(delete=False, dir=dest_dir, prefix="handle-")
        with os.fdopen(fd, "rb") as inf, open(out.name, "wb") as ouf:
            fd = None
            while True:
                chunk = inf.read(65536)
                if not chunk:
                    break
                ouf.write(chunk)
        os.chmod(out.name, 0o600)
        print(out.name)
    finally:
        if fd is not None:
            os.close(fd)
finally:
    os.close(dirfd)
PY
}

WEBHOOK_MAX_BODY_BYTES="${WEBHOOK_MAX_BODY_BYTES:-5242880}"
WEBHOOK_LOCK_WAIT="${WEBHOOK_LOCK_WAIT:-1800}"
_WEBHOOK_LOCK_FD=""
_WEBHOOK_LOCK_DOMAIN=""

_webhook_secret_prefix() {
  local s="${1:-}"
  printf '%s' "${s:0:8}"
}

# 收集站点 webhook secret：CLI --webhook-secret 优先；更新时保留原值；否则交互输入（必填）
_webhook_collect_secret() {
  local old_secret="${1:-}"
  [[ -n "${WEBHOOK_SECRET:-}" ]] && return 0
  if [[ -n "$old_secret" ]]; then
    WEBHOOK_SECRET="$old_secret"
    return 0
  fi
  while [[ -z "${WEBHOOK_SECRET:-}" ]]; do
    prompt_secret "Webhook Secret（GitHub/Gitee 回调校验，必填）"
    WEBHOOK_SECRET="$PROMPT_RESULT"
    if [[ -z "$WEBHOOK_SECRET" ]]; then
      interactive_tty_ok || die "Webhook Secret 不能为空（请指定 --webhook-secret 或在本机终端交互运行）"
      warn "Webhook Secret 不能为空"
    fi
  done
}

_webhook_resolve_ssh_alias_host() {
  local alias_host="$1" cfg="" home=""
  [[ -n "$alias_host" ]] || return 1
  if [[ -n "${WEBHOOK_SSH_CONFIG:-}" && -r "${WEBHOOK_SSH_CONFIG}" ]]; then
    cfg="${WEBHOOK_SSH_CONFIG}"
  elif declare -F _devops_home >/dev/null 2>&1 && home="$(_devops_home 2>/dev/null)" && [[ -r "${home}/.ssh/config" ]]; then
    cfg="${home}/.ssh/config"
  fi
  [[ -n "$cfg" && -r "$cfg" ]] || return 1
  awk -v want="$alias_host" '
    BEGIN { hit = 0 }
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    tolower($1) == "host" {
      hit = 0
      for (i = 2; i <= NF; i++) {
        if (tolower($i) == tolower(want)) { hit = 1; break }
      }
      next
    }
    hit && tolower($1) == "hostname" && NF >= 2 {
      print tolower($2)
      exit
    }
  ' "$cfg" 2>/dev/null || true
}

# 统一为 provider:namespace/repo（小写 host/path，支持 ssh://、多级子组路径与 SSH Host 别名）
_webhook_normalize_repo() {
  local raw="${1:-}" host="" path="" provider="" resolved=""
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  while [[ "$raw" == */ ]]; do raw="${raw%/}"; done
  raw="${raw%.git}"
  while [[ "$raw" == */ ]]; do raw="${raw%/}"; done
  if [[ "$raw" =~ ^ssh://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
    host="${BASH_REMATCH[2]}"
    path="${BASH_REMATCH[4]}"
  elif [[ "$raw" =~ ^https?://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
    host="${BASH_REMATCH[2]}"
    path="${BASH_REMATCH[4]}"
  elif [[ "$raw" =~ ^[A-Za-z0-9._-]+@([^:]+):(.+)$ ]]; then
    host="${BASH_REMATCH[1]}"
    path="${BASH_REMATCH[2]}"
  elif [[ "$raw" != *:* && "$raw" =~ ^([^/]+/.+)$ ]]; then
    host="github.com"
    path="${raw}"
  else
    printf '%s' "$raw"
    return 0
  fi
  host="${host#www.}"
  host="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
  resolved="$(_webhook_resolve_ssh_alias_host "$host" || true)"
  if [[ -n "$resolved" ]]; then
    host="${resolved#www.}"
  fi
  while [[ "$path" == /* ]]; do path="${path#/}"; done
  while [[ "$path" == */ ]]; do path="${path%/}"; done
  path="${path%.git}"
  while [[ "$path" == *"//"* ]]; do path="${path//\/\///}"; done
  path="$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')"
  [[ "$path" == */* ]] || { printf '%s' "$raw"; return 0; }
  case "$host" in
    github.com) provider=github ;;
    gitee.com)  provider=gitee ;;
    *) provider="${host:-unknown}" ;;
  esac
  printf '%s:%s' "$provider" "$path"
}

# 可比对的 namespace/repo（忽略 provider 前缀）
_webhook_repo_slug() {
  local norm
  norm="$(_webhook_normalize_repo "$1")"
  [[ "$norm" =~ ^[^:]+:(.+)$ ]] && { printf '%s' "${BASH_REMATCH[1]}"; return 0; }
  printf '%s' "$norm"
}

_webhook_known_git_provider() {
  case "${1:-}" in
    github|gitee) return 0 ;;
    *) return 1 ;;
  esac
}

_webhook_provider_family() {
  local p="${1:-}"
  p="$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')"
  case "$p" in
    github|github[-_.]*|*[-_.]github) printf 'github' ;;
    gitee|gitee[-_.]*|*[-_.]gitee)    printf 'gitee' ;;
    *.*)                              printf '%s' "$p" ;;
    "")                               printf 'unknown' ;;
    *)                                printf 'alias' ;;
  esac
}

# payload_norm 已是 provider:namespace/repo。站点 git_repo 可用 github-backend / gitee-api 或通用 SSH 别名。
_webhook_normalized_repo_matches() {
  local site_norm="$1" payload_norm="$2"
  local site_prov payload_prov site_fam payload_fam slug
  [[ -n "$site_norm" && -n "$payload_norm" ]] || return 1
  [[ "$site_norm" = "$payload_norm" ]] && return 0
  slug="${site_norm#*:}"
  [[ "$slug" = "${payload_norm#*:}" && "$slug" == */* ]] || return 1
  site_prov="${site_norm%%:*}"
  payload_prov="${payload_norm%%:*}"
  site_fam="$(_webhook_provider_family "$site_prov")"
  payload_fam="$(_webhook_provider_family "$payload_prov")"
  if [[ "$site_fam" = "$payload_fam" && "$site_fam" != "unknown" && "$site_fam" != "alias" ]]; then
    return 0
  fi
  if [[ "$site_fam" = "alias" ]] && _webhook_known_git_provider "$payload_fam"; then
    return 0
  fi
  if [[ "$payload_fam" = "alias" ]] && _webhook_known_git_provider "$site_fam"; then
    return 0
  fi
  return 1
}

_webhook_read_kv() {
  local file="$1" key="$2" line k v
  [[ -f "$file" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; v="${line#*=}"
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    v="${v%$'\r'}"
    [[ "$k" = "$key" ]] && { printf '%s' "$(_webhook_unquote_env_value "$v")"; return 0; }
  done < "$file"
  return 1
}

# 1=增量覆盖；0=全量（下载完成后清空站点再写入）
_webhook_normalize_incremental() {
  case "${1,,}" in
    1|y|yes|true|on) printf '1' ;;
    *) printf '0' ;;
  esac
}

_webhook_site_incremental() {
  local wf="$1" v=""
  [[ -n "$wf" && -f "$wf" ]] && v="$(_webhook_read_kv "$wf" incremental)" || true
  _webhook_normalize_incremental "${v:-0}"
}

# 全量部署前清空站点（保留 .well-known 供 ACME）
_webhook_clear_site_dir() {
  local site_dir="$1" name base
  [[ -d "$site_dir" ]] || return 0
  shopt -s dotglob nullglob
  for name in "$site_dir"/*; do
    [[ -e "$name" ]] || continue
    base="$(basename "$name")"
    [[ "$base" = ".well-known" ]] && continue
    rm -rf "$name"
  done
  shopt -u dotglob nullglob
}

# Gateway PM2 部署：保留 env、日志与持久化数据目录
_webhook_clear_gateway_site_dir() {
  local site_dir="$1" name base
  [[ -d "$site_dir" ]] || return 0
  shopt -s dotglob nullglob
  for name in "$site_dir"/*; do
    [[ -e "$name" ]] || continue
    base="$(basename "$name")"
    case "$base" in
      .well-known|.env|.env.production|.env.production.local|logs|data) continue ;;
    esac
    rm -rf "$name"
  done
  shopt -u dotglob nullglob
}

# .env.production + .env.production.local → .env（PM2 env_file / node --env-file 读取）
_webhook_merge_gateway_env() {
  local site_dir="$1" tmp f
  tmp="${site_dir}/.env.merged.$$"
  : > "$tmp"
  for f in .env.production .env.production.local; do
    [[ -f "${site_dir}/${f}" ]] || continue
    cat "${site_dir}/${f}" >> "$tmp"
    printf '\n' >> "$tmp"
  done
  if [[ -s "$tmp" ]]; then
    mv "$tmp" "${site_dir}/.env"
    chown "${DEVOPS_USER}:$(_devops_primary_group)" "${site_dir}/.env" 2>/dev/null || true
    chmod 640 "${site_dir}/.env" 2>/dev/null || true
    info "已合并 .env.production → .env"
  else
    rm -f "$tmp"
    [[ -f "${site_dir}/.env" ]] || warn "未找到 .env / .env.production，请先在站点目录配置环境变量"
  fi
}

_webhook_write_site_config() {
  local domain="$1" mode="$2" git_repo="$3" release_name="${4:-}" secret="${5:-}"
  local f inc; f="$(site_webhook_file "$domain")"
  mkdir -p "$NGINX_CONF"
  [[ -n "$secret" ]] || die "Webhook Secret 不能为空"
  if [[ "$mode" = "release" ]]; then
    inc="${WEBHOOK_INCREMENTAL:-}"
    if [[ -z "$inc" && -f "$f" ]]; then
      inc="$(_webhook_read_kv "$f" incremental)" || true
    fi
    inc="$(_webhook_normalize_incremental "${inc:-0}")"
    cat > "$f" <<EOF
enabled=1
mode=release
git_repo=$(_webhook_quote_env_value "$git_repo")
release_name=$(_webhook_quote_env_value "$release_name")
secret=$(_webhook_quote_env_value "$secret")
incremental=${inc}
EOF
  else
    cat > "$f" <<EOF
enabled=1
mode=$(_webhook_quote_env_value "$mode")
git_repo=$(_webhook_quote_env_value "$git_repo")
release_name=$(_webhook_quote_env_value "$release_name")
secret=$(_webhook_quote_env_value "$secret")
EOF
  fi
  [[ -n "${WEBHOOK_SITE_GITHUB_TOKEN:-}" ]] && printf 'github_token=%s\n' "$(_webhook_quote_env_value "$WEBHOOK_SITE_GITHUB_TOKEN")" >> "$f"
  [[ -n "${WEBHOOK_SITE_GITEE_TOKEN:-}" ]] && printf 'gitee_token=%s\n' "$(_webhook_quote_env_value "$WEBHOOK_SITE_GITEE_TOKEN")" >> "$f"
  [[ -n "${WEBHOOK_ASSET_NAME:-}" ]] && printf 'asset_name=%s\n' "$(_webhook_quote_env_value "$WEBHOOK_ASSET_NAME")" >> "$f"
  [[ -n "${WEBHOOK_ASSET_MIRROR_URL:-}" ]] && printf 'asset_mirror_url=%s\n' "$(_webhook_quote_env_value "$WEBHOOK_ASSET_MIRROR_URL")" >> "$f"
  chmod 600 "$f"
  if id "${DEVOPS_USER}" &>/dev/null; then
    chown "root:$(_devops_primary_group)" "$f" 2>/dev/null || true
    chmod 640 "$f"
  fi
  printf '%s' "$secret"
}

# 站点级 token 优先，其次 listener.env 全局 token
_webhook_trim_token() {
  local t="${1:-}"
  t="${t//$'\r'/}"
  t="${t#"${t%%[![:space:]]*}"}"
  t="${t%"${t##*[![:space:]]}"}"
  printf '%s' "$t"
}

_webhook_site_download_token() {
  local domain="$1" wf token=""
  wf="$(site_webhook_file "$domain")"
  token="$(_webhook_read_kv "$wf" github_token)" || true
  token="$(_webhook_trim_token "$token")"
  [[ -n "$token" ]] && { printf '%s' "$token"; return 0; }
  token="$(_webhook_read_kv "$wf" gitee_token)" || true
  token="$(_webhook_trim_token "$token")"
  [[ -n "$token" ]] && { printf '%s' "$token"; return 0; }
  _webhook_load_listener_env
  printf '%s' "$(_webhook_trim_token "${WEBHOOK_GITHUB_TOKEN:-${WEBHOOK_GITEE_TOKEN:-}}")"
}

_webhook_unquote_env_value() {
  local v="${1:-}"
  if command -v python3 &>/dev/null; then
    python3 -c 'import ast, shlex, sys
s = sys.argv[1]
if s.startswith("$'\''") and s.endswith("'\''"):
    try:
        print(ast.literal_eval("'\''" + s[2:-1] + "'\''"), end="")
    except Exception:
        print(s, end="")
    raise SystemExit(0)
if len(s) >= 2 and s[0] == s[-1] and s[0] in "'\''\"":
    try:
        xs = shlex.split(s, posix=True)
        print(xs[0] if xs else "", end="")
    except ValueError:
        print(s, end="")
    raise SystemExit(0)
print(s, end="")
' "$v"
    return 0
  fi
  if [[ "$v" == \'*\' ]]; then
    v="${v:1:${#v}-2}"
    v="${v//\'\\\'\'/\'}"
  elif [[ "$v" == \"*\" ]]; then
    v="${v:1:${#v}-2}"
  fi
  printf '%s' "$v"
}

_webhook_quote_env_value() {
  local v="${1:-}"
  if command -v python3 &>/dev/null; then
    python3 -c 'import shlex,sys; print(shlex.quote(sys.argv[1]), end="")' "$v"
    return 0
  fi
  printf '%s' "$(_shell_quote "$v")"
}

_webhook_load_env_file() {
  local file="$1" line k raw v
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; raw="${line#*=}"
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    [[ "$k" == WEBHOOK_* ]] || continue
    v="$(_webhook_unquote_env_value "$raw")"
    printf -v "$k" '%s' "$v"
  done < "$file"
}

_webhook_load_listener_env() {
  local _pm="${WEBHOOK_PUBLIC_MODE:-}" _bind="${WEBHOOK_BIND:-}" _port="${WEBHOOK_PORT:-}" \
        _path="${WEBHOOK_PATH:-}" _proxy="${WEBHOOK_PROXY_DOMAIN:-}" _notify="${WEBHOOK_NOTIFY_URL:-}"
  WEBHOOK_PORT="${WEBHOOK_PORT:-9080}"
  WEBHOOK_BIND="${WEBHOOK_BIND:-127.0.0.1}"
  WEBHOOK_PATH="${WEBHOOK_PATH:-/hooks}"
  WEBHOOK_PUBLIC_MODE="${WEBHOOK_PUBLIC_MODE:-local}"
  WEBHOOK_PROXY_DOMAIN="${WEBHOOK_PROXY_DOMAIN:-}"
  if [[ -f "$WEBHOOK_LISTENER_ENV" ]]; then
    _webhook_load_env_file "$WEBHOOK_LISTENER_ENV"
  fi
  [[ -n "$_pm" ]]    && WEBHOOK_PUBLIC_MODE="$_pm"
  [[ -n "$_bind" ]]  && WEBHOOK_BIND="$_bind"
  [[ -n "$_port" ]]  && WEBHOOK_PORT="$_port"
  [[ -n "$_path" ]]  && WEBHOOK_PATH="$_path"
  if [[ -n "$_proxy" ]]; then WEBHOOK_PROXY_DOMAIN="$_proxy"; fi
  if [[ "${WEBHOOK_NOTIFY_URL_SET:-0}" = 1 ]]; then
    WEBHOOK_NOTIFY_URL="$_notify"
    [[ "$WEBHOOK_NOTIFY_URL" = "-" ]] && WEBHOOK_NOTIFY_URL=""
  fi
}

_webhook_nginx_bind_addr() {
  local gw=""
  gw="$(_docker_host_gateway 2>/dev/null || true)"
  if [[ -n "$gw" ]] && _ipv4_is_local "$gw"; then
    printf '%s' "$gw"
    return 0
  fi
  printf '127.0.0.1'
}

_WEBHOOK_MKDIR_LOCK=""

_webhook_chown_devops() {
  local rec=0 _du="${DEVOPS_USER:-devops}" _dg
  if [[ "${1:-}" = "-R" ]]; then
    rec=1
    shift
  fi
  [[ "$(id -u)" -eq 0 ]] || return 0
  id "$_du" &>/dev/null || return 0
  _dg="$(id -gn "$_du" 2>/dev/null || printf '%s' "$_du")"
  if [[ "$rec" -eq 1 ]]; then
    chown -R "${_du}:${_dg}" "$@" 2>/dev/null || true
  else
    chown "${_du}:${_dg}" "$@" 2>/dev/null || true
  fi
}

_webhook_mkdir_lock_acquire() {
  local lockdir="$1" max_wait="${2:-1800}" waited=0 holder=""
  while ! mkdir "$lockdir" 2>/dev/null; do
    holder="$(tr -d '[:space:]' < "${lockdir}/pid" 2>/dev/null || true)"
    if [[ -n "$holder" && "$holder" =~ ^[0-9]+$ ]] && ! kill -0 "$holder" 2>/dev/null; then
      rm -rf "$lockdir" 2>/dev/null || true
      continue
    fi
    if (( waited >= max_wait )); then
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  printf '%s\n' "$$" > "${lockdir}/pid" 2>/dev/null || true
  return 0
}

_webhook_acquire_lock() {
  local domain="$1"
  local lf ff holder ldir
  lf="$(_webhook_lock_file "$domain")"
  ff="$(_webhook_flock_file "$domain")"
  ldir="$(dirname "$lf")"
  mkdir -p "$ldir"
  chmod 700 "${WEBHOOK_HISTORY_DIR}" "$ldir" 2>/dev/null || true
  _webhook_chown_devops "${WEBHOOK_HISTORY_DIR}" "$ldir"
  if [[ "${_WEBHOOK_PARENT_LOCK_DOMAIN:-}" = "$domain" ]]; then
    return 0
  fi
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" = "$domain" ]] && [[ -n "${_WEBHOOK_LOCK_FD:-}" || -n "${_WEBHOOK_MKDIR_LOCK:-}" ]]; then
    return 0
  fi
  if command -v flock >/dev/null 2>&1; then
    exec {_WEBHOOK_LOCK_FD}>>"$ff" || { warn "无法打开站点 ${domain} 部署锁"; return 1; }
    chmod 600 "$ff" 2>/dev/null || true
    _webhook_chown_devops "$ff"
    info "等待站点 ${domain} 部署锁..."
    if ! flock -w "${WEBHOOK_LOCK_WAIT:-1800}" "$_WEBHOOK_LOCK_FD"; then
      eval "exec ${_WEBHOOK_LOCK_FD}>&-"
      _WEBHOOK_LOCK_FD=""
      warn "等待站点 ${domain} 部署锁超时"
      return 1
    fi
  else
    info "等待站点 ${domain} 部署锁..."
    if ! _webhook_mkdir_lock_acquire "${ff}.lk" "${WEBHOOK_LOCK_WAIT:-1800}"; then
      warn "等待站点 ${domain} 部署锁超时"
      return 1
    fi
    _webhook_chown_devops -R "${ff}.lk"
    _WEBHOOK_MKDIR_LOCK="${ff}.lk"
  fi
  holder=""
  [[ -f "$lf" ]] && holder="$(tr -d '[:space:]' < "$lf" 2>/dev/null || true)"
  if [[ -n "$holder" && "$holder" =~ ^[0-9]+$ && "$holder" != "$$" ]] && kill -0 "$holder" 2>/dev/null; then
    warn "站点 ${domain} 部署锁前序持有者 pid ${holder}"
  fi
  printf '%s\n' "$$" > "$lf"
  chmod 600 "$lf" 2>/dev/null || true
  _webhook_chown_devops "$lf"
  _WEBHOOK_LOCK_DOMAIN="$domain"
  return 0
}

_webhook_release_lock() {
  local domain="$1"
  local lf holder=""
  lf="$(_webhook_lock_file "$domain")"
  [[ -f "$lf" ]] && holder="$(tr -d '[:space:]' < "$lf" 2>/dev/null || true)"
  if [[ "$holder" = "$$" ]]; then
    rm -f "$lf" 2>/dev/null || true
  fi
  if [[ -n "${_WEBHOOK_MKDIR_LOCK:-}" && "${_WEBHOOK_LOCK_DOMAIN:-}" = "$domain" ]]; then
    rm -rf "${_WEBHOOK_MKDIR_LOCK}" 2>/dev/null || true
    _WEBHOOK_MKDIR_LOCK=""
  fi
  if [[ -n "${_WEBHOOK_LOCK_FD:-}" && "${_WEBHOOK_LOCK_DOMAIN:-}" = "$domain" ]]; then
    flock -u "$_WEBHOOK_LOCK_FD" 2>/dev/null || true
    eval "exec ${_WEBHOOK_LOCK_FD}>&-"
    _WEBHOOK_LOCK_FD=""
  fi
  if [[ "${_WEBHOOK_LOCK_DOMAIN:-}" = "$domain" ]]; then
    _WEBHOOK_LOCK_DOMAIN=""
  fi
}

_webhook_trim_history() {
  local domain="$1" hf dir line bid
  local -a keep=()
  hf="$(_webhook_history_file "$domain")"
  dir="$(dirname "$hf")"
  [[ -f "$hf" ]] || return 0
  tail -n 20 "$hf" > "${hf}.tmp" 2>/dev/null && mv "${hf}.tmp" "$hf" || return 1
  chmod 600 "$hf" 2>/dev/null || true
  _webhook_chown_devops "$hf"
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    bid="${line##*|}"
    [[ -n "$bid" ]] && keep+=("$bid")
  done < "$hf"
  local d k found
  shopt -s nullglob
  for d in "$dir"/*; do
    [[ -d "$d" ]] || continue
    found=0
    for k in "${keep[@]+"${keep[@]}"}"; do
      [[ "$d" = "$k" ]] && { found=1; break; }
    done
    [[ "$found" -eq 1 ]] && continue
    rm -rf "$d"
  done
  shopt -u nullglob
}

_webhook_backup_site() {
  local domain="$1" version="$2" mode="$3"
  local site_dir="${WWW_ROOT}/${domain}"
  local ts bid hf meta st_now ref=""
  ts="$(date '+%Y%m%d%H%M%S')"
  bid="${WEBHOOK_HISTORY_DIR}/${domain}/${ts}_${version//\//_}"
  if [[ -e "$bid" ]]; then
    bid="${bid}_$$_${RANDOM:-0}"
  fi
  hf="$(_webhook_history_file "$domain")"
  mkdir -p "$bid" "$(dirname "$hf")" || { warn "无法创建备份目录 ${bid}" >&2; return 1; }
  chmod 700 "${WEBHOOK_HISTORY_DIR}" "$(dirname "$hf")" "$bid" 2>/dev/null || true
  _webhook_chown_devops "${WEBHOOK_HISTORY_DIR}" "$(dirname "$hf")"

  st_now="$(_site_type_for_domain "$domain")"
  meta="${bid}/meta.conf"
  case "$st_now" in
    laravel|spring)
      if [[ -d "${site_dir}/.git" ]]; then
        ref="$(_devops_git "$site_dir" rev-parse HEAD 2>/dev/null || git -c "safe.directory=${site_dir}" -C "$site_dir" rev-parse HEAD 2>/dev/null || true)"
      fi
      if [[ -n "$ref" ]] && ! _validate_git_ref "$ref"; then
        ref=""
      fi
      if [[ -z "$ref" && "$version" != "manual" && ! -d "$site_dir" ]]; then
        warn "站点 ${domain} 预部署备份失败：无法记录 git_ref" >&2
        rm -rf "$bid"
        return 1
      fi
      if [[ "$st_now" = "laravel" ]] && declare -F dump_site_database >/dev/null 2>&1; then
        dump_site_database "$domain" "${bid}/db.sql" || { warn "站点 ${domain} 预部署数据库备份失败" >&2; rm -rf "$bid"; return 1; }
      fi
      if [[ "$version" = "manual" || -z "$ref" ]]; then
        if [[ -d "$site_dir" ]]; then
          mkdir -p "${bid}/snapshot" || { warn "无法创建 snapshot 目录" >&2; rm -rf "$bid"; return 1; }
          if ! rsync -a --delete "${site_dir}/" "${bid}/snapshot/" 2>/dev/null; then
            if ! cp -a "${site_dir}/." "${bid}/snapshot/"; then
              warn "站点 ${domain} 快照备份失败" >&2
              rm -rf "$bid"
              return 1
            fi
          fi
        fi
      fi
      {
        printf 'mode=%s\n' "$mode"
        printf 'version=%s\n' "$version"
        [[ -n "$ref" ]] && printf 'git_ref=%s\n' "$ref"
        printf 'site_type=%s\n' "$st_now"
      } > "$meta"
      ;;
    *)
      {
        printf 'mode=%s\n' "$mode"
        printf 'version=%s\n' "$version"
        printf 'site_type=%s\n' "$st_now"
      } > "$meta"
      if [[ -d "$site_dir" ]]; then
        mkdir -p "${bid}/snapshot" || { warn "无法创建 snapshot 目录" >&2; rm -rf "$bid"; return 1; }
        if ! rsync -a --delete "${site_dir}/" "${bid}/snapshot/" 2>/dev/null; then
          if ! cp -a "${site_dir}/." "${bid}/snapshot/"; then
            warn "站点 ${domain} 预部署备份失败" >&2
            rm -rf "$bid"
            return 1
          fi
        fi
      fi
      ;;
  esac
  [[ -f "$meta" ]] || { warn "写入备份 meta 失败" >&2; rm -rf "$bid"; return 1; }

  printf '%s|%s|%s|%s\n' "$ts" "$version" "$mode" "$bid" >> "$hf" || { warn "写入部署历史失败" >&2; rm -rf "$bid"; return 1; }
  chmod 600 "$hf" 2>/dev/null || true
  _webhook_chown_devops "$hf"
  _webhook_chown_devops -R "$bid"
  _webhook_trim_history "$domain" || warn "清理过期备份目录失败" >&2
  printf '%s' "$bid"
}

_webhook_history_count() {
  local domain="$1" hf line n=0
  hf="$(_webhook_history_file "$domain")"
  [[ -f "$hf" ]] || { printf '0'; return 0; }
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    n=$((n + 1))
  done < "$hf"
  printf '%s' "$n"
}

_webhook_list_history() {
  local domain="$1" hf
  hf="$(_webhook_history_file "$domain")"
  [[ -f "$hf" ]] || return 0
  local n=1 line
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    printf '%3d) %s\n' "$n" "$line"
    n=$((n + 1))
  done < "$hf"
}

_webhook_history_entry() {
  local domain="$1" idx="$2" hf line n=1
  hf="$(_webhook_history_file "$domain")"
  [[ -f "$hf" ]] || return 1
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    [[ "$n" -eq "$idx" ]] && { printf '%s' "$line"; return 0; }
    n=$((n + 1))
  done < "$hf"
  return 1
}

_webhook_restore_backup() {
  local domain="$1" backup_dir="$2"
  local site_dir="${WWW_ROOT}/${domain}" meta st
  [[ -d "$backup_dir" ]] || die "备份不存在: ${backup_dir}"
  meta="${backup_dir}/meta.conf"
  [[ -f "$meta" ]] || die "缺少 meta.conf"

  st="$(_webhook_read_kv "$meta" site_type)"
  [[ -n "$st" ]] || st="$(_site_type_for_domain "$domain")"
  if [[ "$st" = "laravel" || "$st" = "spring" ]]; then
    if [[ -d "${backup_dir}/snapshot" ]]; then
      mkdir -p "$site_dir"
      if ! rsync -aI --delete "${backup_dir}/snapshot/" "${site_dir}/" 2>/dev/null; then
        find "$site_dir" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || die "清理站点目录失败"
        cp -a "${backup_dir}/snapshot/." "${site_dir}/" || die "恢复站点备份文件失败"
      fi
      chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$site_dir" 2>/dev/null || true
      # 快照属主已扁平化为 devops：立即重建 .env 属组/ACL 与 storage 权限，不依赖后续 cmd_update 成功（P2-1）
      fix_site_readable_for_nginx "$domain" "$st" "" || warn "恢复后刷新站点权限失败（${domain}）"
    else
      local ref; ref="$(_webhook_read_kv "$meta" git_ref)"
      [[ -n "$ref" ]] || die "备份无 git_ref 或 snapshot"
      _validate_git_ref "$ref" || die "无效 git ref: ${ref}"
      [[ -d "${site_dir}/.git" ]] || die "站点无 .git，无法回退 git ref"
      _git_fetch_checkout "$site_dir" "$ref"
    fi
    if [[ "$st" = "laravel" && -f "${backup_dir}/db.sql" ]] && declare -F restore_site_database >/dev/null 2>&1; then
      restore_site_database "$domain" "${backup_dir}/db.sql" || die "回退站点数据库失败"
    fi
    # shellcheck disable=SC2034
    DOMAIN="$domain"
    deploy_log_bind_domain "$domain"
    # shellcheck disable=SC2034
    YES=1
    # shellcheck disable=SC2034
    RUN_MIGRATE=n
    # shellcheck disable=SC2034
    SKIP_GIT=1
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=1
    cmd_update
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=0
    # shellcheck disable=SC2034
    SKIP_GIT=0
  elif [[ "$st" = "pm2" ]]; then
    [[ -d "${backup_dir}/snapshot" ]] || die "PM2 备份 snapshot 不存在"
    mkdir -p "$site_dir"
    if ! rsync -aI --delete "${backup_dir}/snapshot/" "${site_dir}/" 2>/dev/null; then
      find "$site_dir" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || die "清理 PM2 站点目录失败"
      cp -a "${backup_dir}/snapshot/." "${site_dir}/" || die "恢复 PM2 备份文件失败"
    fi
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$site_dir" 2>/dev/null || true
    if [[ "$(_webhook_read_kv "$meta" mode 2>/dev/null || true)" = "gateway-release" || ! -f "${site_dir}/.env" ]]; then
      _webhook_merge_gateway_env "$site_dir"
    fi
    # shellcheck disable=SC2034
    DOMAIN="$domain"
    deploy_log_bind_domain "$domain"
    # shellcheck disable=SC2034
    YES=1
    # shellcheck disable=SC2034
    SKIP_GIT=1
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=1
    # shellcheck disable=SC2034
    PM2_BUILD=n
    cmd_update
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=0
    # shellcheck disable=SC2034
    SKIP_GIT=0
    gen_nginx_pm2 "$domain"
    fix_site_readable_for_nginx "$domain" "pm2" ""
    _caddy_validate_and_reload_soft "$domain" "Caddy 已 reload"
  else
    [[ -d "${backup_dir}/snapshot" ]] || die "前端备份 snapshot 不存在"
    mkdir -p "$site_dir"
    if ! rsync -aI --delete "${backup_dir}/snapshot/" "${site_dir}/" 2>/dev/null; then
      find "$site_dir" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || die "清理前端站点目录失败"
      cp -a "${backup_dir}/snapshot/." "${site_dir}/" || die "恢复前端备份文件失败"
    fi
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$site_dir" 2>/dev/null || true
    if frontend_release_webhook_site "$domain" 2>/dev/null && [[ ! -d "${site_dir}/.git" ]]; then
      _webhook_flatten_frontend_root "$site_dir"
    fi
    # 恢复后立即重建 Web 可读权限（P2-1）
    fix_site_readable_for_nginx "$domain" "frontend" "$(effective_frontend_subdir "$domain" 2>/dev/null || true)" \
      || warn "恢复后刷新站点权限失败（${domain}）"
    # shellcheck disable=SC2034
    DOMAIN="$domain"
    deploy_log_bind_domain "$domain"
    # shellcheck disable=SC2034
    YES=1
    # shellcheck disable=SC2034
    SKIP_GIT=1
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=1
    cmd_update
    # shellcheck disable=SC2034
    SKIP_PRE_UPDATE_BACKUP=0
    # shellcheck disable=SC2034
    SKIP_GIT=0
  fi
}

_webhook_apply_site_update() {
  local domain="$1"
  # shellcheck disable=SC2034
  DOMAIN="$domain"
  deploy_log_bind_domain "$domain"
  # shellcheck disable=SC2034
  YES=1
  # shellcheck disable=SC2034
  SKIP_GIT=1
  # shellcheck disable=SC2034
  SKIP_PRE_UPDATE_BACKUP=1
  cmd_update
  # shellcheck disable=SC2034
  SKIP_PRE_UPDATE_BACKUP=0
  # shellcheck disable=SC2034
  SKIP_GIT=0
}

_webhook_hmac_sha256_file() {
  local secret="$1" body_file="$2" digest=""
  command -v python3 &>/dev/null || return 1
  digest="$(WH_HMAC_SECRET="$secret" python3 -c '
import hmac, hashlib, os, sys
secret = os.environ.get("WH_HMAC_SECRET", "").encode("utf-8")
with open(sys.argv[1], "rb") as f:
    body = f.read()
print(hmac.new(secret, body, hashlib.sha256).hexdigest())
' "$body_file")" || return 1
  printf '%s' "$digest"
}

_webhook_verify_github_sig() {
  local body_file="$1" sig="${2:-}" secret="${3:-}"
  [[ -n "$secret" && -f "$body_file" ]] || return 1
  local expected digest
  [[ "$sig" =~ ^sha256=([A-Fa-f0-9]+)$ ]] || return 1
  expected="${BASH_REMATCH[1]}"
  expected="$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')"
  digest="$(_webhook_hmac_sha256_file "$secret" "$body_file")" || return 1
  _secret_eq "$digest" "$expected"
}

_webhook_verify_gitee_token() {
  local token="${1:-}" secret="${2:-}"
  [[ -n "$secret" && -n "$token" ]] || return 1
  _secret_eq "$token" "$secret"
}

_webhook_json_field() {
  local file="$1" pattern="$2"
  { grep -oE "$pattern" "$file" 2>/dev/null | head -n1 | sed 's/^[^:]*:[[:space:]]*//; s/^"//; s/"$//; s/\\"/"/g'; } || true
}

_webhook_sites_for_repo() {
  local norm="$1" conf name mode repo site_norm
  for conf in "${NGINX_CONF}"/*.webhook; do
    [[ -f "$conf" ]] || continue
    [[ "$(_webhook_read_kv "$conf" enabled)" = "1" ]] || continue
    repo="$(_webhook_read_kv "$conf" git_repo)"
    [[ -n "$repo" ]] || continue
    site_norm="$(_webhook_normalize_repo "$repo")"
    _webhook_normalized_repo_matches "$site_norm" "$norm" || continue
    name=$(basename "$conf" .webhook)
    _validate_domain "$name" || continue
    mode="$(_webhook_read_kv "$conf" mode)"
    printf '%s|%s\n' "$name" "$mode"
  done
}

_webhook_release_name_match() {
  local expected="${1:-}" actual_name="${2:-}" actual_tag="${3:-}" candidate suffix ver_suffix=""
  [[ -n "$expected" ]] || return 0
  expected="$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')"
  actual_name="$(printf '%s' "$actual_name" | tr '[:upper:]' '[:lower:]')"
  actual_tag="$(printf '%s' "$actual_tag" | tr '[:upper:]' '[:lower:]')"
  [[ "$expected" = "$actual_name" || "$expected" = "$actual_tag" ]] && return 0
  [[ "$actual_name" == "$expected "* || "$actual_name" == "$expected-"* ]] && return 0
  # 前缀匹配：slimppt → slimppt-v1.0.2；slimppt- → slimppt-v1.0.2；official-v → official-v1.0.0
  for candidate in "$actual_tag" "$actual_name"; do
    [[ -z "$candidate" ]] && continue
    [[ "$candidate" = "$expected" || "$candidate" == "$expected-"* ]] && return 0
    if [[ "$candidate" == "$expected"* ]]; then
      suffix="${candidate#"$expected"}"
      ver_suffix="$suffix"
      [[ "$ver_suffix" == v* ]] && ver_suffix="${ver_suffix#v}"
      [[ -z "$suffix" || "$suffix" == -* || "$ver_suffix" == [0-9.]* ]] && return 0
    fi
  done
  return 1
}

_webhook_ci_release_match() {
  local expected="${1:-}" release="${2:-}" app="${3:-}" tag="${4:-}"
  local expected_lc app_lc
  [[ -n "$expected" ]] || return 0
  _webhook_release_name_match "$expected" "$release" "$tag" && return 0
  [[ -n "$app" ]] || return 1
  expected_lc="$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')"
  app_lc="$(printf '%s' "$app" | tr '[:upper:]' '[:lower:]')"
  [[ "$expected_lc" = "$app_lc" ]]
}

_webhook_release_event_ok() {
  local event="${1:-}"
  [[ "$event" = "release" || "$event" = "Release Hook" ]]
}

_webhook_release_action_ok() {
  local action="${1:-}" event="${2:-}"
  _webhook_release_event_ok "$event" || return 1
  [[ -n "$action" ]] || return 1
  case "$action" in
    published|publish|released|prereleased|release) return 0 ;;
    *) return 1 ;;
  esac
}

# GitHub/Gitee release payload 含嵌套 JSON，grep 不可靠
_webhook_parse_release_payload() {
  local body_file="$1"
  command -v python3 &>/dev/null || return 1
  python3 - "$body_file" <<'PY' 2>/dev/null || return 1
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    d = json.load(f)
rel = d.get("release") or {}
repo = d.get("repository") or {}
assets = rel.get("assets") or []
asset_url = ""
if assets:
    a0 = assets[0]
    # 私有仓须用 API url + token；browser_download_url 对 CLI 常 404
    asset_url = a0.get("url") or a0.get("browser_download_url") or ""
out = {
    "action": d.get("action") or "",
    "ref": d.get("ref") or "",
    "rel_tag": rel.get("tag_name") or "",
    "rel_name": rel.get("name") or "",
    "repo_full": repo.get("full_name") or d.get("path_with_namespace") or "",
    "clone_url": repo.get("clone_url") or d.get("git_ssh_url") or "",
    "html_url": repo.get("html_url") or "",
    "asset_url": asset_url,
    "zipball_url": rel.get("zipball_url") or "",
    "tarball_url": rel.get("tarball_url") or "",
}
for k, v in out.items():
    if v:
        print(f"{k}={v}")
PY
}

_webhook_file_size() {
  local f="$1" n=0
  [[ -f "$f" ]] || { printf '0'; return 0; }
  n="$(wc -c <"$f" 2>/dev/null | tr -d '[:space:]' || true)"
  [[ -n "$n" && "$n" =~ ^[0-9]+$ ]] || n="$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null || echo 0)"
  printf '%s' "${n:-0}"
}

_webhook_download_progress_monitor() {
  local dest="$1" stop_file="$2"
  # stop_file 须为尚不存在的路径（勿用 mktemp 直接创建的文件）
  while [[ ! -f "$stop_file" ]]; do
    info "已下载 $(_webhook_file_size "$dest") 字节"
    sleep 10
    [[ -f "$stop_file" ]] && break
  done
}

_webhook_download_progress_stop() {
  local monitor_pid="$1" stop_file="$2"
  touch "$stop_file" 2>/dev/null || true
  if [[ -n "$monitor_pid" ]]; then
    kill "$monitor_pid" 2>/dev/null || true
    wait "$monitor_pid" 2>/dev/null || true
  fi
  rm -f "$stop_file"
}

_webhook_expand_mirror_url() {
  local u="$1" tag="${2:-}" asset="${3:-}"
  u="${u//\{tag\}/$tag}"
  u="${u//\{asset\}/$asset}"
  printf '%s' "$u"
}

_webhook_pick_release_asset_name() {
  local body_file="$1" asset_hint="${2:-}"
  command -v python3 &>/dev/null || return 1
  python3 - "$body_file" "$asset_hint" <<'PY' 2>/dev/null || return 1
import json, sys
rel = json.load(open(sys.argv[1], encoding="utf-8")).get("release") or {}
hint = (sys.argv[2] or "").lower()
assets = rel.get("assets") or []
if not assets:
    raise SystemExit(1)
if hint:
    for a in assets:
        if hint in (a.get("name") or "").lower():
            print(a.get("name") or "", end="")
            break
    else:
        raise SystemExit(1)
else:
    print(assets[0].get("name") or "", end="")
PY
}

# 与 init.sh GH_PROXY 相同：https://ghfast.top + / + https://github.com/...
_webhook_gh_proxy_prefix() {
  _webhook_load_listener_env
  local p="${WEBHOOK_GH_PROXY:-${GH_PROXY:-}}"
  p="${p%/}"
  printf '%s' "$p"
}

_webhook_url_is_gh_proxied() {
  local url="$1" prefix
  prefix="$(_webhook_gh_proxy_prefix)"
  [[ -n "$prefix" && "$url" == "$prefix/"* ]]
}

_webhook_with_gh_proxy() {
  local url="$1" prefix
  prefix="$(_webhook_gh_proxy_prefix)"
  [[ -n "$prefix" && -n "$url" ]] || { printf '%s' "$url"; return 0; }
  [[ "$url" == "$prefix/"* ]] && { printf '%s' "$url"; return 0; }
  [[ -n "${WEBHOOK_HTTP_PROXY:-}" ]] && { printf '%s' "$url"; return 0; }
  case "$url" in
    https://github.com/*|https://objects.githubusercontent.com/*|https://release-assets.githubusercontent.com/*)
      printf '%s/%s' "$prefix" "$url"
      ;;
    *)
      printf '%s' "$url"
      ;;
  esac
}

_webhook_gh_proxy_release_url() {
  local repo="$1" tag="$2" asset="$3" gh_dl proxied
  [[ -n "$repo" && -n "$tag" && -n "$asset" ]] || return 1
  [[ -n "$(_webhook_gh_proxy_prefix)" ]] || return 1
  [[ -z "${WEBHOOK_HTTP_PROXY:-}" ]] || return 1
  gh_dl="$(_webhook_github_release_asset_download_url "$repo" "$tag" "$asset")" || return 1
  [[ -n "$gh_dl" ]] || return 1
  proxied="$(_webhook_with_gh_proxy "$gh_dl")"
  [[ "$proxied" != "$gh_dl" ]] || return 1
  printf '%s' "$proxied"
}

# GitHub API 302 到 release-assets；国内 ECS 常在 200 后正文卡住
_webhook_curl_proxy_args() {
  _webhook_load_listener_env
  [[ -n "${WEBHOOK_HTTP_PROXY:-}" ]] && printf '%s' "--proxy" "${WEBHOOK_HTTP_PROXY}"
}

_webhook_github_api_curl() {
  local url="$1" token="$2"
  local err_file proxy=() rc=0 out="" hf=""
  _webhook_url_is_allowed_download "$url" || { warn "拒绝非允许的 GitHub API URL"; return 1; }
  err_file="$(mktemp "${TMPDIR:-/tmp}/webhook-gh-api.XXXXXX")"
  hf="$(_webhook_write_auth_header_file "$token")"
  read -r -a proxy <<< "$(_webhook_curl_proxy_args)"
  out="$(curl -sS --connect-timeout 30 --max-time 60 --proto =https --max-redirs 0 \
    ${proxy[@]+"${proxy[@]}"} \
    -H "@${hf}" \
    -H "Accept: application/vnd.github+json" \
    -H "User-Agent: lnmp-deploy-webhook" \
    -w $'\nHTTP_CODE:%{http_code}' \
    "$url" 2>"$err_file")" || rc=$?
  rm -f "$hf"
  if [[ "$rc" -ne 0 ]]; then
    warn "GitHub API 请求失败: ${url%%\?*}（$(tr '\n' ' ' <"$err_file" | sed 's/  */ /g' | head -c 200)）"
    rm -f "$err_file"
    return 1
  fi
  rm -f "$err_file"
  printf '%s' "$out"
}

_webhook_resolve_github_release_cdn() {
  local api_url="$1" token="$2" proxy=() out="" hf=""
  [[ -n "$token" ]] || return 1
  _webhook_url_is_allowed_download "$api_url" || return 1
  hf="$(_webhook_write_auth_header_file "$token")"
  read -r -a proxy <<< "$(_webhook_curl_proxy_args)"
  out="$(curl -fsS --connect-timeout 30 --max-time 60 --proto =https --max-redirs 0 \
    ${proxy[@]+"${proxy[@]}"} \
    -H "@${hf}" \
    -H "Accept: application/octet-stream" \
    -o /dev/null -w '%{redirect_url}' "$api_url" 2>/dev/null)" || { rm -f "$hf"; return 1; }
  rm -f "$hf"
  if [[ -n "$out" ]]; then
    _webhook_url_is_allowed_download "$out" || return 1
  fi
  printf '%s' "$out"
}

_webhook_curl_common_opts() {
  local speed_time="${1:-60}" extra=""
  curl --help 2>/dev/null | grep -q -- '--retry-all-errors' && extra="--retry-all-errors"
  printf '%s' "--http1.1 --connect-timeout 30 --max-time 1800 --retry 5 --retry-delay 5 ${extra} --speed-time ${speed_time} --speed-limit 1024 -C - --proto =https --proto-redir =https"
}

_webhook_url_host() {
  local url="$1"
  command -v python3 &>/dev/null || return 1
  python3 -c '
from urllib.parse import urlparse
import sys
u = urlparse(sys.argv[1])
if u.scheme != "https" or u.username or u.password or not u.hostname:
    raise SystemExit(1)
print(u.hostname.lower(), end="")
' "$url"
}

_webhook_allowed_download_host() {
  case "${1:-}" in
    github.com|api.github.com|gitee.com|objects.githubusercontent.com|release-assets.githubusercontent.com) return 0 ;;
    *) return 1 ;;
  esac
}

_webhook_url_is_allowed_download() {
  local url="$1" host inner prefix
  host="$(_webhook_url_host "$url")" || return 1
  _webhook_allowed_download_host "$host" && return 0
  if _webhook_url_is_gh_proxied "$url"; then
    prefix="$(_webhook_gh_proxy_prefix)"
    inner="${url#"${prefix}/"}"
    _webhook_url_is_allowed_download "$inner"
    return $?
  fi
  return 1
}

_webhook_url_is_https() {
  local host
  host="$(_webhook_url_host "$1")" || return 1
  [[ -n "$host" ]]
}

_webhook_token_for_url() {
  local url="$1" token="${2:-}" host
  [[ -n "$token" ]] || return 0
  host="$(_webhook_url_host "$url")" || return 0
  _webhook_allowed_download_host "$host" || return 0
  printf '%s' "$token"
}

_webhook_write_auth_header_file() {
  local token="$1" f
  f="$(mktemp "${TMPDIR:-/tmp}/webhook-auth.XXXXXX")"
  chmod 600 "$f"
  printf 'Authorization: Bearer %s\n' "$token" > "$f"
  printf '%s' "$f"
}


_webhook_download_url_one() {
  local url="$1" dest="$2" token="${3:-}" speed_time="${4:-60}" allow_mirror="${5:-0}"
  local hdr=() err rc=0 t0 t1 nbytes monitor_pid=0 stop_file fetch_url cdn_url curl_opts
  local use_token="" hf="" loc="" curl_opts_extra=()
  _webhook_load_listener_env
  fetch_url="$url"
  if [[ "$allow_mirror" = "1" ]]; then
    _webhook_url_is_https "$url" || { warn "镜像地址必须为 https: ${url%%\?*}"; return 1; }
    use_token=""
  else
    _webhook_url_is_allowed_download "$url" || { warn "拒绝非允许的下载地址: ${url%%\?*}"; return 1; }
    use_token="$(_webhook_token_for_url "$url" "$token")"
  fi
  if _webhook_url_is_gh_proxied "$url"; then
    hdr=()
    use_token=""
    info "GitHub 代理: ${fetch_url%%\?*}"
  elif [[ "$url" == *"api.github.com/"*"/releases/assets/"* ]]; then
    hdr=(-H "Accept: application/octet-stream")
    if [[ -n "$use_token" ]]; then
      hf="$(_webhook_write_auth_header_file "$use_token")"
      hdr+=(-H "@${hf}")
    fi
    cdn_url="$(_webhook_resolve_github_release_cdn "$url" "$use_token")" || true
    if [[ -n "$cdn_url" ]]; then
      fetch_url="$cdn_url"
      hdr=()
      rm -f "$hf"
      hf=""
      use_token=""
      info "GitHub API → CDN（HTTP/1.1）"
    fi
  elif [[ -n "$use_token" && "$url" == *"github.com/"*"/releases/download/"* ]]; then
    hf="$(_webhook_write_auth_header_file "$use_token")"
    hdr=(-H "@${hf}")
  elif [[ -n "$use_token" ]]; then
    hf="$(_webhook_write_auth_header_file "$use_token")"
    hdr=(-H "@${hf}")
  fi
  curl_opts_extra=(--max-redirs 0)
  read -r -a curl_opts <<< "$(_webhook_curl_common_opts "$speed_time")"
  stop_file="$(mktemp -u "${TMPDIR:-/tmp}/webhook-dl-stop.XXXXXX")"
  t0=$(date +%s)
  : > "$dest"
  if [[ "$(id -u)" -eq 0 ]] && id "${DEVOPS_USER}" &>/dev/null; then
    chown "${DEVOPS_USER}:$(_devops_primary_group)" "$dest" 2>/dev/null || true
    [[ -n "$hf" ]] && chown "${DEVOPS_USER}:$(_devops_primary_group)" "$hf" 2>/dev/null || true
  fi
  _webhook_download_progress_monitor "$dest" "$stop_file" &
  monitor_pid=$!
  if command -v curl &>/dev/null; then
    local hops=0 redir_file=""
    redir_file="$(mktemp "${TMPDIR:-/tmp}/webhook-redir.XXXXXX")"
    while [[ "$hops" -lt 6 ]]; do
      hops=$((hops + 1))
      rc=0
      : > "$redir_file"
      if [[ -n "${WEBHOOK_HTTP_PROXY:-}" ]]; then
        err="$(_webhook_run_as_devops_cmd curl -fsS "${curl_opts[@]}" "${curl_opts_extra[@]}" --proxy "${WEBHOOK_HTTP_PROXY}" ${hdr[@]+"${hdr[@]}"} -o "$dest" -w '%{redirect_url}' "$fetch_url" 2>&1 >"$redir_file")" || rc=$?
      else
        err="$(_webhook_run_as_devops_cmd curl -fsS "${curl_opts[@]}" "${curl_opts_extra[@]}" ${hdr[@]+"${hdr[@]}"} -o "$dest" -w '%{redirect_url}' "$fetch_url" 2>&1 >"$redir_file")" || rc=$?
      fi
      loc=""
      [[ "$rc" -eq 0 ]] && loc="$(tr -d '\r\n' < "$redir_file" 2>/dev/null || true)"
      if [[ "$rc" -eq 0 && "$loc" == https://* ]]; then
        if [[ "$allow_mirror" = "1" ]]; then
          _webhook_url_is_https "$loc" || {
            _webhook_download_progress_stop "$monitor_pid" "$stop_file"
            rm -f "$hf" "$dest" "$redir_file"
            warn "拒绝跟随到非 https 的镜像重定向"
            return 1
          }
        elif ! _webhook_url_is_allowed_download "$loc"; then
          _webhook_download_progress_stop "$monitor_pid" "$stop_file"
          rm -f "$hf" "$dest" "$redir_file"
          warn "拒绝跟随到非允许主机的重定向"
          return 1
        fi
        rm -f "$hf" "$dest"
        hf=""
        fetch_url="$loc"
        hdr=()
        use_token=""
        continue
      fi
      break
    done
    _webhook_download_progress_stop "$monitor_pid" "$stop_file"
    rm -f "$hf" "$redir_file"
    t1=$(date +%s)
    if [[ "$rc" -ne 0 ]]; then
      warn "${err:-curl 下载失败}"
      return 1
    fi
    nbytes="$(_webhook_file_size "$dest")"
    info "下载完成: ${nbytes} 字节, 耗时 $((t1 - t0)) 秒"
    return 0
  elif command -v wget &>/dev/null; then
    local wget_hdr=() wget_cfg=""
    if [[ -n "$use_token" ]]; then
      wget_cfg="$(mktemp "${TMPDIR:-/tmp}/webhook-wget.XXXXXX")"
      chmod 600 "$wget_cfg"
      printf 'header = Authorization: Bearer %s\n' "$use_token" > "$wget_cfg"
    fi
    [[ "$fetch_url" == *"api.github.com/"*"/releases/assets/"* ]] \
      && wget_hdr+=(--header="Accept: application/octet-stream")
    [[ -n "${WEBHOOK_HTTP_PROXY:-}" ]] && wget_hdr+=(--execute="use_proxy=yes" --execute="https_proxy=${WEBHOOK_HTTP_PROXY}")
    if [[ -n "$wget_cfg" ]]; then
      chown "${DEVOPS_USER}:$(_devops_primary_group)" "$wget_cfg" 2>/dev/null || true
      _webhook_run_as_devops_cmd wget -q --timeout=30 --tries=5 --waitretry=5 --max-redirect=0 -c --config="$wget_cfg" ${wget_hdr[@]+"${wget_hdr[@]}"} -O "$dest" "$fetch_url" || rc=$?
      rm -f "$wget_cfg"
    else
      _webhook_run_as_devops_cmd wget -q --timeout=30 --tries=5 --waitretry=5 --max-redirect=0 -c ${wget_hdr[@]+"${wget_hdr[@]}"} -O "$dest" "$fetch_url" || rc=$?
    fi
    _webhook_download_progress_stop "$monitor_pid" "$stop_file"
    rm -f "$hf"
    [[ "$rc" -eq 0 ]] || return 1
    t1=$(date +%s)
    nbytes="$(_webhook_file_size "$dest")"
    info "下载完成: ${nbytes} 字节, 耗时 $((t1 - t0)) 秒"
    return 0
  else
    _webhook_download_progress_stop "$monitor_pid" "$stop_file"
    rm -f "$hf"
    die "缺少 curl/wget"
  fi
}

_webhook_notify() { ops_notify "$1"; }

_webhook_notify_bind_event() {
  local repo="${1:-}" ref="${2:-}" tag="${3:-}" branch=""
  case "$ref" in
    refs/tags/*)
      [[ -n "$tag" ]] || tag="${ref#refs/tags/}"
      ;;
    refs/heads/*)
      branch="${ref#refs/heads/}"
      ;;
  esac
  ops_notify_bind repo="$repo" branch="$branch" tag="$tag"
}

_webhook_notify_bind_site() {
  ops_notify_bind site="${1:-}"
}

_webhook_notify_update_ok() {
  local domain="$1" kind="$2" ver="$3"
  ops_notify_bind site="$domain" tag="$ver"
  ops_notify_success "webhook 更新成功" "站点 ${domain} 已更新到 ${kind} ${ver}" "$ver"
}

_webhook_download_try_urls() {
  local dest="$1" token="$2" speed_time="${3:-60}"
  shift 3
  local u n="$#" i=0 allow_mirror=0
  [[ "$n" -gt 0 ]] || return 1
  for u in "$@"; do
    [[ -z "$u" ]] && continue
    i=$((i + 1))
    [[ "$i" -gt 1 ]] && rm -f "$dest"
    if ! _webhook_url_is_allowed_download "$u"; then
      warn "跳过非法下载地址: ${u%%\?*}"
      continue
    fi
    info "下载 (${i}/${n}): ${u%%\?*}"
    if _webhook_download_url_one "$u" "$dest" "$token" "$speed_time" 0; then
      return 0
    fi
    [[ "$i" -lt "$n" ]] && warn "当前地址失败，尝试下一地址"
  done
  warn "全部下载地址均失败；可在 ${NGINX_CONF}/<域名>.webhook 设置 asset_mirror_url（OSS），或 init.sh 配置 GH_PROXY / listener.env 的 WEBHOOK_HTTP_PROXY"
  return 1
}

_webhook_download_url() {
  local url="$1" dest="$2" token="${3:-}"
  _webhook_download_try_urls "$dest" "$token" 60 "$url"
}

_webhook_flatten_frontend_root() {
  local site_dir="$1" d src
  [[ -d "$site_dir" ]] || return 0
  [[ -f "${site_dir}/index.html" ]] && return 0
  for d in dist out .output/public build output; do
    src="${site_dir}/${d}"
    [[ -f "${src}/index.html" ]] || continue
    shopt -s dotglob
    mv "$src"/* "$site_dir/" 2>/dev/null || true
    shopt -u dotglob
    rm -rf "$src"
    info "静态产物已从 ${d}/ 提升到站点根"
    return 0
  done
}

_webhook_archive_kind() {
  local archive="$1"
  command -v python3 &>/dev/null || return 1
  python3 - "$archive" <<'PY'
import sys
with open(sys.argv[1], "rb") as f:
    head = f.read(512)
if head.startswith(b"PK"):
    print("zip", end="")
elif head.startswith(b"\x1f\x8b"):
    print("tar.gz", end="")
elif len(head) >= 262 and head[257:262] == b"ustar":
    print("tar", end="")
else:
    raise SystemExit(1)
PY
}

_webhook_archive_members_safe() {
  local archive="$1" kind
  command -v python3 &>/dev/null || return 1
  kind="$(_webhook_archive_kind "$archive")" || return 1
  python3 - "$archive" "$kind" <<'PY'
import stat, sys, tarfile, zipfile
archive, kind = sys.argv[1], sys.argv[2]
def bad_name(name):
    if not name:
        return False
    if "\x00" in name:
        return True
    n = name.replace("\\", "/")
    if n.startswith("/") or n.startswith("../") or n == "..":
        return True
    parts = [p for p in n.split("/") if p not in ("", ".")]
    return ".." in parts

if kind == "zip":
    with zipfile.ZipFile(archive) as z:
        for zi in z.infolist():
            if bad_name(zi.filename):
                sys.stderr.write("unsafe archive member: %s\n" % zi.filename)
                raise SystemExit(1)
            mode = (zi.external_attr >> 16) & 0xFFFF
            if mode and (
                stat.S_ISLNK(mode)
                or stat.S_ISFIFO(mode)
                or stat.S_ISCHR(mode)
                or stat.S_ISBLK(mode)
                or stat.S_ISSOCK(mode)
            ):
                sys.stderr.write("unsafe zip special/symlink member: %s\n" % zi.filename)
                raise SystemExit(1)
elif kind in ("tar.gz", "tar"):
    tmode = "r:gz" if kind == "tar.gz" else "r:"
    with tarfile.open(archive, tmode) as t:
        for m in t.getmembers():
            if bad_name(m.name):
                sys.stderr.write("unsafe archive member: %s\n" % m.name)
                raise SystemExit(1)
            if m.issym() or m.islnk() or not (m.isfile() or m.isdir()):
                sys.stderr.write("unsafe tar link/special member: %s\n" % m.name)
                raise SystemExit(1)
else:
    raise SystemExit(1)
PY
}

_webhook_run_as_devops_cmd() {
  if [[ "$(id -u)" -eq 0 ]]; then
    id "${DEVOPS_USER}" &>/dev/null || die "缺少部署用户 ${DEVOPS_USER}，拒绝以 root 下载或解压"
    if declare -F _devops_exec_cmd >/dev/null 2>&1; then
      _devops_exec_cmd "$@"
    elif command -v setpriv >/dev/null 2>&1; then
      setpriv --reuid="$(id -u "${DEVOPS_USER}")" --regid="$(id -g "${DEVOPS_USER}")" --init-groups -- "$@"
    else
      runuser -u "${DEVOPS_USER}" -- "$@"
    fi
  else
    "$@"
  fi
}

_webhook_make_tmp() {
  local tmp
  tmp="$(mktemp -d)"
  if [[ "$(id -u)" -eq 0 ]] && id "${DEVOPS_USER}" &>/dev/null; then
    chown "${DEVOPS_USER}:$(_devops_primary_group)" "$tmp"
    chmod 700 "$tmp"
  fi
  printf '%s' "$tmp"
}

_webhook_should_preserve_single_top_dir() {
  local base
  base="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$base" in
    assets|static|public|css|js|img|images|fonts|media|uploads|storage|api|_next|_nuxt|well-known|.well-known)
      return 0
      ;;
  esac
  return 1
}

_webhook_extract_archive() {
  local archive="$1" dest="$2" kind
  mkdir -p "$dest"
  chown "${DEVOPS_USER}:$(_devops_primary_group)" "$dest" 2>/dev/null || true
  kind="$(_webhook_archive_kind "$archive")" || die "无法识别压缩包类型"
  _webhook_archive_members_safe "$archive" || die "压缩包包含绝对路径、.. 或软硬链接/特殊文件成员，已拒绝解压"
  case "$kind" in
    zip)
      command -v unzip &>/dev/null || die "缺少 unzip"
      _webhook_run_as_devops_cmd unzip -oq "$archive" -d "$dest" \
        || die "以 ${DEVOPS_USER} 解压 zip 失败"
      ;;
    tar.gz)
      _webhook_run_as_devops_cmd tar --no-same-owner --no-same-permissions -xzf "$archive" -C "$dest" \
        || die "以 ${DEVOPS_USER} 解压 tar.gz 失败"
      ;;
    tar)
      _webhook_run_as_devops_cmd tar --no-same-owner --no-same-permissions -xf "$archive" -C "$dest" \
        || die "以 ${DEVOPS_USER} 解压 tar 失败"
      ;;
    *) die "不支持的压缩包: ${archive}" ;;
  esac
  local top top_base flat_tmp
  top="$(find "$dest" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n1 || true)"
  if [[ -n "$top" && "$(find "$dest" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -eq 1 ]]; then
    top_base="$(basename "$top")"
    if ! _webhook_should_preserve_single_top_dir "$top_base"; then
      flat_tmp="${dest}/.flatten.$$"
      mv "$top" "$flat_tmp"
      shopt -s dotglob nullglob
      for _item in "$flat_tmp"/*; do
        mv "$_item" "$dest/"
      done
      shopt -u dotglob nullglob
      rmdir "$flat_tmp" 2>/dev/null || rm -rf "$flat_tmp"
    fi
  fi
}

_webhook_install_pm2_prod_deps() {
  local site_dir="$1" pm
  [[ -f "${site_dir}/package.json" ]] || die "未找到 ${site_dir}/package.json"
  pm="$(_pm2_detect_pkg_manager "$site_dir")" || die "无法检测包管理器"
  info "${pm} install（生产依赖）..."
  case "$pm" in
    pnpm) _pm2_run_as_devops "$site_dir" "pnpm install --prod --frozen-lockfile || pnpm install --prod" ;;
    yarn) _pm2_run_as_devops "$site_dir" "yarn install --production --frozen-lockfile || yarn install --production" ;;
    npm)  _pm2_run_as_devops "$site_dir" "npm ci --omit=dev || npm install --omit=dev" ;;
    *) die "不支持的包管理器: ${pm}" ;;
  esac
  ok "依赖安装完成"
}

_webhook_try_mirror_then_urls() {
  local dest="$1" token="$2" mirror="$3"
  shift 3
  if [[ -n "$mirror" ]]; then
    if _webhook_url_is_https "$mirror"; then
      info "下载镜像: ${mirror%%\?*}"
      if _webhook_download_url_one "$mirror" "$dest" "" 60 1; then
        return 0
      fi
      warn "镜像下载失败，尝试下一地址"
      rm -f "$dest"
    else
      warn "镜像地址必须为 https，已跳过"
    fi
  fi
  _webhook_download_try_urls "$dest" "$token" 60 "$@"
}

_webhook_pick_release_asset_url() {
  local body_file="$1" asset_hint="${2:-}"
  local url name parsed line k v
  parsed="$(_webhook_parse_release_payload "$body_file" 2>/dev/null || true)"
  if [[ -n "$parsed" && -n "$asset_hint" ]]; then
    url="$(python3 - "$body_file" "$asset_hint" <<'PY' 2>/dev/null || true
import json, sys
rel = json.load(open(sys.argv[1], encoding="utf-8")).get("release") or {}
hint = sys.argv[2].lower()
for a in rel.get("assets") or []:
    name = (a.get("name") or "").lower()
    url = a.get("url") or a.get("browser_download_url") or ""
    if url and hint in name:
        print(url, end="")
        break
PY
)"
    [[ -n "$url" ]] && { printf '%s' "$url"; return 0; }
  fi
  if [[ -n "$parsed" ]]; then
    while IFS= read -r line; do
      [[ "$line" != *=* ]] && continue
      k="${line%%=*}"; v="${line#*=}"
      case "$k" in
        asset_url) [[ -n "$v" ]] && url="$v" ;;
      esac
    done <<< "$parsed"
    [[ -n "$url" ]] && { printf '%s' "$url"; return 0; }
  fi
  if [[ -n "$asset_hint" ]]; then
    while IFS= read -r line; do
      name="$(printf '%s' "$line" | grep -oE '"name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n1 | sed 's/.*"\([^"]*\)"$/\1/' || true)"
      url="$(printf '%s' "$line" | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n1 | sed 's/.*"\([^"]*\)"$/\1/' || true)"
      [[ -n "$url" && "$name" = *"$asset_hint"* ]] && { printf '%s' "$url"; return 0; }
    done < <(grep -oE '\{[^{}]*"browser_download_url"[^{}]*\}' "$body_file" 2>/dev/null || true)
  fi
  url="$(_webhook_json_field "$body_file" '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  [[ -n "$url" ]] && { printf '%s' "$url"; return 0; }
  if [[ -n "$parsed" ]]; then
    while IFS= read -r line; do
      [[ "$line" != *=* ]] && continue
      k="${line%%=*}"; v="${line#*=}"
      case "$k" in
        zipball_url|tarball_url) [[ -z "$url" && -n "$v" ]] && url="$v" ;;
      esac
    done <<< "$parsed"
    [[ -n "$url" ]] && { printf '%s' "$url"; return 0; }
  fi
  url="$(_webhook_json_field "$body_file" '"zipball_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  [[ -n "$url" ]] && { printf '%s' "$url"; return 0; }
  url="$(_webhook_json_field "$body_file" '"tarball_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  printf '%s' "$url"
}

_webhook_fail_restore() {
  local domain="$1" backup_dir="$2"
  warn "站点 ${domain} 部署失败，正在恢复本次备份"
  if [[ -n "$backup_dir" && -d "$backup_dir" ]]; then
    _run_errexit_tx _webhook_restore_backup "$domain" "$backup_dir"
    if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
      warn "自动恢复备份失败"
    fi
  fi
}

_webhook_sync_extracted_dir() {
  local src="$1" dest="$2"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a "${src}/" "${dest}/" && return 0
  fi
  cp -a "${src}/." "${dest}/"
}

_webhook_deploy_release_tx() {
  local domain="$1" body_file="$2" ver="$3" download_url="${4:-}"
  local site_dir="${WWW_ROOT}/${domain}" wf asset_hint token tmp arch
  local mirror="" asset_file dl_urls=() proxied expanded_mirror="" incremental
  wf="$(site_webhook_file "$domain")"
  asset_hint="$(_webhook_read_kv "$wf" asset_name)" || true
  token="$(_webhook_site_download_token "$domain")"

  [[ -n "$download_url" ]] || download_url="$(_webhook_pick_release_asset_url "$body_file" "$asset_hint")"
  [[ -n "$download_url" ]] || die "未找到 release 下载地址"
  _webhook_url_is_allowed_download "$download_url" || die "release 下载地址不在允许列表"

  if [[ -z "$token" && "$download_url" == *"github.com/"*"/releases/download/"* ]]; then
    warn "未配置 github_token，私有仓库 release 附件将 404"
  elif [[ -n "$token" && "$download_url" == *"github.com/"*"/releases/download/"* ]]; then
    info "已配置下载 token，用于拉取 release 附件"
  fi
  _webhook_resolve_github_download_url download_url "$download_url" "$token"

  mirror="$(_webhook_read_kv "$wf" asset_mirror_url)" || true
  asset_file="$(_webhook_pick_release_asset_name "$body_file" "$asset_hint")" || true
  _webhook_load_listener_env
  if [[ -n "$mirror" ]]; then
    expanded_mirror="$(_webhook_expand_mirror_url "$mirror" "$ver" "$asset_file")"
  fi
  proxied="$(_webhook_gh_proxy_release_url "$(_webhook_read_kv "$wf" git_repo)" "$ver" "$asset_file")" || true
  [[ -z "$token" && -n "$proxied" ]] && dl_urls+=("$proxied")
  dl_urls+=("$download_url")

  tmp="$(_webhook_make_tmp)"
  arch="${tmp}/pkg"
  case "$download_url" in
    *.zip|*zipball*) arch="${arch}.zip" ;;
    *) arch="${arch}.tar.gz" ;;
  esac
  _webhook_try_mirror_then_urls "$arch" "$token" "$expanded_mirror" ${dl_urls[@]+"${dl_urls[@]}"} || { rm -rf "$tmp"; die "下载失败"; }

  incremental="$(_webhook_site_incremental "$wf")"
  _webhook_extract_archive "$arch" "${tmp}/extract"
  mkdir -p "$site_dir"
  if [[ "$incremental" = "1" ]]; then
    info "增量部署：覆盖同名文件，保留站点内其余文件"
    _webhook_sync_extracted_dir "${tmp}/extract" "$site_dir" || { rm -rf "$tmp"; die "增量同步产物文件失败"; }
  else
    info "全量部署：下载完成，清空站点目录后替换"
    _webhook_clear_site_dir "$site_dir"
    _webhook_sync_extracted_dir "${tmp}/extract" "$site_dir" || { rm -rf "$tmp"; die "全量同步产物文件失败"; }
  fi
  rm -rf "$tmp"
  _webhook_flatten_frontend_root "$site_dir"
  chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$site_dir" 2>/dev/null || true
  _webhook_apply_site_update "$domain"
  ok "站点 ${domain} 已更新到 release ${ver}"
}

_webhook_deploy_release() {
  local domain="$1" body_file="$2" release_name="${3:-}" release_tag="${4:-}" download_url="${5:-}"
  local st ver backup_dir=""
  _webhook_notify_bind_site "$domain"
  st="$(_site_type_for_domain "$domain")"
  if [[ "$st" != "frontend" && "$st" != "pm2" ]]; then
    warn "站点 ${domain} 类型 ${st} 不支持 release 压缩包（请用 git tag webhook 或 deploy-site update）"
    return 1
  fi
  if [[ "$st" = "pm2" ]]; then
    _webhook_deploy_gateway_release "$domain" "$body_file" "$release_name" "$release_tag" "$download_url"
    return $?
  fi
  ver="${release_tag:-$release_name}"
  [[ -n "$ver" ]] || ver="release"
  ops_notify_bind tag="$ver"

  _webhook_acquire_lock "$domain" || return 1

  backup_dir="$(_webhook_backup_site "$domain" "$ver" "release")" || {
    _webhook_release_lock "$domain"
    warn "站点 ${domain} 预部署备份失败，中止部署"
    return 1
  }

  _run_errexit_tx _webhook_deploy_release_tx "$domain" "$body_file" "$ver" "$download_url"
  if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
    _webhook_fail_restore "$domain" "$backup_dir"
    _webhook_release_lock "$domain"
    return 1
  fi
  _webhook_release_lock "$domain"
  _webhook_notify_update_ok "$domain" "release" "$ver"
  return 0
}

_webhook_deploy_tag_tx() {
  local domain="$1" tag="$2"
  local site_dir="${WWW_ROOT}/${domain}"
  _git_fetch_checkout "$site_dir" "$tag"
  # shellcheck disable=SC2034
  DOMAIN="$domain"
  deploy_log_bind_domain "$domain"
  # shellcheck disable=SC2034
  YES=1
  # shellcheck disable=SC2034
  RUN_MIGRATE="${WEBHOOK_RUN_MIGRATE:-y}"
  # shellcheck disable=SC2034
  GIT_REF=""
  # shellcheck disable=SC2034
  SKIP_GIT=1
  # shellcheck disable=SC2034
  SKIP_PRE_UPDATE_BACKUP=1
  cmd_update
  # shellcheck disable=SC2034
  SKIP_PRE_UPDATE_BACKUP=0
  # shellcheck disable=SC2034
  SKIP_GIT=0
  ok "站点 ${domain} 已更新到 tag ${tag}"
}

_webhook_deploy_tag() {
  local domain="$1" tag="$2"
  local site_dir="${WWW_ROOT}/${domain}" backup_dir=""
  _webhook_notify_bind_site "$domain"
  ops_notify_bind tag="$tag"
  [[ -d "${site_dir}/.git" ]] || { warn "站点 ${domain} 无 .git，无法按 tag 更新"; return 1; }
  _validate_git_ref "$tag" || { warn "无效 git tag/ref: ${tag}"; return 1; }

  _webhook_acquire_lock "$domain" || return 1

  backup_dir="$(_webhook_backup_site "$domain" "$tag" "tag")" || {
    _webhook_release_lock "$domain"
    warn "站点 ${domain} 预部署备份失败，中止部署"
    return 1
  }
  _run_errexit_tx _webhook_deploy_tag_tx "$domain" "$tag"
  if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
    _webhook_fail_restore "$domain" "$backup_dir"
    _webhook_release_lock "$domain"
    return 1
  fi
  _webhook_release_lock "$domain"
  _webhook_notify_update_ok "$domain" "tag" "$tag"
  return 0
}

_webhook_json_release_name() {
  local body_file="$1" name
  name="$(_webhook_parse_release_payload "$body_file" 2>/dev/null | awk -F= '$1=="rel_name"{print substr($0,index($0,"=")+1); exit}' || true)"
  [[ -n "$name" ]] && { printf '%s' "$name"; return 0; }
  _webhook_json_field "$body_file" '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"'
}

# GitHub Actions scripts/ci/trigger-deploy-webhook.mjs → event=static-release + Bearer token
_webhook_parse_ci_static_release() {
  local body_file="$1"
  command -v python3 &>/dev/null || return 1
  python3 - "$body_file" <<'PY' 2>/dev/null || return 1
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    d = json.load(f)
if d.get("event") != "static-release":
    raise SystemExit(1)
for k in ("repository", "tag", "release", "artifact", "app", "version"):
    v = d.get(k) or ""
    if v:
        print(f"{k}={v}")
PY
}

_webhook_header_value() {
  local file="$1" want="${2,,}" line k v
  [[ -f "$file" && -n "$want" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" != *:* ]] && continue
    k="${line%%:*}"; v="${line#*:}"
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    v="${v#"${v%%[![:space:]]*}"}"
    [[ "${k,,}" = "$want" ]] && { printf '%s' "$v"; return 0; }
  done < "$file"
  return 1
}

_webhook_bearer_from_headers() {
  local headers_file="$1" auth=""
  auth="$(_webhook_header_value "$headers_file" "Authorization")" || return 1
  case "$auth" in
    [Bb][Ee][Aa][Rr][Ee][Rr]\ *) auth="${auth#*[Bb][Ee][Aa][Rr][Ee][Rr] }" ;;
  esac
  auth="${auth#"${auth%%[![:space:]]*}"}"
  auth="${auth%"${auth##*[![:space:]]}"}"
  [[ -n "$auth" ]] || return 1
  printf '%s' "$auth"
}

_webhook_verify_bearer_token() {
  local token="${1:-}" secret="${2:-}"
  [[ -n "$token" && -n "$secret" ]] || return 1
  _secret_eq "$token" "$secret"
}

_webhook_github_release_asset_download_url() {
  local repo_ref="$1" tag="$2" artifact="$3" slug owner repo
  [[ -n "$repo_ref" && -n "$tag" && -n "$artifact" ]] || return 1
  slug="$(_webhook_repo_slug "$(_webhook_normalize_repo "$repo_ref")")"
  owner="${slug%%/*}"
  repo="${slug#*/}"
  [[ -n "$owner" && -n "$repo" ]] || return 1
  printf 'https://github.com/%s/%s/releases/download/%s/%s' "$owner" "$repo" "$tag" "$artifact"
}

# 私有仓须走 API asset；有 token 时解析为 api.github.com/.../releases/assets/{id}
# 输出变量名作为第 1 参数（勿用 $() 捕获，避免 info/warn 污染 URL）
_webhook_github_api_release_asset_url() {
  local _out="$1" repo_ref="$2" tag="$3" artifact="$4" token="$5"
  local slug owner repo resp http_code json asset_id api_msg avail=""
  printf -v "$_out" '%s' ""
  token="$(_webhook_trim_token "$token")"
  artifact="$(_webhook_trim_token "$artifact")"
  tag="$(_webhook_trim_token "$tag")"
  [[ -n "$repo_ref" && -n "$tag" && -n "$artifact" && -n "$token" ]] || {
    warn "GitHub API 解析附件缺少参数（需 github_token、tag、artifact）"
    return 1
  }
  command -v python3 &>/dev/null || { warn "缺少 python3，无法查询 GitHub Release 附件"; return 1; }
  slug="$(_webhook_repo_slug "$(_webhook_normalize_repo "$repo_ref")")"
  owner="${slug%%/*}"
  repo="${slug#*/}"
  [[ -n "$owner" && -n "$repo" ]] || { warn "无法解析仓库: ${repo_ref}"; return 1; }
  resp="$(_webhook_github_api_curl "https://api.github.com/repos/${owner}/${repo}/releases/tags/${tag}" "$token")" || return 1
  http_code="${resp##*HTTP_CODE:}"
  json="${resp%HTTP_CODE:*}"
  if [[ "$http_code" != "200" ]]; then
    api_msg="$(printf '%s' "$json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('message',''))" 2>/dev/null || true)"
    warn "GitHub API HTTP ${http_code}（releases/tags/${tag}）${api_msg:+: ${api_msg}}"
    return 1
  fi
  asset_id="$(printf '%s' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
want = sys.argv[1].strip()
for a in d.get("assets") or []:
    name = (a.get("name") or "").strip()
    if name == want:
        aid = a.get("id")
        if aid is not None:
            print(aid, end="")
        break
' "$artifact" 2>/dev/null)"
  if [[ -z "$asset_id" ]]; then
    avail="$(printf '%s' "$json" | python3 -c "import json,sys; print(', '.join(a.get('name') or '' for a in json.load(sys.stdin).get('assets') or []))" 2>/dev/null || true)"
    warn "GitHub API 未找到附件 ${artifact}（tag=${tag}）${avail:+；可用: ${avail}}"
    return 1
  fi
  printf -v "$_out" '%s' "https://api.github.com/repos/${owner}/${repo}/releases/assets/${asset_id}"
}

_webhook_resolve_github_download_url() {
  local _out="$1" url="$2" token="$3" owner repo tag artifact api_url=""
  [[ -n "$_out" && -n "$url" ]] || return 1
  if [[ "$url" == *"api.github.com/"*"/releases/assets/"* ]]; then
    printf -v "$_out" '%s' "$url"
    return 0
  fi
  if [[ -n "$token" && "$url" == *"github.com/"*"/releases/download/"* ]] \
    && [[ "$url" =~ github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^/?]+) ]]; then
    owner="${BASH_REMATCH[1]}"
    repo="${BASH_REMATCH[2]}"
    tag="${BASH_REMATCH[3]}"
    artifact="${BASH_REMATCH[4]}"
    if _webhook_github_api_release_asset_url api_url "${owner}/${repo}" "$tag" "$artifact" "$token"; then
      info "GitHub API asset: ${artifact}"
      printf -v "$_out" '%s' "$api_url"
      return 0
    fi
    warn "回退 releases/download 直链"
  fi
  printf -v "$_out" '%s' "$url"
}

_webhook_ci_artifact_ok() {
  local artifact="${1:-}" hint="${2:-}"
  [[ -n "$artifact" ]] || return 1
  [[ -z "$hint" ]] && return 0
  [[ "$artifact" == *"$hint"* ]]
}

_webhook_parse_ci_gateway_release() {
  local body_file="$1"
  command -v python3 &>/dev/null || return 1
  python3 - "$body_file" <<'PY' 2>/dev/null || return 1
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    d = json.load(f)
if d.get("event") != "gateway-release":
    raise SystemExit(1)
for k in ("repository", "tag", "release", "artifact", "app", "version", "buildTarget"):
    v = d.get(k) or ""
    if v:
        print(f"{k}={v}")
PY
}

_webhook_deploy_gateway_release_tx() {
  local domain="$1" body_file="$2" ver="$3" download_url="${4:-}"
  local site_dir="${WWW_ROOT}/${domain}" wf asset_hint token tmp arch
  local dl_urls=() mirror="" asset_file proxied expanded_mirror="" incremental port
  wf="$(site_webhook_file "$domain")"
  asset_hint="$(_webhook_read_kv "$wf" asset_name)" || true
  token="$(_webhook_site_download_token "$domain")"

  [[ -n "$download_url" ]] || download_url="$(_webhook_pick_release_asset_url "$body_file" "$asset_hint")"
  [[ -n "$download_url" ]] || die "未找到 gateway release 下载地址"
  _webhook_url_is_allowed_download "$download_url" || die "gateway release 下载地址不在允许列表"

  if [[ -z "$token" && "$download_url" == *"github.com/"*"/releases/download/"* ]]; then
    warn "未配置 github_token，私有仓库 release 附件将 404"
  fi
  _webhook_resolve_github_download_url download_url "$download_url" "$token"

  mirror="$(_webhook_read_kv "$wf" asset_mirror_url)" || true
  asset_file="$(_webhook_pick_release_asset_name "$body_file" "$asset_hint")" || true
  _webhook_load_listener_env
  if [[ -n "$mirror" ]]; then
    expanded_mirror="$(_webhook_expand_mirror_url "$mirror" "$ver" "$asset_file")"
  fi
  proxied="$(_webhook_gh_proxy_release_url "$(_webhook_read_kv "$wf" git_repo)" "$ver" "$asset_file")" || true
  [[ -z "$token" && -n "$proxied" ]] && dl_urls+=("$proxied")
  dl_urls+=("$download_url")

  tmp="$(_webhook_make_tmp)"
  arch="${tmp}/pkg"
  case "$download_url" in
    *.zip|*zipball*) arch="${arch}.zip" ;;
    *) arch="${arch}.tar.gz" ;;
  esac
  _webhook_try_mirror_then_urls "$arch" "$token" "$expanded_mirror" ${dl_urls[@]+"${dl_urls[@]}"} || { rm -rf "$tmp"; die "下载失败"; }

  incremental="$(_webhook_site_incremental "$wf")"
  _webhook_extract_archive "$arch" "${tmp}/extract"
  mkdir -p "$site_dir"
  if [[ "$incremental" = "1" ]]; then
    info "增量部署：覆盖同名文件，保留站点内其余文件"
    _webhook_sync_extracted_dir "${tmp}/extract" "$site_dir" || { rm -rf "$tmp"; die "增量同步 gateway 产物失败"; }
  else
    info "全量部署：清空站点（保留 .env* / logs / data）后替换"
    _webhook_clear_gateway_site_dir "$site_dir"
    _webhook_sync_extracted_dir "${tmp}/extract" "$site_dir" || { rm -rf "$tmp"; die "全量同步 gateway 产物失败"; }
  fi
  rm -rf "$tmp"
  chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$site_dir" 2>/dev/null || true

  _webhook_merge_gateway_env "$site_dir"

  ensure_pm2_runtime
  apply_site_pm2_port_cli "$domain"
  apply_site_pm2_cmd_cli "$domain"
  port="$(allocate_pm2_port "$domain" "${SITE_PM2_PORT:-3000}")"
  _write_site_meta_atomic "$(site_pm2_port_file "$domain")" "$port" 664

  _webhook_install_pm2_prod_deps "$site_dir"

  PM2_BUILD=n PM2_INSTALL=n _webhook_apply_site_update "$domain"
  ok "站点 ${domain} 已更新到 gateway release ${ver}"
}

_webhook_deploy_gateway_release() {
  local domain="$1" body_file="$2" release_name="${3:-}" release_tag="${4:-}" download_url="${5:-}"
  local ver backup_dir=""
  _webhook_notify_bind_site "$domain"
  [[ "$(_site_type_for_domain "$domain")" = "pm2" ]] || { warn "站点 ${domain} 非 pm2 类型，无法部署 gateway-release"; return 1; }

  ver="${release_tag:-$release_name}"
  [[ -n "$ver" ]] || ver="release"
  ops_notify_bind tag="$ver"

  _webhook_acquire_lock "$domain" || return 1

  backup_dir="$(_webhook_backup_site "$domain" "$ver" "gateway-release")" || {
    _webhook_release_lock "$domain"
    warn "站点 ${domain} 预部署备份失败，中止部署"
    return 1
  }

  _run_errexit_tx _webhook_deploy_gateway_release_tx "$domain" "$body_file" "$ver" "$download_url"
  if [[ "${_ERREXIT_TX_RC:-0}" -ne 0 ]]; then
    _webhook_fail_restore "$domain" "$backup_dir"
    _webhook_release_lock "$domain"
    return 1
  fi
  _webhook_release_lock "$domain"
  _webhook_notify_update_ok "$domain" "gateway release" "$ver"
  return 0
}

_webhook_process_ci_gateway_release() {
  local body_file="$1" headers_file="${2:-}"
  local parsed repository="" tag="" artifact="" app="" release="" build_target="" bearer norm dl_url
  local matched=0 site_count=0 domain mode wf secret expected asset_hint line k v

  parsed="$(_webhook_parse_ci_gateway_release "$body_file")" || { warn "无法解析 CI gateway-release payload"; return 1; }
  while IFS= read -r line; do
    [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
      repository)  repository="$v" ;;
      tag)         tag="$(_webhook_trim_token "$v")" ;;
      release)     release="$(_webhook_trim_token "$v")" ;;
      artifact)    artifact="$(_webhook_trim_token "$v")" ;;
      app)         app="$(_webhook_trim_token "$v")" ;;
      buildTarget) build_target="$(_webhook_trim_token "$v")" ;;
    esac
  done <<< "$parsed"

  bearer="$(_webhook_bearer_from_headers "$headers_file")" || true
  norm="$(_webhook_normalize_repo "$repository")"
  [[ -n "$norm" ]] || { warn "无法解析仓库: ${repository:-}"; return 1; }
  [[ -n "$tag" && -n "$artifact" ]] || { warn "CI payload 缺少 tag 或 artifact"; return 1; }
  _validate_git_ref "$tag" || { warn "无效 CI tag/ref: ${tag}"; return 1; }

  info "webhook 解析: event=gateway-release tag=${tag} artifact=${artifact} buildTarget=${build_target:-} repo=${norm}"
  _webhook_notify_bind_event "$norm" "" "$tag"

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    site_count=$((site_count + 1))
    domain="${line%%|*}"
    mode="${line#*|}"
    deploy_log_bind_domain "$domain"
    _webhook_notify_bind_site "$domain"
    wf="$(site_webhook_file "$domain")"
    secret="$(_webhook_read_kv "$wf" secret)"
    if ! _webhook_verify_bearer_token "$bearer" "$secret"; then
      warn "站点 ${domain} Bearer token 校验失败，跳过"
      continue
    fi
    [[ "$mode" = "release" ]] || { warn "站点 ${domain} 跳过: mode=${mode}（gateway CI 仅支持 release）"; continue; }
    [[ "$(_site_type_for_domain "$domain")" = "pm2" ]] || {
      warn "站点 ${domain} 跳过: 非 pm2 类型"
      continue
    }

    expected="$(_webhook_read_kv "$wf" release_name)"
    if ! _webhook_ci_release_match "$expected" "$release" "$app" "$tag"; then
      warn "站点 ${domain} 跳过: release 不匹配（期望 ${expected:-任意}，实际 release=${release:-} app=${app:-} tag=${tag}）"
      continue
    fi
    asset_hint="$(_webhook_read_kv "$wf" asset_name)" || true
    if ! _webhook_ci_artifact_ok "$artifact" "$asset_hint"; then
      warn "站点 ${domain} 跳过: artifact 不匹配（期望含 ${asset_hint}，实际 ${artifact}）"
      continue
    fi
    dl_url="$(_webhook_github_release_asset_download_url "$repository" "$tag" "$artifact")" \
      || { warn "站点 ${domain} 跳过: 无法构造 release 下载地址"; continue; }
    if _webhook_deploy_gateway_release "$domain" "$body_file" "${app:-}" "$tag" "$dl_url"; then
      matched=1
    else
      warn "站点 ${domain} gateway release 部署未执行（见上方原因）"
      return 1
    fi
  done < <(_webhook_sites_for_repo "$norm")

  if [[ "$matched" -eq 1 ]]; then
    info "webhook 处理完成: 已触发 gateway 部署"
    return 0
  fi
  if [[ "$site_count" -eq 0 ]]; then
    info "webhook 处理完成: 无已启用 webhook 站点匹配仓库 ${norm}（slug=$(_webhook_repo_slug "$norm")）"
  else
    info "webhook 处理完成: 仓库 ${norm} 有 ${site_count} 个站点，均未触发 gateway 部署（见上方跳过原因）"
  fi
  return 0
}

_webhook_process_ci_static_release() {
  local body_file="$1" headers_file="${2:-}"
  local parsed repository="" tag="" artifact="" app="" release="" bearer norm dl_url
  local matched=0 site_count=0 domain mode wf secret expected asset_hint line k v

  parsed="$(_webhook_parse_ci_static_release "$body_file")" || { warn "无法解析 CI static-release payload"; return 1; }
  while IFS= read -r line; do
    [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
      repository) repository="$v" ;;
      tag)        tag="$(_webhook_trim_token "$v")" ;;
      release)    release="$(_webhook_trim_token "$v")" ;;
      artifact)   artifact="$(_webhook_trim_token "$v")" ;;
      app)        app="$(_webhook_trim_token "$v")" ;;
    esac
  done <<< "$parsed"

  bearer="$(_webhook_bearer_from_headers "$headers_file")" || true
  norm="$(_webhook_normalize_repo "$repository")"
  [[ -n "$norm" ]] || { warn "无法解析仓库: ${repository:-}"; return 1; }
  [[ -n "$tag" && -n "$artifact" ]] || { warn "CI payload 缺少 tag 或 artifact"; return 1; }
  _validate_git_ref "$tag" || { warn "无效 CI tag/ref: ${tag}"; return 1; }

  info "webhook 解析: event=static-release tag=${tag} artifact=${artifact} repo=${norm}"
  _webhook_notify_bind_event "$norm" "" "$tag"

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    site_count=$((site_count + 1))
    domain="${line%%|*}"
    mode="${line#*|}"
    deploy_log_bind_domain "$domain"
    _webhook_notify_bind_site "$domain"
    wf="$(site_webhook_file "$domain")"
    secret="$(_webhook_read_kv "$wf" secret)"
    if ! _webhook_verify_bearer_token "$bearer" "$secret"; then
      warn "站点 ${domain} Bearer token 校验失败，跳过"
      continue
    fi
    [[ "$mode" = "release" ]] || { warn "站点 ${domain} 跳过: mode=${mode}（CI 仅支持 release）"; continue; }
    [[ "$(_site_type_for_domain "$domain")" = "frontend" ]] || {
      warn "站点 ${domain} 跳过: 非 frontend 类型"
      continue
    }

    expected="$(_webhook_read_kv "$wf" release_name)"
    if ! _webhook_ci_release_match "$expected" "$release" "$app" "$tag"; then
      warn "站点 ${domain} 跳过: release 不匹配（期望 ${expected:-任意}，实际 release=${release:-} app=${app:-} tag=${tag}）"
      continue
    fi
    asset_hint="$(_webhook_read_kv "$wf" asset_name)" || true
    if ! _webhook_ci_artifact_ok "$artifact" "$asset_hint"; then
      warn "站点 ${domain} 跳过: artifact 不匹配（期望含 ${asset_hint}，实际 ${artifact}）"
      continue
    fi
    dl_url="$(_webhook_github_release_asset_download_url "$repository" "$tag" "$artifact")" \
      || { warn "站点 ${domain} 跳过: 无法构造 release 下载地址"; continue; }
    if _webhook_deploy_release "$domain" "$body_file" "${app:-}" "$tag" "$dl_url"; then
      matched=1
    else
      warn "站点 ${domain} release 部署未执行（见上方原因）"
      return 1
    fi
  done < <(_webhook_sites_for_repo "$norm")

  if [[ "$matched" -eq 1 ]]; then
    info "webhook 处理完成: 已触发部署"
    return 0
  fi
  if [[ "$site_count" -eq 0 ]]; then
    info "webhook 处理完成: 无已启用 webhook 站点匹配仓库 ${norm}（slug=$(_webhook_repo_slug "$norm")）"
  else
    info "webhook 处理完成: 仓库 ${norm} 有 ${site_count} 个站点，均未触发部署（见上方跳过原因）"
  fi
  return 0
}

_webhook_delivery_id_from_headers() {
  local headers_file="$1" body_file="$2" id="" from_body=0
  id="$(_webhook_header_value "$headers_file" "X-GitHub-Delivery")" || true
  [[ -n "$id" ]] || id="$(_webhook_header_value "$headers_file" "X-Gitee-Delivery")" || true
  [[ -n "$id" ]] || id="$(_webhook_header_value "$headers_file" "X-Request-Id")" || true
  if [[ -z "$id" && -f "$body_file" ]]; then
    id="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$body_file" 2>/dev/null || true)"
    from_body=1
  fi
  id="$(printf '%s' "$id" | tr -cd 'A-Za-z0-9._-')"
  if [[ "$from_body" -eq 1 && -n "$id" ]]; then
    id="body-${id}"
  fi
  printf '%s' "$id"
}

_webhook_delivery_done() {
  local delivery_id="$1" f ts now ttl
  [[ -n "$delivery_id" ]] || return 1
  f="$(_webhook_delivery_dir)/${delivery_id}"
  [[ -f "$f" ]] || return 1
  # 无 X-*-Delivery 请求头时使用短窗口去重（默认 60s），避免 72h 内同 tag/CI 重推被误拦
  if [[ "$delivery_id" == body-* ]]; then
    ttl="${WEBHOOK_BODY_DEDUP_TTL:-60}"
    ts="$(head -n1 "$f" 2>/dev/null | tr -cd '0-9' || true)"
    now="$(date +%s)"
    if [[ -n "$ts" ]] && (( now - ts >= ttl )); then
      rm -f "$f" 2>/dev/null || true
      return 1
    fi
  fi
  return 0
}

_webhook_remember_delivery() {
  local delivery_id="$1" dir f
  [[ -n "$delivery_id" ]] || return 1
  dir="$(_webhook_delivery_dir)"
  mkdir -p "$dir"
  chmod 700 "$dir" 2>/dev/null || true
  f="${dir}/${delivery_id}"
  printf '%s\n' "$(date +%s)" > "$f"
  _webhook_chown_devops "$dir" "$f"
  find "$dir" -type f -name 'body-*' -mmin +10 -delete 2>/dev/null || true
  find "$dir" -type f -mtime +2 -delete 2>/dev/null || true
  return 0
}

_webhook_forget_delivery() {
  local delivery_id="$1"
  [[ -n "$delivery_id" ]] || return 0
  rm -f "$(_webhook_delivery_dir)/${delivery_id}"
}

_WEBHOOK_DELIVERY_FD=""
_WEBHOOK_DELIVERY_MKDIR_LOCK=""

_webhook_acquire_delivery_lock() {
  local delivery_id="$1" dir lf
  [[ -n "$delivery_id" ]] || return 0
  dir="$(_webhook_delivery_dir)"
  mkdir -p "$dir"
  _webhook_chown_devops "$dir"
  lf="${dir}/${delivery_id}.lock"
  if command -v flock >/dev/null 2>&1; then
    exec {_WEBHOOK_DELIVERY_FD}>"$lf"
    # root 手动重放后不得留下 root 0644 的锁阻塞 devops 再次投递同一 GUID（P2-12）
    chmod 600 "$lf" 2>/dev/null || true
    _webhook_chown_devops "$lf"
    if ! flock -w "${WEBHOOK_LOCK_WAIT:-1800}" "$_WEBHOOK_DELIVERY_FD"; then
      warn "等待 webhook delivery 锁超时: ${delivery_id}"
      return 1
    fi
  else
    if ! _webhook_mkdir_lock_acquire "${lf}.d" "${WEBHOOK_LOCK_WAIT:-1800}"; then
      warn "等待 webhook delivery 锁超时: ${delivery_id}"
      return 1
    fi
    _WEBHOOK_DELIVERY_MKDIR_LOCK="${lf}.d"
  fi
  return 0
}

_webhook_release_delivery_lock() {
  if [[ -n "${_WEBHOOK_LOCK_DOMAIN:-}" ]]; then
    _webhook_release_lock "${_WEBHOOK_LOCK_DOMAIN}"
  fi
  if [[ -n "${_WEBHOOK_DELIVERY_MKDIR_LOCK:-}" ]]; then
    rm -rf "${_WEBHOOK_DELIVERY_MKDIR_LOCK}" 2>/dev/null || true
    _WEBHOOK_DELIVERY_MKDIR_LOCK=""
  fi
  [[ -n "${_WEBHOOK_DELIVERY_FD:-}" ]] || return 0
  flock -u "$_WEBHOOK_DELIVERY_FD" 2>/dev/null || true
  eval "exec ${_WEBHOOK_DELIVERY_FD}>&-" 2>/dev/null || true
  _WEBHOOK_DELIVERY_FD=""
}

_webhook_process_payload() {
  local body_file="$1" event="${2:-}" gh_sig="${3:-}" gitee_token="${4:-}" headers_file="${5:-}"

  if _webhook_parse_ci_gateway_release "$body_file" &>/dev/null; then
    _webhook_process_ci_gateway_release "$body_file" "$headers_file"
    return $?
  fi

  if _webhook_parse_ci_static_release "$body_file" &>/dev/null; then
    _webhook_process_ci_static_release "$body_file" "$headers_file"
    return $?
  fi

  local action ref repo_full clone_url html_url norm provider parsed line k v
  action="$(_webhook_json_field "$body_file" '"action"[[:space:]]*:[[:space:]]*"[^"]+"')"
  ref="$(_webhook_json_field "$body_file" '"ref"[[:space:]]*:[[:space:]]*"[^"]+"')"
  repo_full="$(_webhook_json_field "$body_file" '"full_name"[[:space:]]*:[[:space:]]*"[^"]+"')"
  [[ -z "$repo_full" ]] && repo_full="$(_webhook_json_field "$body_file" '"path_with_namespace"[[:space:]]*:[[:space:]]*"[^"]+"')"
  clone_url="$(_webhook_json_field "$body_file" '"clone_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  [[ -z "$clone_url" ]] && clone_url="$(_webhook_json_field "$body_file" '"git_ssh_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  html_url="$(_webhook_json_field "$body_file" '"html_url"[[:space:]]*:[[:space:]]*"[^"]+"')"
  [[ -z "$html_url" ]] && html_url="$(_webhook_json_field "$body_file" '"url"[[:space:]]*:[[:space:]]*"https://gitee\.com[^"]+"')"

  parsed="$(_webhook_parse_release_payload "$body_file" 2>/dev/null || true)"
  if [[ -n "$parsed" ]]; then
    while IFS= read -r line; do
      [[ "$line" != *=* ]] && continue
      k="${line%%=*}"; v="${line#*=}"
      case "$k" in
        action)    [[ -n "$v" ]] && action="$v" ;;
        ref)       [[ -n "$v" ]] && ref="$v" ;;
        repo_full) [[ -n "$v" ]] && repo_full="$v" ;;
        clone_url) [[ -n "$v" ]] && clone_url="$v" ;;
        html_url)  [[ -n "$v" ]] && html_url="$v" ;;
      esac
    done <<< "$parsed"
  fi

  norm=""
  [[ -n "$clone_url" ]] && norm="$(_webhook_normalize_repo "$clone_url")"
  [[ -z "$norm" && -n "$html_url" ]] && norm="$(_webhook_normalize_repo "$html_url")"
  [[ -z "$norm" && -n "$repo_full" ]] && norm="$(_webhook_normalize_repo "$repo_full")"
  [[ -n "$norm" ]] || { warn "无法解析仓库"; return 1; }
  provider="${norm%%:*}"

  local rel_name rel_tag matched=0 domain mode wf secret ok_verify=0 site_count=0
  rel_tag="$(_webhook_json_field "$body_file" '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"')"
  rel_name="$(_webhook_json_release_name "$body_file")"
  if [[ -n "$parsed" ]]; then
    while IFS= read -r line; do
      [[ "$line" != *=* ]] && continue
      k="${line%%=*}"; v="${line#*=}"
      case "$k" in
        rel_tag)  [[ -n "$v" ]] && rel_tag="$v" ;;
        rel_name) [[ -n "$v" ]] && rel_name="$v" ;;
      esac
    done <<< "$parsed"
  fi

  info "webhook 解析: event=${event} action=${action} tag=${rel_tag:-} name=${rel_name:-} repo=${norm}"
  _webhook_notify_bind_event "$norm" "$ref" "${rel_tag:-}"

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    site_count=$((site_count + 1))
    domain="${line%%|*}"
    mode="${line#*|}"
    deploy_log_bind_domain "$domain"
    _webhook_notify_bind_site "$domain"
    wf="$(site_webhook_file "$domain")"
    secret="$(_webhook_read_kv "$wf" secret)"
    ok_verify=0
    if [[ "$provider" = "github" && -n "$gh_sig" ]]; then
      _webhook_verify_github_sig "$body_file" "$gh_sig" "$secret" && ok_verify=1
    elif [[ "$provider" = "gitee" && -n "$gitee_token" ]]; then
      _webhook_verify_gitee_token "$gitee_token" "$secret" && ok_verify=1
    fi
    [[ "$ok_verify" -eq 1 ]] || { warn "站点 ${domain} webhook 签名校验失败，跳过"; continue; }

    if [[ "$mode" = "release" ]]; then
      if ! _webhook_release_event_ok "$event"; then
        warn "站点 ${domain} 跳过: event=${event} 非 release"
        continue
      fi
      if ! _webhook_release_action_ok "$action" "$event"; then
        warn "站点 ${domain} 跳过: action=${action} 非发布事件"
        continue
      fi
      if [[ "$(_site_type_for_domain "$domain")" != "frontend" && "$(_site_type_for_domain "$domain")" != "pm2" ]]; then
        warn "站点 ${domain} 跳过: 当前类型不支持 release 产物包"
        continue
      fi
      local expected
      expected="$(_webhook_read_kv "$wf" release_name)" || true
      if ! _webhook_release_name_match "$expected" "$rel_name" "$rel_tag"; then
        warn "站点 ${domain} 跳过: release 不匹配（期望 ${expected:-任意}，实际 name=${rel_name:-} tag=${rel_tag:-}）"
        continue
      fi
      if _webhook_deploy_release "$domain" "$body_file" "$rel_name" "$rel_tag" ""; then
        matched=1
      else
        warn "站点 ${domain} release 部署未执行（见上方原因）"
        return 1
      fi
    elif [[ "$mode" = "tag" ]]; then
      local tag="${ref#refs/tags/}"
      [[ -n "$tag" && "$ref" == refs/tags/* ]] || { warn "站点 ${domain} 跳过: 无 tag ref"; continue; }
      _validate_git_ref "$tag" || { warn "站点 ${domain} 跳过: 无效 tag ${tag}"; continue; }
      [[ "$event" = "push" || "$event" = "Push Hook" || "$event" = "Tag Push Hook" ]] || { warn "站点 ${domain} 跳过: event=${event}"; continue; }
      if _webhook_deploy_tag "$domain" "$tag"; then
        matched=1
      else
        warn "站点 ${domain} tag 部署未执行（见上方原因）"
        return 1
      fi
    fi
  done < <(_webhook_sites_for_repo "$norm")

  if [[ "$matched" -eq 1 ]]; then
    info "webhook 处理完成: 已触发部署"
    return 0
  fi
  if [[ "$site_count" -eq 0 ]]; then
    info "webhook 处理完成: 无已启用 webhook 站点匹配仓库 ${norm}（slug=$(_webhook_repo_slug "$norm")）"
  else
    info "webhook 处理完成: 仓库 ${norm} 有 ${site_count} 个站点，均未触发部署（见上方跳过原因）"
  fi
  return 0
}

_webhook_write_listener_env() {
  local _http_proxy _gh_proxy _notify _gh_token _ge_token
  _webhook_load_listener_env
  _http_proxy="${WEBHOOK_HTTP_PROXY:-}"
  _gh_proxy="${WEBHOOK_GH_PROXY:-}"
  _notify="${WEBHOOK_NOTIFY_URL:-}"
  _gh_token="${WEBHOOK_GITHUB_TOKEN:-}"
  _ge_token="${WEBHOOK_GITEE_TOKEN:-}"
  mkdir -p "$WEBHOOK_DIR"
  {
    printf 'WEBHOOK_PORT=%s\n' "$(_webhook_quote_env_value "${WEBHOOK_PORT:-9080}")"
    printf 'WEBHOOK_BIND=%s\n' "$(_webhook_quote_env_value "${WEBHOOK_BIND:-127.0.0.1}")"
    printf 'WEBHOOK_PATH=%s\n' "$(_webhook_quote_env_value "${WEBHOOK_PATH:-/hooks}")"
    printf 'WEBHOOK_PUBLIC_MODE=%s\n' "$(_webhook_quote_env_value "${WEBHOOK_PUBLIC_MODE:-local}")"
    printf 'WEBHOOK_PROXY_DOMAIN=%s\n' "$(_webhook_quote_env_value "${WEBHOOK_PROXY_DOMAIN:-}")"
    [[ -n "$_http_proxy" ]] && printf 'WEBHOOK_HTTP_PROXY=%s\n' "$(_webhook_quote_env_value "$_http_proxy")"
    [[ -n "$_gh_proxy" ]] && printf 'WEBHOOK_GH_PROXY=%s\n' "$(_webhook_quote_env_value "$_gh_proxy")"
    [[ -n "$_notify" ]] && printf 'WEBHOOK_NOTIFY_URL=%s\n' "$(_webhook_quote_env_value "$_notify")"
    [[ -n "$_gh_token" ]] && printf 'WEBHOOK_GITHUB_TOKEN=%s\n' "$(_webhook_quote_env_value "$_gh_token")"
    [[ -n "$_ge_token" ]] && printf 'WEBHOOK_GITEE_TOKEN=%s\n' "$(_webhook_quote_env_value "$_ge_token")"
  } > "$WEBHOOK_LISTENER_ENV"
  chmod 600 "$WEBHOOK_LISTENER_ENV"
  if id "${DEVOPS_USER}" &>/dev/null; then
    chown "root:$(_devops_primary_group)" "$WEBHOOK_LISTENER_ENV" 2>/dev/null || true
    chmod 640 "$WEBHOOK_LISTENER_ENV"
  fi
}

_webhook_validate_path() {
  local p="${1:-}"
  [[ -n "$p" && "$p" == /* && "$p" != "/" ]] || return 1
  [[ "$p" != *".."* && "$p" != *"//"* ]] || return 1
  [[ "$p" =~ ^/[A-Za-z0-9._/-]+$ ]]
}

_webhook_validate_bind() {
  local b="${1:-}"
  [[ -n "$b" ]] || return 1
  case "$b" in
    127.0.0.1|0.0.0.0|::1|::|localhost) return 0 ;;
  esac
  [[ "$b" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || "$b" =~ ^[0-9A-Fa-f:]+$ ]]
}

_webhook_devops_can_exec_script() {
  local sp="$1" sdir
  [[ -n "$sp" && -f "$sp" && -x "$sp" ]] || return 1
  sdir="$(_resolve_script_dir "$sp" 2>/dev/null || dirname "$sp")"
  [[ -f "${sdir}/lib/load.sh" ]] || return 1
  if ! id "${DEVOPS_USER}" &>/dev/null; then
    return 0
  fi
  if [[ "$(id -un)" = "${DEVOPS_USER}" ]]; then
    [[ -r "$sp" && -x "$sp" && -r "${sdir}/lib/load.sh" ]]
    return $?
  fi
  if declare -F _devops_exec_cmd >/dev/null 2>&1; then
    _devops_exec_cmd test -r "$sp" -a -x "$sp" -a -r "${sdir}/lib/load.sh" 2>/dev/null
    return $?
  elif command -v setpriv >/dev/null 2>&1; then
    setpriv --reuid="$(id -u "${DEVOPS_USER}")" --regid="$(id -g "${DEVOPS_USER}")" --init-groups -- \
      test -r "$sp" -a -x "$sp" -a -r "${sdir}/lib/load.sh" 2>/dev/null
    return $?
  else
    runuser -u "${DEVOPS_USER}" -- test -r "$sp" -a -x "$sp" -a -r "${sdir}/lib/load.sh" 2>/dev/null
    return $?
  fi
}

_webhook_resolve_service_script_path() {
  local preferred="$1" cand
  if _webhook_devops_can_exec_script "$preferred"; then
    printf '%s' "$preferred"
    return 0
  fi
  for cand in /usr/local/bin/deploy-site.sh /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /opt/linux-lnmp-deploy/deploy-site.sh; do
    [[ "$cand" = "$preferred" ]] && continue
    if _webhook_devops_can_exec_script "$cand"; then
      info "当前脚本路径 ${preferred} 对用户 ${DEVOPS_USER} 不可达，systemd 服务自动改用: ${cand}" >&2
      printf '%s' "$cand"
      return 0
    fi
  done
  die "用户 ${DEVOPS_USER} 无权访问或执行 ${preferred}（常见原因：仓库克隆在 /root 目录下）。请将仓库移至 /opt/alibaba-cloud-ecs-deployment（并可软链到 /usr/local/bin/deploy-site.sh）后重新执行 webhook setup"
}

_webhook_prepare_runtime_perms() {
  local sudo_tmp
  mkdir -p "$WEBHOOK_DIR" "$(_webhook_delivery_dir)" "${WEBHOOK_DIR}/incoming" "$(_webhook_handle_tmp_dir)" "${WEBHOOK_DIR}/logs"
  chown root:root "$WEBHOOK_DIR" 2>/dev/null || true
  chmod 755 "$WEBHOOK_DIR" 2>/dev/null || true
  if [[ -f "$CONF_FILE" ]] && id "${DEVOPS_USER}" &>/dev/null; then
    chown "root:$(_devops_primary_group)" "$CONF_FILE" 2>/dev/null || true
    chmod 640 "$CONF_FILE" 2>/dev/null || true
  fi
  if id "${DEVOPS_USER}" &>/dev/null; then
    gpasswd -d "${DEVOPS_USER}" devops >/dev/null 2>&1 || true
    gpasswd -d "${DEVOPS_USER}" lnmp-deploy >/dev/null 2>&1 || true
    gpasswd -d "${DEVOPS_USER}" docker >/dev/null 2>&1 || true
    mkdir -p "$(_horizon_supervisor_conf_dir)"
    getent group lnmp-deploy >/dev/null 2>&1 || groupadd lnmp-deploy
    if [[ -f /etc/sudoers.d/devops-deploy ]]; then
      sudo_tmp="$(umask 077; mktemp /etc/sudoers.d/.devops-deploy.tmp.XXXXXX)"
      printf '%s\n' "%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site" > "$sudo_tmp"
      chmod 440 "$sudo_tmp"
      chown root:root "$sudo_tmp" 2>/dev/null || chown root "$sudo_tmp" 2>/dev/null || true
      if command -v visudo >/dev/null 2>&1 && visudo -cf "$sudo_tmp" >/dev/null 2>&1; then
        mv -f "$sudo_tmp" /etc/sudoers.d/devops-deploy
        chmod 440 /etc/sudoers.d/devops-deploy
        command -v restorecon >/dev/null 2>&1 && restorecon -F /etc/sudoers.d/devops-deploy 2>/dev/null || true
      else
        rm -f "$sudo_tmp"
      fi
    fi
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "$(_webhook_delivery_dir)" "${WEBHOOK_DIR}/incoming" "$(_webhook_handle_tmp_dir)" "${WEBHOOK_DIR}/logs" 2>/dev/null || true
    chmod 700 "$(_webhook_delivery_dir)" "${WEBHOOK_DIR}/incoming" "$(_webhook_handle_tmp_dir)" "${WEBHOOK_DIR}/logs" 2>/dev/null || true
    mkdir -p "${DATA_DIR}/logs"
    chown "root:$(_devops_primary_group)" "${DATA_DIR}/logs" 2>/dev/null || true
    chmod 2770 "${DATA_DIR}/logs" 2>/dev/null || true
    mkdir -p "${DATA_DIR}/backups" "${DATA_DIR}/deploy-history"
    chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${DATA_DIR}/backups" "${DATA_DIR}/deploy-history" 2>/dev/null || true
    chmod 700 "${DATA_DIR}/backups" "${DATA_DIR}/deploy-history" 2>/dev/null || true
    mkdir -p /usr/local/libexec
    if [[ -f "${SCRIPT_DIR}/scripts/lnmp-docker" ]]; then
      install -m 755 "${SCRIPT_DIR}/scripts/lnmp-docker" /usr/local/libexec/lnmp-docker
    elif [[ ! -x /usr/local/libexec/lnmp-docker ]]; then
      die "缺少 ${SCRIPT_DIR}/scripts/lnmp-docker"
    fi
    if [[ -f "${SCRIPT_DIR}/scripts/lnmp-horizon" ]]; then
      install -m 755 "${SCRIPT_DIR}/scripts/lnmp-horizon" /usr/local/libexec/lnmp-horizon
    elif [[ ! -x /usr/local/libexec/lnmp-horizon ]]; then
      die "缺少 ${SCRIPT_DIR}/scripts/lnmp-horizon"
    fi
    normalize_nginx_conf_d
    mkdir -p /etc/sudoers.d
    sudo_tmp="$(umask 077; mktemp /etc/sudoers.d/.lnmp-webhook-handle.tmp.XXXXXX)"
    {
      printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *\n' "$DEVOPS_USER"
      printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-horizon *\n' "$DEVOPS_USER"
    } > "$sudo_tmp"
    chmod 440 "$sudo_tmp"
    chown root:root "$sudo_tmp" 2>/dev/null || chown root "$sudo_tmp" 2>/dev/null || true
    command -v visudo >/dev/null 2>&1 || { rm -f "$sudo_tmp"; die "缺少 visudo，拒绝写入 webhook sudoers"; }
    if ! visudo -cf "$sudo_tmp" >/dev/null 2>&1; then
      rm -f "$sudo_tmp"
      die "写入 webhook sudoers 失败"
    fi
    mv -f "$sudo_tmp" /etc/sudoers.d/lnmp-webhook-handle
    chmod 440 /etc/sudoers.d/lnmp-webhook-handle
    command -v restorecon >/dev/null 2>&1 && restorecon -F /etc/sudoers.d/lnmp-webhook-handle 2>/dev/null || true
  fi
}

_webhook_public_callback_url() {
  _webhook_load_listener_env
  local path="${WEBHOOK_PATH:-/hooks}"
  case "${WEBHOOK_PUBLIC_MODE:-local}" in
    nginx)
      if [[ -n "${WEBHOOK_PROXY_DOMAIN:-}" ]]; then
        printf 'https://%s%s' "${WEBHOOK_PROXY_DOMAIN}" "$path"
      fi
      ;;
    bind)
      if [[ "${WEBHOOK_BIND:-127.0.0.1}" = "0.0.0.0" || "${WEBHOOK_BIND}" = "::" ]]; then
        printf 'http://<服务器公网IP>:%s%s' "${WEBHOOK_PORT:-9080}" "$path"
      else
        printf 'http://%s:%s%s' "${WEBHOOK_BIND}" "${WEBHOOK_PORT:-9080}" "$path"
      fi
      ;;
    *)
      printf 'http://127.0.0.1:%s%s（仅本机）' "${WEBHOOK_PORT:-9080}" "$path"
      ;;
  esac
  return 0
}

_caddy_restore_webhook_proxy() {
  local domain="$1"
  [[ -n "$domain" ]] || return 0
  _webhook_load_listener_env
  [[ "${WEBHOOK_PUBLIC_MODE:-}" = "nginx" ]] || return 0
  [[ "${WEBHOOK_PROXY_DOMAIN:-}" = "$domain" ]] || return 0
  local conf
  conf="$(site_caddy_file "$domain")"
  [[ -f "$conf" ]] || return 0
  _caddy_merge_webhook_proxy "$conf" "${WEBHOOK_PATH:-/hooks}" "${WEBHOOK_PORT:-9080}"
}

_caddy_strip_webhook_proxy() {
  local conf="$1" dir tmp
  [[ -f "$conf" ]] || return 0
  dir="$(dirname "$conf")"
  tmp="$(mktemp "${dir}/.$(basename "$conf").strip.XXXXXX")"
  awk '
    /# deploy-site webhook-proxy BEGIN/ { skip = 1; next }
    /# deploy-site webhook-proxy END/   { skip = 0; next }
    !skip { print }
  ' "$conf" > "$tmp"
  fix_nginx_conf_d_file "$tmp"
  mv "$tmp" "$conf"
  fix_nginx_conf_d_file "$conf"
  if grep -Fq "# deploy-site maintenance BEGIN" "$conf" 2>/dev/null && declare -F _caddy_merge_maintenance >/dev/null 2>&1; then
    _caddy_merge_maintenance "$conf"
  fi
}

_caddy_webhook_proxy_block() {
  local hook_path="$1" port="$2" host
  host="$(_docker_host_gateway)"
  hook_path="${hook_path%/}"
  [[ -n "$hook_path" ]] || hook_path="/hooks"
  _webhook_validate_path "$hook_path" || die "无效 WEBHOOK_PATH: ${hook_path}"
  _validate_port "$port" || die "无效 WEBHOOK_PORT: ${port}"
  cat <<CADDY
	# deploy-site webhook-proxy BEGIN
	@deploy_site_webhook path ${hook_path} ${hook_path}/*
	handle @deploy_site_webhook {
		reverse_proxy ${host}:${port}
	}
	# deploy-site webhook-proxy END
CADDY
}

_caddy_merge_webhook_proxy() {
  local conf="$1" hook_path="$2" port="$3"
  local dir stripped_tmp blk_file out_tmp
  [[ -f "$conf" ]] || return 1
  dir="$(dirname "$conf")"
  _ensure_shared_conf_dir "$dir"
  blk_file="$(mktemp "${dir}/.webhook-blk.XXXXXX")"
  stripped_tmp="$(mktemp "${dir}/.webhook-stripped.XXXXXX")"
  out_tmp="$(mktemp "${dir}/.$(basename "$conf").merge.XXXXXX")"
  _caddy_webhook_proxy_block "$hook_path" "$port" > "$blk_file"
  awk '
    /# deploy-site webhook-proxy BEGIN/ { skip = 1; next }
    /# deploy-site webhook-proxy END/   { skip = 0; next }
    !skip { print }
  ' "$conf" > "$stripped_tmp"
  if ! awk -v bf="$blk_file" '
    BEGIN { inserted = 0 }
    /^[^#{\n]+ \{[[:space:]]*$/ && !inserted {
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
    die "无法向 ${conf} 注入 Webhook 反代块（未找到合法的 Caddy 站点块起始行）"
  fi
  rm -f "$blk_file" "$stripped_tmp"
  fix_nginx_conf_d_file "$out_tmp"
  mv "$out_tmp" "$conf"
  fix_nginx_conf_d_file "$conf"
  if grep -Fq "# deploy-site maintenance BEGIN" "$conf" 2>/dev/null && declare -F _caddy_merge_maintenance >/dev/null 2>&1; then
    _caddy_merge_maintenance "$conf"
  fi
}

_webhook_gen_standalone_caddy() {
  local domain="$1" hook_path="$2" port="$3"
  local dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}" tmp dest tls headers body
  _caddy_backup_begin "$domain"
  _ensure_shared_conf_dir "$dir"
  tls="$(_caddy_tls_block "$domain")"
  headers="$(_caddy_security_headers)"
  body="$(_caddy_webhook_proxy_block "$hook_path" "$port")
	respond 404"
  dest="$(site_caddy_file "$domain")"
  tmp="$(mktemp "${dir}/.${domain}.caddy.tmp.XXXXXX")"
  cat > "$tmp" <<CADDY
# lnmp-standalone-webhook-proxy
${domain} {
${tls}
${headers}
${body}
}
CADDY
  fix_nginx_conf_d_file "$tmp"
  mv "$tmp" "$dest"
  fix_nginx_conf_d_file "$dest"
}

_webhook_apply_nginx_proxy() {
  local domain="$1"
  require_domain "$domain"
  local hook_path="${WEBHOOK_PATH:-/hooks}"
  local port="${WEBHOOK_PORT:-9080}"
  _webhook_validate_path "$hook_path" || die "无效 WEBHOOK_PATH: ${hook_path}"
  _validate_port "$port" || die "无效 WEBHOOK_PORT: ${port}"
  local conf
  conf="$(site_caddy_file "$domain")"
  mkdir -p "${WWW_ROOT}/${domain}"
  chown -R "${DEVOPS_USER}:$(_devops_primary_group)" "${WWW_ROOT}/${domain}" 2>/dev/null || true
  _caddy_backup_begin "$domain"
  if [[ -f "$conf" ]] && ! _is_standalone_webhook_caddy "$domain"; then
    info "在已有 Caddy 配置 ${conf} 中注入 Webhook 反代"
    _caddy_merge_webhook_proxy "$conf" "$hook_path" "$port"
  else
    info "生成 Webhook 专用 Caddy 配置 ${conf}"
    _write_site_meta_atomic "${NGINX_CONF}/${domain}.tls-mode" "auto" 664
    _webhook_gen_standalone_caddy "$domain" "$hook_path" "$port"
    info "Caddy 自动 HTTPS（HTTP-01）"
  fi
  if container_ok "$(_web_container)"; then
    if ! caddy_validate; then
      _caddy_backup_rollback "$domain"
      die "Caddy 配置校验失败，已回滚 ${domain} 配置"
    fi
    if ! caddy_reload; then
      _caddy_backup_rollback "$domain"
      die "Caddy reload 失败，已回滚 ${domain} 配置"
    fi
    _caddy_backup_commit
    ok "Caddy 已 reload"
  else
    _caddy_backup_commit
  fi
}

_webhook_remove_nginx_proxy() {
  local domain="${WEBHOOK_PROXY_DOMAIN:-}"
  [[ -n "$domain" ]] || return 0
  local conf
  conf="$(site_caddy_file "$domain")"
  [[ -f "$conf" ]] || return 0
  if _is_standalone_webhook_caddy "$domain"; then
    rm -f "$conf" "${NGINX_CONF}/${domain}.tls-mode" 2>/dev/null || true
    info "已清理独立 Webhook Caddy 配置: ${conf}"
  else
    _caddy_strip_webhook_proxy "$conf"
  fi
  container_ok "$(_web_container)" && caddy_reload 2>/dev/null || true
}

_webhook_write_systemd_unit() {
  local script_path="$1" run_user="root" run_group="root"
  _webhook_prepare_runtime_perms
  if id "${DEVOPS_USER}" &>/dev/null; then
    run_user="${DEVOPS_USER}"
    run_group="$(_devops_primary_group)"
    script_path="$(_webhook_resolve_service_script_path "$script_path")"
  fi
  local rw_paths="" _rw
  for _rw in /etc/supervisord.d /etc/supervisor/conf.d; do
    [[ -d "$_rw" ]] && rw_paths="${rw_paths} ${_rw}"
  done
  rw_paths="${rw_paths# }"
  if [[ -z "$rw_paths" ]]; then
    rw_paths="$(_horizon_supervisor_conf_dir)"
    mkdir -p "$rw_paths"
  fi
  cat > "$WEBHOOK_SYSTEMD_UNIT" <<EOF
[Unit]
Description=LNMP deploy-site webhook listener
After=network.target docker.service

[Service]
Type=simple
User=${run_user}
Group=${run_group}
ExecStart=${script_path} webhook serve
Restart=on-failure
RestartSec=3
NoNewPrivileges=no
PrivateTmp=yes
ProtectSystem=true
ReadWritePaths=${rw_paths}
ProtectControlGroups=yes

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$WEBHOOK_SYSTEMD_UNIT" 2>/dev/null || true
  _lnmp_restorecon "$WEBHOOK_SYSTEMD_UNIT"
}

_webhook_run_python_server() {
  local script_path="$1"
  _webhook_load_listener_env
  case "${WEBHOOK_PUBLIC_MODE:-local}" in
    bind)
      [[ -n "${WEBHOOK_BIND:-}" ]] || WEBHOOK_BIND=127.0.0.1
      ;;
    nginx)
      if [[ "${WEBHOOK_BIND:-}" = "0.0.0.0" || "${WEBHOOK_BIND:-}" = "::" || -z "${WEBHOOK_BIND:-}" ]]; then
        WEBHOOK_BIND="$(_webhook_nginx_bind_addr)"
      elif { ! declare -F _ipv4_is_local >/dev/null 2>&1 || ! _ipv4_is_local "${WEBHOOK_BIND}"; } && [[ "${WEBHOOK_BIND}" != "127.0.0.1" && "${WEBHOOK_BIND}" != "::1" ]]; then
        WEBHOOK_BIND="$(_webhook_nginx_bind_addr)"
      fi
      ;;
    *)
      if [[ "${WEBHOOK_BIND:-}" = "0.0.0.0" || "${WEBHOOK_BIND:-}" = "::" || -z "${WEBHOOK_BIND:-}" ]]; then
        WEBHOOK_BIND=127.0.0.1
      elif [[ "${WEBHOOK_BIND}" != "127.0.0.1" && "${WEBHOOK_BIND}" != "::1" ]] && { ! declare -F _ipv4_is_local >/dev/null 2>&1 || ! _ipv4_is_local "${WEBHOOK_BIND}"; }; then
        WEBHOOK_BIND=127.0.0.1
      fi
      ;;
  esac
  command -v python3 &>/dev/null || die "需要 python3 运行 webhook 监听"
  mkdir -p "$(_webhook_delivery_dir)" "${WEBHOOK_DIR}/incoming"
  WEBHOOK_SCRIPT="$script_path" WEBHOOK_PORT="$WEBHOOK_PORT" WEBHOOK_BIND="$WEBHOOK_BIND" WEBHOOK_PATH="$WEBHOOK_PATH" \
    WEBHOOK_PUBLIC_MODE="${WEBHOOK_PUBLIC_MODE:-local}" WEBHOOK_MAX_BODY_BYTES="${WEBHOOK_MAX_BODY_BYTES:-5242880}" \
    WEBHOOK_HTTP_TIMEOUT="${WEBHOOK_HTTP_TIMEOUT:-30}" WEBHOOK_MAX_CONCURRENT="${WEBHOOK_MAX_CONCURRENT:-4}" \
    WEBHOOK_BODY_DEDUP_TTL="${WEBHOOK_BODY_DEDUP_TTL:-60}" \
    WEBHOOK_DELIVERY_DIR="$(_webhook_delivery_dir)" WEBHOOK_INCOMING_DIR="${WEBHOOK_DIR}/incoming" \
    python3 - <<'PY'
import hashlib, os, re, socket, subprocess, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn

class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads = True

SCRIPT = os.environ["WEBHOOK_SCRIPT"]
PORT = int(os.environ.get("WEBHOOK_PORT", "9080"))
BIND = os.environ.get("WEBHOOK_BIND", "127.0.0.1")
PATH = os.environ.get("WEBHOOK_PATH", "/hooks")
MODE = os.environ.get("WEBHOOK_PUBLIC_MODE", "local")
MAX_BODY = int(os.environ.get("WEBHOOK_MAX_BODY_BYTES", "5242880"))
SOCK_TIMEOUT = max(1, int(os.environ.get("WEBHOOK_HTTP_TIMEOUT", "30")))
MAX_CONCURRENT = max(1, int(os.environ.get("WEBHOOK_MAX_CONCURRENT", "4")))
BODY_DEDUP_TTL = max(0, int(os.environ.get("WEBHOOK_BODY_DEDUP_TTL", "60")))
DELIVERY_DIR = os.environ.get("WEBHOOK_DELIVERY_DIR", "")
INCOMING_DIR = os.environ.get("WEBHOOK_INCOMING_DIR", "")
SAFE_ID = re.compile(r"[^A-Za-z0-9._-]+")
SEM = threading.BoundedSemaphore(MAX_CONCURRENT)

class Handler(BaseHTTPRequestHandler):
    timeout = SOCK_TIMEOUT

    def setup(self):
        super().setup()
        self.connection.settimeout(SOCK_TIMEOUT)

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _hook_path(self):
        p = self.path.split("?", 1)[0].rstrip("/") or "/"
        return p

    def do_POST(self):
        if self._hook_path() != (PATH.rstrip("/") or "/"):
            self.send_response(404); self.end_headers(); return
        raw_len = self.headers.get("Content-Length")
        if raw_len is None or raw_len == "":
            self.send_response(411); self.end_headers(); return
        try:
            length = int(raw_len)
        except ValueError:
            self.send_response(400); self.end_headers(); return
        if length < 0 or length > MAX_BODY:
            self.send_response(413); self.end_headers(); return
        try:
            body = self.rfile.read(length) if length else b""
        except (socket.timeout, TimeoutError, OSError):
            try:
                self.send_response(408); self.end_headers()
            except OSError:
                pass
            return
        hdr_id = (self.headers.get("X-GitHub-Delivery")
                  or self.headers.get("X-Gitee-Delivery")
                  or self.headers.get("X-Request-Id"))
        if hdr_id:
            delivery = SAFE_ID.sub("", hdr_id)[:128]
            is_body_hash = False
        else:
            delivery = "body-" + hashlib.sha256(body).hexdigest()
            is_body_hash = True
        if DELIVERY_DIR and delivery:
            os.makedirs(DELIVERY_DIR, exist_ok=True)
            marker = os.path.join(DELIVERY_DIR, delivery)
            if os.path.exists(marker):
                already = True
                if is_body_hash:
                    try:
                        with open(marker, "r", encoding="utf-8") as mf:
                            ts = int(mf.readline().strip() or "0")
                        if time.time() - ts >= BODY_DEDUP_TTL:
                            already = False
                            try:
                                os.unlink(marker)
                            except OSError:
                                pass
                    except (OSError, ValueError):
                        already = False
                if already:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/plain; charset=utf-8")
                    self.end_headers()
                    self.wfile.write(b"already deployed\n")
                    return
        if not SEM.acquire(timeout=5):
            self.send_response(429)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"too many concurrent webhook tasks\n")
            return
        hdr_path = body_path = None
        handed_off = False
        try:
            incoming = INCOMING_DIR or tempfile.gettempdir()
            os.makedirs(incoming, exist_ok=True)
            tf = tempfile.NamedTemporaryFile(delete=False, mode="wb", dir=incoming)
            tf.write(body); tf.close(); body_path = tf.name
            hf = tempfile.NamedTemporaryFile(delete=False, mode="w", encoding="utf-8", dir=incoming)
            for k, v in self.headers.items():
                hf.write(f"{k}: {v}\n")
            hf.close(); hdr_path = hf.name
            event = (self.headers.get("X-GitHub-Event") or self.headers.get("X-Gitee-Event") or "").strip()
            cmd = [SCRIPT, "webhook", "handle",
                   "--body-file", body_path,
                   "--headers-file", hdr_path]
            if event:
                cmd.extend(["--event", event])
            proc = subprocess.Popen(
                cmd,
                start_new_session=True,
                stdin=subprocess.DEVNULL,
                stdout=sys.stderr,
                stderr=sys.stderr,
                close_fds=True,
            )
            handed_off = True
            body_path = hdr_path = None
            def _reap(p):
                try:
                    rc = p.wait()
                    sys.stderr.write("webhook handle finished rc=%s\n" % rc)
                finally:
                    SEM.release()
            threading.Thread(target=_reap, args=(proc,), daemon=True).start()
            self.send_response(202)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"accepted\n")
        except Exception as exc:
            sys.stderr.write("webhook handle failed: %s\n" % exc)
            self.send_response(500)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"spawn failed\n")
        finally:
            if not handed_off:
                SEM.release()
            for p in (body_path, hdr_path):
                if p:
                    try: os.unlink(p)
                    except OSError: pass

    def do_GET(self):
        if self._hook_path() == (PATH.rstrip("/") or "/"):
            self.send_response(200); self.end_headers()
            self.wfile.write(b"lnmp deploy webhook ok\n")
        else:
            self.send_response(404); self.end_headers()

ThreadingHTTPServer((BIND, PORT), Handler).serve_forever()
PY
}
