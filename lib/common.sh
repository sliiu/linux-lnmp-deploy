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
    --mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password|--db-pwd|--db-password|--webhook-secret|--webhook-notify-url|--github-token|--gitee-token|--ssl-dns-token|--cf-token|--ali-key|--ali-secret|--aws-secret-key|--tencent-secret-key|--gd-secret|--dp-key|--webhook-github-token|--webhook-gitee-token|--aws-access-key|--tencent-secret-id|--gd-key|--mercure-publisher-key|--mercure-subscriber-key|--env)
      return 0
      ;;
  esac
  return 1
}

_redact_cli_argv() {
  local out="" tok key skip_next=0 skip_env=0 env_kv env_key
  for tok in "$@"; do
    if [[ "$skip_next" -eq 1 ]]; then
      if [[ "$skip_env" -eq 1 && "$tok" == *=* ]]; then
        env_key="${tok%%=*}"
        out+="${env_key}=*** "
      else
        out+="*** "
      fi
      skip_next=0
      skip_env=0
      continue
    fi
    case "$tok" in
      MERCURE_PUBLISHER_JWT_KEY=*|MERCURE_SUBSCRIBER_JWT_KEY=*)
        key="${tok%%=*}"
        out+="${key}=*** "
        continue
        ;;
      --*=*)
        key="${tok%%=*}"
        if _redact_cli_secret_flag "$key"; then
          if [[ "$key" = "--env" ]]; then
            env_kv="${tok#--env=}"
            if [[ "$env_kv" == *=* ]]; then
              env_key="${env_kv%%=*}"
              out+="--env=${env_key}=*** "
            else
              out+="--env=*** "
            fi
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
      [[ "$tok" = "--env" ]] && skip_env=1 || skip_env=0
      continue
    fi
    out+="${tok} "
  done
  printf '%s' "${out% }"
}

_redact_cli_args() {
  local raw="${1:-}"
  [[ -n "$raw" ]] || return 0
  local -a words=()
  read -r -a words <<< "$raw"
  local out="" tok key env_kv env_key need_val=0 need_env=0 swallow_cont=0
  for tok in ${words[@]+"${words[@]}"}; do
    if [[ "$need_val" -eq 1 ]]; then
      if [[ "$need_env" -eq 1 && "$tok" == *=* ]]; then
        env_key="${tok%%=*}"
        out+="${env_key}=*** "
      else
        out+="*** "
      fi
      need_val=0
      need_env=0
      swallow_cont=1
      continue
    fi
    if [[ "$swallow_cont" -eq 1 ]]; then
      case "$tok" in
        -*|add|update|config|edit|remove|list|status|ssl|webhook|rollback|doctor|backup|logs|restart|maintenance|install|uninstall|account|link)
          swallow_cont=0
          ;;
        *)
          continue
          ;;
      esac
    fi
    case "$tok" in
      MERCURE_PUBLISHER_JWT_KEY=*|MERCURE_SUBSCRIBER_JWT_KEY=*)
        key="${tok%%=*}"
        out+="${key}=*** "
        swallow_cont=1
        continue
        ;;
      --*=*)
        key="${tok%%=*}"
        if _redact_cli_secret_flag "$key"; then
          if [[ "$key" = "--env" ]]; then
            env_kv="${tok#--env=}"
            if [[ "$env_kv" == *=* ]]; then
              env_key="${env_kv%%=*}"
              out+="--env=${env_key}=*** "
            else
              out+="--env=*** "
            fi
          else
            out+="${key}=*** "
          fi
          swallow_cont=1
          continue
        fi
        ;;
    esac
    if _redact_cli_secret_flag "$tok"; then
      out+="${tok} "
      need_val=1
      [[ "$tok" = "--env" ]] && need_env=1 || need_env=0
      continue
    fi
    out+="${tok} "
  done
  printf '%s' "${out% }"
}

