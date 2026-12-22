# shellcheck shell=bash

# 运行时镜像回退映射（仅在 update_lnmp 生命周期内生效，绝不污染 conf_save 持久化变量）
_LNMP_RUNTIME_IMG_OVERRIDES=""

_lnmp_set_runtime_img_override() {
  local key="$1" val="$2" line out=""
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == "${key}="* ]] && continue
    out+="${line}"$'\n'
  done <<< "${_LNMP_RUNTIME_IMG_OVERRIDES:-}"
  out+="${key}=${val}"
  _LNMP_RUNTIME_IMG_OVERRIDES="$out"
}

_lnmp_get_runtime_img_override() {
  local key="$1" line
  while IFS= read -r line; do
    if [[ "$line" == "${key}="* ]]; then
      printf '%s' "${line#*=}"
      return 0
    fi
  done <<< "${_LNMP_RUNTIME_IMG_OVERRIDES:-}"
  return 1
}

_lnmp_effective_image() {
  local key="$1" default_img="$2" ov=""
  if ov="$(_lnmp_get_runtime_img_override "$key")" && [[ -n "$ov" ]]; then
    printf '%s' "$ov"
  else
    printf '%s' "$default_img"
  fi
}

_php_desired_franken_image() {
  local ver="${1:-${PHP_VERSION}}"
  if [[ "$ver" = "${PHP_VERSION}" && -n "${PHP_IMAGE:-}" ]]; then
    printf '%s' "$PHP_IMAGE"
  else
    printf 'dunglas/frankenphp:1.14.2-php%s' "$ver"
  fi
}

_php_franken_image() {
  local ver="${1:-${PHP_VERSION}}" ov=""
  if ov="$(_lnmp_get_runtime_img_override "php:${ver}")" && [[ -n "$ov" ]]; then
    printf '%s' "$ov"
  else
    _php_desired_franken_image "$ver"
  fi
}

_php_ext_vol_local() {
  local ver="${1:-$PHP_VERSION}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php-extensions'; else printf 'php-extensions-%s' "$(_php_ver_no_dot "$ver")"; fi
}

_php_confd_vol_local() {
  local ver="${1:-$PHP_VERSION}"
  if [[ "$ver" = "${PHP_VERSION}" ]]; then printf 'php-confd'; else printf 'php-confd-%s' "$(_php_ver_no_dot "$ver")"; fi
}

_php_ext_vol_docker() {
  printf '%s_%s' "$(_compose_project_name)" "$(_php_ext_vol_local "$1")"
}

_php_confd_vol_docker() {
  printf '%s_%s' "$(_compose_project_name)" "$(_php_confd_vol_local "$1")"
}

_php_ver_for_cname() {
  local cname="$1" _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    if [[ "$(_php_container_name "$_ev")" = "$cname" ]]; then
      printf '%s' "$_ev"
      return 0
    fi
  done < <(_php_extra_list)
  printf '%s' "$PHP_VERSION"
}

# 同步预填充 PHP 扩展 .so 卷与 conf.d 配置卷，防止卷挂载遮蔽镜像自带文件且保证 docker-php-ext-*.ini 重建不丢
_seed_php_dir_volume() {
  local vol="$1" img="$2" src_dir="$3" label="$4" copied
  docker volume create "$vol" >/dev/null
  copied="$(docker run --rm -v "${vol}:/dest" --entrypoint sh "$img" -c '
    set -e
    src="$1"
    [ -d "$src" ] || exit 0
    mkdir -p /dest
    cd "$src"
    find . -type d -exec mkdir -p "/dest/{}" \;
    find . -type f | while IFS= read -r f; do
      if [ ! -e "/dest/$f" ]; then
        cp -a "$src/$f" "/dest/$f"
        echo copied
      fi
    done
    chmod -R a+rX /dest 2>/dev/null || true
  ' sh "$src_dir")" || die "无法同步 PHP 数据卷（${label} / ${vol}）"
  if grep -q '^copied$' <<< "$copied"; then
    info "已同步镜像内置文件到数据卷（${label}）"
  fi
}

_seed_php_ext_volume() {
  local ver="${1:-$PHP_VERSION}" img="${2:-}"
  [[ -n "$img" ]] || img="$(_php_franken_image "$ver")"
  _seed_php_dir_volume "$(_php_ext_vol_docker "$ver")" "$img" "/usr/local/lib/php/extensions" "extensions:${ver}"
  _seed_php_dir_volume "$(_php_confd_vol_docker "$ver")" "$img" "/usr/local/etc/php/conf.d" "conf.d:${ver}"
}

