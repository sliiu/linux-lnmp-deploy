# shellcheck shell=bash

# ═══════════════════════════════════════════════
#  init.sh 非交互配置管理 (config) 与多组件/预设安装编排
# ═══════════════════════════════════════════════

_init_generate_random_secret() {
  local len="${1:-24}" raw=""
  [[ "$len" =~ ^[0-9]+$ && "$len" -ge 8 ]] || len=24
  if command -v python3 >/dev/null 2>&1; then
    raw="$(python3 -c 'import secrets, string, sys
n = int(sys.argv[1])
alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(n)), end="")
' "$len" 2>/dev/null || true)"
  fi
  while [[ ${#raw} -lt $len ]]; do
    if command -v openssl >/dev/null 2>&1; then
      raw+="$(openssl rand -base64 48 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    else
      raw+="$(dd if=/dev/urandom bs=128 count=1 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    fi
  done
  printf '%s' "${raw:0:$len}"
}

_init_config_is_secret_key() {
  case "${1:-}" in
    MYSQL_ROOT_PWD|POSTGRES_PWD|REDIS_PASSWORD|REDIS_PWD|DEVOPS_PWD|WHEEL_PWD|MERCURE_PUBLISHER_JWT_KEY|MERCURE_SUBSCRIBER_JWT_KEY|*_PWD|*PASSWORD*|*SECRET*|*_JWT_KEY)
      return 0
      ;;
  esac
  return 1
}

_init_config_public_keys() {
  cat <<'KEYS'
DEVOPS_USER
LNMP_DATA_DIR
CONTAINER_WWW
LNMP_SERVICES
PHP_VERSION
PHP_IMAGE
EXTRA_PHP_VERSIONS
PHP_EXTENSIONS
PHP_MEM_LIMIT_MB
CADDY_ENABLE_FULL_DUPLEX
FRANKENPHP_NUM_THREADS
FRANKENPHP_MAX_THREADS
ALPINE_MIRROR
CADDY_IMAGE
MYSQL_IMAGE
POSTGRES_IMAGE
REDIS_IMAGE
ACME_IMAGE
ACME_EMAIL
ACME_SSL_DNS_DEFAULT
PHPMYADMIN_IMAGE
PHPMYADMIN_BIND
PHPMYADMIN_PORT
NODE_VERSION
FNM_NODE_DIST_MIRROR
NPM_REGISTRY
JAVA_IMAGE
JAVA_JDK_IMAGE
MAVEN_IMAGE
GRADLE_IMAGE
GH_PROXY
DOCKER_MIRRORS_STR
SSH_PORT
ROOT_LOGIN
WHEEL_USER
KEYS
}

_init_config_get_public_val() {
  local key="$1"
  case "$key" in
    DEVOPS_USER)          printf '%s' "${DEVOPS_USER:-devops}" ;;
    LNMP_DATA_DIR)        printf '%s' "${DATA_DIR:-/data/docker-lnmp}" ;;
    CONTAINER_WWW)        printf '%s' "${CONTAINER_WWW:-${DATA_DIR:-/data/docker-lnmp}/www}" ;;
    LNMP_SERVICES)        printf '%s' "${LNMP_SERVICES:-}" ;;
    PHP_VERSION)          printf '%s' "${PHP_VERSION:-8.3}" ;;
    PHP_IMAGE)            printf '%s' "${PHP_IMAGE:-}" ;;
    EXTRA_PHP_VERSIONS)   printf '%s' "${EXTRA_PHP_VERSIONS:-}" ;;
    PHP_EXTENSIONS)       printf '%s' "${PHP_EXTENSIONS:-}" ;;
    PHP_MEM_LIMIT_MB)     printf '%s' "${PHP_MEM_LIMIT_MB:-}" ;;
    CADDY_ENABLE_FULL_DUPLEX) printf '%s' "${CADDY_ENABLE_FULL_DUPLEX:-}" ;;
    FRANKENPHP_NUM_THREADS) printf '%s' "${FRANKENPHP_NUM_THREADS:-}" ;;
    FRANKENPHP_MAX_THREADS) printf '%s' "${FRANKENPHP_MAX_THREADS:-}" ;;
    ALPINE_MIRROR)        printf '%s' "${ALPINE_MIRROR:-}" ;;
    CADDY_IMAGE)          printf '%s' "${CADDY_IMAGE:-}" ;;
    MYSQL_IMAGE)          printf '%s' "${MYSQL_IMAGE:-}" ;;
    POSTGRES_IMAGE)       printf '%s' "${POSTGRES_IMAGE:-}" ;;
    REDIS_IMAGE)          printf '%s' "${REDIS_IMAGE:-}" ;;
    ACME_IMAGE)           printf '%s' "${ACME_IMAGE:-}" ;;
    ACME_EMAIL)           printf '%s' "${ACME_EMAIL:-}" ;;
    ACME_SSL_DNS_DEFAULT) printf '%s' "${ACME_SSL_DNS_DEFAULT:-webroot}" ;;
    PHPMYADMIN_IMAGE)     printf '%s' "${PHPMYADMIN_IMAGE:-}" ;;
    PHPMYADMIN_BIND)      printf '%s' "${PHPMYADMIN_BIND:-127.0.0.1}" ;;
    PHPMYADMIN_PORT)      printf '%s' "${PHPMYADMIN_PORT:-8080}" ;;
    NODE_VERSION)         printf '%s' "${NODE_VERSION:-22}" ;;
    FNM_NODE_DIST_MIRROR) printf '%s' "${FNM_NODE_DIST_MIRROR:-}" ;;
    NPM_REGISTRY)         printf '%s' "${NPM_REGISTRY:-}" ;;
    JAVA_IMAGE)           printf '%s' "${JAVA_IMAGE:-}" ;;
    JAVA_JDK_IMAGE)       printf '%s' "${JAVA_JDK_IMAGE:-}" ;;
    MAVEN_IMAGE)          printf '%s' "${MAVEN_IMAGE:-}" ;;
    GRADLE_IMAGE)         printf '%s' "${GRADLE_IMAGE:-}" ;;
    GH_PROXY)             printf '%s' "${GH_PROXY:-}" ;;
    DOCKER_MIRRORS_STR)   printf '%s' "${DOCKER_MIRRORS_STR:-}" ;;
    SSH_PORT)             printf '%s' "${SSH_PORT:-22}" ;;
    ROOT_LOGIN)           printf '%s' "${ROOT_LOGIN:-prohibit-password}" ;;
    WHEEL_USER)           printf '%s' "${WHEEL_USER:-}" ;;
    *) return 1 ;;
  esac
}

