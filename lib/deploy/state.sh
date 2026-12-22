# shellcheck shell=bash

# ═══════════════════════════════════════════════
#  部署 CLI 状态、参数解析与站点选择器
# ═══════════════════════════════════════════════
# shellcheck disable=SC2034
{
_DEPLOY_REDIS_PASSWORD="${REDIS_PASSWORD:-}"
DOMAIN="" GIT_REPO="" GIT_BRANCH="" GIT_REF="" SITE_TYPE="" SITE_TYPE_CLI=0
SITE_PHP_VERSION="" SITE_PHP_VERSION_CLI=0
SITE_SSE_PREFIXES="" SITE_SSE_PREFIXES_CLI=0
SITE_MERCURE="" SITE_MERCURE_CLI=0
SITE_MERCURE_CORS="" SITE_MERCURE_CORS_CLI=0
SITE_MERCURE_COMPAT="" SITE_MERCURE_COMPAT_CLI=0
APP_NAME="" APP_NAME_CLI=0 REDIS_HOST="" REDIS_PORT="" REDIS_PORT_FROM_CLI=0 REDIS_PASSWORD="${_DEPLOY_REDIS_PASSWORD}"
REDIS_HOST_FROM_CLI=0
REDIS_PASSWORD_FROM_CLI=0
NEED_DB="" DB_CONNECTION="" DB_HOST="" DB_NAME="" DB_PWD="" DB_USERNAME="" DB_PORT=""
DB_PWD_FROM_CLI=0
CREATE_DB="" RUN_MIGRATE="" RUN_SEED="" ADD_CRONTAB="" ADD_CRONTAB_CLI=0 NEED_HORIZON="" NEED_HORIZON_CLI=0
FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0
FRONTEND_BUILD="" FRONTEND_BUILD_CLI=0 FRONTEND_BUILD_CMD="" FRONTEND_BUILD_CMD_CLI=0
SITE_PM2_PORT="" SITE_PM2_PORT_CLI=0 SITE_PM2_CMD="" SITE_PM2_CMD_CLI=0 PM2_BUILD="" PM2_BUILD_CLI=0
SITE_SPRING_PORT="" SITE_SPRING_PORT_CLI=0 SITE_SPRING_JAR="" SITE_SPRING_JAR_CLI=0
SPRING_BUILD="" SPRING_BUILD_CLI=0 SITE_SPRING_PROFILES="" SITE_SPRING_PROFILES_CLI=0
SITE_SPRING_JAVA_OPTS="" SITE_SPRING_JAVA_OPTS_CLI=0
SITE_PROXY_PASS="" SITE_PROXY_PASS_CLI=0
SSL_DNS="" CF_TOKEN="" FORCE_SSL="" SSL_STAGING=0 SKIP_DNS_CHECK=0
ALI_KEY="" ALI_SECRET="" DP_ID="" DP_KEY="" GD_KEY="" GD_SECRET=""
AWS_ACCESS_KEY_ID="" AWS_SECRET_ACCESS_KEY="" TENCENT_SECRET_ID="" TENCENT_SECRET_KEY=""
CUSTOM_ENV=()
UNSET_ENV=()
WEBHOOK_MODE="" WEBHOOK_RELEASE_NAME="" WEBHOOK_SECRET="" WEBHOOK_ENABLE=0
WEBHOOK_SITE_GITHUB_TOKEN="" WEBHOOK_SITE_GITEE_TOKEN="" WEBHOOK_ASSET_NAME="" WEBHOOK_INCREMENTAL=""
ROLLBACK_TO="" ROLLBACK_INDEX=0
WEBHOOK_BODY_FILE="" WEBHOOK_HEADERS_FILE="" WEBHOOK_EVENT=""
WEBHOOK_GH_SIG="" WEBHOOK_GITEE_TOKEN=""
WEBHOOK_ONLY=0
WEBHOOK_BIND=""
WEBHOOK_PORT=""
WEBHOOK_PATH=""
WEBHOOK_PROXY_DOMAIN=""
WEBHOOK_PUBLIC_MODE=""
WEBHOOK_NOTIFY_URL=""
WEBHOOK_NOTIFY_URL_SET=0
WEBHOOK_SETUP_CLI=0
YES=0
STATUS_ALL=0
SKIP_GIT=0
SKIP_PRE_UPDATE_BACKUP=0
DROP_DB=0
PURGE_CODE=0
OUTPUT_JSON=0
DOCTOR_FIX=0
DOCTOR_JSON=0
BACKUP_NOTE=""
LOG_SOURCE="all"
LOG_LINES=100
LOG_FOLLOW=0
CONFIG_ONLY=0
EXPORT_CONF=0
FROM_FILE=""
AUTO_INIT=0
NO_RESTART=0
}

