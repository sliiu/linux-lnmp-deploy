#!/bin/bash
set -euo pipefail

export PATH="${PATH:+${PATH}:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

VERSION="2.0.0"
CONF_FILE="${LNMP_CONF_FILE:-/etc/lnmp-env.conf}"
SECRETS_FILE="${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
_CALLER_LNMP_DATA_DIR="${LNMP_DATA_DIR:-}"

DEPLOY_HELP_ONLY=0
DEPLOY_WEBHOOK_SERVE=0
DEPLOY_WEBHOOK_HANDLE=0
DEPLOY_JSON_MODE=0
for _boot_arg in "$@"; do
  [[ "$_boot_arg" = "--" ]] && break
  case "$_boot_arg" in
    -h|--help) DEPLOY_HELP_ONLY=1 ;;
    --json|--export) DEPLOY_JSON_MODE=1 ;;
  esac
done

_deploy_allows_nonroot_boot() {
  [[ "$DEPLOY_HELP_ONLY" -eq 1 ]] && return 0
  local sub="${1:-}" a want_fix=0 config_mutates=0 skip_val=0
  shift || true
  for a in "$@"; do
    [[ "$a" = "--" ]] && break
    if [[ "$skip_val" -eq 1 ]]; then
      skip_val=0
      continue
    fi
    [[ "$a" = "--fix" ]] && want_fix=1
    if [[ "$sub" = "config" ]]; then
      case "$a" in
        --domain=*) ;;
        --domain) skip_val=1 ;;
        --json|--export) ;;
        *) config_mutates=1 ;;
      esac
    fi
  done
  case "$sub" in
    list|status) return 0 ;;
    config)
      [[ "$config_mutates" -eq 0 ]] && return 0
      ;;
    doctor)
      if [[ "$want_fix" -eq 0 || -n "${_CALLER_LNMP_DATA_DIR:-}" || -n "${LNMP_DOCTOR_ROOT:-}" ]]; then
        return 0
      fi
      ;;
  esac
  return 1
}

DEPLOY_NONROOT_READONLY=0
if [[ "$DEPLOY_HELP_ONLY" -eq 1 ]]; then
  :
elif [[ "${1:-}" = "webhook" && "${2:-}" = "serve" ]]; then
  DEPLOY_WEBHOOK_SERVE=1
elif [[ "${1:-}" = "webhook" && "${2:-}" = "handle" ]]; then
  DEPLOY_WEBHOOK_HANDLE=1
elif [[ "$(id -u)" -ne 0 ]]; then
  if _deploy_allows_nonroot_boot "$@"; then
    # shellcheck disable=SC2034
    DEPLOY_NONROOT_READONLY=1
  else
    echo "✗ 请用 root 执行" >&2
    exit 1
  fi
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
    elif [[ "$DEPLOY_WEBHOOK_SERVE" -ne 1 && "$DEPLOY_WEBHOOK_HANDLE" -ne 1 && "$DEPLOY_NONROOT_READONLY" -ne 1 ]]; then
      echo "✗ 无法加载 ${CONF_FILE}" >&2
      exit 1
    fi
  fi
  if [[ -f "$SECRETS_FILE" ]]; then
    if [[ -r "$SECRETS_FILE" ]]; then
      # shellcheck disable=SC1090
      source "$SECRETS_FILE" || { echo "✗ 无法加载 ${SECRETS_FILE}" >&2; exit 1; }
    elif [[ "$DEPLOY_WEBHOOK_SERVE" -ne 1 && "$DEPLOY_WEBHOOK_HANDLE" -ne 1 && "$DEPLOY_NONROOT_READONLY" -ne 1 ]]; then
      echo "✗ 无法加载 ${SECRETS_FILE}" >&2
      exit 1
    fi
  fi
  export -n MYSQL_ROOT_PWD POSTGRES_PWD REDIS_PASSWORD MERCURE_PUBLISHER_JWT_KEY MERCURE_SUBSCRIBER_JWT_KEY 2>/dev/null || true
fi

if [[ -n "$_CALLER_LNMP_DATA_DIR" ]]; then
  LNMP_DATA_DIR="$_CALLER_LNMP_DATA_DIR"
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
SITES_META_DIR="${DATA_DIR}/sites"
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
_source_lib lib/deploy/state.sh
_source_lib lib/deploy/laravel.sh
_source_lib lib/deploy/site-conf.sh
_source_lib lib/deploy/cmd-config.sh
_source_lib lib/deploy/cmd-update.sh
_source_lib lib/deploy/cmd-add.sh
_source_lib lib/deploy/cmd-remove.sh
_source_lib lib/deploy/cmd-list.sh
_source_lib lib/deploy/cmd-ssl.sh
_source_lib lib/deploy/cmd-webhook.sh
_source_lib lib/deploy/cmd-doctor.sh
_source_lib lib/deploy/cmd-ops.sh

