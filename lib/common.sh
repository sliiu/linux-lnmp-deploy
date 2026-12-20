# shellcheck shell=bash
# init.sh / deploy-site.sh 共用工具函数
# 此文件由两个入口脚本通过 source 引入，脚本独立运行时请使用 bootstrap.sh

_deploy_log_bound_domain=""

_deploy_log_safe_slug() {
  local s="$1"
  s="${s//\//_}"
  s="${s// /_}"
  while [[ "$s" == *..* ]]; do
    s="${s//../_}"
  done
  [[ -n "$s" && "$s" != "." && "$s" != ".." ]] || s="_invalid"
  printf '%s' "$s"
}

_redact_cli_secret_flag() {
  case "$1" in
    --mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password|--db-pwd|--db-password|--webhook-secret|--github-token|--gitee-token|--ssl-dns-token|--cf-token|--ali-key|--ali-secret|--aws-secret-key|--tencent-secret-key|--gd-secret|--dp-key|--webhook-github-token|--webhook-gitee-token|--aws-access-key|--tencent-secret-id|--gd-key|--env)
      return 0
      ;;
  esac
  return 1
}

_redact_cli_argv() {
  local out="" tok key skip_next=0 env_kv env_key
  for tok in "$@"; do
    if [[ "$skip_next" -eq 1 ]]; then
      out+="*** "
      skip_next=0
      continue
    fi
    case "$tok" in
      --*=*)
        key="${tok%%=*}"
        if _redact_cli_secret_flag "$key"; then
          if [[ "$key" = "--env" ]]; then
            env_kv="${tok#--env=}"
            env_key="${env_kv%%=*}"
            out+="--env=${env_key}=*** "
          else
            out+="${key}=*** "
          fi
          continue
        fi
        ;;
    esac
    if _redact_cli_secret_flag "$tok"; then
      out+="${tok} "
      skip_next=1
      continue
    fi
    out+="${tok} "
  done
  printf '%s' "${out% }"
}

_redact_cli_args() {
  local raw="${1:-}"
  raw="$(printf '%s' "$raw" | sed -E \
    -e 's/(--(mysql-pwd|postgres-pwd|redis-pwd|redis-password|db-pwd|db-password|webhook-secret|github-token|gitee-token|ssl-dns-token|cf-token|ali-key|ali-secret|aws-secret-key|tencent-secret-key|gd-secret|dp-key|webhook-github-token|webhook-gitee-token|aws-access-key|tencent-secret-id|gd-key)=)[^[:space:]]+/\1***/g' \
    -e 's/(--(mysql-pwd|postgres-pwd|redis-pwd|redis-password|db-pwd|db-password|webhook-secret|github-token|gitee-token|ssl-dns-token|cf-token|ali-key|ali-secret|aws-secret-key|tencent-secret-key|gd-secret|dp-key|webhook-github-token|webhook-gitee-token|aws-access-key|tencent-secret-id|gd-key|env))[[:space:]]+[^[:space:]]+/\1 ***/g' \
    -e 's/(--env=[A-Za-z_][A-Za-z0-9_]*=)[^[:space:]]+/\1***/g')"
  printf '%s' "$raw"
}