# 主菜单每次操作前调用，避免 DOMAIN / SITE_TYPE 等残留导致跳过交互
# shellcheck disable=SC2034
reset_menu_deploy_state() {
  DOMAIN=""
  GIT_REPO=""
  GIT_BRANCH=""
  GIT_REF=""
  SITE_TYPE=""
  SITE_TYPE_CLI=0
  SITE_PHP_VERSION=""
  SITE_PHP_VERSION_CLI=0
  SITE_SSE_PREFIXES=""
  SITE_SSE_PREFIXES_CLI=0
  SITE_MERCURE=""
  SITE_MERCURE_CLI=0
  SITE_MERCURE_CORS=""
  SITE_MERCURE_CORS_CLI=0
  SITE_MERCURE_COMPAT=""
  SITE_MERCURE_COMPAT_CLI=0
  APP_NAME=""
  APP_NAME_CLI=0
  REDIS_HOST=""
  REDIS_PORT=""
  REDIS_PORT_FROM_CLI=0
  REDIS_PASSWORD="${_DEPLOY_REDIS_PASSWORD:-}"
  REDIS_HOST_FROM_CLI=0
  REDIS_PASSWORD_FROM_CLI=0
  NEED_DB=""
  DB_CONNECTION=""
  DB_HOST=""
  DB_NAME=""
  DB_PWD=""
  DB_USERNAME=""
  DB_PORT=""
  DB_PWD_FROM_CLI=0
  CREATE_DB=""
  RUN_MIGRATE=""
  RUN_SEED=""
  ADD_CRONTAB=""
  ADD_CRONTAB_CLI=0
  NEED_HORIZON=""
  NEED_HORIZON_CLI=0
  FRONTEND_ROOT=""
  FRONTEND_ROOT_CLI=0
  FRONTEND_BUILD=""
  FRONTEND_BUILD_CLI=0
  FRONTEND_BUILD_CMD=""
  FRONTEND_BUILD_CMD_CLI=0
  SITE_PM2_PORT="" SITE_PM2_PORT_CLI=0 SITE_PM2_CMD="" SITE_PM2_CMD_CLI=0 PM2_BUILD="" PM2_BUILD_CLI=0
  SITE_SPRING_PORT="" SITE_SPRING_PORT_CLI=0 SITE_SPRING_JAR="" SITE_SPRING_JAR_CLI=0
  SPRING_BUILD="" SPRING_BUILD_CLI=0 SITE_SPRING_PROFILES="" SITE_SPRING_PROFILES_CLI=0
  SITE_SPRING_JAVA_OPTS="" SITE_SPRING_JAVA_OPTS_CLI=0
  SITE_PROXY_PASS="" SITE_PROXY_PASS_CLI=0
  SSL_DNS=""
  CF_TOKEN=""
  FORCE_SSL=""
  SSL_STAGING=0
  SKIP_DNS_CHECK=0
  ALI_KEY=""
  ALI_SECRET=""
  DP_ID=""
  DP_KEY=""
  GD_KEY=""
  GD_SECRET=""
  AWS_ACCESS_KEY_ID=""
  AWS_SECRET_ACCESS_KEY=""
  TENCENT_SECRET_ID=""
  TENCENT_SECRET_KEY=""
  CUSTOM_ENV=()
  UNSET_ENV=()
  WEBHOOK_MODE=""
  WEBHOOK_RELEASE_NAME=""
  WEBHOOK_SECRET=""
  WEBHOOK_ENABLE=0
  WEBHOOK_SITE_GITHUB_TOKEN=""
  WEBHOOK_SITE_GITEE_TOKEN=""
  WEBHOOK_ASSET_NAME=""
  WEBHOOK_INCREMENTAL=""
  ROLLBACK_TO=""
  ROLLBACK_INDEX=0
  WEBHOOK_BODY_FILE=""
  WEBHOOK_HEADERS_FILE=""
  WEBHOOK_EVENT=""
  WEBHOOK_GH_SIG=""
  WEBHOOK_GITEE_TOKEN=""
  WEBHOOK_ONLY=0
  WEBHOOK_BIND=""
  WEBHOOK_PORT=""
  WEBHOOK_PATH=""
  WEBHOOK_PROXY_DOMAIN=""
  WEBHOOK_PUBLIC_MODE=""
  WEBHOOK_NOTIFY_URL=""
  WEBHOOK_NOTIFY_URL_SET=0
  WEBHOOK_SETUP_CLI=0
  YES=0
  STATUS_ALL=0
  SKIP_GIT=0
  SKIP_PRE_UPDATE_BACKUP=0
  DROP_DB=0
  PURGE_CODE=0
  OUTPUT_JSON=0
  DOCTOR_FIX=0
  DOCTOR_JSON=0
  export DEPLOY_LOG_QUIET_STDOUT=0
  BACKUP_NOTE=""
  LOG_SOURCE="all"
  LOG_LINES=100
  LOG_FOLLOW=0
  CONFIG_ONLY=0
  EXPORT_CONF=0
  FROM_FILE=""
  AUTO_INIT=0
  NO_RESTART=0
}

_validate_log_source() {
  case "${1:-}" in
    all|deploy|caddy|app|webhook) return 0 ;;
    *) return 1 ;;
  esac
}

_validate_positive_int() {
  [[ "${1:-}" =~ ^[1-9][0-9]{0,5}$ ]]
}

_validate_mercure_compat() {
  [[ "${1:-}" =~ ^[1-9][0-9]?$ ]]
}

