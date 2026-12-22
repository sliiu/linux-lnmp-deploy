# shellcheck shell=bash

# ═══════════════════════════════════════════════
#  统一声明式站点配置 (${DATA_DIR}/sites/<domain>.conf)
#  仅存储非敏感元数据（0664），与 ${NGINX_CONF}/<domain>.* 双向同步
#  敏感凭据始终保存在站点 .env / .spring-env / .webhook (0640)
# ═══════════════════════════════════════════════

site_meta_dir() {
  printf '%s' "${SITES_META_DIR:-${DATA_DIR}/sites}"
}

site_conf_file() {
  printf '%s/%s.conf' "$(site_meta_dir)" "$1"
}

_site_conf_format_val() {
  local v="${1:-}" esc
  [[ "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die "声明式站点配置值不能包含换行符"
  if [[ -z "$v" ]]; then
    printf '""'
    return 0
  fi
  if [[ "$v" =~ ^[A-Za-z0-9._/:@+-]+$ ]]; then
    printf '%s' "$v"
    return 0
  fi
  esc="$v"
  esc="${esc//\\/\\\\}"
  esc="${esc//\"/\\\"}"
  esc="${esc//\$/\\\$}"
  esc="${esc//\`/\\\`}"
  printf '"%s"' "$esc"
}

_site_conf_is_secret_key() {
  local k="${1:-}"
  case "$k" in
    DB_PWD|DB_PASSWORD|REDIS_PWD|REDIS_PASSWORD|MYSQL_ROOT_PWD|POSTGRES_PWD|MERCURE_PUBLISHER_JWT_KEY|MERCURE_SUBSCRIBER_JWT_KEY|*_JWT_KEY|WEBHOOK_SECRET|WEBHOOK_GITHUB_TOKEN|WEBHOOK_GITEE_TOKEN|WEBHOOK_SITE_GITHUB_TOKEN|WEBHOOK_SITE_GITEE_TOKEN|CF_TOKEN|ALI_KEY|ALI_SECRET|DP_ID|DP_KEY|GD_KEY|GD_SECRET|AWS_ACCESS_KEY_ID|AWS_SECRET_ACCESS_KEY|TENCENT_SECRET_ID|TENCENT_SECRET_KEY|APP_KEY|*PASSWORD*|*SECRET*|*TOKEN*)
      return 0
      ;;
  esac
  return 1
}

_site_conf_has_unsafe_raw_subst() {
  local raw="${1:-}" mode="none" len i ch nxt
  raw="${raw%$'\r'}"
  len=${#raw}
  for ((i = 0; i < len; i++)); do
    ch="${raw:i:1}"
    case "$mode" in
      none)
        if [[ "$ch" = '$' && $((i + 1)) -lt $len && "${raw:i+1:1}" = "'" ]]; then
          mode="ansic"
          i=$((i + 1))
        elif [[ "$ch" = "'" ]]; then
          mode="sq"
        elif [[ "$ch" = '"' ]]; then
          mode="dq"
        elif [[ "$ch" = '\' ]]; then
          i=$((i + 1))
        elif [[ "$ch" = '`' || "$ch" = ';' || "$ch" = '|' || "$ch" = '&' ]]; then
          return 0
        elif [[ "$ch" = '$' && $((i + 1)) -lt $len && ( "${raw:i+1:1}" = '(' || "${raw:i+1:1}" = '{' ) ]]; then
          return 0
        fi
        ;;
      sq)
        [[ "$ch" = "'" ]] && mode="none"
        ;;
      dq)
        if [[ "$ch" = '"' ]]; then
          mode="none"
        elif [[ "$ch" = '\' ]]; then
          i=$((i + 1))
        elif [[ "$ch" = '`' ]]; then
          return 0
        elif [[ "$ch" = '$' && $((i + 1)) -lt $len ]]; then
          nxt="${raw:i+1:1}"
          if [[ "$nxt" = '(' || "$nxt" = '{' || "$nxt" =~ [A-Za-z0-9_@*#?$!-] ]]; then
            return 0
          fi
        fi
        ;;
      ansic)
        if [[ "$ch" = "'" ]]; then
          mode="none"
        elif [[ "$ch" = '\' ]]; then
          i=$((i + 1))
        fi
        ;;
    esac
  done
  [[ "$mode" = "none" ]] || return 0
  return 1
}

_site_conf_git_repo_for_domain() {
  local domain="$1" site_dir="${WWW_ROOT}/$1" wf repo=""
  if [[ -d "${site_dir}/.git" ]]; then
    repo="$(git -C "$site_dir" config --get remote.origin.url 2>/dev/null || true)"
  fi
  if [[ -z "$repo" ]] && declare -F site_webhook_file >/dev/null 2>&1; then
    wf="$(site_webhook_file "$domain")"
    if [[ -f "$wf" && -r "$wf" ]] && declare -F _webhook_read_kv >/dev/null 2>&1; then
      repo="$(_webhook_read_kv "$wf" git_repo 2>/dev/null || true)"
    fi
  fi
  printf '%s' "$repo"
}

_site_conf_git_branch_for_domain() {
  local domain="$1" site_dir="${WWW_ROOT}/$1" bf="${NGINX_CONF}/${1}.git-branch" br=""
  if [[ -f "$bf" ]]; then
    br="$(head -n1 "$bf" 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  if [[ -z "$br" && -d "${site_dir}/.git" ]]; then
    br="$(git -C "$site_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)"
  fi
  printf '%s' "$br"
}

site_conf_render() {
  local domain="$1"
  require_domain "$domain"
  local st site_dir tls_mode="auto" maint="off" git_repo="" git_branch=""
  st="$(_site_type_for_domain "$domain")"
  site_dir="${WWW_ROOT}/${domain}"
  if [[ -f "${NGINX_CONF}/${domain}.tls-mode" ]]; then
    tls_mode="$(head -n1 "${NGINX_CONF}/${domain}.tls-mode" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$tls_mode" ]] || tls_mode="auto"
  fi
  site_is_in_maintenance "$domain" && maint="on"
  git_repo="$(_site_conf_git_repo_for_domain "$domain")"
  git_branch="$(_site_conf_git_branch_for_domain "$domain")"

  printf '# 声明式站点配置（由 deploy-site 自动同步；可通过 deploy-site edit 或 --from-file 使用）\n'
  printf '# 注意：数据库密码、Webhook Secret 与自定义敏感 ENV 存储在 0640 密钥文件中，请勿写入此文件\n'
  printf 'DOMAIN=%s\n' "$(_site_conf_format_val "$domain")"
  printf 'SITE_TYPE=%s\n' "$(_site_conf_format_val "$st")"
  if [[ "$st" != "proxy" && "$st" != "webhook" ]]; then
    printf 'GIT_REPO=%s\n' "$(_site_conf_format_val "$git_repo")"
    printf 'GIT_BRANCH=%s\n' "$(_site_conf_format_val "$git_branch")"
  fi
  printf 'TLS_MODE=%s\n' "$(_site_conf_format_val "$tls_mode")"
  printf 'MAINTENANCE=%s\n' "$(_site_conf_format_val "$maint")"

  case "$st" in
    laravel)
      local phpv sse_raw="" cron_yn="n" hz_yn="n" envf="${site_dir}/.env"
      local app_n="Laravel" db_conn="" db_host="" db_port="" db_name="" db_user="" r_host="redis" r_port="6379"
      phpv="$(_php_ver_for_site "$domain")"
      if [[ -f "${NGINX_CONF}/${domain}.sse-prefixes" ]]; then
        sse_raw="$(tr '\n' ' ' < "${NGINX_CONF}/${domain}.sse-prefixes" 2>/dev/null | tr -s '[:space:]' ' ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      fi
      site_has_crontab "$domain" && cron_yn="y"
      site_has_horizon "$domain" && hz_yn="y"
      if [[ -f "$envf" && -r "$envf" ]]; then
        app_n="$(_env_get_key "$envf" "APP_NAME")"
        db_conn="$(_env_get_key "$envf" "DB_CONNECTION")"
        db_host="$(_env_get_key "$envf" "DB_HOST")"
        db_port="$(_env_get_key "$envf" "DB_PORT")"
        db_name="$(_env_get_key "$envf" "DB_DATABASE")"
        db_user="$(_env_get_key "$envf" "DB_USERNAME")"
        r_host="$(_env_get_key "$envf" "REDIS_HOST")"
        r_port="$(_env_get_key "$envf" "REDIS_PORT")"
      fi
      printf 'PHP_VERSION=%s\n' "$(_site_conf_format_val "$phpv")"
      printf 'APP_NAME=%s\n' "$(_site_conf_format_val "${app_n:-Laravel}")"
      printf 'SSE_PREFIXES=%s\n' "$(_site_conf_format_val "$sse_raw")"
      local mercure_yn="n" mercure_cors="" mercure_compat="8"
      if declare -F _site_mercure_enabled >/dev/null 2>&1 && _site_mercure_enabled "$domain"; then
        mercure_yn="y"
        mercure_cors="$(_site_mercure_cors_origins "$domain")"
        mercure_compat="$(_site_mercure_compat "$domain")"
      fi
      printf 'MERCURE=%s\n' "$(_site_conf_format_val "$mercure_yn")"
      if [[ "$mercure_yn" = "y" ]]; then
        printf 'MERCURE_CORS=%s\n' "$(_site_conf_format_val "$mercure_cors")"
        printf 'MERCURE_COMPAT=%s\n' "$(_site_conf_format_val "$mercure_compat")"
      fi
      printf 'ADD_CRONTAB=%s\n' "$(_site_conf_format_val "$cron_yn")"
      printf 'NEED_HORIZON=%s\n' "$(_site_conf_format_val "$hz_yn")"
      printf 'REDIS_HOST=%s\n' "$(_site_conf_format_val "${r_host:-redis}")"
      printf 'REDIS_PORT=%s\n' "$(_site_conf_format_val "${r_port:-6379}")"
      if [[ -n "$db_name" ]]; then
        printf 'NEED_DB=y\n'
        printf 'DB_CONNECTION=%s\n' "$(_site_conf_format_val "${db_conn:-mysql}")"
        printf 'DB_HOST=%s\n' "$(_site_conf_format_val "$db_host")"
        printf 'DB_PORT=%s\n' "$(_site_conf_format_val "$db_port")"
        printf 'DB_NAME=%s\n' "$(_site_conf_format_val "$db_name")"
        printf 'DB_USERNAME=%s\n' "$(_site_conf_format_val "$db_user")"
      fi
      ;;
    frontend)
      local fe_root="" fe_build="n" fe_bcmd=""
      if [[ -f "$(site_frontend_root_file "$domain")" ]]; then
        fe_root="$(head -n1 "$(site_frontend_root_file "$domain")" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      else
        fe_root="$(_extract_frontend_subdir_from_caddy "$domain" 2>/dev/null || true)"
        [[ -n "$fe_root" ]] || fe_root="$(FRONTEND_ROOT="" FRONTEND_ROOT_CLI=0 effective_frontend_subdir "$domain")"
      fi
      fe_build="$(FRONTEND_BUILD="" FRONTEND_BUILD_CLI=0 effective_frontend_build "$domain")"
      fe_bcmd="$(FRONTEND_BUILD_CMD="" FRONTEND_BUILD_CMD_CLI=0 effective_frontend_build_cmd "$domain")"
      printf 'FRONTEND_ROOT=%s\n' "$(_site_conf_format_val "$fe_root")"
      printf 'FRONTEND_BUILD=%s\n' "$(_site_conf_format_val "$fe_build")"
      printf 'FRONTEND_BUILD_CMD=%s\n' "$(_site_conf_format_val "$fe_bcmd")"
      ;;
    pm2)
      local p_port="" p_cmd="" p_build="y"
      p_port="$(pm2_port_for_site "$domain" 2>/dev/null || true)"
      if [[ -f "$(site_pm2_cmd_file "$domain")" ]]; then
        p_cmd="$(head -n1 "$(site_pm2_cmd_file "$domain")" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      fi
      p_build="$(PM2_BUILD="" PM2_BUILD_CLI=0 _pm2_effective_build "$domain")"
      printf 'PM2_PORT=%s\n' "$(_site_conf_format_val "${p_port:-auto}")"
      printf 'PM2_CMD=%s\n' "$(_site_conf_format_val "$p_cmd")"
      printf 'PM2_BUILD=%s\n' "$(_site_conf_format_val "$p_build")"
      ;;
    spring)
      local s_port s_jar="" s_build s_prof="" s_opts=""
      s_port="$(spring_listen_port "$domain")"
      s_jar="$(spring_jar_for_site "$domain" 2>/dev/null || true)"
      s_build="$(SPRING_BUILD="" _spring_effective_build "$domain")"
      if [[ -f "$(site_spring_profiles_file "$domain")" ]]; then
        s_prof="$(head -n1 "$(site_spring_profiles_file "$domain")" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      else
        s_prof="prod"
      fi
      if [[ -f "$(site_spring_java_opts_file "$domain")" ]]; then
        s_opts="$(head -n1 "$(site_spring_java_opts_file "$domain")" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
      fi
      printf 'SPRING_PORT=%s\n' "$(_site_conf_format_val "$s_port")"
      printf 'SPRING_JAR=%s\n' "$(_site_conf_format_val "$s_jar")"
      printf 'SPRING_BUILD=%s\n' "$(_site_conf_format_val "$s_build")"
      printf 'SPRING_PROFILES=%s\n' "$(_site_conf_format_val "$s_prof")"
      printf 'SPRING_JAVA_OPTS=%s\n' "$(_site_conf_format_val "$s_opts")"
      ;;
    proxy)
      local pp=""
      pp="$(proxy_pass_for_site "$domain")"
      printf 'PROXY_PASS=%s\n' "$(_site_conf_format_val "$pp")"
      ;;
  esac

  if declare -F site_webhook_file >/dev/null 2>&1; then
    local wf w_mode="" w_rel="" w_asset="" w_inc=""
    wf="$(site_webhook_file "$domain")"
    if [[ -f "$wf" && -r "$wf" ]] && declare -F _webhook_read_kv >/dev/null 2>&1; then
      w_mode="$(_webhook_read_kv "$wf" mode 2>/dev/null || true)"
      w_rel="$(_webhook_read_kv "$wf" release_name 2>/dev/null || true)"
      w_asset="$(_webhook_read_kv "$wf" asset_name 2>/dev/null || true)"
      w_inc="$(_webhook_read_kv "$wf" incremental 2>/dev/null || true)"
      if [[ -n "$w_mode" ]]; then
        printf 'WEBHOOK_MODE=%s\n' "$(_site_conf_format_val "$w_mode")"
        if [[ "$w_mode" = "release" ]]; then
          printf 'WEBHOOK_RELEASE_NAME=%s\n' "$(_site_conf_format_val "$w_rel")"
          printf 'WEBHOOK_ASSET_NAME=%s\n' "$(_site_conf_format_val "$w_asset")"
          printf 'WEBHOOK_INCREMENTAL=%s\n' "$(_site_conf_format_val "$([[ "$(_webhook_normalize_incremental "${w_inc:-0}")" = "1" ]] && printf 'y' || printf 'n')")"
        fi
      fi
    fi
  fi
}