_validate_domain() {
  local d="${1:-}"
  [[ -n "$d" && ${#d} -le 253 ]] || return 1
  [[ "$d" != *"/"* && "$d" != *".."* && "$d" != *" "* && "$d" != *"*"* ]] || return 1
  [[ "$d" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+([A-Za-z]{2,63}|[Xx][Nn]--[A-Za-z0-9-]{1,58}[A-Za-z0-9])$ ]]
}

require_domain() {
  local d="${1:-}"
  _validate_domain "$d" || die "无效域名: ${d}（仅允许标准多级域名，禁止通配符 *、单标签名、路径与 ..）"
}

_validate_rel_subdir() {
  local s="${1:-}" seg
  [[ -z "$s" ]] && return 0
  [[ "$s" != /* && "$s" != *"//"* ]] || return 1
  s="${s%/}"
  [[ -n "$s" ]] || return 1
  [[ "$s" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  local IFS='/'
  local -a parts=()
  read -r -a parts <<< "$s"
  for seg in ${parts[@]+"${parts[@]}"}; do
    [[ -n "$seg" && "$seg" != "." && "$seg" != ".." && "$seg" != ".git" ]] || return 1
  done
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

_shell_unquote_bash() {
  local s="${1:-}" out="" mode="none" len i ch nxt
  s="${s%$'\r'}"
  len=${#s}
  for ((i = 0; i < len; i++)); do
    ch="${s:i:1}"
    case "$mode" in
      none)
        if [[ "$ch" = '$' && $((i + 1)) -lt $len && "${s:i+1:1}" = "'" ]]; then
          mode="ansic"
          i=$((i + 1))
        elif [[ "$ch" = "'" ]]; then
          mode="sq"
        elif [[ "$ch" = '"' ]]; then
          mode="dq"
        elif [[ "$ch" = '\' ]]; then
          if ((i + 1 < len)); then
            i=$((i + 1))
            out+="${s:i:1}"
          fi
        else
          out+="$ch"
        fi
        ;;
      sq)
        if [[ "$ch" = "'" ]]; then
          mode="none"
        else
          out+="$ch"
        fi
        ;;
      dq)
        if [[ "$ch" = '"' ]]; then
          mode="none"
        elif [[ "$ch" = '\' && $((i + 1)) -lt $len ]]; then
          nxt="${s:i+1:1}"
          case "$nxt" in
            '"'|'\'|'$'|'`')
              out+="$nxt"
              i=$((i + 1))
              ;;
            *)
              out+="$ch"
              ;;
          esac
        else
          out+="$ch"
        fi
        ;;
      ansic)
        if [[ "$ch" = "'" ]]; then
          mode="none"
        elif [[ "$ch" = '\' && $((i + 1)) -lt $len ]]; then
          i=$((i + 1))
          nxt="${s:i:1}"
          case "$nxt" in
            n) out+=$'\n' ;;
            r) out+=$'\r' ;;
            t) out+=$'\t' ;;
            '\') out+='\' ;;
            "'") out+="'" ;;
            '"') out+='"' ;;
            *) out+="$nxt" ;;
          esac
        else
          out+="$ch"
        fi
        ;;
    esac
  done
  printf '%s' "$out"
}

_shell_unquote_value() {
  local raw="${1:-}"
  raw="${raw%$'\r'}"
  [[ -n "$raw" ]] || return 0
  if [[ "$raw" == "$'"*"'" ]] || ! command -v python3 >/dev/null 2>&1; then
    _shell_unquote_bash "$raw"
    return 0
  fi
  python3 -c 'import shlex, sys
s = sys.argv[1]
try:
    xs = shlex.split(s, posix=True)
    print(xs[0] if xs else "", end="")
except ValueError:
    sys.exit(1)
' "$raw" 2>/dev/null || _shell_unquote_bash "$raw"
}

_conf_get() {
  local file="$1" key="$2" line="" cur
  [[ -f "$file" && -r "$file" ]] || return 1
  while IFS= read -r cur || [[ -n "$cur" ]]; do
    cur="${cur%$'\r'}"
    if [[ "$cur" == "${key}="* ]]; then
      line="$cur"
    fi
  done < "$file"
  [[ -n "$line" ]] || return 1
  local raw="${line#*=}"
  _shell_unquote_value "$raw"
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
  sed -E \
    -e 's/([Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn][=:][[:space:]]*(([Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc]|[Tt][Oo][Kk][Ee][Nn]|[Dd][Ii][Gg][Ee][Ss][Tt])[[:space:]]+)?)[^[:space:]"'\'']+/\1***/g' \
    -e 's/(([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Pp][Ww][Dd]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn])[=:][[:space:]]*)[^[:space:]&"'\'']+/\1***/g' \
    -e 's/((webhook\/send\?key|robot\/send\?access_token)=)[^[:space:]&"'\'']+/\1***/g'
}

_lib_extract_trap_cmd() {
  local spec="${1:-}"
  [[ -n "$spec" ]] || return 0
  spec="${spec#trap -- }"
  spec="${spec% EXIT}"
  spec="${spec% SIGEXIT}"
  _shell_unquote_bash "$spec"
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
  local rc prev_cmd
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
  if [[ "${_OPS_NOTIFY_CTX_KEEP:-0}" != "1" ]]; then
    rm -f "$(_ops_notify_ctx_path)" 2>/dev/null || true
  fi
  if declare -F _webhook_release_delivery_lock >/dev/null 2>&1; then
    _webhook_release_delivery_lock
  fi
  if [[ -n "${_LIB_EXIT_PREV:-}" ]]; then
    prev_cmd="$(_lib_extract_trap_cmd "${_LIB_EXIT_PREV}")"
    if [[ -n "$prev_cmd" && "$prev_cmd" != "_lib_cleanup_run" ]]; then
      eval "$prev_cmd" 2>/dev/null || true
    fi
  fi
  return "$rc"
}

_devops_primary_group() {
  local u="${1:-${DEVOPS_USER:-devops}}"
  id -gn "$u" 2>/dev/null || printf '%s' "$u"
}

# 日志：优先 ${DATA_DIR}/logs/<域名>/YYYY-MM-DD.log；非 root 无写权限时回退 ${DATA_DIR}/webhook/logs，再回退 /tmp
deploy_log_init() {
  local domain="${1:-}" slug sub day cand sub_dir candidate_file picked="" tmp_fallback _dg=""
  local data_root="${DATA_DIR:-/data/docker-lnmp}"
  tmp_fallback="/tmp/lnmp-deploy-logs-$(id -u)"
  day="$(date '+%Y-%m-%d')"
  if [[ -n "$domain" ]]; then
    slug="$(_deploy_log_safe_slug "$domain")"
    sub="$slug"
    _deploy_log_bound_domain="$domain"
  else
    sub="_global"
    _deploy_log_bound_domain=""
  fi
  if [[ "$(id -u)" -eq 0 ]] && id "${DEVOPS_USER:-devops}" &>/dev/null; then
    _dg="$(_devops_primary_group)"
  fi
  for cand in "${data_root}/logs" "${data_root}/webhook/logs" "$tmp_fallback"; do
    sub_dir="${cand}/${sub}"
    candidate_file="${sub_dir}/${day}.log"
    if [[ "$cand" = "$tmp_fallback" ]]; then
      ( umask 077; mkdir -p "$cand" ) 2>/dev/null || true
    fi
    if mkdir -p "$sub_dir" 2>/dev/null && { : >> "$candidate_file"; } 2>/dev/null; then
      if [[ "$cand" != "$tmp_fallback" ]]; then
        if [[ -n "$_dg" ]]; then
          chgrp "$_dg" "$sub_dir" "$candidate_file" 2>/dev/null || true
          chmod 2770 "$sub_dir" 2>/dev/null || chmod 0770 "$sub_dir" 2>/dev/null || true
        elif [[ "$(id -u)" -ne 0 && -O "$sub_dir" ]]; then
          # 非 root（devops）新建子目录：已继承 setgid 组，但 umask 022 会得到 2755，显式收敛为 2770
          chmod 2770 "$sub_dir" 2>/dev/null || chmod 0770 "$sub_dir" 2>/dev/null || true
        fi
        chmod 660 "$candidate_file" 2>/dev/null || true
      else
        chmod 600 "$candidate_file" 2>/dev/null || true
      fi
      picked="$candidate_file"
      break
    fi
  done
  LOG_FILE="$picked"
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
  local cmd="${1:-deploy-site}" args="${2:-}" data_root="${DATA_DIR:-/data/docker-lnmp}" _dg=""
  args="$(_redact_cli_args "$args")"
  info "===== $(date '+%Y-%m-%d %H:%M:%S') START ${cmd} ${args} pid=$$ log=${LOG_FILE:-} ====="
  if [[ -n "${LOG_FILE:-}" ]]; then
    case "$LOG_FILE" in
      "${data_root}/logs/"*|"${data_root}/webhook/logs/"*)
        if [[ "$(id -u)" -eq 0 ]] && id "${DEVOPS_USER:-devops}" &>/dev/null; then
          _dg="$(_devops_primary_group)"
          { chgrp "$_dg" "$LOG_FILE"; } 2>/dev/null || true
        fi
        { chmod 660 "$LOG_FILE"; } 2>/dev/null || true
        ;;
      *)
        { chmod 600 "$LOG_FILE"; } 2>/dev/null || true
        ;;
    esac
  fi
}

_deploy_log_append() {
  local text="$1" dir
  [[ "${DEPLOY_LOG_TEE:-0}" = "1" && -n "${LOG_FILE:-}" ]] || return 0
  dir="$(dirname "$LOG_FILE")"
  {
    [[ -d "$dir" ]] || mkdir -p "$dir"
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$text" >> "$LOG_FILE"
  } 2>/dev/null || true
}

_deploy_log_out() {
  _deploy_log_append "$1"
  if [[ "${DEPLOY_LOG_QUIET_STDOUT:-0}" = "1" ]]; then
    return 0
  fi
  printf '%s\n' "$1"
}

deploy_log_bootstrap_entrypoint() {
  local mode="${1:-normal}" cmd0="${2:-deploy-site.sh}"
  if [[ $# -ge 2 ]]; then
    shift 2
  else
    shift $#
  fi
  local _quiet_stdout="${DEPLOY_LOG_QUIET_STDOUT:-0}" _arg
  for _arg in "$@"; do
    [[ "$_arg" = "--" ]] && break
    if [[ "$_arg" = "--json" || "$_arg" = "--export" ]]; then
      _quiet_stdout=1
      break
    fi
  done
  export DEPLOY_LOG_QUIET_STDOUT="$_quiet_stdout"

  case "$mode" in
    webhook_serve)
      if [[ "$(id -u)" -ne 0 ]]; then
        export DEPLOY_LOG_TEE=0
        LOG_FILE=""
        export LOG_FILE
        return 0
      fi
      ;;
    webhook_handle)
      if [[ "$(id -u)" -ne 0 ]]; then
        export DEPLOY_SESSION_CMD="$cmd0"
        DEPLOY_SESSION_ARGS="$(_redact_cli_argv "$@")"
        export DEPLOY_SESSION_ARGS
        if [[ -d "${DATA_DIR:-/data/docker-lnmp}/logs" && -w "${DATA_DIR:-/data/docker-lnmp}/logs" ]]; then
          export DEPLOY_LOG_TEE=1
          deploy_log_init ""
          deploy_log_session_start "$cmd0" "${DEPLOY_SESSION_ARGS}"
        elif mkdir -p "${DATA_DIR:-/data/docker-lnmp}/webhook/logs/_global" 2>/dev/null; then
          chmod 700 "${DATA_DIR:-/data/docker-lnmp}/webhook/logs" 2>/dev/null || true
          export DEPLOY_LOG_TEE=1
          LOG_FILE="${DATA_DIR:-/data/docker-lnmp}/webhook/logs/_global/$(date '+%Y-%m-%d').log"
          export LOG_FILE
          deploy_log_session_start "$cmd0" "${DEPLOY_SESSION_ARGS}"
        else
          export DEPLOY_LOG_TEE=0
          LOG_FILE=""
          export LOG_FILE
        fi
        return 0
      fi
      ;;
    normal)
      ;;
    *)
      die "未知日志初始化模式: ${mode}"
      ;;
  esac

  local _logs_dir="${DATA_DIR:-/data/docker-lnmp}/logs"
  mkdir -p "$_logs_dir" 2>/dev/null || true
  if [[ "$(id -u)" -eq 0 ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chown "root:$(_devops_primary_group)" "$_logs_dir" 2>/dev/null || true
      chmod 2770 "$_logs_dir" 2>/dev/null || true
    else
      chmod 700 "$_logs_dir" 2>/dev/null || true
    fi
  elif [[ -d "$_logs_dir" && -O "$_logs_dir" ]]; then
    if id "${DEVOPS_USER:-devops}" &>/dev/null; then
      chgrp "$(_devops_primary_group)" "$_logs_dir" 2>/dev/null || true
      chmod 2770 "$_logs_dir" 2>/dev/null || chmod 0770 "$_logs_dir" 2>/dev/null || true
    else
      chmod 700 "$_logs_dir" 2>/dev/null || true
    fi
  fi
  export DEPLOY_LOG_TEE=1
  export DEPLOY_SESSION_CMD="$cmd0"
  DEPLOY_SESSION_ARGS="$(_redact_cli_argv "$@")"
  export DEPLOY_SESSION_ARGS
  deploy_log_init ""
  deploy_log_session_start "$cmd0" "${DEPLOY_SESSION_ARGS}"
}

_OPS_NOTIFY_SITE=""
_OPS_NOTIFY_REPO=""
_OPS_NOTIFY_BRANCH=""
_OPS_NOTIFY_TAG=""

_ops_notify_dash() {
  [[ -n "${1:-}" ]] && printf '%s' "$1" || printf '—'
}

_ops_notify_sanitize() {
  local s="${1:-}"
  s="${s//$'\r'/}"
  s="${s//$'\n'/ }"
  s="${s//\`/\'}"
  if [[ "$s" =~ ^(https?://)[^/@]+@(.+)$ ]]; then
    s="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  fi
  printf '%s' "$s" | _redact_log_text
}

_ops_notify_ctx_path() {
  local d="${DATA_DIR:-/data/docker-lnmp}/webhook/handle-tmp"
  if [[ -d "$d" && -w "$d" ]]; then
    printf '%s/notify-ctx.%s' "$d" "$$"
  else
    printf '%s/lnmp-notify-ctx.%s' "${TMPDIR:-/tmp}" "$$"
  fi
}

_ops_notify_write_ctx() {
  local f
  f="$(_ops_notify_ctx_path)"
  mkdir -p "$(dirname "$f")" 2>/dev/null || true
  {
    printf 'site=%s\n' "${_OPS_NOTIFY_SITE:-}"
    printf 'repo=%s\n' "${_OPS_NOTIFY_REPO:-}"
    printf 'branch=%s\n' "${_OPS_NOTIFY_BRANCH:-}"
    printf 'tag=%s\n' "${_OPS_NOTIFY_TAG:-}"
  } > "$f" 2>/dev/null || true
}

_ops_notify_load_ctx() {
  local f line k v
  f="$(_ops_notify_ctx_path)"
  [[ -f "$f" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *=* ]] || continue
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
      site)   [[ -n "${_OPS_NOTIFY_SITE:-}" ]] || _OPS_NOTIFY_SITE="$v" ;;
      repo)   [[ -n "${_OPS_NOTIFY_REPO:-}" ]] || _OPS_NOTIFY_REPO="$v" ;;
      branch) [[ -n "${_OPS_NOTIFY_BRANCH:-}" ]] || _OPS_NOTIFY_BRANCH="$v" ;;
      tag)    [[ -n "${_OPS_NOTIFY_TAG:-}" ]] || _OPS_NOTIFY_TAG="$v" ;;
    esac
  done < "$f"
}

ops_notify_bind() {
  local kv k v
  for kv in "$@"; do
    [[ "$kv" == *=* ]] || continue
    k="${kv%%=*}"; v="${kv#*=}"
    [[ -n "$v" ]] || continue
    case "$k" in
      site)   _OPS_NOTIFY_SITE="$v" ;;
      repo)   _OPS_NOTIFY_REPO="$v" ;;
      branch) _OPS_NOTIFY_BRANCH="$v" ;;
      tag)    _OPS_NOTIFY_TAG="$v" ;;
    esac
  done
  _ops_notify_write_ctx
}