_seed_all_php_ext_volumes() {
  has_service "php" || return 0
  _seed_php_ext_volume "$PHP_VERSION"
  local _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _seed_php_ext_volume "$_ev"
  done < <(_php_extra_list)
}

_ensure_php_ext_swap() {
  local total
  total=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
  (( total > 0 && total < 2097152 )) || return 0
  [[ -n "$(swapon --show=NAME --noheadings 2>/dev/null)" ]] && return 0
  local f="/var/lib/lnmp-ext-swap"
  mkdir -p /var/lib
  if [[ ! -f "$f" ]]; then
    info "内存不足 2G，创建 2G swap 供编译 PHP 扩展与 Composer"
    (
      umask 077
      fallocate -l 2G "$f" 2>/dev/null || dd if=/dev/zero of="$f" bs=1M count=2048 status=none
      chmod 0600 "$f"
      mkswap "$f" >/dev/null
    )
  fi
  swapon "$f" 2>/dev/null || true
}

_php_image_matches_version() {
  local img="$1" ver="$2" tag_part="" probed="" _re
  [[ -n "$img" && -n "$ver" ]] || return 1
  if [[ "$img" == *:* ]]; then
    tag_part="${img##*:}"
    tag_part="${tag_part%%@*}"
  fi
  _re="(^|[^0-9])php${ver//./\\.}([^0-9]|$)"
  if [[ -n "$tag_part" && "$tag_part" =~ $_re ]]; then
    return 0
  fi
  probed="$(docker run --rm --entrypoint php "$img" -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
  probed="${probed//[[:space:]]/}"
  [[ "$probed" = "$ver" ]]
}

# 按优先级在本机查找兼容镜像：
# 1) 本机已存在 $desired_img
# 2) 现有容器 $cname 绑定的镜像在本机存在（PHP 容器额外校验匹配 PHP X.Y 主次版本）
# 3) PHP 服务回退检查旧版遗留 tag dunglas/frankenphp:phpX.Y
_lnmp_find_local_fallback_image() {
  local desired_img="$1" cname="$2" php_ver="${3:-}"
  if [[ -n "$desired_img" ]] && docker image inspect "$desired_img" &>/dev/null; then
    printf '%s' "$desired_img"
    return 0
  fi
  if [[ -n "$cname" ]]; then
    local cur_img=""
    cur_img="$(docker inspect -f '{{.Config.Image}}' "$cname" 2>/dev/null || true)"
    cur_img="${cur_img//[[:space:]]/}"
    if [[ -n "$cur_img" ]] && _validate_image_ref "$cur_img" && docker image inspect "$cur_img" &>/dev/null; then
      if [[ -z "$php_ver" ]] || _php_image_matches_version "$cur_img" "$php_ver"; then
        printf '%s' "$cur_img"
        return 0
      fi
    fi
  fi
  if [[ -n "$php_ver" ]]; then
    local legacy_img="dunglas/frankenphp:php${php_ver}"
    if docker image inspect "$legacy_img" &>/dev/null; then
      printf '%s' "$legacy_img"
      return 0
    fi
  fi
  return 1
}

_lnmp_collect_image_specs() {
  local one="${1:-}"
  if [[ -n "$one" ]]; then
    case "$one" in
      php) printf 'php:%s|%s|lnmp-php|%s\n' "$PHP_VERSION" "$(_php_desired_franken_image "$PHP_VERSION")" "$PHP_VERSION" ;;
      php-*)
        local _v="${one#php-}"
        printf 'php:%s|%s|%s|%s\n' "$_v" "$(_php_desired_franken_image "$_v")" "$(_php_container_name "$_v")" "$_v"
        ;;
      caddy) printf 'caddy|%s|lnmp-caddy|\n' "${CADDY_IMAGE}" ;;
      mysql) printf 'mysql|%s|lnmp-mysql|\n' "${MYSQL_IMAGE}" ;;
      postgres) printf 'postgres|%s|lnmp-postgres|\n' "${POSTGRES_IMAGE}" ;;
      redis) printf 'redis|%s|lnmp-redis|\n' "${REDIS_IMAGE}" ;;
      acme) printf 'acme|%s|lnmp-acme|\n' "${ACME_IMAGE}" ;;
      phpmyadmin) printf 'phpmyadmin|%s|lnmp-phpmyadmin|\n' "${PHPMYADMIN_IMAGE}" ;;
    esac
    return 0
  fi
  if has_service "php"; then
    printf 'php:%s|%s|lnmp-php|%s\n' "$PHP_VERSION" "$(_php_desired_franken_image "$PHP_VERSION")" "$PHP_VERSION"
    local _ev
    while IFS= read -r _ev; do
      [[ -z "$_ev" ]] && continue
      printf 'php:%s|%s|%s|%s\n' "$_ev" "$(_php_desired_franken_image "$_ev")" "$(_php_container_name "$_ev")" "$_ev"
    done < <(_php_extra_list)
  elif has_service "caddy"; then
    printf 'caddy|%s|lnmp-caddy|\n' "${CADDY_IMAGE}"
  fi
  has_service "mysql" && printf 'mysql|%s|lnmp-mysql|\n' "${MYSQL_IMAGE}"
  has_service "postgres" && printf 'postgres|%s|lnmp-postgres|\n' "${POSTGRES_IMAGE}"
  has_service "redis" && printf 'redis|%s|lnmp-redis|\n' "${REDIS_IMAGE}"
  has_service "acme" && printf 'acme|%s|lnmp-acme|\n' "${ACME_IMAGE}"
  has_service "phpmyadmin" && printf 'phpmyadmin|%s|lnmp-phpmyadmin|\n' "${PHPMYADMIN_IMAGE}"
  return 0
}