_init_config_map_key_to_flag() {
  case "$1" in
    GH_PROXY)             printf '%s' "--gh-proxy" ;;
    DOCKER_MIRRORS_STR|DOCKER_MIRRORS) printf '%s' "--docker-mirrors" ;;
    ALPINE_MIRROR)        printf '%s' "--alpine-mirror" ;;
    PHP_VERSION)          printf '%s' "--php-version" ;;
    PHP_IMAGE)            printf '%s' "--php-image" ;;
    EXTRA_PHP_VERSIONS)   printf '%s' "--extra-php-versions" ;;
    PHP_EXTENSIONS)       printf '%s' "--php-ext" ;;
    NODE_VERSION)         printf '%s' "--node-version" ;;
    FNM_NODE_DIST_MIRROR|NODE_MIRROR) printf '%s' "--node-mirror" ;;
    NPM_REGISTRY)         printf '%s' "--npm-registry" ;;
    JAVA_IMAGE)           printf '%s' "--java-image" ;;
    JAVA_JDK_IMAGE)       printf '%s' "--java-jdk-image" ;;
    MAVEN_IMAGE)          printf '%s' "--maven-image" ;;
    GRADLE_IMAGE)         printf '%s' "--gradle-image" ;;
    CADDY_IMAGE)          printf '%s' "--caddy-image" ;;
    NGINX_IMAGE)          printf '%s' "--nginx-image" ;;
    MYSQL_IMAGE)          printf '%s' "--mysql-image" ;;
    POSTGRES_IMAGE)       printf '%s' "--postgres-image" ;;
    REDIS_IMAGE)          printf '%s' "--redis-image" ;;
    ACME_IMAGE)           printf '%s' "--acme-image" ;;
    PHPMYADMIN_IMAGE)     printf '%s' "--phpmyadmin-image" ;;
    PHPMYADMIN_BIND)      printf '%s' "--phpmyadmin-bind" ;;
    PHPMYADMIN_PORT)      printf '%s' "--phpmyadmin-port" ;;
    MYSQL_ROOT_PWD)       printf '%s' "--mysql-pwd" ;;
    POSTGRES_PWD)         printf '%s' "--postgres-pwd" ;;
    REDIS_PASSWORD|REDIS_PWD) printf '%s' "--redis-pwd" ;;
    DEVOPS_PWD)           printf '%s' "--devops-pwd" ;;
    WHEEL_PWD)            printf '%s' "--wheel-pwd" ;;
    ACME_EMAIL)           printf '%s' "--acme-email" ;;
    ACME_SSL_DNS_DEFAULT) printf '%s' "--acme-dns-default" ;;
    SSH_PORT)             printf '%s' "--ssh-port" ;;
    ROOT_LOGIN)           printf '%s' "--root-login" ;;
    DEVOPS_USER)          printf '%s' "--devops-user" ;;
    WHEEL_USER)           printf '%s' "--wheel-user" ;;
    *) return 1 ;;
  esac
}