_ops_notify_read_meta_line() {
  local f="$1"
  [[ -f "$f" && -r "$f" ]] || return 0
  head -n1 "$f" 2>/dev/null | tr -d '[:space:]' || true
}

_ops_notify_git() {
  local site_dir="$1"
  shift
  git -c "safe.directory=${site_dir}" -C "$site_dir" "$@" 2>/dev/null || true
}

_ops_notify_fill_from_site() {
  local site="$1" site_dir="" wf="" repo="" branch="" tag=""
  [[ -n "$site" && "$site" != "—" ]] || return 0
  site_dir="${WWW_ROOT:-${DATA_DIR:-/data/docker-lnmp}/www}/${site}"
  if [[ -z "${_OPS_NOTIFY_REPO:-}" ]]; then
    if [[ -n "${NGINX_CONF:-}" ]]; then
      wf="${NGINX_CONF}/${site}.webhook"
      repo="$(_conf_get "$wf" git_repo 2>/dev/null || true)"
    fi
    if [[ -z "$repo" && -d "${site_dir}/.git" ]]; then
      repo="$(_ops_notify_git "$site_dir" config --get remote.origin.url)"
    fi
    [[ -n "$repo" ]] || repo="${GIT_REPO:-}"
    _OPS_NOTIFY_REPO="$repo"
  fi
  if [[ -z "${_OPS_NOTIFY_BRANCH:-}" ]]; then
    if [[ -n "${NGINX_CONF:-}" ]]; then
      branch="$(_ops_notify_read_meta_line "${NGINX_CONF}/${site}.git-branch")"
    fi
    if [[ -z "$branch" && -d "${site_dir}/.git" ]]; then
      branch="$(_ops_notify_git "$site_dir" symbolic-ref --short -q HEAD)"
    fi
    [[ -n "$branch" ]] || branch="${GIT_BRANCH:-}"
    _OPS_NOTIFY_BRANCH="$branch"
  fi
  if [[ -z "${_OPS_NOTIFY_TAG:-}" ]]; then
    tag="${GIT_REF:-}"
    if [[ -z "$tag" && -d "${site_dir}/.git" ]]; then
      tag="$(_ops_notify_git "$site_dir" describe --tags --exact-match HEAD)"
    fi
    _OPS_NOTIFY_TAG="$tag"
  fi
}

_ops_notify_resolve_fields() {
  _ops_notify_load_ctx
  [[ -n "${_OPS_NOTIFY_SITE:-}" ]] || _OPS_NOTIFY_SITE="${_deploy_log_bound_domain:-${DOMAIN:-}}"
  _ops_notify_fill_from_site "${_OPS_NOTIFY_SITE:-}"
  if [[ -n "${_OPS_NOTIFY_REPO:-}" ]] && declare -F _webhook_normalize_repo >/dev/null 2>&1; then
    _OPS_NOTIFY_REPO="$(_webhook_normalize_repo "$_OPS_NOTIFY_REPO")"
  fi
  _OPS_NOTIFY_SITE="$(_ops_notify_sanitize "${_OPS_NOTIFY_SITE:-}")"
  _OPS_NOTIFY_REPO="$(_ops_notify_sanitize "${_OPS_NOTIFY_REPO:-}")"
  _OPS_NOTIFY_BRANCH="$(_ops_notify_sanitize "${_OPS_NOTIFY_BRANCH:-}")"
  _OPS_NOTIFY_TAG="$(_ops_notify_sanitize "${_OPS_NOTIFY_TAG:-}")"
}

_ops_notify_level_meta() {
  # 输出: <badge>|<label>|<wecom_color>|<is_urgent>
  case "${1:-info}" in
    critical|p0|fatal) printf '🚨 【紧急】|紧急 (P0)|warning|1' ;;
    error|p1|fail)     printf '❌ 【严重】|严重 (P1)|warning|1' ;;
    warning|warn|p2)   printf '⚠️ 【告警】|告警 (P2)|warning|0' ;;
    *)                 printf '✅ 【正常】|正常 (INFO)|info|0' ;;
  esac
}

_ops_notify_fields_md() {
  local host site repo branch tag level_label="${1:-}"
  _ops_notify_resolve_fields
  host="$(hostname -s 2>/dev/null || hostname || echo unknown)"
  site="$(_ops_notify_dash "${_OPS_NOTIFY_SITE:-}")"
  repo="$(_ops_notify_dash "${_OPS_NOTIFY_REPO:-}")"
  branch="$(_ops_notify_dash "${_OPS_NOTIFY_BRANCH:-}")"
  tag="$(_ops_notify_dash "${_OPS_NOTIFY_TAG:-}")"
  if [[ -n "$level_label" ]]; then
    printf -- '- 级别: **%s**\n' "$level_label"
  fi
  printf -- '- 站点: `%s`\n- 仓库: `%s`\n- 分支: `%s`\n- Tag: `%s`\n- 主机: `%s`\n- 时间: `%s`' \
    "$site" "$repo" "$branch" "$tag" "$host" "$(date '+%Y-%m-%d %H:%M:%S')"
}

_ops_notify_render() {
  local title="$1" level="$2" text="$3"
  local meta badge label color urgent clean_text heading quote
  meta="$(_ops_notify_level_meta "$level")"
  IFS='|' read -r badge label color urgent <<< "$meta"
  clean_text="$(_ops_notify_sanitize "$text")"
  if [[ "$urgent" = "1" ]]; then
    heading="### <font color=\"${color}\">${badge} ${title}</font>"
    quote="> **<font color=\"${color}\">${clean_text}</font>**"
  else
    heading="**${badge} ${title}**"
    quote="> <font color=\"${color}\">${clean_text}</font>"
  fi
  printf '%s\n%s\n\n%s' "$heading" "$quote" "$(_ops_notify_fields_md "$label")"
}