_validate_yn_flag() {
  local flag="$1" val="$2"
  case "$val" in
    y|n) return 0 ;;
    *) die "无效 ${flag}: ${val}（仅支持 y|n）" ;;
  esac
}

_validate_env_key_name() {
  [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

_is_known_deploy_cli_flag() {
  local f="${1:-}"
  [[ "$f" == --* || "$f" == "-f" ]] || return 1
  local k="${f%%=*}"
  case "$k" in
    -f|--|--domain|--sse-prefixes|--mercure|--mercure-cors|--mercure-compat|--git|--git-branch|--git-ref|--git-tag|--type|--php-version|--app-name|--redis-host|--redis-port|--redis-password|--need-db|--db-connection|--db-host|--db-port|--db-user|--db-name|--db-password|--create-db|--run-migrate|--run-seed|--add-crontab|--need-horizon|--frontend-root|--frontend-build|--frontend-build-cmd|--pm2-port|--pm2-cmd|--pm2-build|--spring-port|--spring-jar|--spring-build|--spring-profiles|--spring-java-opts|--proxy-pass|--webhook|--webhook-release-name|--webhook-secret|--webhook-github-token|--webhook-gitee-token|--webhook-asset-name|--webhook-incremental|--webhook-no-incremental|--webhook-only|--webhook-bind|--webhook-port|--webhook-path|--webhook-proxy-domain|--webhook-public-mode|--webhook-notify-url|--rollback-to|--rollback-index|--body-file|--headers-file|--event|--github-signature|--gitee-token|--env|--unset-env|--dns|--cf-token|--ali-key|--ali-secret|--dp-id|--dp-key|--gd-key|--gd-secret|--aws-access-key|--aws-secret-key|--tencent-secret-id|--tencent-secret-key|--force-ssl|--ssl-staging|--skip-dns-check|--drop-db|--purge-code|--yes|--all|--json|--fix|--note|--source|--lines|--follow|--config-only|--export|--from-file|--auto-init|--no-restart)
      return 0
      ;;
  esac
  return 1
}

_parse_flag_needs_value() {
  case "$1" in
    --*=*) return 1 ;;
    -f|--follow|--json|--fix|--yes|--all|--force-ssl|--ssl-staging|--skip-dns-check|--drop-db|--purge-code|--webhook-no-incremental|--webhook-only|--config-only|--export|--auto-init|--no-restart) return 1 ;;
    --sse-prefixes|--mercure-cors|--mercure-compat|--php-version|--redis-password|--db-password|--frontend-root|--frontend-build-cmd|--pm2-port|--pm2-cmd|--spring-port|--spring-jar|--spring-profiles|--spring-java-opts|--event|--github-signature|--gitee-token) return 1 ;;
    --*) return 0 ;;
    *) return 1 ;;
  esac
}