site_conf_export() {
  local domain="$1"
  site_conf_render "$domain"
}

site_conf_sync() {
  local domain="$1"
  [[ -n "$domain" ]] || return 0
  _validate_domain "$domain" || return 0
  _is_standalone_webhook_caddy "$domain" && return 0
  if [[ ! -f "$(site_caddy_file "$domain")" && ! -f "$(site_type_file "$domain")" && ! -d "${WWW_ROOT}/${domain}" ]]; then
    return 0
  fi
  local content dest
  content="$(site_conf_render "$domain")"
  dest="$(site_conf_file "$domain")"
  _write_site_meta_atomic "$dest" "$content" 664
}

# 解析并严格校验声明式配置文件，输出归一化后的 KEY<TAB>VALUE 行（绝不 eval / source）
_SITE_CONF_PARSE_ERR=""
site_conf_parse_file() {
  local file="$1" line raw_k raw_v val lno=0
  _SITE_CONF_PARSE_ERR=""
  if [[ ! -f "$file" || ! -r "$file" ]]; then
    _SITE_CONF_PARSE_ERR="找不到或无法读取站点配置文件: ${file}"
    return 1
  fi

  local -a out_lines=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    lno=$((lno + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ ! "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      _SITE_CONF_PARSE_ERR="第 ${lno} 行语法无效（应为 KEY=VALUE）: ${line}"
      return 1
    fi
    raw_k="${BASH_REMATCH[1]}"
    raw_v="${BASH_REMATCH[2]}"
    raw_v="${raw_v#"${raw_v%%[![:space:]]*}"}"
    if [[ "$raw_v" != \"* && "$raw_v" != \'* && "$raw_v" != "$'"* ]]; then
      raw_v="${raw_v%%[[:space:]]#*}"
      raw_v="${raw_v%"${raw_v##*[![:space:]]}"}"
    fi
    if _site_conf_is_secret_key "$raw_k"; then
      _SITE_CONF_PARSE_ERR="第 ${lno} 行禁止在声明式站点配置中写入密钥字段 ${raw_k}（请使用 --db-password / --env / --webhook-secret）"
      return 1
    fi
    if _site_conf_has_unsafe_raw_subst "$raw_v"; then
      _SITE_CONF_PARSE_ERR="第 ${lno} 行包含未闭合引号或禁止的 shell 元字符/命令替换 (${raw_k})"
      return 1
    fi
    val="$(_shell_unquote_bash "$raw_v")"
    if [[ "$val" == *$'\n'* || "$val" == *$'\r'* || "$val" == *$'\t'* ]]; then
      _SITE_CONF_PARSE_ERR="第 ${lno} 行字段 ${raw_k} 不能包含控制字符（换行/制表符）"
      return 1
    fi

    case "$raw_k" in
      DOMAIN)
        if [[ -n "$val" ]] && ! _validate_domain "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 DOMAIN 无效: ${val}"
          return 1
        fi
        ;;
      SITE_TYPE)
        case "$val" in
          laravel|frontend|pm2|spring|proxy) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 SITE_TYPE 无效: ${val}（支持 laravel|frontend|pm2|spring|proxy）"; return 1 ;;
        esac
        ;;
      GIT_REPO)
        if [[ -n "$val" ]] && ! _validate_git_repo "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 GIT_REPO 无效: ${val}"
          return 1
        fi
        ;;
      GIT_BRANCH|GIT_REF)
        if [[ -n "$val" ]] && ! _validate_git_ref "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 无效: ${val}"
          return 1
        fi
        ;;
      TLS_MODE)
        case "$val" in
          ""|auto|file) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 TLS_MODE 无效: ${val}（auto|file）"; return 1 ;;
        esac
        ;;
      SSL_DNS)
        case "$val" in
          ""|webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 SSL_DNS 无效: ${val}"; return 1 ;;
        esac
        ;;
      MAINTENANCE)
        case "$val" in
          on|off) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 MAINTENANCE 无效: ${val}（on|off）"; return 1 ;;
        esac
        ;;
      PHP_VERSION)
        if [[ -n "$val" && "$val" != "-" ]] && ! _validate_php_version "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 PHP_VERSION 无效: ${val}（支持 8.2|8.3|8.4|8.5 或留空）"
          return 1
        fi
        ;;
      APP_NAME)
        ;;
      SSE_PREFIXES)
        ;;
      MERCURE_CORS)
        if [[ -n "$val" && "$val" != "-" ]] && ! _validate_mercure_cors_origins "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 MERCURE_CORS 无效: ${val}"
          return 1
        fi
        ;;
      MERCURE_COMPAT)
        if [[ -n "$val" && "$val" != "-" && ! "$val" =~ ^[1-9][0-9]?$ ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 MERCURE_COMPAT 无效: ${val}（须为 1..99 的正整数）"
          return 1
        fi
        ;;
      MERCURE|ADD_CRONTAB|NEED_HORIZON|NEED_DB|CREATE_DB|RUN_MIGRATE|RUN_SEED|FRONTEND_BUILD|PM2_BUILD|SPRING_BUILD|WEBHOOK_INCREMENTAL)
        case "$val" in
          y|n) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 仅支持 y|n（当前: ${val}）"; return 1 ;;
        esac
        ;;
      DB_CONNECTION)
        case "$val" in
          ""|mysql|mariadb|pgsql|postgres|postgresql) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 DB_CONNECTION 无效: ${val}"; return 1 ;;
        esac
        ;;
      DB_HOST|REDIS_HOST)
        if [[ -n "$val" && ! "$val" =~ ^[A-Za-z0-9._:-]+$ ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 无效: ${val}"
          return 1
        fi
        ;;
      DB_PORT|REDIS_PORT)
        if [[ -n "$val" ]] && ! _validate_port "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 端口无效: ${val}"
          return 1
        fi
        ;;
      DB_NAME|DB_DATABASE)
        if [[ -n "$val" && ! "$val" =~ ^[a-zA-Z0-9_]+$ ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 库名无效: ${val}"
          return 1
        fi
        raw_k="DB_NAME"
        ;;
      DB_USERNAME|DB_USER)
        if [[ -n "$val" && ( ! "$val" =~ ^[a-zA-Z0-9_]+$ || "$val" = "root" || "$val" = "postgres" ) ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 数据库用户名无效: ${val}"
          return 1
        fi
        raw_k="DB_USERNAME"
        ;;
      FRONTEND_ROOT)
        if [[ -n "$val" && "$val" != "." && "$val" != "-" ]] && ! _validate_rel_subdir "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 FRONTEND_ROOT 无效: ${val}"
          return 1
        fi
        ;;
      FRONTEND_BUILD_CMD|PM2_CMD)
        if [[ -n "$val" && "$val" != "-" ]] && ! _pm2_cmd_ok "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 包含非法字符: ${val}"
          return 1
        fi
        ;;
      PM2_PORT|SPRING_PORT)
        if [[ -n "$val" && "$val" != "auto" && "$val" != "-" ]] && ! _validate_port "$val"; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 ${raw_k} 端口无效: ${val}"
          return 1
        fi
        ;;
      SPRING_JAR)
        if [[ -n "$val" && "$val" != "-" && ( "$val" = /* || "$val" == *..* || "$val" == *[[:space:]]* ) ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 SPRING_JAR 路径无效: ${val}"
          return 1
        fi
        ;;
      SPRING_PROFILES)
        ;;
      SPRING_JAVA_OPTS)
        if [[ "$val" == *\"* ]]; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 SPRING_JAVA_OPTS 不能包含双引号"
          return 1
        fi
        ;;
      PROXY_PASS)
        if [[ -n "$val" ]] && ! _normalize_proxy_pass "$val" >/dev/null 2>&1; then
          _SITE_CONF_PARSE_ERR="第 ${lno} 行 PROXY_PASS 无效: ${val}"
          return 1
        fi
        ;;
      WEBHOOK_MODE)
        case "$val" in
          ""|tag|release) ;;
          *) _SITE_CONF_PARSE_ERR="第 ${lno} 行 WEBHOOK_MODE 无效: ${val}（tag|release）"; return 1 ;;
        esac
        ;;
      WEBHOOK_RELEASE_NAME|WEBHOOK_ASSET_NAME)
        ;;
      *)
        _SITE_CONF_PARSE_ERR="第 ${lno} 行存在未知配置项: ${raw_k}"
        return 1
        ;;
    esac
    out_lines+=("${raw_k}"$'\t'"${val}")
  done < "$file"

  local item
  for item in ${out_lines[@]+"${out_lines[@]}"}; do
    printf '%s\n' "$item"
  done
  return 0
}

# 将声明式站点配置文件加载进 CLI 状态变量（在显式命令行 flag 解析前运行）
# shellcheck disable=SC2034
site_conf_load_into_cli_defaults() {
  local file="$1" parsed="" line k v
  if ! parsed="$(site_conf_parse_file "$file")"; then
    die "解析站点配置文件失败 (${file}): ${_SITE_CONF_PARSE_ERR}"
  fi
  while IFS=$'\t' read -r k v || [[ -n "${k:-}" ]]; do
    [[ -n "$k" ]] || continue
    case "$k" in
      DOMAIN)               [[ -n "$v" ]] && DOMAIN="$v" ;;
      SITE_TYPE)            SITE_TYPE="$v"; SITE_TYPE_CLI=1 ;;
      GIT_REPO)             GIT_REPO="$v" ;;
      GIT_BRANCH)           GIT_BRANCH="$v" ;;
      GIT_REF)              GIT_REF="$v" ;;
      SSL_DNS)              [[ -n "$v" ]] && SSL_DNS="$v" ;;
      MAINTENANCE)          SITE_CONF_MAINTENANCE="$v" ;;
      PHP_VERSION)          SITE_PHP_VERSION="$v"; SITE_PHP_VERSION_CLI=1 ;;
      APP_NAME)             APP_NAME="$v"; APP_NAME_CLI=1 ;;
      SSE_PREFIXES)         SITE_SSE_PREFIXES="$v"; SITE_SSE_PREFIXES_CLI=1 ;;
      MERCURE)              SITE_MERCURE="$v"; SITE_MERCURE_CLI=1 ;;
      MERCURE_CORS)         SITE_MERCURE_CORS="$v"; SITE_MERCURE_CORS_CLI=1 ;;
      MERCURE_COMPAT)       SITE_MERCURE_COMPAT="$v"; SITE_MERCURE_COMPAT_CLI=1 ;;
      ADD_CRONTAB)          ADD_CRONTAB="$v"; ADD_CRONTAB_CLI=1 ;;
      NEED_HORIZON)         NEED_HORIZON="$v"; NEED_HORIZON_CLI=1 ;;
      NEED_DB)              NEED_DB="$v" ;;
      CREATE_DB)            CREATE_DB="$v" ;;
      RUN_MIGRATE)          RUN_MIGRATE="$v" ;;
      RUN_SEED)             RUN_SEED="$v" ;;
      DB_CONNECTION)        [[ -n "$v" ]] && DB_CONNECTION="$v" ;;
      DB_HOST)              [[ -n "$v" ]] && DB_HOST="$v" ;;
      DB_PORT)              [[ -n "$v" ]] && DB_PORT="$v" ;;
      DB_NAME)              [[ -n "$v" ]] && DB_NAME="$v" ;;
      DB_USERNAME)          [[ -n "$v" ]] && DB_USERNAME="$v" ;;
      REDIS_HOST)           [[ -n "$v" ]] && REDIS_HOST="$v" && REDIS_HOST_FROM_CLI=1 ;;
      REDIS_PORT)           [[ -n "$v" ]] && REDIS_PORT="$v" && REDIS_PORT_FROM_CLI=1 ;;
      FRONTEND_ROOT)        FRONTEND_ROOT="$v"; FRONTEND_ROOT_CLI=1 ;;
      FRONTEND_BUILD)       FRONTEND_BUILD="$v"; FRONTEND_BUILD_CLI=1 ;;
      FRONTEND_BUILD_CMD)   FRONTEND_BUILD_CMD="$v"; FRONTEND_BUILD_CMD_CLI=1 ;;
      PM2_PORT)
        if [[ "$v" = "auto" ]]; then SITE_PM2_PORT=""; else SITE_PM2_PORT="$v"; fi
        SITE_PM2_PORT_CLI=1
        ;;
      PM2_CMD)              SITE_PM2_CMD="$v"; SITE_PM2_CMD_CLI=1 ;;
      PM2_BUILD)            PM2_BUILD="$v"; PM2_BUILD_CLI=1 ;;
      SPRING_PORT)          SITE_SPRING_PORT="$v"; SITE_SPRING_PORT_CLI=1 ;;
      SPRING_JAR)           SITE_SPRING_JAR="$v"; SITE_SPRING_JAR_CLI=1 ;;
      SPRING_BUILD)         SPRING_BUILD="$v"; SPRING_BUILD_CLI=1 ;;
      SPRING_PROFILES)      SITE_SPRING_PROFILES="$v"; SITE_SPRING_PROFILES_CLI=1 ;;
      SPRING_JAVA_OPTS)     SITE_SPRING_JAVA_OPTS="$v"; SITE_SPRING_JAVA_OPTS_CLI=1 ;;
      PROXY_PASS)           [[ -n "$v" ]] && SITE_PROXY_PASS="$v" && SITE_PROXY_PASS_CLI=1 ;;
      WEBHOOK_MODE)         [[ -n "$v" ]] && WEBHOOK_MODE="$v" && WEBHOOK_ENABLE=1 ;;
      WEBHOOK_RELEASE_NAME) [[ -n "$v" ]] && WEBHOOK_RELEASE_NAME="$v" ;;
      WEBHOOK_ASSET_NAME)   [[ -n "$v" ]] && WEBHOOK_ASSET_NAME="$v" ;;
      WEBHOOK_INCREMENTAL)  [[ "$v" = "y" ]] && WEBHOOK_INCREMENTAL="1" || WEBHOOK_INCREMENTAL="0" ;;
    esac
  done <<< "$parsed"
}