_init_normalize_extra_php_against_default() {
  [[ -n "${EXTRA_PHP_VERSIONS:-}" ]] || return 0
  local one out=""
  local -a arr=()
  IFS=',' read -ra arr <<< "${EXTRA_PHP_VERSIONS}"
  for one in ${arr[@]+"${arr[@]}"}; do
    one="${one//[[:space:]]/}"
    [[ -z "$one" ]] && continue
    [[ "$one" = "${PHP_VERSION:-8.3}" ]] && continue
    case ",${out}," in *,"${one}",*) continue ;; esac
    out+="${out:+,}${one}"
  done
  EXTRA_PHP_VERSIONS="$out"
}

_init_config_apply_direct_kv() {
  local key="$1" val="$2"
  case "$key" in
    PHP_MEM_LIMIT_MB)
      if [[ -z "$val" || "$val" = "-" ]]; then
        PHP_MEM_LIMIT_MB=""
      elif [[ "$val" =~ ^[1-9][0-9]*$ ]] && (( val >= 256 && val <= 65536 )); then
        PHP_MEM_LIMIT_MB="$val"
      else
        die "无效 PHP_MEM_LIMIT_MB: ${val}（仅允许 256..65536 正整数，或留空/- 恢复自动计算）"
      fi
      return 0
      ;;
    CADDY_ENABLE_FULL_DUPLEX)
      case "$val" in
        ""|-) CADDY_ENABLE_FULL_DUPLEX="" ;;
        0|1)  CADDY_ENABLE_FULL_DUPLEX="$val" ;;
        *)    die "无效 CADDY_ENABLE_FULL_DUPLEX: ${val}（仅允许 0|1 或留空）" ;;
      esac
      return 0
      ;;
    FRANKENPHP_NUM_THREADS|FRANKENPHP_MAX_THREADS)
      if [[ -z "$val" || "$val" = "-" ]]; then
        printf -v "$key" '%s' ""
      elif [[ "$val" =~ ^[1-9][0-9]*$ ]] && (( val >= 1 && val <= 1024 )); then
        printf -v "$key" '%s' "$val"
      else
        die "无效 ${key}: ${val}（仅允许 1..1024 正整数，或留空/- 清空）"
      fi
      return 0
      ;;
    MERCURE_PUBLISHER_JWT_KEY|MERCURE_SUBSCRIBER_JWT_KEY)
      if [[ -z "$val" || "$val" = "-" ]]; then
        printf -v "$key" '%s' ""
      elif [[ "$val" = "auto" ]]; then
        local gen
        gen="$(_init_generate_random_secret 48)"
        printf -v "$key" '%s' "$gen"
        ok "已自动生成 48 位随机 ${key}（值已隐藏，写入 ${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}）"
      else
        if [[ ${#val} -lt 32 || "$val" == *$'\n'* || "$val" == *$'\r'* || "$val" == *"'"* || "$val" == *'"'* ]]; then
          die "无效 ${key}（需为 auto、-、空，或长度 >= 32 且不含换行与引号的密钥）"
        fi
        printf -v "$key" '%s' "$val"
      fi
      return 0
      ;;
  esac
  return 1
}

_init_config_list() {
  local k v json_items=""
  local mysql_set="false" pg_set="false" redis_set="false" mercure_pub_set="false" mercure_sub_set="false"
  [[ -n "${MYSQL_ROOT_PWD:-}" ]] && mysql_set="true"
  [[ -n "${POSTGRES_PWD:-}" ]] && pg_set="true"
  [[ -n "${REDIS_PASSWORD:-}" ]] && redis_set="true"
  [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" ]] && mercure_pub_set="true"
  [[ -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]] && mercure_sub_set="true"

  if [[ "${INIT_JSON:-0}" -eq 1 ]]; then
    while IFS= read -r k; do
      [[ -n "$k" ]] || continue
      v="$(_init_config_get_public_val "$k")"
      local pair
      pair="$(printf '"%s":"%s"' "$(_json_escape "$k")" "$(_json_escape "$v")")"
      [[ -n "$json_items" ]] && json_items+=","
      json_items+="$pair"
    done < <(_init_config_public_keys)
    printf '{"conf_file":"%s","config":{%s},"secrets_configured":{"MYSQL_ROOT_PWD":%s,"POSTGRES_PWD":%s,"REDIS_PASSWORD":%s,"MERCURE_PUBLISHER_JWT_KEY":%s,"MERCURE_SUBSCRIBER_JWT_KEY":%s}}\n' \
      "$(_json_escape "${CONF_FILE:-/etc/lnmp-env.conf}")" \
      "$json_items" \
      "$mysql_set" "$pg_set" "$redis_set" "$mercure_pub_set" "$mercure_sub_set"
    return 0
  fi

  echo ""
  hr
  info "全局基础配置 (${CONF_FILE:-/etc/lnmp-env.conf})"
  hr
  while IFS= read -r k; do
    [[ -n "$k" ]] || continue
    v="$(_init_config_get_public_val "$k")"
    if [[ -z "$v" ]]; then
      case "$k" in
        PHP_MEM_LIMIT_MB)
          if declare -F _lnmp_php_mem_limit_mb >/dev/null 2>&1; then
            v="(auto: $(_lnmp_php_mem_limit_mb) MB)"
          fi
          ;;
        FRANKENPHP_NUM_THREADS)
          if declare -F _lnmp_auto_php_num_threads >/dev/null 2>&1; then
            v="(auto: $(_lnmp_auto_php_num_threads))"
          fi
          ;;
        FRANKENPHP_MAX_THREADS)
          if declare -F _lnmp_auto_php_max_threads >/dev/null 2>&1; then
            v="(auto: $(_lnmp_auto_php_max_threads "${FRANKENPHP_NUM_THREADS:-}"))"
          fi
          ;;
      esac
    fi
    printf "  %-24s = %s\n" "$k" "${v:-<空>}"
  done < <(_init_config_public_keys)
  echo ""
  info "密钥状态 (${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}，值已隐藏):"
  printf "  %-26s = %s\n" "MYSQL_ROOT_PWD" "$([[ "$mysql_set" = "true" ]] && printf '<已设置>' || printf '<未设置>')"
  printf "  %-26s = %s\n" "POSTGRES_PWD" "$([[ "$pg_set" = "true" ]] && printf '<已设置>' || printf '<未设置>')"
  printf "  %-26s = %s\n" "REDIS_PASSWORD" "$([[ "$redis_set" = "true" ]] && printf '<已设置>' || printf '<未设置>')"
  printf "  %-26s = %s\n" "MERCURE_PUBLISHER_JWT_KEY" "$([[ "$mercure_pub_set" = "true" ]] && printf '<已设置>' || printf '<未设置>')"
  printf "  %-26s = %s\n" "MERCURE_SUBSCRIBER_JWT_KEY" "$([[ "$mercure_sub_set" = "true" ]] && printf '<已设置>' || printf '<未设置>')"
  hr
}

