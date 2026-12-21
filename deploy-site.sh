#!/bin/bash
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

VERSION="2.0.0"
CONF_FILE="/etc/lnmp-env.conf"

DEPLOY_HELP_ONLY=0
DEPLOY_WEBHOOK_SERVE=0
DEPLOY_WEBHOOK_HANDLE=0
if [[ "${1:-}" = "-h" || "${1:-}" = "--help" || "${2:-}" = "-h" || "${2:-}" = "--help" ]]; then
  DEPLOY_HELP_ONLY=1
elif [[ "${1:-}" = "webhook" && "${2:-}" = "serve" ]]; then
  DEPLOY_WEBHOOK_SERVE=1
elif [[ "${1:-}" = "webhook" && "${2:-}" = "handle" ]]; then
  DEPLOY_WEBHOOK_HANDLE=1
elif [[ "$(id -u)" -ne 0 ]]; then
  echo "✗ 请用 root 执行" >&2
  exit 1
fi

# shellcheck disable=SC2034
readonly NGINX_C_UID=33
# shellcheck disable=SC2034
readonly NGINX_C_GID=33
# shellcheck disable=SC2034
readonly PHP_C_UID=33
# shellcheck disable=SC2034
readonly PHP_C_GID=33

if [[ "$DEPLOY_HELP_ONLY" -ne 1 ]]; then
  if [[ -f "$CONF_FILE" ]]; then
    if [[ -r "$CONF_FILE" ]]; then
      # shellcheck disable=SC1090
      source "$CONF_FILE" || { echo "✗ 无法加载 ${CONF_FILE}" >&2; exit 1; }
    elif [[ "$DEPLOY_WEBHOOK_SERVE" -ne 1 && "$DEPLOY_WEBHOOK_HANDLE" -ne 1 ]]; then
      echo "✗ 无法加载 ${CONF_FILE}" >&2
      exit 1
    fi
  fi
  if [[ -f /etc/lnmp-secrets.conf ]]; then
    if [[ -r /etc/lnmp-secrets.conf ]]; then
      # shellcheck disable=SC1091
      source /etc/lnmp-secrets.conf || { echo "✗ 无法加载 /etc/lnmp-secrets.conf" >&2; exit 1; }
    elif [[ "$DEPLOY_WEBHOOK_SERVE" -ne 1 && "$DEPLOY_WEBHOOK_HANDLE" -ne 1 ]]; then
      echo "✗ 无法加载 /etc/lnmp-secrets.conf" >&2
      exit 1
    fi
  fi
  export -n MYSQL_ROOT_PWD POSTGRES_PWD REDIS_PASSWORD 2>/dev/null || true
fi

ACME_SSL_DNS_DEFAULT="${ACME_SSL_DNS_DEFAULT:-webroot}"
DATA_DIR="${LNMP_DATA_DIR:-/data/docker-lnmp}"
CONTAINER_WWW="${CONTAINER_WWW:-${DATA_DIR}/www}"
# shellcheck disable=SC2034
WWW_ROOT="${DATA_DIR}/www"
# shellcheck disable=SC2034
NGINX_CONF="${DATA_DIR}/nginx/conf.d"
# shellcheck disable=SC2034
CADDY_SITES="${DATA_DIR}/caddy/sites"
# shellcheck disable=SC2034
SSL_DIR="${DATA_DIR}/ssl"
# 无 per-site 文件时的全局默认 SSE 前缀（空格分隔）；每站点可写 ${NGINX_CONF}/<域名>.sse-prefixes 覆盖
LARAVEL_SSE_PREFIXES="${LARAVEL_SSE_PREFIXES:-wave}"