ops_notify() {
  local content="$1" level="${2:-}" url payload envf host at_all="0"
  envf="${DATA_DIR:-/data/docker-lnmp}/webhook/listener.env"
  url="${WEBHOOK_NOTIFY_URL:-}"
  [[ -n "$url" ]] || url="$(_conf_get "${CONF_FILE:-/etc/lnmp-env.conf}" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  [[ -n "$url" ]] || url="$(_conf_get "$envf" WEBHOOK_NOTIFY_URL 2>/dev/null || true)"
  if declare -F _webhook_unquote_env_value >/dev/null 2>&1; then
    url="$(_webhook_unquote_env_value "$url")"
  fi
  [[ -n "$url" ]] || return 0
  command -v python3 &>/dev/null && command -v curl &>/dev/null || return 0
  host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  if [[ "$level" = "critical" || "$level" = "p0" || "$level" = "fatal" ]]; then
    local cfg_at="${WEBHOOK_NOTIFY_AT_ALL_CRITICAL:-}"
    [[ -n "$cfg_at" ]] || cfg_at="$(_conf_get "${CONF_FILE:-/etc/lnmp-env.conf}" WEBHOOK_NOTIFY_AT_ALL_CRITICAL 2>/dev/null || true)"
    [[ -n "$cfg_at" ]] || cfg_at="$(_conf_get "$envf" WEBHOOK_NOTIFY_AT_ALL_CRITICAL 2>/dev/null || true)"
    [[ "$cfg_at" = "1" || "$cfg_at" = "true" ]] && at_all="1"
  fi
  payload="$(NOTIFY_URL="$url" NOTIFY_SITE="$(_ops_notify_dash "${_OPS_NOTIFY_SITE:-}")" NOTIFY_HOST="$host" NOTIFY_AT_ALL="$at_all" python3 -c '
import json, os, re, sys
content = sys.argv[1]
url = os.environ.get("NOTIFY_URL", "")
site = os.environ.get("NOTIFY_SITE", "")
host = os.environ.get("NOTIFY_HOST", "") or "unknown"
at_all = os.environ.get("NOTIFY_AT_ALL", "0") == "1"
if "- 主机:" not in content:
    content = "%s\n\n- 主机: `%s`" % (content.rstrip(), host)
if "dingtalk.com" in url:
    text = re.sub(r"</?font[^>]*>", "", content)
    first = text.splitlines()[0] if text else "部署通知"
    first = re.sub(r"[*#>`]", "", first).strip() or "部署通知"
    if site and site != "—" and site not in first:
        first = "%s · %s" % (first, site)
    if host and host not in first:
        first = "%s · %s" % (first, host)
    body = {"msgtype": "markdown", "markdown": {"title": first[:80], "text": text}}
    if at_all:
        body["at"] = {"isAtAll": True}
else:
    body = {"msgtype": "markdown", "markdown": {"content": content}}
print(json.dumps(body, ensure_ascii=False))
' "$content")" || return 0
  curl -fsS --connect-timeout 8 --max-time 15 -H 'Content-Type: application/json' -d "$payload" "$url" >/dev/null 2>&1 || true
}

ops_notify_alert() {
  local level="$1" title="$2" detail="$3" md
  md="$(_ops_notify_render "$title" "$level" "$detail")"
  ops_notify "$md" "$level"
}

ops_notify_exception() {
  local title="$1" err="$2" level="${3:-error}" cmd args logtail md
  cmd="${DEPLOY_SESSION_CMD:-}"
  args="$(_redact_cli_args "${DEPLOY_SESSION_ARGS:-}")"
  logtail=""
  if [[ -n "${LOG_FILE:-}" && -f "$LOG_FILE" ]]; then
    logtail="$(tail -n 20 "$LOG_FILE" 2>/dev/null | sed 's/`/'"'"'/g' | _redact_log_text || true)"
  fi
  md="$(_ops_notify_render "$title" "$level" "$err")"
  md+=$(printf '\n- pid: `%s`' "$$")
  [[ -n "$cmd" ]] && md+=$(printf '\n- 命令: `%s %s`' "$cmd" "$args")
  [[ -n "${LOG_FILE:-}" ]] && md+=$(printf '\n- 日志: `%s`' "$LOG_FILE")
  [[ -n "$logtail" ]] && md+=$(printf '\n\n**日志尾部**\n<pre>%s</pre>' "$logtail")
  ops_notify "$md" "$level"
  _ops_notified=1
}

ops_notify_success() {
  local title="$1" detail="$2" ver="${3:-}" md
  [[ -n "$ver" ]] && ops_notify_bind tag="$ver"
  md="$(_ops_notify_render "$title" info "$detail")"
  ops_notify "$md" info
}

die() {
  _deploy_log_append "✗ $*"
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
  [[ "${LNMP_FORCE_NO_TTY:-0}" != "1" ]] || return 1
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
    printf '  %s %s: ' "${msg}" "${prompt_str}"
    read -r ans || die "非交互环境读取确认输入遇到 EOF: ${msg}"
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
    printf '  请输入: '
    read -r var || die "非交互环境读取输入遇到 EOF: ${msg}"
  fi
  # shellcheck disable=SC2034
  PROMPT_RESULT="${var:-$default}"
}

# 交互菜单循环内：warn 并 return 1（回到菜单）；CLI 子命令或非 TTY：die
menu_fail() {
  if [[ "${DEPLOY_IN_MENU:-0}" = "1" ]] && interactive_tty_ok; then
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
    printf '  请输入: ' >/dev/tty
    read -rs var </dev/tty || var=""
    echo "" >/dev/tty 2>/dev/null || echo ""
  else
    printf '  请输入: '
    read -rs var || die "非交互环境读取密钥输入遇到 EOF: ${msg}"
    echo ""
  fi
  # shellcheck disable=SC2034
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
      printf '  选择 [1-%s] (回车=第1项): ' "$n"
      read -r raw || die "非交互环境菜单选择遇到 EOF: ${title}"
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
  # shellcheck disable=SC2034
  MENU_SELECT_RESULT=$choice
}

_lookup_user_home() {
  local user="$1" h=""
  if command -v getent >/dev/null 2>&1; then
    h="$(getent passwd "$user" 2>/dev/null | cut -d: -f6 || true)"
  fi
  if [[ -z "$h" ]] && command -v python3 >/dev/null 2>&1; then
    h="$(python3 -c 'import pwd, sys; print(pwd.getpwnam(sys.argv[1]).pw_dir)' "$user" 2>/dev/null || true)"
  fi
  [[ -n "$h" ]] || return 1
  printf '%s' "$h"
}

devops_bash_c() {
  local _fnm="${FNM_BIN_DIR:-/usr/local/fnm}"
  local _home _uid _gid _mirror _script
  _home="$(_lookup_user_home "${DEVOPS_USER}")" || return 1
  _uid="$(id -u "${DEVOPS_USER}")"
  _gid="$(id -g "${DEVOPS_USER}")"
  _mirror="${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}"
  _script="
unset XDG_RUNTIME_DIR XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME PM2_HOME NPM_CONFIG_PREFIX NPM_CONFIG_CACHE npm_config_prefix npm_config_cache
export HOME=$(_shell_quote "${_home}")
export USER=$(_shell_quote "${DEVOPS_USER}")
export LOGNAME=$(_shell_quote "${DEVOPS_USER}")
export FNM_DIR=\"\$HOME/.local/share/fnm\"
export FNM_NODE_DIST_MIRROR=$(_shell_quote "${_mirror}")
export PATH=$(_shell_quote "${_fnm}"):\"\$HOME/.local/share/fnm/aliases/default/bin:\$PATH\"
mkdir -p \"\$HOME/.local/share/fnm\" \"\$HOME/.local/state/fnm_multishells\" 2>/dev/null || true
if command -v fnm >/dev/null 2>&1; then
  eval \"\$(fnm env --shell bash 2>/dev/null || true)\"
  fnm use default >/dev/null 2>&1 || fnm use $(_shell_quote "${NODE_VERSION:-22}") >/dev/null 2>&1 || true
fi
$1
"
  if [[ "$(id -un)" = "${DEVOPS_USER}" ]]; then
    env -u XDG_RUNTIME_DIR -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u PM2_HOME \
      HOME="${_home}" USER="${DEVOPS_USER}" LOGNAME="${DEVOPS_USER}" \
      /bin/bash -c "${_script}"
  elif command -v setpriv >/dev/null 2>&1; then
    setpriv --reuid="${_uid}" --regid="${_gid}" --init-groups -- \
      env -u XDG_RUNTIME_DIR -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u PM2_HOME \
      HOME="${_home}" USER="${DEVOPS_USER}" LOGNAME="${DEVOPS_USER}" \
      /bin/bash -c "${_script}"
  elif command -v runuser >/dev/null 2>&1; then
    runuser -u "${DEVOPS_USER}" -- \
      env -u XDG_RUNTIME_DIR -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u PM2_HOME \
      HOME="${_home}" USER="${DEVOPS_USER}" LOGNAME="${DEVOPS_USER}" \
      /bin/bash -c "${_script}"
  else
    su "${DEVOPS_USER}" -s /bin/bash -c "${_script}"
  fi
}