# P2-21：DEVOPS_USER 改名后同步属组/GID 33 附加组/受限 helper sudoers，并清单化提示无法自动迁移的项目
_init_migrate_devops_user() {
  local old_u="$1" new_u="$2" php_g new_g
  [[ -n "$old_u" && -n "$new_u" && "$old_u" != "$new_u" ]] || return 0
  warn "DEVOPS_USER 已由 ${old_u} 改为 ${new_u}"
  if [[ "$(id -u)" -ne 0 ]] || ! id "$new_u" >/dev/null 2>&1; then
    warn "未以 root 执行或新用户 ${new_u} 不存在：请以 root 执行 lnmp-init install devops 后再 lnmp-init update lnmp 完成迁移"
    return 0
  fi
  new_g="$(id -gn "$new_u" 2>/dev/null || true)"
  php_g="$(getent group 33 2>/dev/null | cut -d: -f1 || true)"
  [[ -n "$php_g" ]] && { usermod -aG "$php_g" "$new_u" 2>/dev/null || warn "未能把 ${new_u} 加入 GID 33 组 ${php_g}"; }
  getent group lnmp-deploy >/dev/null 2>&1 && { usermod -aG lnmp-deploy "$new_u" 2>/dev/null || true; }
  if declare -F _ensure_lnmp_docker_helper_root >/dev/null 2>&1; then
    _ensure_lnmp_docker_helper_root || warn "受限 lnmp-docker/lnmp-horizon sudoers 未能切换到 ${new_u}"
  fi
  if [[ -n "${DATA_DIR:-}" && -d "${DATA_DIR}" ]] && declare -F _lnmp_restore_special_perms >/dev/null 2>&1; then
    [[ -n "$new_g" ]] && { chgrp "$new_g" "${DATA_DIR}" 2>/dev/null || true; }
    declare -F _lnmp_chown_www >/dev/null 2>&1 && _lnmp_chown_www
    _lnmp_restore_special_perms
  fi
  warn "以下项目不会自动迁移，请按需处理："
  warn "  1) 已部署站点代码树属主：chown -R ${new_u}:${new_g:-${new_u}} ${DATA_DIR:-/data/docker-lnmp}/www/<域名> 后 deploy-site update <域名>"
  warn "  2) ${old_u} 的 crontab（schedule:run）与 PM2 进程：crontab -u ${old_u} -l | crontab -u ${new_u} -，并重新 lnmp-init install pm2"
  warn "  3) 旧用户 ${old_u} 仍保留在 lnmp-deploy/GID 33 组，确认不再使用后执行 gpasswd -d ${old_u} lnmp-deploy"
}