_resolve_script_dir() {
  local src="${1:-}" dir="" link=""
  if command -v readlink >/dev/null 2>&1 && link="$(readlink -f "$src" 2>/dev/null)" && [[ -n "$link" ]]; then
    cd -P "$(dirname "$link")" && pwd
    return 0
  fi
  while [[ -L "$src" ]]; do
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    link="$(readlink "$src")"
    if [[ "$link" = /* ]]; then
      src="$link"
    else
      src="${dir}/${link}"
    fi
  done
  cd -P "$(dirname "$src")" && pwd
}

SCRIPT_DIR="$(_resolve_script_dir "${BASH_SOURCE[0]}")"
_LIB_TMPDIR=""
[[ -f "${SCRIPT_DIR}/lib/load.sh" ]] || { echo "✗ 缺少 lib/load.sh，请使用完整仓库" >&2; exit 1; }
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/lib/load.sh"
_lib_raw_base_from_checkout

_source_lib lib/common.sh
_lib_cleanup_register
_source_lib lib/deploy/tools.sh
_source_lib lib/deploy/db.sh
_source_lib lib/deploy/perms.sh
_source_lib lib/deploy/nginx.sh
_source_lib lib/deploy/pm2.sh
_source_lib lib/deploy/spring.sh
_source_lib lib/deploy/ssl.sh
_source_lib lib/deploy/git.sh
_source_lib lib/deploy/webhook.sh
_source_lib lib/deploy/cmd-add.sh
_source_lib lib/deploy/cmd-remove.sh
_source_lib lib/deploy/cmd-list.sh
_source_lib lib/deploy/cmd-ssl.sh
_source_lib lib/deploy/cmd-webhook.sh

if [[ "$DEPLOY_HELP_ONLY" -eq 1 ]]; then
  usage
  exit 0
fi

if [[ "$DEPLOY_WEBHOOK_HANDLE" -eq 1 && "$(id -u)" -ne 0 ]]; then
  [[ "$(id -un)" = "${DEVOPS_USER:-devops}" ]] || { echo "✗ webhook handle 只能由 root 或 ${DEVOPS_USER:-devops} 执行" >&2; exit 1; }
  docker() { sudo -n /usr/local/libexec/lnmp-docker "$@"; }
fi

if [[ "$(id -u)" -eq 0 ]]; then
  _drop_devops_docker_group
fi

if [[ "$DEPLOY_WEBHOOK_SERVE" -eq 1 && "$(id -u)" -ne 0 ]]; then
  export DEPLOY_LOG_TEE=0
  LOG_FILE=""
  export LOG_FILE
elif [[ "$DEPLOY_WEBHOOK_HANDLE" -eq 1 && "$(id -u)" -ne 0 ]]; then
  export DEPLOY_SESSION_CMD="$0"
  DEPLOY_SESSION_ARGS="$(_redact_cli_argv "$@")"
  export DEPLOY_SESSION_ARGS
  if [[ -d "${DATA_DIR}/logs" && -w "${DATA_DIR}/logs" ]]; then
    export DEPLOY_LOG_TEE=1
    deploy_log_init ""
    deploy_log_session_start "$0" "${DEPLOY_SESSION_ARGS}"
  elif mkdir -p "${DATA_DIR}/webhook/logs/_global" 2>/dev/null; then
    chmod 700 "${DATA_DIR}/webhook/logs" 2>/dev/null || true
    export DEPLOY_LOG_TEE=1
    LOG_FILE="${DATA_DIR}/webhook/logs/_global/$(date '+%Y-%m-%d').log"
    export LOG_FILE
    deploy_log_session_start "$0" "${DEPLOY_SESSION_ARGS}"
  else
    export DEPLOY_LOG_TEE=0
    LOG_FILE=""
    export LOG_FILE
  fi
else
  mkdir -p "${DATA_DIR}/logs" 2>/dev/null || true
  if id "${DEVOPS_USER:-devops}" &>/dev/null; then
    chown "root:$(_devops_primary_group)" "${DATA_DIR}/logs" 2>/dev/null || true
    chmod 2770 "${DATA_DIR}/logs" 2>/dev/null || true
  else
    chmod 700 "${DATA_DIR}/logs" 2>/dev/null || true
  fi
  export DEPLOY_LOG_TEE=1
  export DEPLOY_SESSION_CMD="$0"
  DEPLOY_SESSION_ARGS="$(_redact_cli_argv "$@")"
  export DEPLOY_SESSION_ARGS
  deploy_log_init ""
  deploy_log_session_start "$0" "${DEPLOY_SESSION_ARGS}"
fi

# ═══════════════════════════════════════════════
#  主入口
# ═══════════════════════════════════════════════
main() {
  local cmd="${1:-}"

  case "$cmd" in
    -h|--help) usage; exit 0 ;;
    add)    shift; parse_args "$@"; cmd_add ;;
    update) shift; parse_args "$@"; cmd_update ;;
    rollback) shift; parse_args "$@"; cmd_rollback ;;
    webhook) shift; cmd_webhook "$@" ;;
    remove) shift; parse_args "$@"; cmd_remove ;;
    list)   cmd_list ;;
    status) shift; parse_args "$@"; cmd_status ;;
    ssl)    shift; parse_args "$@"; cmd_ssl ;;
    "")
      while true; do
        clear 2>/dev/null || true
        hr
        printf "  多站点部署管理 v%s\n" "${VERSION}"
        hr
        local _idx
        menu_select "请选择操作" \
          "查看站点列表（推荐先看一眼）" \
          "部署新站点" \
          "更新站点" \
          "Webhook 自动部署" \
          "回退站点版本" \
          "站点运行状态（含证书 / Caddy 日志）" \
          "SSL 证书签发/续期" \
          "移除站点" \
          "退出"
        _idx=$MENU_SELECT_RESULT
        echo ""
        case "$_idx" in
          0) _run_errexit_tx cmd_list ;;
          1) reset_menu_deploy_state; _run_errexit_tx cmd_add ;;
          2) reset_menu_deploy_state; _run_errexit_tx cmd_update ;;
          3) reset_menu_deploy_state; _run_errexit_tx cmd_webhook; echo ""; continue ;;
          4) reset_menu_deploy_state; _run_errexit_tx cmd_rollback ;;
          5)
            reset_menu_deploy_state
            # shellcheck disable=SC2034
            STATUS_ALL=0
            _run_errexit_tx cmd_status
            ;;
          6) reset_menu_deploy_state; _run_errexit_tx cmd_ssl ;;
          7) reset_menu_deploy_state; _run_errexit_tx cmd_remove ;;
          8) ok "再见"; exit 0 ;;
        esac
        echo ""
        _ui_wait_enter
      done
      ;;
    *)
      usage; die "未知命令: $cmd"
      ;;
  esac
}

main "$@"