# shellcheck disable=SC2034
parse_args() {
  local -a _raw_args=("$@")
  # 预扫描 --from-file，使显式命令行选项始终高于文件中的默认值
  local _i=0 _argc=${#_raw_args[@]} _tok _ff=""
  while (( _i < _argc )); do
    _tok="${_raw_args[$_i]}"
    [[ "$_tok" = "--" ]] && break
    case "$_tok" in
      --from-file=*)
        _ff="${_tok#*=}"
        ;;
      --from-file)
        if (( _i + 1 < _argc )); then
          _ff="${_raw_args[$((_i + 1))]}"
        fi
        _i=$((_i + 1))
        ;;
    esac
    _i=$((_i + 1))
  done
  if [[ -n "$_ff" ]] && declare -F site_conf_load_into_cli_defaults >/dev/null 2>&1; then
    FROM_FILE="$_ff"
    site_conf_load_into_cli_defaults "$_ff"
  fi

  while [[ $# -gt 0 ]]; do
    if _parse_flag_needs_value "$1"; then
      _require_opt_val "$1" "$#" "${2:-}"
      if [[ "$2" == --* ]]; then
        die "$1 需要参数"
      fi
    fi
    case "$1" in
      --domain=*)        DOMAIN="${1#*=}" ;;
      --domain)          shift; DOMAIN="$1" ;;
      --from-file=*)     FROM_FILE="${1#*=}"; [[ -n "$FROM_FILE" ]] || die "--from-file 不能为空" ;;
      --from-file)       shift; FROM_FILE="$1"; [[ -n "$FROM_FILE" ]] || die "--from-file 不能为空" ;;
      --sse-prefixes=*)  SITE_SSE_PREFIXES="${1#*=}"; SITE_SSE_PREFIXES_CLI=1 ;;
      --sse-prefixes)
        SITE_SSE_PREFIXES_CLI=1
        if [[ $# -ge 2 && "$2" != --* ]]; then
          shift
          SITE_SSE_PREFIXES="$1"
        else
          SITE_SSE_PREFIXES=""
        fi
        ;;
      --mercure=*)       SITE_MERCURE="${1#*=}"; _validate_yn_flag "--mercure" "$SITE_MERCURE"; SITE_MERCURE_CLI=1 ;;
      --mercure)         shift; SITE_MERCURE="$1"; _validate_yn_flag "--mercure" "$SITE_MERCURE"; SITE_MERCURE_CLI=1 ;;
      --mercure-cors=*)
        SITE_MERCURE_CORS="${1#*=}"
        SITE_MERCURE_CORS_CLI=1
        if [[ -n "$SITE_MERCURE_CORS" && "$SITE_MERCURE_CORS" != "-" ]] && declare -F _validate_mercure_cors_origins >/dev/null 2>&1; then
          _validate_mercure_cors_origins "$SITE_MERCURE_CORS" || die "无效 --mercure-cors: ${SITE_MERCURE_CORS}（须为 http(s)://host[:port]，逗号或空格分隔）"
        fi
        ;;
      --mercure-cors)
        SITE_MERCURE_CORS_CLI=1
        if [[ $# -ge 2 && "$2" != --* ]]; then
          shift
          SITE_MERCURE_CORS="$1"
          if [[ -n "$SITE_MERCURE_CORS" && "$SITE_MERCURE_CORS" != "-" ]] && declare -F _validate_mercure_cors_origins >/dev/null 2>&1; then
            _validate_mercure_cors_origins "$SITE_MERCURE_CORS" || die "无效 --mercure-cors: ${SITE_MERCURE_CORS}（须为 http(s)://host[:port]，逗号或空格分隔）"
          fi
        else
          SITE_MERCURE_CORS=""
        fi
        ;;
      --mercure-compat=*)
        SITE_MERCURE_COMPAT="${1#*=}"
        SITE_MERCURE_COMPAT_CLI=1
        if [[ -n "$SITE_MERCURE_COMPAT" && "$SITE_MERCURE_COMPAT" != "-" ]]; then
          _validate_mercure_compat "$SITE_MERCURE_COMPAT" || die "无效 --mercure-compat: ${SITE_MERCURE_COMPAT}（须为 1..99 的正整数）"
        fi
        ;;
      --mercure-compat)
        SITE_MERCURE_COMPAT_CLI=1
        if [[ $# -ge 2 && "$2" != --* ]]; then
          shift
          SITE_MERCURE_COMPAT="$1"
          if [[ -n "$SITE_MERCURE_COMPAT" && "$SITE_MERCURE_COMPAT" != "-" ]]; then
            _validate_mercure_compat "$SITE_MERCURE_COMPAT" || die "无效 --mercure-compat: ${SITE_MERCURE_COMPAT}（须为 1..99 的正整数）"
          fi
        else
          SITE_MERCURE_COMPAT=""
        fi
        ;;
      --git=*)           GIT_REPO="${1#*=}" ;;
      --git)             shift; GIT_REPO="$1" ;;
      --git-branch=*)    GIT_BRANCH="${1#*=}" ;;
      --git-branch)      shift; GIT_BRANCH="$1" ;;
      --git-ref=*)       GIT_REF="${1#*=}" ;;
      --git-ref)         shift; GIT_REF="$1" ;;
      --git-tag=*)       GIT_REF="${1#*=}" ;;
      --git-tag)         shift; GIT_REF="$1" ;;
      --type=*)          SITE_TYPE="${1#*=}"; SITE_TYPE_CLI=1 ;;
      --type)            shift; SITE_TYPE="$1"; SITE_TYPE_CLI=1 ;;
      --php-version=*)   SITE_PHP_VERSION="${1#*=}"; SITE_PHP_VERSION_CLI=1 ;;
      --php-version)
        SITE_PHP_VERSION_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift; SITE_PHP_VERSION="$1"
        else
          SITE_PHP_VERSION=""
        fi
        ;;
      --app-name=*)      APP_NAME="${1#*=}"; APP_NAME_CLI=1 ;;
      --app-name)        shift; APP_NAME="$1"; APP_NAME_CLI=1 ;;
      --redis-host=*)    REDIS_HOST="${1#*=}"; REDIS_HOST_FROM_CLI=1 ;;
      --redis-host)      shift; REDIS_HOST="$1"; REDIS_HOST_FROM_CLI=1 ;;
      --redis-port=*)    REDIS_PORT="${1#*=}"; REDIS_PORT_FROM_CLI=1 ;;
      --redis-port)      shift; REDIS_PORT="$1"; REDIS_PORT_FROM_CLI=1 ;;
      --redis-password=*)
        REDIS_PASSWORD="${1#*=}"
        REDIS_PASSWORD_FROM_CLI=1
        ;;
      --redis-password)
        REDIS_PASSWORD_FROM_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift
          REDIS_PASSWORD="$1"
        else
          REDIS_PASSWORD=""
        fi
        ;;
      --need-db=*)       NEED_DB="${1#*=}" ;;
      --need-db)         shift; NEED_DB="$1" ;;
      --db-connection=*) DB_CONNECTION="${1#*=}" ;;
      --db-connection)   shift; DB_CONNECTION="$1" ;;
      --db-host=*)       DB_HOST="${1#*=}" ;;
      --db-host)         shift; DB_HOST="$1" ;;
      --db-port=*)       DB_PORT="${1#*=}" ;;
      --db-port)         shift; DB_PORT="$1" ;;
      --db-user=*)       DB_USERNAME="${1#*=}" ;;
      --db-user)         shift; DB_USERNAME="$1" ;;
      --db-name=*)       DB_NAME="${1#*=}" ;;
      --db-name)         shift; DB_NAME="$1" ;;
      --db-password=*)
        DB_PWD="${1#*=}"
        DB_PWD_FROM_CLI=1
        ;;
      --db-password)
        DB_PWD_FROM_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift
          DB_PWD="$1"
        else
          DB_PWD=""
        fi
        ;;
      --create-db=*)     CREATE_DB="${1#*=}" ;;
      --create-db)       shift; CREATE_DB="$1" ;;
      --run-migrate=*)   RUN_MIGRATE="${1#*=}" ;;
      --run-migrate)     shift; RUN_MIGRATE="$1" ;;
      --run-seed=*)      RUN_SEED="${1#*=}" ;;
      --run-seed)        shift; RUN_SEED="$1" ;;
      --add-crontab=*)   ADD_CRONTAB="${1#*=}"; _validate_yn_flag "--add-crontab" "$ADD_CRONTAB"; ADD_CRONTAB_CLI=1 ;;
      --add-crontab)     shift; ADD_CRONTAB="$1"; _validate_yn_flag "--add-crontab" "$ADD_CRONTAB"; ADD_CRONTAB_CLI=1 ;;
      --need-horizon=*)  NEED_HORIZON="${1#*=}"; _validate_yn_flag "--need-horizon" "$NEED_HORIZON"; NEED_HORIZON_CLI=1 ;;
      --need-horizon)    shift; NEED_HORIZON="$1"; _validate_yn_flag "--need-horizon" "$NEED_HORIZON"; NEED_HORIZON_CLI=1 ;;
      --frontend-root=*)
        FRONTEND_ROOT="${1#*=}"
        FRONTEND_ROOT_CLI=1
        [[ -z "$FRONTEND_ROOT" || "$FRONTEND_ROOT" = "." || "$FRONTEND_ROOT" = "-" ]] \
          || _validate_rel_subdir "$FRONTEND_ROOT" || die "无效 --frontend-root: ${FRONTEND_ROOT}"
        ;;
      --frontend-root)
        FRONTEND_ROOT_CLI=1
        if [[ $# -ge 2 && "$2" != --* ]]; then
          shift
          FRONTEND_ROOT="$1"
        else
          FRONTEND_ROOT=""
        fi
        [[ -z "$FRONTEND_ROOT" || "$FRONTEND_ROOT" = "." || "$FRONTEND_ROOT" = "-" ]] \
          || _validate_rel_subdir "$FRONTEND_ROOT" || die "无效 --frontend-root: ${FRONTEND_ROOT}"
        ;;
      --frontend-build=*) FRONTEND_BUILD="${1#*=}"; _validate_yn_flag "--frontend-build" "$FRONTEND_BUILD"; FRONTEND_BUILD_CLI=1 ;;
      --frontend-build)   shift; FRONTEND_BUILD="$1"; _validate_yn_flag "--frontend-build" "$FRONTEND_BUILD"; FRONTEND_BUILD_CLI=1 ;;
      --frontend-build-cmd=*)
        FRONTEND_BUILD_CMD="${1#*=}"
        FRONTEND_BUILD_CMD_CLI=1
        if [[ -n "$FRONTEND_BUILD_CMD" && "$FRONTEND_BUILD_CMD" != "-" ]]; then
          _pm2_cmd_ok "$FRONTEND_BUILD_CMD" || die "无效 --frontend-build-cmd"
        fi
        ;;
      --frontend-build-cmd)
        FRONTEND_BUILD_CMD_CLI=1
        if [[ $# -ge 2 ]] && ! _is_known_deploy_cli_flag "$2"; then
          shift
          FRONTEND_BUILD_CMD="$1"
          if [[ -n "$FRONTEND_BUILD_CMD" && "$FRONTEND_BUILD_CMD" != "-" ]]; then
            _pm2_cmd_ok "$FRONTEND_BUILD_CMD" || die "无效 --frontend-build-cmd"
          fi
        else
          FRONTEND_BUILD_CMD=""
        fi
        ;;
      --pm2-port=*)      SITE_PM2_PORT="${1#*=}"; SITE_PM2_PORT_CLI=1 ;;
      --pm2-port)
        SITE_PM2_PORT_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift; SITE_PM2_PORT="$1"
        else
          SITE_PM2_PORT=""
        fi
        ;;
      --pm2-cmd=*)
        SITE_PM2_CMD="${1#*=}"
        SITE_PM2_CMD_CLI=1
        if [[ -n "$SITE_PM2_CMD" && "$SITE_PM2_CMD" != "-" ]]; then
          _pm2_cmd_ok "$SITE_PM2_CMD" || die "无效 --pm2-cmd"
        fi
        ;;
      --pm2-cmd)
        SITE_PM2_CMD_CLI=1
        if [[ $# -ge 2 ]] && ! _is_known_deploy_cli_flag "$2"; then
          shift
          SITE_PM2_CMD="$1"
          if [[ -n "$SITE_PM2_CMD" && "$SITE_PM2_CMD" != "-" ]]; then
            _pm2_cmd_ok "$SITE_PM2_CMD" || die "无效 --pm2-cmd"
          fi
        else
          SITE_PM2_CMD=""
        fi
        ;;
      --pm2-build=*)     PM2_BUILD="${1#*=}"; _validate_yn_flag "--pm2-build" "$PM2_BUILD"; PM2_BUILD_CLI=1 ;;
      --pm2-build)       shift; PM2_BUILD="$1"; _validate_yn_flag "--pm2-build" "$PM2_BUILD"; PM2_BUILD_CLI=1 ;;
      --spring-port=*)   SITE_SPRING_PORT="${1#*=}"; SITE_SPRING_PORT_CLI=1 ;;
      --spring-port)
        SITE_SPRING_PORT_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift; SITE_SPRING_PORT="$1"
        else
          SITE_SPRING_PORT=""
        fi
        ;;
      --spring-jar=*)    SITE_SPRING_JAR="${1#*=}"; SITE_SPRING_JAR_CLI=1 ;;
      --spring-jar)
        SITE_SPRING_JAR_CLI=1
        if [[ $# -ge 2 && -n "$2" && "$2" != --* ]]; then
          shift; SITE_SPRING_JAR="$1"
        else
          SITE_SPRING_JAR=""
        fi
        ;;
      --spring-build=*)  SPRING_BUILD="${1#*=}"; _validate_yn_flag "--spring-build" "$SPRING_BUILD"; SPRING_BUILD_CLI=1 ;;
      --spring-build)    shift; SPRING_BUILD="$1"; _validate_yn_flag "--spring-build" "$SPRING_BUILD"; SPRING_BUILD_CLI=1 ;;
      --spring-profiles=*) SITE_SPRING_PROFILES="${1#*=}"; SITE_SPRING_PROFILES_CLI=1 ;;
      --spring-profiles)
        SITE_SPRING_PROFILES_CLI=1
        if [[ $# -ge 2 && "$2" != --* ]]; then
          shift; SITE_SPRING_PROFILES="$1"
        else
          SITE_SPRING_PROFILES=""
        fi
        ;;
      --spring-java-opts=*) SITE_SPRING_JAVA_OPTS="${1#*=}"; SITE_SPRING_JAVA_OPTS_CLI=1 ;;
      --spring-java-opts)
        SITE_SPRING_JAVA_OPTS_CLI=1
        if [[ $# -ge 2 ]] && ! _is_known_deploy_cli_flag "$2"; then
          shift; SITE_SPRING_JAVA_OPTS="$1"
        else
          SITE_SPRING_JAVA_OPTS=""
        fi
        ;;
      --proxy-pass=*)    SITE_PROXY_PASS="${1#*=}"; SITE_PROXY_PASS_CLI=1 ;;
      --proxy-pass)      shift; SITE_PROXY_PASS="$1"; SITE_PROXY_PASS_CLI=1 ;;
      --webhook=*)       WEBHOOK_MODE="${1#*=}"; WEBHOOK_ENABLE=1 ;;
      --webhook)         shift; WEBHOOK_MODE="$1"; WEBHOOK_ENABLE=1 ;;
      --webhook-release-name=*) WEBHOOK_RELEASE_NAME="${1#*=}" ;;
      --webhook-release-name)   shift; WEBHOOK_RELEASE_NAME="$1" ;;
      --webhook-secret=*) WEBHOOK_SECRET="${1#*=}" ;;
      --webhook-secret)   shift; WEBHOOK_SECRET="$1" ;;
      --webhook-github-token=*) WEBHOOK_SITE_GITHUB_TOKEN="${1#*=}" ;;
      --webhook-github-token)   shift; WEBHOOK_SITE_GITHUB_TOKEN="$1" ;;
      --webhook-gitee-token=*) WEBHOOK_SITE_GITEE_TOKEN="${1#*=}" ;;
      --webhook-gitee-token)   shift; WEBHOOK_SITE_GITEE_TOKEN="$1" ;;
      --webhook-asset-name=*) WEBHOOK_ASSET_NAME="${1#*=}" ;;
      --webhook-asset-name)   shift; WEBHOOK_ASSET_NAME="$1" ;;
      --webhook-incremental=*) WEBHOOK_INCREMENTAL="${1#*=}" ;;
      --webhook-incremental)   shift; WEBHOOK_INCREMENTAL="$1" ;;
      --webhook-no-incremental) WEBHOOK_INCREMENTAL=0 ;;
      --webhook-only)    WEBHOOK_ONLY=1; WEBHOOK_ENABLE=1 ;;
      --webhook-bind=*)  WEBHOOK_BIND="${1#*=}"; _webhook_validate_bind "$WEBHOOK_BIND" || die "无效 --webhook-bind: ${WEBHOOK_BIND}"; WEBHOOK_PUBLIC_MODE=bind; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-bind)    shift; WEBHOOK_BIND="$1"; _webhook_validate_bind "$WEBHOOK_BIND" || die "无效 --webhook-bind: ${WEBHOOK_BIND}"; WEBHOOK_PUBLIC_MODE=bind; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-port=*)  WEBHOOK_PORT="${1#*=}"; _validate_port "$WEBHOOK_PORT" || die "无效 --webhook-port: ${WEBHOOK_PORT}"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-port)    shift; WEBHOOK_PORT="$1"; _validate_port "$WEBHOOK_PORT" || die "无效 --webhook-port: ${WEBHOOK_PORT}"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-path=*)  WEBHOOK_PATH="${1#*=}"; _webhook_validate_path "$WEBHOOK_PATH" || die "无效 --webhook-path: ${WEBHOOK_PATH}"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-path)    shift; WEBHOOK_PATH="$1"; _webhook_validate_path "$WEBHOOK_PATH" || die "无效 --webhook-path: ${WEBHOOK_PATH}"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-proxy-domain=*) WEBHOOK_PROXY_DOMAIN="${1#*=}"; require_domain "$WEBHOOK_PROXY_DOMAIN"; WEBHOOK_PUBLIC_MODE=nginx; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-proxy-domain)   shift; WEBHOOK_PROXY_DOMAIN="$1"; require_domain "$WEBHOOK_PROXY_DOMAIN"; WEBHOOK_PUBLIC_MODE=nginx; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-public-mode=*) WEBHOOK_PUBLIC_MODE="${1#*=}"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-public-mode)   shift; WEBHOOK_PUBLIC_MODE="$1"; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-notify-url=*) WEBHOOK_NOTIFY_URL="${1#*=}"; WEBHOOK_NOTIFY_URL_SET=1; WEBHOOK_SETUP_CLI=1 ;;
      --webhook-notify-url)   shift; WEBHOOK_NOTIFY_URL="$1"; WEBHOOK_NOTIFY_URL_SET=1; WEBHOOK_SETUP_CLI=1 ;;
      --rollback-to=*)   ROLLBACK_TO="${1#*=}" ;;
      --rollback-to)     shift; ROLLBACK_TO="$1" ;;
      --rollback-index=*) ROLLBACK_INDEX="${1#*=}" ;;
      --rollback-index)  shift; ROLLBACK_INDEX="$1" ;;
      --body-file=*)     WEBHOOK_BODY_FILE="${1#*=}" ;;
      --body-file)       shift; WEBHOOK_BODY_FILE="$1" ;;
      --headers-file=*)  WEBHOOK_HEADERS_FILE="${1#*=}" ;;
      --headers-file)    shift; WEBHOOK_HEADERS_FILE="$1" ;;
      --event=*)         WEBHOOK_EVENT="${1#*=}" ;;
      --event)           [[ $# -ge 2 && "$2" != --* ]] || die "$1 需要参数"; shift; WEBHOOK_EVENT="$1" ;;
      --github-signature=*) WEBHOOK_GH_SIG="${1#*=}" ;;
      --github-signature) [[ $# -ge 2 && "$2" != --* ]] || die "$1 需要参数"; shift; WEBHOOK_GH_SIG="$1" ;;
      --gitee-token=*)   WEBHOOK_GITEE_TOKEN="${1#*=}" ;;
      --gitee-token)     [[ $# -ge 2 && "$2" != --* ]] || die "$1 需要参数"; shift; WEBHOOK_GITEE_TOKEN="$1" ;;
      --env=*)           CUSTOM_ENV+=("${1#*=}") ;;
      --env)             shift; CUSTOM_ENV+=("$1") ;;
      --unset-env=*)
        _validate_env_key_name "${1#*=}" || die "无效 --unset-env 键名: ${1#*=}"
        UNSET_ENV+=("${1#*=}")
        ;;
      --unset-env)
        shift
        _validate_env_key_name "$1" || die "无效 --unset-env 键名: $1"
        UNSET_ENV+=("$1")
        ;;
      --dns=*)           SSL_DNS="${1#*=}" ;;
      --dns)             shift; SSL_DNS="$1" ;;
      --cf-token=*)      CF_TOKEN="${1#*=}" ;;
      --cf-token)        shift; CF_TOKEN="$1" ;;
      --ali-key=*)       ALI_KEY="${1#*=}" ;;
      --ali-key)         shift; ALI_KEY="$1" ;;
      --ali-secret=*)    ALI_SECRET="${1#*=}" ;;
      --ali-secret)      shift; ALI_SECRET="$1" ;;
      --dp-id=*)         DP_ID="${1#*=}" ;;
      --dp-id)           shift; DP_ID="$1" ;;
      --dp-key=*)        DP_KEY="${1#*=}" ;;
      --dp-key)          shift; DP_KEY="$1" ;;
      --gd-key=*)        GD_KEY="${1#*=}" ;;
      --gd-key)          shift; GD_KEY="$1" ;;
      --gd-secret=*)     GD_SECRET="${1#*=}" ;;
      --gd-secret)       shift; GD_SECRET="$1" ;;
      --aws-access-key=*) AWS_ACCESS_KEY_ID="${1#*=}" ;;
      --aws-access-key)  shift; AWS_ACCESS_KEY_ID="$1" ;;
      --aws-secret-key=*) AWS_SECRET_ACCESS_KEY="${1#*=}" ;;
      --aws-secret-key)  shift; AWS_SECRET_ACCESS_KEY="$1" ;;
      --tencent-secret-id=*)  TENCENT_SECRET_ID="${1#*=}" ;;
      --tencent-secret-id)    shift; TENCENT_SECRET_ID="$1" ;;
      --tencent-secret-key=*) TENCENT_SECRET_KEY="${1#*=}" ;;
      --tencent-secret-key)   shift; TENCENT_SECRET_KEY="$1" ;;
      --force-ssl)       FORCE_SSL="--force" ;;
      --ssl-staging)     SSL_STAGING=1 ;;
      --skip-dns-check)  SKIP_DNS_CHECK=1 ;;
      --drop-db)         DROP_DB=1 ;;
      --purge-code)      PURGE_CODE=1 ;;
      --yes)             YES=1 ;;
      --all)             STATUS_ALL=1 ;;
      --json)            OUTPUT_JSON=1; DOCTOR_JSON=1; export DEPLOY_LOG_QUIET_STDOUT=1 ;;
      --fix)             DOCTOR_FIX=1 ;;
      --config-only)     CONFIG_ONLY=1 ;;
      --export)          EXPORT_CONF=1; export DEPLOY_LOG_QUIET_STDOUT=1 ;;
      --auto-init)       AUTO_INIT=1 ;;
      --no-restart)      NO_RESTART=1 ;;
      --note=*)
        BACKUP_NOTE="${1#*=}"
        [[ "$BACKUP_NOTE" != *$'\n'* && "$BACKUP_NOTE" != *$'\r'* && "$BACKUP_NOTE" != *'|'* ]] \
          || die "无效 --note：不能含换行符或管道符 |"
        ;;
      --note)
        _require_opt_val "$1" "$#" "${2:-}"
        shift
        BACKUP_NOTE="$1"
        [[ "$BACKUP_NOTE" != *$'\n'* && "$BACKUP_NOTE" != *$'\r'* && "$BACKUP_NOTE" != *'|'* ]] \
          || die "无效 --note：不能含换行符或管道符 |"
        ;;
      --source=*)
        LOG_SOURCE="${1#*=}"
        _validate_log_source "$LOG_SOURCE" || die "无效 --source: ${LOG_SOURCE}（可选: all|deploy|caddy|app|webhook）"
        ;;
      --source)
        _require_opt_val "$1" "$#" "${2:-}"
        shift
        LOG_SOURCE="$1"
        _validate_log_source "$LOG_SOURCE" || die "无效 --source: ${LOG_SOURCE}（可选: all|deploy|caddy|app|webhook）"
        ;;
      --lines=*)
        LOG_LINES="${1#*=}"
        _validate_positive_int "$LOG_LINES" || die "无效 --lines: ${LOG_LINES}（须为正整数）"
        ;;
      --lines)
        _require_opt_val "$1" "$#" "${2:-}"
        shift
        LOG_LINES="$1"
        _validate_positive_int "$LOG_LINES" || die "无效 --lines: ${LOG_LINES}（须为正整数）"
        ;;
      -f|--follow)       LOG_FOLLOW=1 ;;
      --)                shift; break ;;
      -*)                die "未知选项: $1" ;;
      *)                 die "多余参数: $1" ;;
    esac
    shift
  done
  deploy_log_bind_domain "${DOMAIN:-}"
}