_init_config_print_set_summary() {
  local touched="$1"
  info "本次变更项: ${touched}"
  if declare -F _lnmp_php_mem_limit_mb >/dev/null 2>&1; then
    local php_mem mem_desc auto_num auto_max num_desc max_desc fd_desc mercure_desc
    php_mem="$(_lnmp_php_mem_limit_mb)"
    if [[ "${PHP_MEM_LIMIT_MB:-}" =~ ^[1-9][0-9]*$ ]]; then
      mem_desc="${php_mem} MB (manual)"
    elif declare -F _lnmp_has_local_db >/dev/null 2>&1 && _lnmp_has_local_db; then
      mem_desc="${php_mem} MB (auto: 含本机 DB 按 20%)"
    else
      mem_desc="${php_mem} MB (auto: 无本机 DB 按 50%)"
    fi
    auto_num="$(_lnmp_auto_php_num_threads)"
    auto_max="$(_lnmp_auto_php_max_threads "${FRANKENPHP_NUM_THREADS:-$auto_num}")"
    if [[ -n "${FRANKENPHP_NUM_THREADS:-}" ]]; then
      num_desc="${FRANKENPHP_NUM_THREADS} (manual)"
    else
      num_desc="auto (建议 ${auto_num})"
    fi
    if [[ -n "${FRANKENPHP_MAX_THREADS:-}" ]]; then
      max_desc="${FRANKENPHP_MAX_THREADS} (manual)"
    else
      max_desc="auto (建议 ${auto_max})"
    fi
    case "${CADDY_ENABLE_FULL_DUPLEX:-}" in
      1) fd_desc="已开启 (1)" ;;
      0) fd_desc="已关闭 (0)" ;;
      *) fd_desc="默认关闭" ;;
    esac
    if [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" && -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]; then
      mercure_desc="已就绪"
    elif [[ -n "${MERCURE_PUBLISHER_JWT_KEY:-}" || -n "${MERCURE_SUBSCRIBER_JWT_KEY:-}" ]]; then
      mercure_desc="部分配置"
    else
      mercure_desc="未配置"
    fi
    info "当前生效值: PHP_MEM_LIMIT_MB=${mem_desc} | num_threads=${num_desc}, max_threads=${max_desc} | enable_full_duplex=${fd_desc} | Mercure=${mercure_desc}"
  fi
}