_validate_domain() {
  local d="${1:-}"
  [[ -n "$d" ]] || return 1
  [[ "$d" != *"/"* && "$d" != *".."* && "$d" != *" "* ]] || return 1
  [[ "$d" =~ ^(\*\.)?([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] && return 0
  [[ "$d" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] && return 0
  return 1
}

require_domain() {
  local d="${1:-}"
  _validate_domain "$d" || die "无效域名: ${d}（仅允许主机名，禁止路径与 ..）"
}

_validate_rel_subdir() {
  local s="${1:-}"
  [[ -z "$s" ]] && return 0
  [[ "$s" != /* && "$s" != *".."* && "$s" != *"/"*"/"* ]] || return 1
  [[ "$s" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  return 0
}

_validate_git_ref() {
  local r="${1:-}"
  [[ -n "$r" ]] || return 1
  [[ "$r" =~ ^[A-Za-z0-9._/@+-]+$ ]] || return 1
  [[ "$r" != -* ]] || return 1
  [[ "$r" != *".."* ]] || return 1
  return 0
}

_validate_image_ref() {
  local r="${1:-}"
  [[ -n "$r" ]] || return 1
  [[ "$r" =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]*$ ]] || return 1
  [[ "$r" != *..* ]] || return 1
  return 0
}

_validate_port() {
  local p="${1:-}"
  [[ "$p" =~ ^[0-9]+$ ]] || return 1
  (( p >= 1 && p <= 65535 ))
}

_validate_php_version() {
  case "${1:-}" in
    8.2|8.3|8.4|8.5) return 0 ;;
    *) return 1 ;;
  esac
}

_validate_https_url() {
  local u="${1:-}"
  local _https_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+$'
  [[ "$u" =~ $_https_re ]]
}

_validate_git_repo() {
  local r="${1:-}"
  [[ -z "$r" ]] && return 0
  [[ "$r" != -* ]] || return 1
  [[ "$r" =~ ^(git@|ssh://|https://|http://) ]] || [[ "$r" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  [[ "$r" != *"'"* && "$r" != *'"'* && "$r" != *'$'* && "$r" != *'`'* && "$r" != *';'* && "$r" != *'|'* && "$r" != *'&'* ]] || return 1
  return 0
}

_shell_quote() {
  printf '%q' "$1"
}

_conf_get() {
  local file="$1" key="$2" line
  [[ -f "$file" ]] || return 1
  line="$(grep -E "^${key}=" "$file" 2>/dev/null | tail -1 || true)"
  [[ -n "$line" ]] || return 1
  local raw="${line#*=}"
  if declare -F _webhook_unquote_env_value >/dev/null 2>&1; then
    raw="$(_webhook_unquote_env_value "$raw")"
  elif [[ "$raw" == \'*\' || "$raw" == \"*\" ]]; then
    raw="${raw:1:${#raw}-2}"
  fi
  printf '%s' "$raw"
}

_secret_eq() {
  local a="${1:-}" b="${2:-}"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s\0%s' "$a" "$b" | python3 -c 'import hmac,sys
raw=sys.stdin.buffer.read().split(b"\0",1)
left=raw[0]
right=raw[1] if len(raw)>1 else b""
sys.exit(0 if hmac.compare_digest(left, right) else 1)'
    return $?
  fi
  [[ ${#a} -eq ${#b} ]] || return 1
  local i diff=0
  for ((i = 0; i < ${#a}; i++)); do
    [[ "${a:i:1}" = "${b:i:1}" ]] || diff=1
  done
  [[ $diff -eq 0 ]]
}

_redact_log_text() {
  sed -E 's/((password|passwd|pwd|secret|token|authorization)[=:][[:space:]]*)[^[:space:]]+/\1***/Ig'
}

_lib_cleanup_register() {
  local prev
  [[ "${_LIB_CLEANUP_REGISTERED:-0}" = "1" ]] && return 0
  prev="$(trap -p EXIT || true)"
  _LIB_EXIT_PREV="$prev"
  _LIB_CLEANUP_REGISTERED=1
  trap '_lib_cleanup_run' EXIT
}

_lib_cleanup_run() {
  local rc
  rc=$?
  if [[ $rc -ne 0 && "${_CMD_UPDATE_RESTORE:-0}" = "1" ]] && declare -F _cmd_update_restore_backup >/dev/null 2>&1; then
    _cmd_update_restore_backup || warn "更新失败后恢复站点备份失败"
  fi
  [[ -n "${_LIB_TMPDIR:-}" ]] && rm -rf "${_LIB_TMPDIR}"
  [[ -n "${_LIB_TMP_FOR_CLEANUP:-}" ]] && rm -rf "${_LIB_TMP_FOR_CLEANUP}"
  if declare -F _webhook_incoming_file_ok >/dev/null 2>&1; then
    if [[ -n "${_WEBHOOK_BODY_CLEAN:-}" ]] && _webhook_incoming_file_ok "${_WEBHOOK_BODY_CLEAN}"; then
      rm -f "${_WEBHOOK_BODY_CLEAN}"
    fi
    if [[ -n "${_WEBHOOK_HEADERS_CLEAN:-}" ]] && _webhook_incoming_file_ok "${_WEBHOOK_HEADERS_CLEAN}"; then
      rm -f "${_WEBHOOK_HEADERS_CLEAN}"
    fi
  fi
  [[ -n "${_WEBHOOK_SNAP_BODY:-}" ]] && rm -f "${_WEBHOOK_SNAP_BODY}"
  [[ -n "${_WEBHOOK_SNAP_HEADERS:-}" ]] && rm -f "${_WEBHOOK_SNAP_HEADERS}"
  if declare -F _webhook_release_delivery_lock >/dev/null 2>&1; then
    _webhook_release_delivery_lock
  fi
  if [[ -n "${_LIB_EXIT_PREV:-}" ]]; then
    eval "${_LIB_EXIT_PREV#trap -- }" 2>/dev/null || true
  fi
}

# 日志：${DATA_DIR}/logs/<域名>/YYYY-MM-DD.log；无域名时用 _global/YYYY-MM-DD.log
deploy_log_init() {
  local domain="${1:-}" slug base="${DATA_DIR:-/data/docker-lnmp}/logs" day
  day="$(date '+%Y-%m-%d')"
  if [[ -n "$domain" ]]; then
    slug="$(_deploy_log_safe_slug "$domain")"
    mkdir -p "${base}/${slug}"
    LOG_FILE="${base}/${slug}/${day}.log"
    _deploy_log_bound_domain="$domain"
  else
    mkdir -p "${base}/_global"
    LOG_FILE="${base}/_global/${day}.log"
    _deploy_log_bound_domain=""
  fi
  export LOG_FILE
}

deploy_log_bind_domain() {
  local d="${1:-}"
  [[ -z "$d" ]] && return 0
  [[ "$d" = "${_deploy_log_bound_domain:-}" ]] && return 0
  deploy_log_init "$d"
  deploy_log_session_start "${DEPLOY_SESSION_CMD:-deploy-site}" "${DEPLOY_SESSION_ARGS:-}"
}

deploy_log_session_start() {
  local cmd="${1:-deploy-site}" args="${2:-}"
  args="$(_redact_cli_args "$args")"
  info "===== $(date '+%Y-%m-%d %H:%M:%S') START ${cmd} ${args} pid=$$ log=${LOG_FILE} ====="
  [[ -n "${LOG_FILE:-}" ]] && chmod 600 "$LOG_FILE" 2>/dev/null || true
}

_deploy_log_out() {
  if [[ "${DEPLOY_LOG_TEE:-0}" = "1" && -n "${LOG_FILE:-}" ]]; then
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE"
  fi
  printf '%s\n' "$1"
}

ops_notify() {
  local content="$1" url payload envf
  envf="${DATA_DIR:-/data/docker-lnmp}/webhook/listener.env"
  url="${WEBHOOK_NOTIFY_URL:-}"
  [[ -n "$url" ]] || url="$(_conf_get "${CONF_FILE:-/etc/lnmp-env.conf}" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  [[ -n "$url" ]] || url="$(_conf_get "$envf" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  if declare -F _webhook_unquote_env_value >/dev/null 2>&1; then
    url="$(_webhook_unquote_env_value "$url")"
  fi
  [[ -n "$url" ]] || return 0
  command -v python3 &>/dev/null && command -v curl &>/dev/null || return 0
  payload="$(NOTIFY_URL="$url" python3 -c '
import json, os, sys
content = sys.argv[1]
url = os.environ.get("NOTIFY_URL", "")
if "dingtalk.com" in url:
    body = {"msgtype": "markdown", "markdown": {"title": content.splitlines()[0][:80] if content else "部署异常", "text": content}}
else:
    body = {"msgtype": "markdown", "markdown": {"content": content}}
print(json.dumps(body, ensure_ascii=False))
' "$content")" || return 0
  curl -fsS --connect-timeout 8 --max-time 15 -H 'Content-Type: application/json' -d "$payload" "$url" >/dev/null 2>&1 || true
}

ops_notify_exception() {
  local title="$1" err="$2" host site cmd args logtail md
  host="$(hostname -s 2>/dev/null || hostname || echo unknown)"
  site="${_deploy_log_bound_domain:-${DOMAIN:-—}}"
  cmd="${DEPLOY_SESSION_CMD:-}"
  args="$(_redact_cli_args "${DEPLOY_SESSION_ARGS:-}")"
  logtail=""
  if [[ -n "${LOG_FILE:-}" && -f "$LOG_FILE" ]]; then
    logtail="$(tail -n 20 "$LOG_FILE" 2>/dev/null | sed 's/`/'"'"'/g' | _redact_log_text || true)"
  fi
  md="$(printf '**%s**\n> <font color="warning">%s</font>\n\n- 主机: `%s`\n- 站点: `%s`\n- 时间: `%s`\n- pid: `%s`' \
    "$title" "$err" "$host" "$site" "$(date '+%Y-%m-%d %H:%M:%S')" "$$")"
  [[ -n "$cmd" ]] && md+=$(printf '\n- 命令: `%s %s`' "$cmd" "$args")
  [[ -n "${LOG_FILE:-}" ]] && md+=$(printf '\n- 日志: `%s`' "$LOG_FILE")
  [[ -n "$logtail" ]] && md+=$(printf '\n\n**日志尾部**\n<pre>%s</pre>' "$logtail")
  ops_notify "$md"
  _ops_notified=1
}

die() {
  if [[ "${DEPLOY_LOG_TEE:-0}" = "1" && -n "${LOG_FILE:-}" ]]; then
    printf '[%s] ✗ %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"
  fi
  printf '✗ %s\n' "$*" >&2
  if [[ "${_ops_notified:-0}" != "1" ]] && ! interactive_tty_ok; then
    ops_notify_exception "部署异常" "$*"
  fi
  exit 1
}
info() { _deploy_log_out "  $*"; }
ok()   { _deploy_log_out "  ✓ $*"; }
warn() { _deploy_log_out "  ! $*"; }
hr()   { _deploy_log_out "══════════════════════════════════════════════"; }

interactive_tty_ok() {
  [[ -e /dev/tty ]] && { : >/dev/tty; } 2>/dev/null
}

# init.sh 等将 stdout 重定向到 tee 管道时，交互菜单须直接写终端
_ui_tty() {
  if interactive_tty_ok; then
    printf '%s\n' "$@" >/dev/tty
  else
    printf '%s\n' "$@"
  fi
}

_ui_wait_enter() {
  interactive_tty_ok || return 0
  printf '\n按回车返回菜单...' >/dev/tty
  read -r _ </dev/tty 2>/dev/null || true
  printf '\n' >/dev/tty
}

confirm() {
  local msg="${1:-确认？}" default="${2:-y}" ans=""
  local prompt_str="[Y/n]"; [[ "$default" != "y" ]] && prompt_str="[y/N]"
  if interactive_tty_ok; then
    printf '  %s %s: ' "${msg}" "${prompt_str}" >/dev/tty
    read -r ans </dev/tty 2>/dev/null || ans=""
    printf '\n' >/dev/tty
  else
    read -rp "  ${msg} ${prompt_str}: " ans || ans=""
  fi
  ans=${ans:-$default}
  [[ "$ans" =~ ^[yY]$ ]]
}

prompt() {
  local msg="$1" default="${2:-}" var=""
  if interactive_tty_ok; then
    _ui_tty ""
    if [[ -n "$default" ]]; then
      _ui_tty "  ${msg}（回车 = ${default}）"
    else
      _ui_tty "  ${msg}"
    fi
    _ui_tty ""
    printf '  请输入: ' >/dev/tty
    read -r var </dev/tty || var=""
    printf '\n' >/dev/tty
  else
    echo ""
    if [[ -n "$default" ]]; then
      info "${msg}（回车 = ${default}）"
    else
      info "${msg}"
    fi
    echo ""
    read -rp "  请输入: " var || var=""
  fi
  PROMPT_RESULT="${var:-$default}"
}

# 交互：warn 并 return 1（回到菜单）；非 TTY：die
menu_fail() {
  if interactive_tty_ok; then
    warn "$1"
    return 1
  fi
  die "$1"
}

# 循环直到非空；非 TTY 空输入则 die
prompt_required() {
  local msg="$1" default="${2:-}"
  while true; do
    prompt "$msg" "$default"
    [[ -n "$PROMPT_RESULT" ]] && return 0
    if interactive_tty_ok; then
      warn "不能为空"
    else
      die "${msg} 不能为空"
    fi
  done
}

# 敏感输入：不回显到 stdout（禁止 $(prompt_secret)）
prompt_secret() {
  local msg="$1" var=""
  echo ""
  info "${msg}"
  echo ""
  if interactive_tty_ok; then
    read -rsp "  请输入: " var </dev/tty || var=""
    echo "" >/dev/tty 2>/dev/null || echo ""
  else
    read -rsp "  请输入: " var || var=""
    echo ""
  fi
  PROMPT_RESULT="$var"
}

# 禁止 $(prompt)；调用后读 PROMPT_RESULT

# 禁止 $(menu_select)；调用后读 MENU_SELECT_RESULT
menu_select() {
  local title="$1"; shift
  local -a items=("$@")
  local choice raw i n="${#items[@]}"
  if interactive_tty_ok; then
    _ui_tty ""
    _ui_tty "  ${title}"
    _ui_tty ""
    for i in "${!items[@]}"; do
      _ui_tty "    $((i + 1))) ${items[$i]}"
    done
    _ui_tty ""
  else
    echo ""
    info "$title"
    echo ""
    for i in "${!items[@]}"; do
      info "    $((i + 1))) ${items[$i]}"
    done
    echo ""
  fi
  while true; do
    if interactive_tty_ok; then
      printf '  选择 [1-%s] (回车=第1项): ' "$n" >/dev/tty
      read -r raw </dev/tty 2>/dev/null || raw=""
      printf '\n' >/dev/tty
    else
      read -rp "  选择 [1-${n}] (回车=第1项): " raw || raw=""
    fi
    if [[ -z "$raw" ]]; then
      choice=0
      break
    fi
    if [[ "$raw" =~ ^[1-9][0-9]*$ ]]; then
      choice=$((raw - 1))
      [[ $choice -ge 0 && $choice -lt $n ]] && break
    fi
    if interactive_tty_ok; then
      _ui_tty "  无效输入，请输入 1-${n}"
    else
      warn "无效输入，请输入 1-${n}"
    fi
  done
  MENU_SELECT_RESULT=$choice
}

devops_bash_c() {
  local _fnm="${FNM_BIN_DIR:-/usr/local/fnm}"
  local _home _uid _gid _script
  _home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
  [[ -n "$_home" ]] || return 1
  _uid="$(id -u "${DEVOPS_USER}")"
  _gid="$(id -g "${DEVOPS_USER}")"
  _script="
export HOME=\"$(_shell_quote "${_home}")\"
export USER=\"$(_shell_quote "${DEVOPS_USER}")\"
export LOGNAME=\"$(_shell_quote "${DEVOPS_USER}")\"
export FNM_DIR=\"\$HOME/.local/share/fnm\"
export FNM_NODE_DIST_MIRROR=\"$(_shell_quote "${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}")\"
export PATH=\"${_fnm}:\$HOME/.local/share/fnm/aliases/default/bin:\$PATH\"
mkdir -p \"\$HOME/.local/share/fnm\" \"\$HOME/.local/state/fnm_multishells\"
if command -v fnm >/dev/null 2>&1; then
  eval \"\$(fnm env --shell bash)\"
  fnm use default >/dev/null 2>&1 || fnm use $(_shell_quote "${NODE_VERSION:-22}") >/dev/null 2>&1 || true
fi
$1
"
  if [[ "$(id -un)" = "${DEVOPS_USER}" ]]; then
    /bin/bash -c "${_script}"
  elif command -v setpriv >/dev/null 2>&1; then
    setpriv --reuid="${_uid}" --regid="${_gid}" --init-groups -- /bin/bash -c "${_script}"
  elif command -v runuser >/dev/null 2>&1; then
    runuser -u "${DEVOPS_USER}" -- /bin/bash -c "${_script}"
  else
    su "${DEVOPS_USER}" -s /bin/bash -c "${_script}"
  fi
}

_php_ext_loaded() {
  local cname="$1" e="$2"
  [[ "$e" =~ ^[A-Za-z0-9_]+$ ]] || return 1
  docker exec "$cname" php -r "exit(extension_loaded('${e}') ? 0 : 1);" 2>/dev/null
}

_php_ext_pending_file() {
  printf '%s/php/%s.ext-restart-needed' "${DATA_DIR:-/data/docker-lnmp}" "$1"
}

_php_iso_to_epoch() {
  local iso="$1"
  date -d "$iso" +%s 2>/dev/null && return 0
  python3 -c 'import sys,datetime
s=sys.argv[1].replace("Z","+00:00")
if "." in s:
    head, rest = s.split(".", 1)
    frac = ""
    tz = ""
    for i, ch in enumerate(rest):
        if ch.isdigit():
            frac += ch
        else:
            tz = rest[i:]
            break
    s = head + "." + frac[:6] + tz
print(int(datetime.datetime.fromisoformat(s).timestamp()))
' "$iso"
}

_php_file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

_php_ext_restart_satisfied() {
  local cname="$1" pending started started_epoch pending_epoch
  pending="$(_php_ext_pending_file "$cname")"
  [[ -f "$pending" ]] || return 0
  started="$(docker inspect -f '{{.State.StartedAt}}' "$cname" 2>/dev/null)" || return 1
  started_epoch="$(_php_iso_to_epoch "$started")" || return 1
  pending_epoch="$(_php_file_mtime "$pending")" || return 1
  if [[ "$started_epoch" -gt "$pending_epoch" ]]; then
    rm -f "$pending"
    return 0
  fi
  return 1
}

_php_ext_mark_restart_needed() {
  local pending
  pending="$(_php_ext_pending_file "$1")"
  mkdir -p "$(dirname "$pending")"
  : > "$pending"
}

_php_ext_clear_restart_needed() {
  rm -f "$(_php_ext_pending_file "$1")"
}

_php_apt_clear() {
  local cname="$1"
  docker exec -u root "$cname" sh -c '
    i=0
    while [ "$i" -lt 30 ]; do
      if flock -n /var/lib/dpkg/lock-frontend true 2>/dev/null && flock -n /var/lib/apt/lists/lock true 2>/dev/null; then
        DEBIAN_FRONTEND=noninteractive dpkg --configure -a >/dev/null 2>&1 || true
        exit 0
      fi
      i=$((i+1))
      sleep 1
    done
    exit 1
  '
}

_php_apt_wait() {
  local cname="$1"
  docker exec -u root "$cname" sh -c '
    i=0
    while [ "$i" -lt 30 ]; do
      flock -n /var/lib/apt/lists/lock true 2>/dev/null || { i=$((i+1)); sleep 1; continue; }
      flock -n /var/lib/dpkg/lock-frontend true 2>/dev/null || { i=$((i+1)); sleep 1; continue; }
      exit 0
    done
    exit 1
  '
}

_php_os_mirror_host() {
  local h="${ALPINE_MIRROR:-}"
  [[ -n "$h" ]] || return 1
  [[ "$h" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 PHP 系统源主机名: ${h}"
  printf '%s' "$h"
}

_php_container_os_mirror() {
  local cname="$1" host
  host="$(_php_os_mirror_host)" || return 0
  info "容器 ${cname} 使用软件源 ${host}"
  docker exec -u root -e "_MIRROR=${host}" "$cname" sh -c '
    if grep -qi alpine /etc/os-release 2>/dev/null; then
        sed -i "s#https\?://dl-cdn.alpinelinux.org/alpine#https://${_MIRROR}/alpine#g" /etc/apk/repositories 2>/dev/null || true
    else
      for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [ -f "$f" ] || continue
        sed -i "s#https\?://deb.debian.org#https://${_MIRROR}#g" "$f"
        sed -i "s#https\?://security.debian.org#https://${_MIRROR}/debian-security#g" "$f"
      done
    fi
  '
}

_docker_name_running() {
  local names
  names="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  [[ $'\n'"${names}"$'\n' == *$'\n'"${1}"$'\n'* ]]
}

_web_container() {
  if _docker_name_running lnmp-php; then
    printf 'lnmp-php'
  elif _docker_name_running lnmp-caddy; then
    printf 'lnmp-caddy'
  else
    printf 'lnmp-php'
  fi
}

_web_bin() {
  local c="${1:-$(_web_container)}" b
  b="$(docker exec "$c" sh -c '
    if test -x /usr/local/bin/frankenphp; then printf %s /usr/local/bin/frankenphp
    elif test -x /usr/bin/caddy; then printf %s /usr/bin/caddy
    elif test -x /usr/local/bin/caddy; then printf %s /usr/local/bin/caddy
    else printf %s caddy
    fi
  ' 2>/dev/null)" || true
  printf '%s' "${b:-caddy}"
}

caddy_validate() {
  local c="${1:-$(_web_container)}"
  docker exec "$c" "$(_web_bin "$c")" validate --config /etc/caddy/Caddyfile
}

caddy_reload() {
  local c="${1:-$(_web_container)}"
  docker exec "$c" "$(_web_bin "$c")" reload --config /etc/caddy/Caddyfile
}

_caddy_reload_soft() {
  local msg="${1:-Caddy 已 reload}"
  local c; c="$(_web_container)"
  if _docker_name_running "$c"; then
    if caddy_validate "$c"; then
      caddy_reload "$c" 2>/dev/null && ok "$msg" || warn "Caddy reload 失败"
    else
      warn "Caddy 配置校验失败，未 reload"
    fi
  fi
}

_php_franken_ok() {
  local v="${1:-}"
  [[ "$v" =~ ^[0-9]+\.[0-9]+$ ]] || return 1
  _lv_ge "$v" "8.2" && _lv_ge "8.5" "$v"
}

# 主.次版本号比较：_lv_ge "5.7" "5.6" → 0
_lv_ge() {
  local a="$1" b="$2" a1 a2 b1 b2
  a1="${a%%.*}"; a2="${a#*.}"; [[ "$a2" = "$a" ]] && a2=0
  b1="${b%%.*}"; b2="${b#*.}"; [[ "$b2" = "$b" ]] && b2=0
  a1="${a1//[^0-9]/}"; a2="${a2%%.*}"; a2="${a2//[^0-9]/}"
  b1="${b1//[^0-9]/}"; b2="${b2%%.*}"; b2="${b2//[^0-9]/}"
  : "${a1:=0}"; : "${a2:=0}"; : "${b1:=0}"; : "${b2:=0}"
  if [[ $a1 -ne $b1 ]]; then [[ $a1 -gt $b1 ]]; return $?; fi
  [[ $a2 -ge $b2 ]]
}

_ensure_lnmp_docker_helper_root() {
  local sudo_tmp src
  [[ "$(id -u)" -eq 0 ]] || return 1
  mkdir -p /usr/local/libexec
  src="${SCRIPT_DIR:-}/scripts/lnmp-docker"
  if [[ -f "$src" ]]; then
    install -m 755 "$src" /usr/local/libexec/lnmp-docker || return 1
  elif [[ ! -x /usr/local/libexec/lnmp-docker ]]; then
    return 1
  fi
  sudo_tmp="$(mktemp)" || return 1
  printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *\n' "${DEVOPS_USER:-devops}" > "$sudo_tmp"
  chmod 440 "$sudo_tmp"
  command -v visudo >/dev/null 2>&1 || { rm -f "$sudo_tmp"; return 1; }
  visudo -cf "$sudo_tmp" >/dev/null 2>&1 || { rm -f "$sudo_tmp"; return 1; }
  mv "$sudo_tmp" /etc/sudoers.d/lnmp-docker
  chmod 440 /etc/sudoers.d/lnmp-docker
}

_migrate_devops_schedule_cron() {
  local existing rewritten line changed=0
  [[ "$(id -u)" -eq 0 ]] || return 0
  id "${DEVOPS_USER:-devops}" &>/dev/null || return 0
  command -v crontab >/dev/null 2>&1 || return 0
  existing="$(crontab -u "${DEVOPS_USER:-devops}" -l 2>/dev/null || true)"
  [[ -n "$existing" ]] || return 0
  rewritten=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == *"docker exec"* && "$line" == *"schedule:run"* && "$line" != *"lnmp-docker"* ]]; then
      line="${line/docker exec/sudo -n /usr/local/libexec/lnmp-docker exec}"
      changed=1
    fi
    rewritten="${rewritten}${line}"$'\n'
  done <<< "$existing"
  [[ "$changed" -eq 1 ]] || return 0
  printf '%s' "$rewritten" | crontab -u "${DEVOPS_USER:-devops}" -
}

_drop_devops_docker_group() {
  local u in_docker=0
  if getent group docker >/dev/null 2>&1; then
    for u in "${DEVOPS_USER:-devops}" "${WHEEL_USER:-}"; do
      [[ -n "$u" ]] || continue
      id -nG "$u" 2>/dev/null | grep -qw docker && in_docker=1
    done
  fi
  if [[ "$(id -u)" -eq 0 ]]; then
    if [[ "$in_docker" -eq 1 ]] || crontab -u "${DEVOPS_USER:-devops}" -l 2>/dev/null | grep -q 'docker exec.*schedule:run'; then
      _ensure_lnmp_docker_helper_root || return 0
      _migrate_devops_schedule_cron || true
    fi
  fi
  getent group docker >/dev/null 2>&1 || return 0
  for u in "${DEVOPS_USER:-devops}" "${WHEEL_USER:-}"; do
    [[ -n "$u" ]] || continue
    gpasswd -d "$u" docker >/dev/null 2>&1 || true
  done
}

# RHEL/Amazon Linux: cronie；Debian/Ubuntu: cron
_devops_crontab() {
  if [[ "$(id -u)" -eq 0 ]]; then
    crontab -u "${DEVOPS_USER}" "$@"
  else
    crontab "$@"
  fi
}

_cron_site_marker() {
  printf '# lnmp-site:%s' "$1"
}

_cron_line_matches_site() {
  local line="$1" domain="$2" cron_log="${3:-}" art="${4:-}"
  local marker
  marker="$(_cron_site_marker "$domain")"
  if [[ "$line" == "$marker" || "$line" == *" ${marker}" ]]; then
    return 0
  fi
  if [[ -n "$cron_log" ]]; then
    [[ "$line" == *">> ${cron_log}" || "$line" == *">> ${cron_log} "* ]] && return 0
  fi
  if [[ -n "$art" ]]; then
    [[ "$line" == *" ${art} "* || "$line" == *" ${art}" ]] && return 0
  fi
  return 1
}

_cron_text_has_site() {
  local text="$1" domain="$2" cron_log="${3:-}" art="${4:-}" line
  while IFS= read -r line || [[ -n "$line" ]]; do
    _cron_line_matches_site "$line" "$domain" "$cron_log" "$art" && return 0
  done <<< "$text"
  return 1
}

_cron_text_without_site() {
  local text="$1" domain="$2" cron_log="${3:-}" art="${4:-}" line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue
    _cron_line_matches_site "$line" "$domain" "$cron_log" "$art" && continue
    printf '%s\n' "$line"
  done <<< "$text"
}

ensure_crontab() {
  command -v crontab &>/dev/null && return 0
  info "安装 cron（未找到 crontab）..."
  if command -v dnf &>/dev/null; then
    dnf install -y cronie 2>/dev/null || return 1
    systemctl enable --now crond 2>/dev/null || true
  elif command -v yum &>/dev/null; then
    yum install -y cronie 2>/dev/null || return 1
    systemctl enable --now crond 2>/dev/null || true
  elif command -v apt-get &>/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get update -y || return 1
    DEBIAN_FRONTEND=noninteractive apt-get install -y cron 2>/dev/null || return 1
    systemctl enable --now cron 2>/dev/null || true
  else
    return 1
  fi
  command -v crontab &>/dev/null
}