# 列出已部署站点（去掉 default / 000-placeholder）
_list_deployed_domains() {
  local f name seen=" "
  local dir="${CADDY_SITES:-${DATA_DIR}/caddy/sites}"
  local sdir="${SITES_META_DIR:-${DATA_DIR}/sites}"
  shopt -s nullglob
  for f in "$dir"/*.caddy "${NGINX_CONF}"/*.conf "$sdir"/*.conf; do
    [[ -f "$f" ]] || continue
    name=$(basename "$f")
    name="${name%.caddy}"
    name="${name%.conf}"
    [[ "$name" = "default" || "$name" = "000-placeholder" ]] && continue
    _validate_domain "$name" || continue
    case "$seen" in *" $name "*) continue ;; esac
    seen+=" $name "
    printf '%s\n' "$name"
  done
  shopt -u nullglob
}

# DOMAIN 为空 + TTY 时弹菜单选择已部署站点
prompt_pick_domain() {
  [[ -n "$DOMAIN" ]] && return 0
  if [[ "${YES:-0}" -eq 1 ]]; then
    die "--yes 非交互模式必须指定 --domain="
  fi
  local -a doms=()
  local d
  while IFS= read -r d; do
    _is_standalone_webhook_caddy "$d" && continue
    doms+=("$d")
  done < <(_list_deployed_domains)
  if [[ ${#doms[@]} -eq 0 ]]; then
    prompt "站点域名（当前无已部署站点）"
    DOMAIN=$PROMPT_RESULT
    return 0
  fi
  local _items=("${doms[@]}" "手动输入...")
  local _i; menu_select "${1:-选择站点}" "${_items[@]}"
  _i=$MENU_SELECT_RESULT
  if [[ "$_i" -lt ${#doms[@]} ]]; then
    DOMAIN="${doms[$_i]}"
  else
    prompt "站点域名"
    DOMAIN=$PROMPT_RESULT
  fi
  deploy_log_bind_domain "${DOMAIN:-}"
}