# 单组件更新重生成完整 docker-compose.yml 时，对未参与本次拉取但本机尚无新版 tag 的其余已启用服务，保持其本机已有镜像
_lnmp_preserve_other_local_images() {
  local target_one="$1" target_skey="" spec skey desired_img cname php_ver fb=""
  case "$target_one" in
    php) target_skey="php:${PHP_VERSION}" ;;
    php-*) target_skey="php:${target_one#php-}" ;;
    *) target_skey="$target_one" ;;
  esac
  while IFS= read -r spec; do
    [[ -n "$spec" ]] || continue
    IFS='|' read -r skey desired_img cname php_ver <<< "$spec"
    [[ "$skey" = "$target_skey" ]] && continue
    if ! docker image inspect "$desired_img" &>/dev/null; then
      if fb="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fb" && "$fb" != "$desired_img" ]]; then
        _lnmp_set_runtime_img_override "$skey" "$fb"
      fi
    fi
  done < <(_lnmp_collect_image_specs "")
}

_lnmp_pull_images() {
  local force="${1:-}" one="${2:-}"
  local spec skey desired_img cname php_ver fallback_img=""
  while IFS= read -r spec; do
    [[ -n "$spec" ]] || continue
    IFS='|' read -r skey desired_img cname php_ver <<< "$spec"
    if [[ "$force" = "no-pull" ]]; then
      if fallback_img="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fallback_img" ]]; then
        if [[ "$fallback_img" = "$desired_img" ]]; then
          info "跳过远端拉取 (--no-pull)，复用本机已有镜像: ${desired_img}"
        else
          warn "跳过远端拉取 (--no-pull)，本机未找到 ${desired_img}，已回退复用本机现有兼容镜像 ${fallback_img} 继续完成容器编排与配置升级"
          _lnmp_set_runtime_img_override "$skey" "$fallback_img"
        fi
        continue
      fi
      die "无法拉取镜像: ${desired_img}（已指定 --no-pull 且本机无可用兼容镜像）"
    elif [[ "$force" = "force" ]]; then
      if _docker_pull "$desired_img" "force"; then
        continue
      fi
      if fallback_img="$(_lnmp_find_local_fallback_image "$desired_img" "$cname" "$php_ver")" && [[ -n "$fallback_img" ]]; then
        warn "远端镜像 ${desired_img} 拉取失败（常见原因为 /etc/docker/daemon.json 中旧国内镜像源如 1hdd0hae.mirror.aliyuncs.com 返回 403、ccr.ccs.tencentyun.com 返回 404 或 Docker Hub 网络不可达），已自动回退复用本机现有镜像 ${fallback_img} 继续完成容器编排与配置升级"
        if [[ "$fallback_img" != "$desired_img" ]]; then
          _lnmp_set_runtime_img_override "$skey" "$fallback_img"
        fi
        continue
      fi
      die "无法拉取镜像: ${desired_img}（且本机无可用兼容镜像可回退）"
    else
      _docker_pull "$desired_img" "$force" || die "无法拉取镜像: ${desired_img}"
    fi
  done < <(_lnmp_collect_image_specs "$one")
}

_compose_up() {
  _write_compose_env
  _write_redis_conf
  if has_service "mysql" && [[ -z "${MYSQL_ROOT_PWD:-}" ]]; then
    die "MySQL root 密码为空，拒绝启动"
  fi
  if has_service "postgres" && [[ -z "${POSTGRES_PWD:-}" ]]; then
    die "PostgreSQL 密码为空，拒绝启动"
  fi
  if has_service "redis" && [[ -z "${REDIS_PASSWORD:-}" ]]; then
    die "Redis 密码为空，拒绝启动"
  fi
  _lnmp_compose_cmd -f "$COMPOSE_FILE" "$@"
}