# shellcheck disable=SC2016
_PHP_EXT_LOADED_PHP_CODE='$e = strtolower($argv[1] ?? "");
if ($e === "") { exit(1); }
$loaded = array_map("strtolower", array_merge(get_loaded_extensions(), get_loaded_extensions(true)));
$aliases = [
  "opcache" => ["opcache", "zend opcache"],
  "zend opcache" => ["opcache", "zend opcache"],
  "ioncube" => ["ioncube", "ioncube_loader", "ioncube loader"],
  "ioncube_loader" => ["ioncube", "ioncube_loader", "ioncube loader"],
  "ioncube loader" => ["ioncube", "ioncube_loader", "ioncube loader"],
  "libsodium" => ["sodium", "libsodium"],
  "sodium" => ["sodium", "libsodium"],
  "pecl_http" => ["http", "pecl_http"],
  "http" => ["http", "pecl_http"],
  "datadog_trace" => ["ddtrace", "datadog_trace"],
  "ddtrace" => ["ddtrace", "datadog_trace"],
  "zend_test" => ["zend-test", "zend_test"],
  "zend-test" => ["zend-test", "zend_test"],
];
foreach ($aliases[$e] ?? [$e] as $cand) {
  if (in_array($cand, $loaded, true) || extension_loaded($cand)) { exit(0); }
}
exit(1);'

_php_ext_loaded() {
  local cname="$1" e="$2"
  [[ "$e" =~ ^[A-Za-z0-9_-]+$ && "$e" != -* ]] || return 1
  docker exec "$cname" php -r "$_PHP_EXT_LOADED_PHP_CODE" "$e" >/dev/null 2>&1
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
  if [[ "$started_epoch" -ge "$pending_epoch" ]]; then
    rm -f "$pending" 2>/dev/null || true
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
  rm -f "$(_php_ext_pending_file "$1")" 2>/dev/null || true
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
  local h="${1:-${ALPINE_MIRROR:-}}"
  [[ -n "$h" ]] || return 1
  [[ "$h" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 PHP 系统源主机名: ${h}"
  printf '%s' "$h"
}

# 生成容器内换源脚本（便于单测直接验证 Alpine / Debian security 源替换与阿里云内网源 HTTP 探测回退）
_php_os_mirror_container_script() {
  cat <<'EOS'
_mirror="${_MIRROR}"
_scheme="https"
if [ "$_mirror" = "mirrors.cloud.aliyuncs.com" ]; then
  _reachable=0
  if command -v curl >/dev/null 2>&1; then
    curl -fsSI --connect-timeout 2 --max-time 4 "http://mirrors.cloud.aliyuncs.com/" >/dev/null 2>&1 && _reachable=1
  elif command -v wget >/dev/null 2>&1; then
    wget -q --spider --timeout=3 "http://mirrors.cloud.aliyuncs.com/" >/dev/null 2>&1 && _reachable=1
  elif command -v php >/dev/null 2>&1; then
    php -r '$fp=@fsockopen("mirrors.cloud.aliyuncs.com",80,$e,$s,2); if($fp){fclose($fp);exit(0);} exit(1);' >/dev/null 2>&1 && _reachable=1
  fi
  if [ "$_reachable" -eq 1 ]; then
    _scheme="http"
  else
    _mirror="mirrors.aliyun.com"
    _scheme="https"
  fi
fi
_base="${_scheme}://${_mirror}"
if [ -f "${_OS_RELEASE_FILE:-/etc/os-release}" ] && grep -qi alpine "${_OS_RELEASE_FILE:-/etc/os-release}" 2>/dev/null; then
  _apk_file="${_APK_REPOS_FILE:-/etc/apk/repositories}"
  if [ -f "$_apk_file" ]; then
    sed -E \
      -e "s#https?://dl-cdn\.alpinelinux\.org/alpine#${_base}/alpine#g" \
      -e "s#https?://mirrors\.cloud\.aliyuncs\.com/alpine#${_base}/alpine#g" \
      "$_apk_file" > "${_apk_file}.lnmp-tmp" && mv "${_apk_file}.lnmp-tmp" "$_apk_file"
  fi
else
  _apt_root="${_APT_ETC_DIR:-/etc/apt}"
  for f in "${_apt_root}/sources.list" "${_apt_root}/sources.list.d/"*.list "${_apt_root}/sources.list.d/"*.sources; do
    [ -f "$f" ] || continue
    sed -E \
      -e "s#https?://deb\.debian\.org#${_base}#g" \
      -e "s#https?://security\.debian\.org/debian-security#${_base}/debian-security#g" \
      -e "s#https?://security\.debian\.org(/|$|[[:space:]])#${_base}/debian-security\1#g" \
      -e "s#https://mirrors\.cloud\.aliyuncs\.com#${_base}#g" \
      -e "s#/debian-security/debian-security#/debian-security#g" \
      "$f" > "${f}.lnmp-tmp" && mv "${f}.lnmp-tmp" "$f"
  done
fi
EOS
}

_php_container_os_mirror() {
  local cname="$1" raw_host="${ALPINE_MIRROR:-}" script
  [[ -n "$raw_host" ]] || return 0
  # 在当前 shell 校验，禁止在 $(...) || return 0 子 shell 中调用 die 导致错误码被吞
  _php_os_mirror_host "$raw_host" >/dev/null
  info "容器 ${cname} 使用软件源 ${raw_host}"
  script="$(_php_os_mirror_container_script)"
  docker exec -u root -e "_MIRROR=${raw_host}" "$cname" sh -c "$script"
}

# 生成容器内 Composer 多级安全回退安装脚本（POSIX sh，在 docker exec -u root 内执行）
# 参数：$1 = want_major (1|2)，$2 = gh_proxy (可选 https://... 前缀，无尾斜杠)
_composer_install_container_script() {
  cat <<'EOS'
set -eu
_want_major="${1:-2}"
_gh_proxy="${2:-}"
_gh_proxy="${_gh_proxy%/}"

case "$_want_major" in
  1|2) ;;
  *)
    echo "不支持的 Composer 主版本: ${_want_major}" >&2
    exit 1
    ;;
esac

_tmp_dir="${_LNMP_COMPOSER_TMP_DIR:-/tmp}"
_bin_dir="${_LNMP_COMPOSER_BIN_DIR:-/usr/local/bin}"
_tmp_name="composer-download.$$.phar"
_tmp="${_tmp_dir}/${_tmp_name}"
_sha_file="${_tmp_dir}/composer-download.$$.sha256sum"
_inst="${_tmp_dir}/composer-setup.$$.php"
_sig_file="${_tmp_dir}/composer-setup.$$.sig"
_bak="${_tmp_dir}/composer-prev.$$.bak"

_cleanup() {
  rm -f "$_tmp" "$_sha_file" "$_inst" "$_sig_file" "$_bak"
}
trap '_cleanup' EXIT INT TERM
_cleanup

_dl_file() {
  _url="$1"
  _dst="$2"
  _max="${3:-60}"
  rm -f "$_dst"
  if command -v curl >/dev/null 2>&1; then
    if curl -fsSL --connect-timeout 10 --max-time "$_max" "$_url" -o "$_dst" 2>/dev/null && [ -s "$_dst" ]; then
      return 0
    fi
  elif command -v wget >/dev/null 2>&1; then
    if wget -q -T "$_max" -O "$_dst" "$_url" 2>/dev/null && [ -s "$_dst" ]; then
      return 0
    fi
  fi
  rm -f "$_dst"
  return 1
}

_check_composer_ver() {
  _bin="$1"
  _maj="$2"
  _ver_out="$(COMPOSER_ALLOW_SUPERUSER=1 php "$_bin" --version 2>/dev/null || true)"
  case "$_ver_out" in
    *"Composer version ${_maj}."*|*"Composer ${_maj}."*)
      return 0
      ;;
  esac
  return 1
}

_commit_composer_phar() {
  mkdir -p "$_bin_dir"
  chmod 0755 "$_tmp"
  mv -f "$_tmp" "${_bin_dir}/composer"
  chmod 0755 "${_bin_dir}/composer"
}