cmd_init_config() {
  local sub="${1:-list}"
  (( $# > 0 )) && shift

  case "$sub" in
    list)
      [[ $# -eq 0 ]] || die "config list 不接受多余位置参数: $*"
      _init_config_list
      ;;
    get)
      local key="${1:-}"
      [[ -n "$key" ]] || die "用法: $0 config get <KEY>"
      [[ $# -le 1 ]] || die "config get 每次仅查询一个配置项"
      if _init_config_is_secret_key "$key"; then
        die "安全限制：拒绝通过 config get 读取敏感密钥 (${key})"
      fi
      local val=""
      val="$(_init_config_get_public_val "$key")" || die "未知配置项: ${key}"
      if [[ "${INIT_JSON:-0}" -eq 1 ]]; then
        printf '{"key":"%s","value":"%s"}\n' "$(_json_escape "$key")" "$(_json_escape "$val")"
      else
        printf '%s\n' "$val"
      fi
      ;;
    set)
      if [[ "$(id -u)" -ne 0 && ( -z "${LNMP_CONF_FILE:-}" || -z "${LNMP_SECRETS_FILE:-}" ) ]]; then
        die "请使用 root 执行 config set"
      fi
      local tok k v mapped_flag touched="${INIT_SET_FLAGS:-}" touched_mercure_runtime=0 _old_devops_user="${_INIT_CONF_DEVOPS_USER:-${DEVOPS_USER:-devops}}"
      for tok in "$@"; do
        [[ "$tok" == *=* ]] || die "无效 config set 参数: ${tok}（格式应为 KEY=VALUE 或 --flag=VALUE）"
        k="${tok%%=*}"
        v="${tok#*=}"
        if _init_config_apply_direct_kv "$k" "$v"; then
          touched+=" ${k}"
          touched_mercure_runtime=1
          continue
        fi
        mapped_flag="$(_init_config_map_key_to_flag "$k")" || die "不支持通过 config set 修改的配置项: ${k}"
        _init_apply_kv_flag "$mapped_flag" "$v" || die "无效配置键值: ${k}"
        touched+=" ${mapped_flag#--}"
      done
      touched="${touched#"${touched%%[![:space:]]*}"}"
      [[ -n "$touched" ]] || die "用法: $0 config set <KEY=VALUE ...> [--no-apply]"

      if [[ -n "${FRANKENPHP_NUM_THREADS:-}" && -n "${FRANKENPHP_MAX_THREADS:-}" ]] \
        && (( FRANKENPHP_MAX_THREADS < FRANKENPHP_NUM_THREADS )); then
        die "无效 FrankenPHP 线程配置：FRANKENPHP_MAX_THREADS (${FRANKENPHP_MAX_THREADS}) 不能小于 FRANKENPHP_NUM_THREADS (${FRANKENPHP_NUM_THREADS})"
      fi

      _init_normalize_extra_php_against_default
      conf_save
      ok "配置已写入 ${CONF_FILE:-/etc/lnmp-env.conf}"
      _init_config_print_set_summary "$touched"
      if [[ "$touched_mercure_runtime" -eq 1 ]]; then
        info "请执行 sudo lnmp-init update lnmp --no-pull 使 PHP 内存/FrankenPHP/Caddy/Mercure 配置生效"
      fi

      if [[ "${INIT_NO_APPLY:-0}" -eq 1 ]]; then
        info "已指定 --no-apply，跳过运行中组件热应用"
        return 0
      fi

      local need_lnmp_upd=0 need_java_upd=0 need_docker_cfg=0 need_node_upd=0 need_node_mirror=0 need_npm_reg=0 need_ssh_upd=0 need_acme_reg=0
      local f
      for f in $touched; do
        case "$f" in
          docker-mirrors) need_docker_cfg=1 ;;
          php-version|php-image|extra-php-versions|php-ext|caddy-image|nginx-image|mysql-image|postgres-image|redis-image|acme-image|phpmyadmin-image|phpmyadmin-bind|phpmyadmin-port|mysql-pwd|postgres-pwd|redis-pwd|redis-password)
            need_lnmp_upd=1
            ;;
          acme-email) need_acme_reg=1 ;;
          node-version) need_node_upd=1 ;;
          node-mirror) need_node_mirror=1 ;;
          npm-registry) need_npm_reg=1 ;;
          java-image|java-jdk-image|maven-image|gradle-image) need_java_upd=1 ;;
          ssh-port|root-login) need_ssh_upd=1 ;;
          devops-user)
            if [[ "$(id -u)" -eq 0 ]]; then setup_devops_user; fi
            if [[ "${DEVOPS_USER:-devops}" != "$_old_devops_user" ]]; then
              _init_migrate_devops_user "$_old_devops_user" "${DEVOPS_USER:-devops}"
              need_lnmp_upd=1
            fi
            ;;
          wheel-user)
            if [[ "$(id -u)" -eq 0 && -n "${WHEEL_USER:-}" ]]; then setup_wheel_user; fi
            ;;
        esac
      done

      if [[ "$need_docker_cfg" -eq 1 ]] && is_docker_ok; then
        _configure_docker_daemon
      fi
      if [[ "$need_lnmp_upd" -eq 1 && -f "$COMPOSE_FILE" ]] && is_docker_ok; then
        update_lnmp
      fi
      if [[ "$need_acme_reg" -eq 1 ]] && is_docker_ok && container_ok "acme"; then
        docker exec lnmp-acme acme.sh --register-account -m "$ACME_EMAIL" >/dev/null 2>&1 \
          && ok "已同步更新 lnmp-acme 注册邮箱" || warn "lnmp-acme 注册邮箱更新失败（下次签发时自动重试）"
      fi
      if [[ "$need_node_upd" -eq 1 ]] && is_node_ok; then
        install_node
      fi
      if [[ "$need_node_mirror" -eq 1 ]] && is_node_ok && declare -F _node_write_devops_shell >/dev/null 2>&1; then
        _node_write_devops_shell
      fi
      if [[ "$need_npm_reg" -eq 1 ]] && is_node_ok; then
        apply_npm_registry
      fi
      if [[ "$need_java_upd" -eq 1 && -f "${JAVA_MARKER:-/etc/java-init.done}" ]] && is_docker_ok; then
        install_java update
      fi
      if [[ "$need_ssh_upd" -eq 1 && ( -f /etc/ssh/sshd_config.d/99-lnmp-hardening.conf || -f /etc/ssh/.lnmp-sshd-backup ) ]]; then
        install_ssh
      fi
      conf_save
      ;;
    *)
      die "未知 config 子命令: ${sub}（支持: list | get <KEY> | set <KEY=VALUE ...>）"
      ;;
  esac
}