_compose_lnmp_up_recreate() {
  local svc="${1:-}"
  if [[ -n "$svc" ]]; then
    _compose_up up -d --force-recreate --no-deps "$svc"
  else
    _compose_up up -d --force-recreate
  fi
}

_ensure_php_container_composer() {
  local cname="${1:-lnmp-php}"
  _docker_name_running "$cname" || return 0
  if docker exec "$cname" sh -c 'test -x /usr/local/bin/composer || command -v composer >/dev/null 2>&1' >/dev/null 2>&1; then
    docker exec -u root "$cname" sh -c '
      if [ -f /usr/local/bin/composer ] && [ ! -s /tmp/composer-cache/composer.phar ]; then
        mkdir -p /tmp/composer-cache && cp -f /usr/local/bin/composer /tmp/composer-cache/composer.phar && chmod 0644 /tmp/composer-cache/composer.phar
      fi
    ' >/dev/null 2>&1 || true
    return 0
  fi
  if docker exec -u root "$cname" sh -c '
    [ -s /tmp/composer-cache/composer.phar ] \
      && COMPOSER_ALLOW_SUPERUSER=1 php /tmp/composer-cache/composer.phar --version >/dev/null 2>&1
  ' >/dev/null 2>&1; then
    if docker exec -u root "$cname" install -m 0755 /tmp/composer-cache/composer.phar /usr/local/bin/composer >/dev/null 2>&1; then
      ok "Composer 已从本地缓存恢复（${cname}）"
      return 0
    fi
  fi
  info "检测到 ${cname} 缺少 /usr/local/bin/composer，自动恢复安装 Composer 2.x ..."
  if _install_composer_in_php_container "$cname" 2 "${GH_PROXY:-}"; then
    docker exec -u root "$cname" sh -c '
      if [ -f /usr/local/bin/composer ]; then
        mkdir -p /tmp/composer-cache && cp -f /usr/local/bin/composer /tmp/composer-cache/composer.phar && chmod 0644 /tmp/composer-cache/composer.phar
      fi
    ' >/dev/null 2>&1 || true
    ok "Composer 已恢复就绪（${cname}）"
  else
    warn "${cname} 自动恢复 Composer 未完成（可稍后以 root 执行 lnmp-init doctor --fix 或 deploy-site update 重试）"
  fi
}

_ensure_all_php_composers() {
  has_service "php" || return 0
  _ensure_php_container_composer "lnmp-php"
  local _ev
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _ensure_php_container_composer "$(_php_container_name "$_ev")"
  done < <(_php_extra_list)
}

_wait_container() {
  local name="$1" max="${2:-30}"
  local cname="lnmp-${name}"
  [[ "$name" = lnmp-* ]] && cname="$name"
  local _i
  for ((_i = 1; _i <= max; _i++)); do
    _docker_name_running "$cname" \
      && docker exec "$cname" true &>/dev/null && return 0
    sleep 2
  done
  docker logs --tail 40 "$cname" 2>&1 | sed 's/^/  /' || true
  die "容器 ${cname} 启动超时"
}

_php_ext_show_log_tail() {
  local logfile="$1"
  [[ -f "$logfile" ]] || return 0
  warn "=== 扩展安装日志（末尾 60 行）: ${logfile} ==="
  tail -n 60 "$logfile" >&2
  warn "=== 日志结束 ==="
}