# 通道 1（首选）：同域 getcomposer.org 官方二进制 + .sha256sum 严格 64 位十六进制 SHA-256 校验
_phar_url="https://getcomposer.org/download/latest-${_want_major}.x/composer.phar"
_sha_url="https://getcomposer.org/download/latest-${_want_major}.x/composer.phar.sha256sum"
if _dl_file "$_sha_url" "$_sha_file" 15 && _dl_file "$_phar_url" "$_tmp" 60; then
  _expect_sha="$(awk '{print tolower($1); exit}' "$_sha_file" 2>/dev/null || true)"
  _actual_sha="$(php -r 'echo hash_file("sha256", $argv[1]);' -- "$_tmp" 2>/dev/null || true)"
  _actual_sha="$(printf '%s' "$_actual_sha" | tr '[:upper:]' '[:lower:]')"
  if printf '%s' "$_expect_sha" | grep -qE '^[0-9a-f]{64}$' && [ "$_expect_sha" = "$_actual_sha" ]; then
    if _check_composer_ver "$_tmp" "$_want_major"; then
      _commit_composer_phar
      exit 0
    fi
  else
    echo "Composer 通道 1 SHA-256 校验未通过，回退下一通道..." >&2
  fi
fi
_cleanup

# 通道 2（备选）：getcomposer.org/installer + composer.github.io/installer.sig（含 GH_PROXY 回退）SHA-384 严格校验
if _dl_file "https://getcomposer.org/installer" "$_inst" 60; then
  _expect_sig=""
  if _dl_file "https://composer.github.io/installer.sig" "$_sig_file" 15; then
    _cand_sig="$(awk '{print tolower($1); exit}' "$_sig_file" 2>/dev/null || true)"
    if printf '%s' "$_cand_sig" | grep -qE '^[0-9a-f]{96}$'; then
      _expect_sig="$_cand_sig"
    fi
  fi
  if [ -z "$_expect_sig" ] && [ -n "$_gh_proxy" ] && _dl_file "${_gh_proxy}/https://composer.github.io/installer.sig" "$_sig_file" 15; then
    _cand_sig="$(awk '{print tolower($1); exit}' "$_sig_file" 2>/dev/null || true)"
    if printf '%s' "$_cand_sig" | grep -qE '^[0-9a-f]{96}$'; then
      _expect_sig="$_cand_sig"
    fi
  fi
  if [ -n "$_expect_sig" ]; then
    _actual_sig="$(php -r 'echo hash_file("sha384", $argv[1]);' -- "$_inst" 2>/dev/null || true)"
    _actual_sig="$(printf '%s' "$_actual_sig" | tr '[:upper:]' '[:lower:]')"
    if [ "$_expect_sig" = "$_actual_sig" ]; then
      if COMPOSER_ALLOW_SUPERUSER=1 php "$_inst" --install-dir="$_tmp_dir" --filename="$_tmp_name" --"${_want_major}" >/dev/null 2>&1 \
        && [ -s "$_tmp" ] && _check_composer_ver "$_tmp" "$_want_major"; then
        _commit_composer_phar
        exit 0
      fi
    else
      echo "Composer 通道 2 安装器 SHA-384 签名校验未通过，回退下一通道..." >&2
    fi
  fi
fi
_cleanup

# 通道 3（国内网络受限兜底，仅限 Composer 2.x）：
# 3a) FrankenPHP 容器内置 install-php-extensions @composer
if [ "$_want_major" = "2" ] && command -v install-php-extensions >/dev/null 2>&1; then
  _had_prev=0
  if [ -f "${_bin_dir}/composer" ]; then
    cp -p "${_bin_dir}/composer" "$_bak" 2>/dev/null && _had_prev=1 || true
  fi
  if install-php-extensions @composer >/dev/null 2>&1 \
    && [ -x "${_bin_dir}/composer" ] && _check_composer_ver "${_bin_dir}/composer" 2; then
    chmod 0755 "${_bin_dir}/composer" 2>/dev/null || true
    exit 0
  fi
  if [ "$_had_prev" -eq 1 ] && [ -f "$_bak" ]; then
    mv -f "$_bak" "${_bin_dir}/composer"
  elif [ "$_had_prev" -eq 0 ]; then
    rm -f "${_bin_dir}/composer"
  fi
fi
_cleanup

# 3b) 阿里云 Composer 镜像 + PHP Phar 结构与内置签名完整性校验 + Composer version 2. 主版本校验
if [ "$_want_major" = "2" ] && _dl_file "https://mirrors.aliyun.com/composer/composer.phar" "$_tmp" 60; then
  if php -r '
    try {
      $p = new Phar($argv[1]);
      $sig = $p->getSignature();
      if (count($p) < 1 || !is_array($sig) || empty($sig["hash"])) {
        exit(1);
      }
      exit(0);
    } catch (Throwable $e) {
      exit(1);
    }
  ' -- "$_tmp" >/dev/null 2>&1; then
    _ali_ver="$(COMPOSER_ALLOW_SUPERUSER=1 php "$_tmp" --version 2>/dev/null || true)"
    case "$_ali_ver" in
      *"Composer version 2."*)
        _commit_composer_phar
        exit 0
        ;;
    esac
  fi
  echo "Composer 通道 3 阿里云镜像 Phar 校验或版本校验未通过" >&2
fi
_cleanup

echo "所有 Composer 下载与校验通道均失败（want_major=${_want_major}）" >&2
exit 1
EOS
}