# ═══════════════════════════════════════════════
#  多组件与预设组合安装 (install docker,devops,php / preset:laravel ...)
# ═══════════════════════════════════════════════

_init_install_single_target() {
  local target="$1"
  case "$target" in
    bbr)      install_bbr ;;
    firewall) install_firewall ;;
    docker)   install_docker ;;
    zsh)      install_zsh ;;
    ssh)      install_ssh ;;
    lnmp)
      [[ -n "${LNMP_SERVICES:-}" ]] || LNMP_SERVICES="php"
      if has_service "mysql"; then
        [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "安装 LNMP/MySQL 需要 --mysql-pwd="
      fi
      if has_service "postgres"; then
        [[ -n "${POSTGRES_PWD:-}" ]] || die "安装 PostgreSQL 需要 --postgres-pwd="
      fi
      if has_service "redis"; then
        [[ -n "${REDIS_PASSWORD:-}" ]] || die "安装 Redis 需要 --redis-pwd="
      fi
      install_lnmp
      ;;
    nginx|caddy)
      if _php_service_deployed; then
        die "已部署 php（FrankenPHP 内含 Caddy），与独立 caddy 容器冲突；如需切换请先执行 uninstall php"
      fi
      _lnmp_service_remove "php"
      _append_service "caddy"
      install_lnmp "caddy"
      ;;
    php)
      _append_service "php"
      install_lnmp "php"
      ;;
    mysql)
      [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "安装 MySQL 需要 --mysql-pwd="
      _append_service "mysql"
      install_lnmp "mysql"
      ;;
    postgres)
      [[ -n "${POSTGRES_PWD:-}" ]] || die "安装 PostgreSQL 需要 --postgres-pwd="
      _append_service "postgres"
      install_lnmp "postgres"
      ;;
    redis)
      [[ -n "${REDIS_PASSWORD:-}" ]] || die "安装 Redis 需要 --redis-pwd="
      _append_service "redis"
      install_lnmp "redis"
      ;;
    acme)
      _append_service "acme"
      install_lnmp "acme"
      ;;
    phpmyadmin)
      if ! has_service "mysql" && ! container_any "mysql"; then
        [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "首次安装 phpMyAdmin（联动安装 MySQL）需要 --mysql-pwd="
        _append_service "mysql"
      elif [[ -z "${MYSQL_ROOT_PWD:-}" ]]; then
        die "安装 phpMyAdmin 需要已配置 MYSQL_ROOT_PWD 或传入 --mysql-pwd="
      fi
      _append_service "phpmyadmin"
      install_lnmp "phpmyadmin"
      ;;
    node)     install_node ;;
    pm2)      install_pm2 ;;
    java)     install_java ;;
    wheel)    setup_wheel_user ;;
    cyber)    setup_cyber_users ;;
    devops)   setup_devops_user ;;
    saferm)   install_saferm ;;
    *)        die "未知组件: $target" ;;
  esac
}