_install_php_extensions_one() {
  local cname="$1"
  local logfile="${DATA_DIR}/php/log/ext-install-${cname}.log"
  mkdir -p "${DATA_DIR}/php/log"
  : > "$logfile" 2>/dev/null || { logfile="/tmp/php-ext-install-${cname}.log"; : > "$logfile"; }
  info "检查/安装 PHP 扩展（${cname}），日志：${logfile}"

  _seed_php_ext_volume "$(_php_ver_for_cname "$cname")"

  local -a exts=()
  IFS=',' read -ra exts <<< "$PHP_EXTENSIONS"
  local e
  local -a need=()
  for e in "${exts[@]}"; do
    e="${e//[[:space:]]/}"
    [[ -z "$e" ]] && continue
    [[ "$e" =~ ^[A-Za-z0-9_-]+$ && "$e" != -* ]] || die "无效 PHP 扩展名: ${e}"
    _php_ext_loaded "$cname" "$e" && continue
    need+=("$e")
  done

  local svc="${cname#lnmp-}"
  if [[ ${#need[@]} -eq 0 ]]; then
    if ! _php_ext_restart_satisfied "$cname"; then
      info "重启 ${cname} 以使早先安装的 PHP 扩展在 Web 进程生效..."
      docker restart "$cname" >/dev/null
      _wait_container "$svc" 30
      _php_ext_clear_restart_needed "$cname"
    fi
    ok "PHP 扩展已齐全（${cname}）"
    return 0
  fi

  _ensure_php_ext_swap
  _php_container_os_mirror "$cname"
  _php_apt_clear "$cname" || die "${cname} 内 apt/dpkg 锁未释放"

  # 编译扩展期间临时放宽内存上限，避免低配机 cgroup 256m/512m OOM
  local base_mem
  base_mem="$(_lnmp_php_mem_limit_mb)"
  if (( base_mem < 1024 )); then
    docker update --memory 1024m --memory-swap -1 "$cname" >/dev/null 2>&1 || true
  fi

  # 先一次性清理所有待装扩展残留的坏 .ini 与无法加载的 .so，再单次批量调用 install-php-extensions，
  # 彻底消除 "Unable to load dynamic library" / "Unrecognized module name" 刷屏警告并只执行一次 apt 求解
  for e in "${need[@]}"; do
    # shellcheck disable=SC2016
    docker exec -u root "$cname" sh -c '
      ext="$1"
      check_code="$2"
      ext_lc="$(printf "%s" "$ext" | tr "[:upper:]" "[:lower:]")"
      rm -f "/usr/local/etc/php/conf.d/docker-php-ext-${ext}.ini"
      if [ "$ext_lc" != "$ext" ]; then
        rm -f "/usr/local/etc/php/conf.d/docker-php-ext-${ext_lc}.ini"
      fi
      ext_dir="$(php -r "echo ini_get(\"extension_dir\");" 2>/dev/null || true)"
      if [ -n "$ext_dir" ] && [ -f "${ext_dir}/${ext}.so" ]; then
        so_ok=0
        case "$ext_lc" in
          opcache|xdebug|ioncube|ioncube_loader)
            if php -d "zend_extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext_dir}/${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1; then
              so_ok=1
            fi
            ;;
          *)
            if php -d "extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1 \
              || php -d "zend_extension=${ext_dir}/${ext}.so" -r "$check_code" "$ext" >/dev/null 2>&1; then
              so_ok=1
            fi
            ;;
        esac
        if [ "$so_ok" -ne 1 ]; then
          rm -f "${ext_dir}/${ext}.so"
        fi
      fi
    ' sh "$e" "$_PHP_EXT_LOADED_PHP_CODE" >/dev/null 2>&1 || true
  done

  _php_apt_wait "$cname" || die "${cname} 内 apt/dpkg 锁未释放"
  info "批量安装 PHP 扩展（${cname}）: ${need[*]}"
  if ! docker exec -u root -e IPE_PROCESSOR_COUNT=1 -e MAKEFLAGS=-j1 \
    "$cname" install-php-extensions "${need[@]}" 2>&1 | tee -a "$logfile"; then
    if (( base_mem < 1024 )); then
      docker update --memory "${base_mem}m" --memory-swap "$((base_mem * 2))m" "$cname" >/dev/null 2>&1 || true
    fi
    _php_ext_show_log_tail "$logfile"
    die "PHP 扩展安装失败（${need[*]} / ${cname}）。日志：${logfile}"
  fi

  if (( base_mem < 1024 )); then
    docker update --memory "${base_mem}m" --memory-swap "$((base_mem * 2))m" "$cname" >/dev/null 2>&1 || true
  fi

  # 扩展安装/恢复完成后必须立即重启容器使 FrankenPHP 主进程加载扩展，绝不在无扩展半瘫痪状态直接 die 或跳过 conf_save
  docker restart "$cname" >/dev/null
  _wait_container "$svc" 30
  _php_ext_clear_restart_needed "$cname"

  for e in "${need[@]}"; do
    _php_ext_loaded "$cname" "$e" || die "PHP 扩展 ${e} 在 ${cname} 重启后仍未就绪"
  done
  ok "PHP 扩展安装并生效完成（${cname}）"
}

_install_php_extensions() {
  _install_php_extensions_one "lnmp-php"
  local _ev _ec
  while IFS= read -r _ev; do
    [[ -z "$_ev" ]] && continue
    _ec="$(_php_container_name "$_ev")"
    _wait_container "$_ec" 45
    _install_php_extensions_one "$_ec"
  done < <(_php_extra_list)
}