if [[ "$DEPLOY_HELP_ONLY" -eq 1 ]]; then
  usage
  exit 0
fi

if [[ "$DEPLOY_WEBHOOK_HANDLE" -eq 1 && "$(id -u)" -ne 0 ]]; then
  [[ "$(id -un)" = "${DEVOPS_USER:-devops}" ]] || { echo "✗ webhook handle 只能由 root 或 ${DEVOPS_USER:-devops} 执行" >&2; exit 1; }
  docker() { sudo -n /usr/local/libexec/lnmp-docker "$@"; }
elif [[ "$DEPLOY_NONROOT_READONLY" -eq 1 && "$(id -u)" -ne 0 ]]; then
  if [[ "$(id -un)" = "${DEVOPS_USER:-devops}" && -x /usr/local/libexec/lnmp-docker ]]; then
    docker() { sudo -n /usr/local/libexec/lnmp-docker "$@"; }
  fi
fi

if [[ "$(id -u)" -eq 0 ]]; then
  _drop_devops_docker_group
fi

_deploy_entry_mode="normal"
if [[ "$DEPLOY_WEBHOOK_SERVE" -eq 1 ]]; then
  _deploy_entry_mode="webhook_serve"
elif [[ "$DEPLOY_WEBHOOK_HANDLE" -eq 1 ]]; then
  _deploy_entry_mode="webhook_handle"
fi
[[ "$DEPLOY_JSON_MODE" -eq 1 ]] && export DEPLOY_LOG_QUIET_STDOUT=1
deploy_log_bootstrap_entrypoint "$_deploy_entry_mode" "$0" "$@"

# ═══════════════════════════════════════════════
#  主入口
# ═══════════════════════════════════════════════
main() {
  local cmd="${1:-}"

  case "$cmd" in
    -h|--help)   usage; exit 0 ;;
    add)         shift; parse_args "$@"; cmd_add ;;
    update)      shift; parse_args "$@"; cmd_update ;;
    config)      shift; parse_args "$@"; cmd_config ;;
    edit)        shift; parse_args "$@"; cmd_edit ;;
    rollback)    shift; parse_args "$@"; cmd_rollback ;;
    backup)      shift; parse_args "$@"; cmd_backup ;;
    logs)        shift; parse_args "$@"; cmd_logs ;;
    restart)     shift; parse_args "$@"; cmd_restart ;;
    maintenance) shift; cmd_maintenance "$@" ;;
    doctor)      shift; parse_args "$@"; cmd_doctor ;;
    webhook)     shift; cmd_webhook "$@" ;;
    remove)      shift; parse_args "$@"; cmd_remove ;;
    list)        shift; parse_args "$@"; cmd_list ;;
    status)      shift; parse_args "$@"; cmd_status ;;
    ssl)         shift; parse_args "$@"; cmd_ssl ;;
    "")
      # shellcheck disable=SC2034
      local DEPLOY_IN_MENU=1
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
          "查看/修改站点配置 (Config / Edit)" \
          "Webhook 自动部署" \
          "手动备份站点快照" \
          "回退站点版本" \
          "站点运行状态（含证书 / Caddy 日志）" \
          "站点健康巡检与自愈 (Doctor)" \
          "查看站点聚合日志" \
          "重启/重载站点服务" \
          "站点维护模式开关" \
          "SSL 证书签发/续期" \
          "移除站点" \
          "退出"
        _idx=$MENU_SELECT_RESULT
        echo ""
        case "$_idx" in
          0)  reset_menu_deploy_state; _run_errexit_tx cmd_list ;;
          1)  reset_menu_deploy_state; _run_errexit_tx cmd_add ;;
          2)  reset_menu_deploy_state; _run_errexit_tx cmd_update ;;
          3)  reset_menu_deploy_state; _run_errexit_tx cmd_config ;;
          4)  reset_menu_deploy_state; _run_errexit_tx cmd_webhook; echo ""; continue ;;
          5)  reset_menu_deploy_state; _run_errexit_tx cmd_backup ;;
          6)  reset_menu_deploy_state; _run_errexit_tx cmd_rollback ;;
          7)
            reset_menu_deploy_state
            # shellcheck disable=SC2034
            STATUS_ALL=0
            _run_errexit_tx cmd_status
            ;;
          8)  reset_menu_deploy_state; _run_errexit_tx cmd_doctor ;;
          9)  reset_menu_deploy_state; _run_errexit_tx cmd_logs ;;
          10) reset_menu_deploy_state; _run_errexit_tx cmd_restart ;;
          11) reset_menu_deploy_state; _run_errexit_tx cmd_maintenance ;;
          12) reset_menu_deploy_state; _run_errexit_tx cmd_ssl ;;
          13) reset_menu_deploy_state; _run_errexit_tx cmd_remove ;;
          14) ok "再见"; exit 0 ;;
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