install_components_dispatch() {
  if [[ $# -eq 1 && "$1" != *,* && "$1" != preset:* ]]; then
    _init_install_single_target "$1"
    conf_save
    return 0
  fi

  local -a expanded=()
  local raw piece sub used_preset=0
  for raw in "$@"; do
    local -a csv_parts=()
    IFS=',' read -ra csv_parts <<< "$raw"
    for piece in ${csv_parts[@]+"${csv_parts[@]}"}; do
      piece="${piece//[[:space:]]/}"
      [[ -n "$piece" ]] || continue
      case "$piece" in
        preset:laravel)
          used_preset=1
          expanded+=(docker devops php mysql redis)
          ;;
        preset:pm2)
          used_preset=1
          expanded+=(docker devops caddy pm2)
          ;;
        preset:spring)
          used_preset=1
          expanded+=(docker devops caddy java)
          ;;
        preset:*)
          die "未知安装预设: ${piece}（支持: preset:laravel | preset:pm2 | preset:spring）"
          ;;
        nginx)
          expanded+=(caddy)
          ;;
        *)
          expanded+=("$piece")
          ;;
      esac
    done
  done

  [[ ${#expanded[@]} -gt 0 ]] || die "请指定要安装的组件"

  local seen=" " want_lnmp_batch=0 want_php=0 want_caddy=0 want_mysql=0 want_pg=0 want_redis=0 want_pma=0
  local c
  for c in "${expanded[@]}"; do
    case "$c" in
      bbr|firewall|saferm|cyber|devops|wheel|docker|lnmp|caddy|php|mysql|postgres|redis|acme|phpmyadmin|node|pm2|java|zsh|ssh) ;;
      *) die "未知组件: ${c}" ;;
    esac
    case "$seen" in *" ${c} "*) continue ;; esac
    seen+=" ${c} "
    case "$c" in
      lnmp|caddy|php|mysql|postgres|redis|acme|phpmyadmin) want_lnmp_batch=1 ;;
    esac
    [[ "$c" = "php" ]] && want_php=1
    [[ "$c" = "caddy" ]] && want_caddy=1
    [[ "$c" = "mysql" ]] && want_mysql=1
    [[ "$c" = "postgres" ]] && want_pg=1
    [[ "$c" = "redis" ]] && want_redis=1
    [[ "$c" = "phpmyadmin" ]] && want_pma=1
  done

  # 预检冲突与必需密钥（Fail-fast）
  if [[ "$want_caddy" -eq 1 && "$want_php" -eq 0 ]] && _php_service_deployed; then
    die "已部署 php（FrankenPHP 内含 Caddy），与独立 caddy 容器冲突；如需切换请先执行 uninstall php"
  fi
  if [[ "$want_pma" -eq 1 && "$want_mysql" -eq 0 ]] && ! has_service "mysql" && ! container_any "mysql"; then
    want_mysql=1
  fi
  if [[ "$want_mysql" -eq 1 || ( "$seen" == *" lnmp "* && "${LNMP_SERVICES:-}" == *mysql* ) ]]; then
    if [[ -z "${MYSQL_ROOT_PWD:-}" ]]; then
      if [[ "$used_preset" -eq 1 && "${YES:-0}" -eq 1 ]]; then
        MYSQL_ROOT_PWD="$(_init_generate_random_secret 24)"
        info "预设模式未指定 --mysql-pwd，已自动生成随机强密码并写入 ${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
      else
        die "安装 MySQL 需要 --mysql-pwd="
      fi
    fi
  fi
  if [[ "$want_pg" -eq 1 || ( "$seen" == *" lnmp "* && "${LNMP_SERVICES:-}" == *postgres* ) ]]; then
    if [[ -z "${POSTGRES_PWD:-}" ]]; then
      if [[ "$used_preset" -eq 1 && "${YES:-0}" -eq 1 ]]; then
        POSTGRES_PWD="$(_init_generate_random_secret 24)"
        info "预设模式未指定 --postgres-pwd，已自动生成随机强密码并写入 ${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
      else
        die "安装 PostgreSQL 需要 --postgres-pwd="
      fi
    fi
  fi
  if [[ "$want_redis" -eq 1 || ( "$seen" == *" lnmp "* && "${LNMP_SERVICES:-}" == *redis* ) ]]; then
    if [[ -z "${REDIS_PASSWORD:-}" ]]; then
      if [[ "$used_preset" -eq 1 && "${YES:-0}" -eq 1 ]]; then
        REDIS_PASSWORD="$(_init_generate_random_secret 24)"
        info "预设模式未指定 --redis-pwd，已自动生成随机强密码并写入 ${LNMP_SECRETS_FILE:-/etc/lnmp-secrets.conf}"
      else
        die "安装 Redis 需要 --redis-pwd="
      fi
    fi
  fi

  # 按安全依赖拓扑顺序执行安装
  local step
  for step in bbr firewall saferm cyber devops wheel docker; do
    if [[ "$seen" == *" ${step} "* ]]; then
      _init_install_single_target "$step"
    fi
  done

  if [[ "$want_lnmp_batch" -eq 1 ]]; then
    if [[ "$seen" == *" lnmp "* && -z "${LNMP_SERVICES:-}" ]]; then
      _append_service "php"
    fi
    [[ "$want_caddy" -eq 1 && "$want_php" -eq 0 ]] && { _lnmp_service_remove "php"; _append_service "caddy"; }
    [[ "$want_php" -eq 1 ]] && _append_service "php"
    [[ "$want_mysql" -eq 1 ]] && _append_service "mysql"
    [[ "$want_pg" -eq 1 ]] && _append_service "postgres"
    [[ "$want_redis" -eq 1 ]] && _append_service "redis"
    [[ "$seen" == *" acme "* ]] && _append_service "acme"
    [[ "$want_pma" -eq 1 ]] && _append_service "phpmyadmin"
    install_lnmp "all"
  fi

  for step in node pm2 java zsh ssh; do
    if [[ "$seen" == *" ${step} "* ]]; then
      _init_install_single_target "$step"
    fi
  done

  conf_save
}