_install_composer_in_php_container() {
  local cname="${1:-lnmp-php}"
  local want_major="${2:-2}"
  local gh_proxy=""
  if [[ $# -ge 3 ]]; then
    gh_proxy="${3%/}"
  else
    gh_proxy="${GH_PROXY:-}"
    gh_proxy="${gh_proxy%/}"
  fi
  [[ -n "$cname" ]] || return 1
  case "$want_major" in
    1|2) ;;
    *) return 1 ;;
  esac
  if [[ -n "$gh_proxy" ]] && ! _validate_https_url "$gh_proxy"; then
    warn "忽略无效 GH_PROXY 地址: ${gh_proxy}"
    gh_proxy=""
  fi
  local script
  script="$(_composer_install_container_script)"
  docker exec -u root "$cname" sh -c "$script" sh "$want_major" "$gh_proxy" || return 1
  docker exec "$cname" composer --version >/dev/null 2>&1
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

# 主.次版本号比较（强制十进制避免 08/09 八进制报错）：_lv_ge "5.7" "5.6" → 0
_lv_ge() {
  local a="$1" b="$2" a1 a2 b1 b2
  a1="${a%%.*}"; a2="${a#*.}"; [[ "$a2" = "$a" ]] && a2=0
  b1="${b%%.*}"; b2="${b#*.}"; [[ "$b2" = "$b" ]] && b2=0
  a1="${a1//[^0-9]/}"; a2="${a2%%.*}"; a2="${a2//[^0-9]/}"
  b1="${b1//[^0-9]/}"; b2="${b2%%.*}"; b2="${b2//[^0-9]/}"
  : "${a1:=0}"; : "${a2:=0}"; : "${b1:=0}"; : "${b2:=0}"
  if (( 10#$a1 != 10#$b1 )); then
    (( 10#$a1 > 10#$b1 ))
    return $?
  fi
  (( 10#$a2 >= 10#$b2 ))
}

# SELinux：写入 /etc/systemd、/etc/supervisor、/etc/sudoers.d 后恢复默认安全上下文（无 restorecon 时静默跳过）
_lnmp_restorecon() {
  command -v restorecon >/dev/null 2>&1 || return 0
  restorecon -F "$@" >/dev/null 2>&1 || true
}

# 为路径的 root 属主祖先目录补 o+x（只加穿透位，不给列目录、不收紧），防加固镜像 umask 077 挡住 devops/33
_lnmp_ensure_ancestors_traverse() {
  local p="${1:-}" uid mode
  [[ "$p" == /* ]] || return 0
  p="${p%/}"
  while [[ -n "$p" && "$p" != "/" ]]; do
    p="${p%/*}"
    [[ -z "$p" ]] && p="/"
    if [[ -d "$p" && ! -L "$p" ]]; then
      uid="$(stat -c '%u' "$p" 2>/dev/null || stat -f '%u' "$p" 2>/dev/null || echo x)"
      mode="$(stat -c '%a' "$p" 2>/dev/null || stat -f '%Lp' "$p" 2>/dev/null || echo 755)"
      [[ "$mode" =~ ^[0-7]+$ ]] || mode=755
      if [[ "$uid" = "${LNMP_TRAVERSE_OWNER_UID:-0}" ]] && (( (8#$mode & 8#0001) == 0 )); then
        chmod o+x "$p" 2>/dev/null || true
      fi
    fi
    [[ "$p" = "/" ]] && break
  done
  return 0
}

# P2-22：仓库脚本/库目录对 devops 可读（加固镜像 umask 077 clone 后 devops 读不到 deploy-site.sh/lib）
_lnmp_repo_ensure_readable() {
  local repo="${1:-}" d f
  [[ -n "$repo" && -d "$repo" ]] || return 0
  [[ "$(id -u)" -eq 0 || "${LNMP_TEST_ALLOW_NONROOT_REPO_PERMS:-0}" = "1" ]] || return 0
  chmod a+rX "$repo" 2>/dev/null || true
  for d in lib scripts; do
    [[ -d "${repo}/${d}" && ! -L "${repo}/${d}" ]] && { chmod -R a+rX "${repo}/${d}" 2>/dev/null || true; }
  done
  for f in "${repo}"/*.sh; do
    [[ -f "$f" && ! -L "$f" ]] && { chmod a+r "$f" 2>/dev/null || true; }
  done
  _lnmp_ensure_ancestors_traverse "$repo"
}

_ensure_lnmp_docker_helper_root() {
  local sudo_tmp src horizon_src
  local libexec_dir="${LNMP_LIBEXEC_DIR:-/usr/local/libexec}"
  local sudoers_dest="${LNMP_SUDOERS_DOCKER_FILE:-/etc/sudoers.d/lnmp-docker}"
  [[ "$(id -u)" -eq 0 || "${LNMP_TEST_ALLOW_NONROOT_HELPER_INSTALL:-0}" = "1" ]] || return 1
  mkdir -p "$libexec_dir"
  src="${SCRIPT_DIR:-}/scripts/lnmp-docker"
  if [[ -f "$src" ]]; then
    install -m 755 "$src" "${libexec_dir}/lnmp-docker" || return 1
  elif [[ ! -x "${libexec_dir}/lnmp-docker" ]]; then
    return 1
  fi
  horizon_src="${SCRIPT_DIR:-}/scripts/lnmp-horizon"
  if [[ -f "$horizon_src" ]]; then
    install -m 755 "$horizon_src" "${libexec_dir}/lnmp-horizon" || true
  fi
  mkdir -p "$(dirname "$sudoers_dest")"
  # 同目录 mktemp（点开头文件名不会被 #includedir 读取）+ mv，避免 /tmp 的 user_tmp_t SELinux 标签残留
  sudo_tmp="$( ( umask 077; mktemp "$(dirname "$sudoers_dest")/.lnmp-docker.XXXXXX" ) )" || return 1
  {
    printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-docker *\n' "${DEVOPS_USER:-devops}"
    printf '%s ALL=(root) NOPASSWD: /usr/local/libexec/lnmp-horizon *\n' "${DEVOPS_USER:-devops}"
  } > "$sudo_tmp"
  chmod 440 "$sudo_tmp"
  command -v visudo >/dev/null 2>&1 || { rm -f "$sudo_tmp"; return 1; }
  visudo -cf "$sudo_tmp" >/dev/null 2>&1 || { rm -f "$sudo_tmp"; return 1; }
  mv -f "$sudo_tmp" "$sudoers_dest"
  chmod 440 "$sudoers_dest"
  _lnmp_restorecon "$sudoers_dest"
}

_rewrite_devops_schedule_cron_text() {
  local existing="$1" rewritten="" line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == *"schedule:run"* && "$line" != *"lnmp-docker"* ]]; then
      if [[ "$line" =~ ^(.*[[:space:]])?(/[^[:space:]]*/)?docker[[:space:]]+exec([[:space:]].*)$ ]]; then
        line="${BASH_REMATCH[1]}sudo -n /usr/local/libexec/lnmp-docker exec${BASH_REMATCH[3]}"
      fi
    fi
    rewritten="${rewritten}${line}"$'\n'
  done <<< "$existing"
  printf '%s' "$rewritten"
}

_migrate_devops_schedule_cron() {
  local existing rewritten
  [[ "$(id -u)" -eq 0 ]] || return 0
  id "${DEVOPS_USER:-devops}" &>/dev/null || return 0
  command -v crontab >/dev/null 2>&1 || return 0
  existing="$(crontab -u "${DEVOPS_USER:-devops}" -l 2>/dev/null || true)"
  [[ -n "$existing" ]] || return 0
  rewritten="$(_rewrite_devops_schedule_cron_text "$existing")"
  [[ "${rewritten%$'\n'}" != "$existing" ]] || return 0
  printf '%s' "$rewritten" | crontab -u "${DEVOPS_USER:-devops}" -
}

_drop_devops_docker_group() {
  local u groups_str cron_existing in_docker=0
  if getent group docker >/dev/null 2>&1; then
    for u in "${DEVOPS_USER:-devops}" "${WHEEL_USER:-}"; do
      [[ -n "$u" ]] || continue
      groups_str=" $(id -nG "$u" 2>/dev/null || true) "
      [[ "$groups_str" == *" docker "* ]] && in_docker=1
    done
  fi
  if [[ "$(id -u)" -eq 0 ]]; then
    cron_existing="$(crontab -u "${DEVOPS_USER:-devops}" -l 2>/dev/null || true)"
    if [[ "$in_docker" -eq 1 ]] || grep -q 'docker[[:space:]]\{1,\}exec.*schedule:run' <<< "$cron_existing"; then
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
    [[ "$line" == *">> ${cron_log}" || "$line" == *">> ${cron_log} "* || "$line" == *">> \"${cron_log}\"" || "$line" == *">> \"${cron_log}\" "* ]] && return 0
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

# ─── JSON 转义、参数校验、统一巡检框架 (doctor_*) 与全局软链注册 ─────────────

_json_escape() {
  local s="${1:-}"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\b'/\\b}"
  s="${s//$'\f'/\\f}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  local LC_ALL=C
  if [[ "$s" == *[$'\x01'-$'\x1f']* ]]; then
    local code hex ch
    for code in 1 2 3 4 5 6 7 11 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31; do
      printf -v hex '%02x' "$code"
      printf -v ch '%b' "\\x${hex}"
      s="${s//"$ch"/\\u00${hex}}"
    done
  fi
  printf '%s' "$s"
}

_require_opt_val() {
  local flag_name="${1:-}" argc_remaining="${2:-0}" next_val="${3:-}"
  if [[ ! "$argc_remaining" =~ ^[0-9]+$ ]] || (( argc_remaining < 2 )) || [[ -z "$next_val" ]]; then
    die "${flag_name} 需要参数"
  fi
}

DOCTOR_JSON="${DOCTOR_JSON:-0}"
DOCTOR_FIX="${DOCTOR_FIX:-0}"
DOCTOR_OK_COUNT="${DOCTOR_OK_COUNT:-0}"
DOCTOR_WARN_COUNT="${DOCTOR_WARN_COUNT:-0}"
DOCTOR_FAIL_COUNT="${DOCTOR_FAIL_COUNT:-0}"
DOCTOR_FIXED_COUNT="${DOCTOR_FIXED_COUNT:-0}"
_DOCTOR_IDS=()
_DOCTOR_STATUSES=()
_DOCTOR_TITLES=()
_DOCTOR_DETAILS=()
_DOCTOR_HINTS=()

doctor_reset() {
  DOCTOR_OK_COUNT=0
  DOCTOR_WARN_COUNT=0
  DOCTOR_FAIL_COUNT=0
  DOCTOR_FIXED_COUNT=0
  _DOCTOR_IDS=()
  _DOCTOR_STATUSES=()
  _DOCTOR_TITLES=()
  _DOCTOR_DETAILS=()
  _DOCTOR_HINTS=()
}

doctor_record() {
  local status="${1:-}" id="${2:-}" title="${3:-}" detail="${4:-}" fix_hint="${5:-}"
  local sym="" line=""
  case "$status" in
    ok)
      DOCTOR_OK_COUNT=$((DOCTOR_OK_COUNT + 1))
      sym="✓"
      ;;
    warn)
      DOCTOR_WARN_COUNT=$((DOCTOR_WARN_COUNT + 1))
      sym="!"
      ;;
    fail)
      DOCTOR_FAIL_COUNT=$((DOCTOR_FAIL_COUNT + 1))
      sym="✗"
      ;;
    fixed)
      DOCTOR_FIXED_COUNT=$((DOCTOR_FIXED_COUNT + 1))
      sym="⚙ [已修复]"
      ;;
    *)
      die "doctor_record: 无效状态 ${status}（仅支持 ok|warn|fail|fixed）"
      ;;
  esac
  _DOCTOR_IDS+=("$id")
  _DOCTOR_STATUSES+=("$status")
  _DOCTOR_TITLES+=("$title")
  _DOCTOR_DETAILS+=("$detail")
  _DOCTOR_HINTS+=("$fix_hint")

  line="  ${sym} [${id}] ${title}"
  [[ -n "$detail" ]] && line+=": ${detail}"
  _deploy_log_append "$line"
  if [[ -n "$fix_hint" ]]; then
    _deploy_log_append "      建议: ${fix_hint}"
  fi
  if [[ "${DOCTOR_JSON:-0}" != "1" ]]; then
    printf '%s\n' "$line"
    if [[ -n "$fix_hint" ]]; then
      printf '      建议: %s\n' "$fix_hint"
    fi
  fi
}

doctor_emit_summary() {
  local scope="${1:-global}"
  local n="${#_DOCTOR_IDS[@]}" i checks_json="" item=""
  if [[ "${DOCTOR_JSON:-0}" = "1" ]]; then
    for ((i = 0; i < n; i++)); do
      item="$(printf '{"id":"%s","status":"%s","title":"%s","detail":"%s","fix_hint":"%s"}' \
        "$(_json_escape "${_DOCTOR_IDS[$i]}")" \
        "$(_json_escape "${_DOCTOR_STATUSES[$i]}")" \
        "$(_json_escape "${_DOCTOR_TITLES[$i]}")" \
        "$(_json_escape "${_DOCTOR_DETAILS[$i]}")" \
        "$(_json_escape "${_DOCTOR_HINTS[$i]}")")"
      if [[ -n "$checks_json" ]]; then
        checks_json+=",${item}"
      else
        checks_json="$item"
      fi
    done
    printf '{"scope":"%s","ok":%d,"warn":%d,"fail":%d,"fixed":%d,"checks":[%s]}\n' \
      "$(_json_escape "$scope")" \
      "${DOCTOR_OK_COUNT:-0}" \
      "${DOCTOR_WARN_COUNT:-0}" \
      "${DOCTOR_FAIL_COUNT:-0}" \
      "${DOCTOR_FIXED_COUNT:-0}" \
      "$checks_json"
  else
    local summary_line
    summary_line="  巡检汇总 (${scope}): ✓ 通过 ${DOCTOR_OK_COUNT:-0} | ⚙ 已修复 ${DOCTOR_FIXED_COUNT:-0} | ! 告警 ${DOCTOR_WARN_COUNT:-0} | ✗ 失败 ${DOCTOR_FAIL_COUNT:-0}"
    _deploy_log_append "══════════════════════════════════════════════"
    _deploy_log_append "$summary_line"
    _deploy_log_append "══════════════════════════════════════════════"
    printf '══════════════════════════════════════════════\n%s\n══════════════════════════════════════════════\n' "$summary_line"
  fi
  if (( ${DOCTOR_FAIL_COUNT:-0} > 0 )); then
    return 1
  fi
  return 0
}

lnmp_install_cli_links() {
  local repo_dir="${1:-}" action="${2:-install}"
  local bin_dir="${LNMP_BIN_DIR:-/usr/local/bin}"
  local helper dst name expected_script link_target resolved_target

  case "$action" in
    install)
      [[ -n "$repo_dir" && -d "$repo_dir" ]] || die "无效仓库目录: ${repo_dir}"
      repo_dir="$(cd -P "$repo_dir" && pwd)"
      [[ -f "${repo_dir}/init.sh" && -f "${repo_dir}/deploy-site.sh" ]] || die "仓库目录缺少 init.sh 或 deploy-site.sh: ${repo_dir}"
      chmod 0755 "${repo_dir}/init.sh" "${repo_dir}/deploy-site.sh"
      _lnmp_repo_ensure_readable "$repo_dir"
      if [[ -f "${repo_dir}/bootstrap.sh" ]]; then
        chmod 0755 "${repo_dir}/bootstrap.sh" 2>/dev/null || true
      fi
      for helper in "${repo_dir}/scripts/lnmp-"*; do
        [[ -f "$helper" ]] && chmod 0755 "$helper"
      done
      mkdir -p "$bin_dir" || die "无法创建命令目录: ${bin_dir}"
      bin_dir="$(cd -P "$bin_dir" && pwd)"
      for name in lnmp-init deploy-site.sh deploy-site; do
        dst="${bin_dir}/${name}"
        if [[ -d "$dst" && ! -L "$dst" ]]; then
          die "目标路径已存在且为目录，拒绝覆盖: ${dst}"
        fi
      done
      ln -sfn "${repo_dir}/init.sh" "${bin_dir}/lnmp-init"
      ln -sfn "${repo_dir}/deploy-site.sh" "${bin_dir}/deploy-site.sh"
      ln -sfn "${repo_dir}/deploy-site.sh" "${bin_dir}/deploy-site"
      if [[ -f "${repo_dir}/scripts/lnmp-completion.sh" ]]; then
        chmod 0644 "${repo_dir}/scripts/lnmp-completion.sh" 2>/dev/null || true
        local comp_dir="${LNMP_BASH_COMPLETION_DIR:-}"
        if [[ -z "$comp_dir" && "$(id -u)" -eq 0 && "$bin_dir" = "/usr/local/bin" && -d /etc/bash_completion.d && -w /etc/bash_completion.d ]]; then
          comp_dir="/etc/bash_completion.d"
        fi
        if [[ -n "$comp_dir" ]]; then
          mkdir -p "$comp_dir" 2>/dev/null || true
          if [[ -d "$comp_dir" && -w "$comp_dir" && ! -d "${comp_dir}/lnmp-cli" ]]; then
            ln -sfn "${repo_dir}/scripts/lnmp-completion.sh" "${comp_dir}/lnmp-cli" 2>/dev/null || true
          fi
        fi
        local zcomp_dir="${LNMP_ZSH_COMPLETION_DIR:-}"
        if [[ -n "$zcomp_dir" ]]; then
          mkdir -p "$zcomp_dir" 2>/dev/null || true
          if [[ -d "$zcomp_dir" && -w "$zcomp_dir" && ! -d "${zcomp_dir}/lnmp-cli.zsh" ]]; then
            ln -sfn "${repo_dir}/scripts/lnmp-completion.sh" "${zcomp_dir}/lnmp-cli.zsh" 2>/dev/null || true
          fi
        fi
      fi
      if [[ "$bin_dir" != "$repo_dir" && -d "${bin_dir}/lib" && ! -L "${bin_dir}/lib" ]] \
        && [[ -f "${bin_dir}/lib/common.sh" || -f "${bin_dir}/lib/load.sh" ]]; then
        warn "检测到 ${bin_dir}/lib 存在旧版拷贝残留（现已通过软链自动解析仓库目录，建议清理 ${bin_dir}/lib 过时副本）"
      fi
      ok "已创建全局命令软链: ${bin_dir}/{lnmp-init,deploy-site,deploy-site.sh} -> ${repo_dir}"
      ;;
    remove)
      [[ -d "$bin_dir" ]] || return 0
      bin_dir="$(cd -P "$bin_dir" && pwd)"
      if [[ -n "$repo_dir" && -d "$repo_dir" ]]; then
        repo_dir="$(cd -P "$repo_dir" && pwd)"
      fi
      for name in lnmp-init deploy-site.sh deploy-site; do
        dst="${bin_dir}/${name}"
        if [[ ! -L "$dst" ]]; then
          if [[ -e "$dst" ]]; then
            warn "跳过非软链接文件: ${dst}"
          fi
          continue
        fi
        case "$name" in
          lnmp-init) expected_script="init.sh" ;;
          deploy-site|deploy-site.sh) expected_script="deploy-site.sh" ;;
        esac
        link_target="$(readlink "$dst" 2>/dev/null || true)"
        resolved_target="$(readlink -f "$dst" 2>/dev/null || printf '%s' "$link_target")"
        if [[ ( -n "$repo_dir" && ( "$link_target" = "${repo_dir}/${expected_script}" || "$resolved_target" = "${repo_dir}/${expected_script}" ) ) \
           || "$link_target" = */"${expected_script}" \
           || "$link_target" = "${expected_script}" ]]; then
          rm -f "$dst"
        else
          warn "跳过指向其他目标的软链接: ${dst} -> ${link_target}"
        fi
      done
      local cpath clink
      for cpath in \
        "${LNMP_BASH_COMPLETION_DIR:-}/lnmp-cli" \
        "$([[ "$(id -u)" -eq 0 && "$bin_dir" = "/usr/local/bin" ]] && printf '/etc/bash_completion.d/lnmp-cli' || true)" \
        "${LNMP_ZSH_COMPLETION_DIR:-}/lnmp-cli.zsh"; do
        [[ -n "$cpath" && "$cpath" != "/lnmp-cli" && "$cpath" != "/lnmp-cli.zsh" && -L "$cpath" ]] || continue
        clink="$(readlink "$cpath" 2>/dev/null || true)"
        if [[ "$clink" = *"/scripts/lnmp-completion.sh" || "$clink" = "lnmp-completion.sh" ]]; then
          rm -f "$cpath" 2>/dev/null || true
        fi
      done
      ok "已清理全局命令软链 (${bin_dir})"
      ;;
    *)
      die "未知软链操作: ${action}（仅支持 install | remove）"
      ;;
  esac
}
