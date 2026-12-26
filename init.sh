#!/bin/bash
set -euo pipefail

export PATH="${PATH:+${PATH}:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# shellcheck disable=SC2034
VERSION="2.0.0"
# shellcheck disable=SC2034
CONF_FILE="${LNMP_CONF_FILE:-/etc/lnmp-env.conf}"
_CALLER_LNMP_DATA_DIR="${LNMP_DATA_DIR:-}"
DATA_DIR="${LNMP_DATA_DIR:-/data/docker-lnmp}"
# shellcheck disable=SC2034
COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
# shellcheck disable=SC2034
CYBERSEC_MARKER="/etc/cybersecurity-init.done"
YES="${YES:-0}"
INIT_JSON="${INIT_JSON:-0}"
INIT_FIX="${INIT_FIX:-0}"
INIT_REMOVE="${INIT_REMOVE:-0}"
INIT_NO_APPLY="${INIT_NO_APPLY:-0}"
INIT_SET_FLAGS=""
LNMP_NO_PULL="${LNMP_NO_PULL:-0}"

# 出厂默认（/etc/lnmp-env.conf 与 CLI 会覆盖；NPM_REGISTRY 空 = 官方）
FNM_NODE_DIST_MIRROR_DEFAULT="https://npmmirror.com/mirrors/node"
NPM_REGISTRY_DEFAULT="https://registry.npmmirror.com"
JAVA_IMAGE_DEFAULT="eclipse-temurin:21.0.6_7-jre"
JAVA_JDK_IMAGE_DEFAULT="eclipse-temurin:21.0.6_7-jdk"
MAVEN_IMAGE_DEFAULT="maven:3.9.11-eclipse-temurin-21"
GRADLE_IMAGE_DEFAULT="gradle:8.14.3-jdk21"

_init_is_help_invocation() {
  case "${1:-}" in
    -h|--help|help) return 0 ;;
    account)
      case "${2:-}" in
        ""|help|-h|--help) return 0 ;;
      esac
      ;;
  esac
  local a
  for a in "$@"; do
    [[ "$a" = "-h" || "$a" = "--help" ]] && return 0
  done
  return 1
}

_init_is_json_invocation() {
  local a p1="" p2=""
  for a in "$@"; do
    [[ "$a" = "--json" ]] && return 0
    if [[ "$a" != -* ]]; then
      if [[ -z "$p1" ]]; then p1="$a"; elif [[ -z "$p2" ]]; then p2="$a"; fi
    fi
  done
  [[ "$p1" = "config" && "$p2" = "get" ]] && return 0
  return 1
}

_init_allows_nonroot_boot() {
  _init_is_help_invocation "$@" && return 0
  local a sub="" sub2="" want_fix=0
  for a in "$@"; do
    case "$a" in
      --fix) want_fix=1 ;;
      -*) ;;
      *)
        if [[ -z "$sub" ]]; then
          sub="$a"
        elif [[ -z "$sub2" ]]; then
          sub2="$a"
        fi
        ;;
    esac
  done
  case "$sub" in
    status) return 0 ;;
    config)
      case "$sub2" in
        ""|list|get) return 0 ;;
        set)
          [[ -n "${LNMP_CONF_FILE:-}" && -n "${LNMP_SECRETS_FILE:-}" ]] && return 0
          ;;
      esac
      ;;
    doctor)
      if [[ "$want_fix" -eq 0 || -n "${LNMP_DOCTOR_ROOT:-}" ]]; then
        return 0
      fi
      ;;
    link)
      [[ -n "${LNMP_BIN_DIR:-}" ]] && return 0
      ;;
  esac
  return 1
}

if ! _init_allows_nonroot_boot "$@" && [[ "$(id -u)" -ne 0 ]]; then
  echo "✗ 请使用 root 执行" >&2
  exit 1
fi

_redact_boot_args() {
  local out="" tok key skip_next=0
  for tok in "$@"; do
    if [[ "$skip_next" -eq 1 ]]; then
      out+="*** "
      skip_next=0
      continue
    fi
    case "$tok" in
      --mysql-pwd=*|--postgres-pwd=*|--redis-pwd=*|--redis-password=*|--devops-pwd=*|--wheel-pwd=*|--mercure-publisher-key=*|--mercure-subscriber-key=*|MERCURE_PUBLISHER_JWT_KEY=*|MERCURE_SUBSCRIBER_JWT_KEY=*)
        key="${tok%%=*}"
        out+="${key}=*** "
        ;;
      --mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password|--devops-pwd|--wheel-pwd|--mercure-publisher-key|--mercure-subscriber-key)
        out+="${tok} "
        skip_next=1
        ;;
      *) out+="${tok} " ;;
    esac
  done
  printf '%s' "${out% }"
}

if ! _init_is_help_invocation "$@"; then
  _init_logs_existed=0
  [[ -d "${DATA_DIR}/logs" ]] && _init_logs_existed=1
  mkdir -p "${DATA_DIR}/logs" 2>/dev/null || true
  LOG_FILE="${DATA_DIR}/logs/init.log"
  if [[ "$_init_logs_existed" -eq 0 ]]; then
    chmod 700 "${DATA_DIR}/logs" 2>/dev/null || true
  fi
  if _init_is_json_invocation "$@"; then
    # --json 模式严禁向 stdout 混入启动横幅或将 stderr 重定向进 stdout，仅静默记入日志文件
    export DEPLOY_LOG_QUIET_STDOUT=1
    if { : >> "$LOG_FILE"; } 2>/dev/null; then
      printf '===== %s START %s %s pid=%s =====\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$0" "$(_redact_boot_args "$@")" "$$" >> "$LOG_FILE" 2>/dev/null || true
      chmod 600 "$LOG_FILE" 2>/dev/null || true
    fi
  elif { : >> "$LOG_FILE"; } 2>/dev/null; then
    # 仅在无参交互模式且 /dev/tty 真实可打开时分流到 /dev/tty；
    # 无控制终端下 [[ -w /dev/tty ]] 会误判为真并触发 ENXIO + SIGPIPE(141)
    if [[ $# -eq 0 ]] && [[ -e /dev/tty ]] && { : >/dev/tty; } 2>/dev/null; then
      if command -v stdbuf &>/dev/null; then
        exec > >(stdbuf -oL tee -a "$LOG_FILE" >/dev/tty) 2>&1
      else
        exec > >(tee -a "$LOG_FILE" >/dev/tty) 2>&1
      fi
    else
      if command -v stdbuf &>/dev/null; then
        exec > >(stdbuf -oL tee -a "$LOG_FILE") 2>&1
      else
        exec > >(tee -a "$LOG_FILE") 2>&1
      fi
    fi
    echo "===== $(date '+%Y-%m-%d %H:%M:%S') START $0 $(_redact_boot_args "$@") pid=$$ ====="
    chmod 600 "$LOG_FILE" 2>/dev/null || true
  fi
fi

_resolve_script_dir() {
  local src="${BASH_SOURCE[0]}" dir target
  if command -v readlink >/dev/null 2>&1 && target="$(readlink -f "$src" 2>/dev/null)" && [[ -n "$target" ]]; then
    cd -P "$(dirname "$target")" && pwd
    return 0
  fi
  while [[ -L "$src" ]]; do
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    src="$(readlink "$src")"
    [[ "$src" == /* ]] || src="${dir}/${src}"
  done
  cd -P "$(dirname "$src")" && pwd
}

SCRIPT_DIR="$(_resolve_script_dir)"
_LIB_TMPDIR=""
[[ -f "${SCRIPT_DIR}/lib/load.sh" ]] || { echo "✗ 缺少 lib/load.sh，请使用完整仓库" >&2; exit 1; }
# shellcheck disable=SC1091
. "${SCRIPT_DIR}/lib/load.sh"
_lib_raw_base_from_checkout

_source_lib lib/common.sh
[[ -n "${_LIB_TMPDIR:-}" ]] && _LIB_TMP_FOR_CLEANUP="$_LIB_TMPDIR"
_lib_cleanup_register
_source_lib lib/init/tools.sh
_source_lib lib/init/config.sh
_source_lib lib/init/detect.sh
_source_lib lib/init/bbr.sh
_source_lib lib/init/firewall.sh
_source_lib lib/init/zsh.sh
_source_lib lib/init/docker.sh
_source_lib lib/init/ssh.sh
_source_lib lib/init/accounts.sh
_source_lib lib/init/lnmp-compose.sh
_source_lib lib/init/lnmp-php.sh
_source_lib lib/init/lnmp.sh
_source_lib lib/init/node.sh
_source_lib lib/init/pm2.sh
_source_lib lib/init/java.sh
_source_lib lib/init/doctor.sh
_source_lib lib/init/status.sh
_source_lib lib/init/interactive.sh
_source_lib lib/init/saferm.sh
_source_lib lib/init/watchdog.sh
_source_lib lib/init/cmd-config.sh

# ═══════════════════════════════════════════════
#  CLI 用法
# ═══════════════════════════════════════════════
usage() {
  cat <<EOF
用法: $0 [命令] [选项]

命令:
  (无参数)                  交互模式
  status [--json]           查看当前状态（--json 输出纯净 JSON）
  doctor [--fix] [--json]   巡检基础设施与配置漂移（--fix 自动修复安全可修项）
  config [list|get|set]     查看或非交互修改全局配置（支持 --json、config get <KEY>、config set KEY=VAL [--no-apply]）
  link [--remove]           注册（或 --remove 移除）全局命令软链及命令自动补全（lnmp-init / deploy-site）
  install <组件[,组件...]>  按拓扑顺序安装单个或多个组件，或预设（preset:laravel | preset:pm2 | preset:spring）
  uninstall <组件>          卸载指定组件
  update lnmp [组件]        拉取镜像并重建容器（加 --no-pull 仅用本地镜像升级编排）；组件: caddy|php|mysql|postgres|redis|acme|phpmyadmin
  update java               重新拉取/更新 Java 运行与构建镜像
  watchdog [子命令]         服务器监控静默管理：watchdog <mute [30m|2h]|unmute|status>
  account [子命令]          账户/组/AllowUsers（见 account help）

组件:
  bbr         TCP BBR 加速
  firewall    Firewalld 防火墙
  docker      Docker 引擎
  zsh         Oh-My-Zsh
  ssh         SSH 安全策略
  lnmp        LNMP 全部容器
  nginx       兼容别名，转 caddy（无 php 时）
  caddy       Caddy 容器（无 PHP 时的 Web 入口）
  php         FrankenPHP（lnmp-php，含 Caddy；会一并卸掉所有额外 PHP）
  php-X.Y     仅卸载额外 PHP（如 php-8.2 → lnmp-php82）
  mysql       MySQL 容器
  postgres    PostgreSQL 容器
  redis       Redis 容器
  acme        ACME 证书容器
  phpmyadmin  phpMyAdmin 容器
  node        Node.js（fnm，devops 用户）
  pm2         PM2（依赖 Node.js，未安装时联动安装）
  java        Java 运行时（Spring 构建/运行镜像，需 Docker）
  wheel       Wheel 管理员
  cyber       等保加固
  devops      Devops 部署用户
  saferm      安全删除脚本（/var/trash，安装到 /usr/local/bin/saferm）
  watchdog    服务器异常/崩溃巡检守护（每 2 分钟检测重启/OOM/容器/服务/资源并推送分级通知）

通用与安装选项（均支持 --flag=VALUE 与 --flag VALUE 两种写法）:
  --yes, -y               非交互确认（跳过可缺省口令与二次确认）
  --json                  输出机器可读纯净 JSON（适用于 status / doctor / config）
  --fix                   自动修复 doctor 检出的权限、包装器与配置漂移
  --no-pull               跳过 docker pull，仅复用本机已有镜像升级 LNMP 编排与配置（用于 update lnmp / config set）
  --no-apply              配合 config set：仅保存 /etc/lnmp-env.conf，不立即热重载或重建运行中容器
  --remove                配合 link 子命令移除已注册的全局软链
  --gh-proxy=URL          GitHub 代理（空或 - = 官方直连）
  --docker-mirrors=URL,.. Docker 镜像源（逗号分隔；空或 - = 清空）
  --alpine-mirror=HOST    PHP 系统源主机名（Debian/Alpine，如 mirrors.cloud.aliyuncs.com）
  --node-version=VER      Node.js 主版本（fnm，默认 22）
  --node-mirror=URL       Node 二进制镜像 [${FNM_NODE_DIST_MIRROR_DEFAULT}；空或 - = 官方]
  --npm-registry=URL      npm registry [${NPM_REGISTRY_DEFAULT}；空或 - = 官方]
  --java-image=IMG        Spring 运行镜像 [${JAVA_IMAGE_DEFAULT}]
  --java-jdk-image=IMG    Spring 构建 JDK 镜像 [${JAVA_JDK_IMAGE_DEFAULT}]
  --maven-image=IMG       无 mvnw 时的 Maven 镜像 [${MAVEN_IMAGE_DEFAULT}]
  --gradle-image=IMG      无 gradlew 时的 Gradle 镜像 [${GRADLE_IMAGE_DEFAULT}]
  --php-version=VER       PHP 主版本，对应 dunglas/frankenphp:1.14.2-phpVER（8.2–8.5）
  --extra-php-versions=.. 额外共存 PHP 版本列表（逗号分隔，如 8.2,8.4；传 - 清空）
  --php-image=IMG         FrankenPHP 主容器镜像（覆盖默认镜像，如自建 ACR 镜像；传 - 清空恢复默认）
  --php-ext=EXT,...       PHP 扩展（逗号分隔）
  --caddy-image=IMG       Caddy 镜像 (如 caddy:2.9.1-alpine)
  --nginx-image=IMG       兼容别名，写入 CADDY_IMAGE
  --mysql-image=IMG       MySQL 镜像 (如 mysql:8.0.40)
  --postgres-image=IMG    PostgreSQL 镜像 (如 postgres:16.6-alpine)
  --redis-image=IMG       Redis 镜像 (如 redis:7.4.2-alpine)
  --acme-image=IMG        acme.sh 镜像 (如 neilpang/acme.sh:3.1.1)
  --phpmyadmin-image=IMG  phpMyAdmin 镜像 (如 phpmyadmin:5.2.2)
  --phpmyadmin-bind=ADDR  phpMyAdmin 绑定地址（默认 127.0.0.1）
  --phpmyadmin-port=PORT  phpMyAdmin 端口（默认 8080）
  --mysql-pwd=PWD         MySQL root 密码
  --postgres-pwd=PWD      PostgreSQL 超级用户密码
  --redis-pwd=PWD         Redis 密码（同 --redis-password=PWD）
  --devops-pwd=PWD        Devops 用户登录密码
  --wheel-pwd=PWD         Wheel 管理员登录密码
  --acme-email=EMAIL      ACME 邮箱
  --acme-dns-default=MODE deploy-site 默认 SSL 校验方式（webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent）
  --ssh-port=PORT         SSH 端口
  --root-login=no|key     SSH root 策略
  --devops-user=NAME      Devops 用户名
  --wheel-user=NAME       Wheel 管理员用户名

示例:
  $0                                    # 交互模式
  $0 status                             # 查看状态
  $0 status --json                      # 输出纯净 JSON 状态
  $0 doctor                             # 巡检基础设施与配置漂移
  $0 doctor --fix                       # 巡检并自动自愈修复
  $0 link                               # 注册 lnmp-init / deploy-site 全局软链
  $0 link --remove                      # 移除全局软链
  $0 install docker --docker-mirrors=https://docker.m.daocloud.io
  $0 install node --node-version=22
  $0 install node --node-mirror=- --npm-registry=-
  $0 install pm2
  $0 install java
  $0 update java --java-image=eclipse-temurin:21.0.6_7-jre
  # PM2 网关栈（无 php）：caddy 反代 + 宿主机 PM2；postgres/redis 按需另装
  $0 install docker --docker-mirrors=https://docker.m.daocloud.io
  $0 install devops --yes
  $0 install caddy --acme-email=a@b.com
  $0 install pm2 --node-version=20
  $0 install lnmp --php-version=8.3 --mysql-pwd=secret --postgres-pwd=secret --acme-email=a@b.com
  $0 install postgres --postgres-image=postgres:16.6-alpine --postgres-pwd=secret
  $0 update lnmp
  $0 update lnmp --no-pull
  $0 update lnmp php
  $0 install ssh --ssh-port=2222 --root-login=no
  $0 uninstall redis --yes
  $0 account list
  $0 account resync-allow --yes
EOF
}

_init_ensure_logs_dir_perms() {
  local d="${DATA_DIR}/logs" u="${DEVOPS_USER:-devops}" grp existed=0
  [[ -d "$d" ]] && existed=1
  mkdir -p "$d" 2>/dev/null || true
  if [[ "$(id -u)" -eq 0 ]]; then
    if id "$u" &>/dev/null; then
      grp="$(id -gn "$u" 2>/dev/null || printf '%s' "$u")"
      chown "root:${grp}" "$d" 2>/dev/null || true
      chmod 2770 "$d" 2>/dev/null || true
    else
      chmod 700 "$d" 2>/dev/null || true
    fi
  elif [[ -d "$d" && -O "$d" ]]; then
    if id "$u" &>/dev/null; then
      grp="$(id -gn "$u" 2>/dev/null || printf '%s' "$u")"
      chgrp "$grp" "$d" 2>/dev/null || true
      chmod 2770 "$d" 2>/dev/null || chmod 0770 "$d" 2>/dev/null || true
    elif [[ "$existed" -eq 0 ]]; then
      chmod 700 "$d" 2>/dev/null || true
    fi
  fi
}

_init_assert_no_newline() {
  local flag="$1" val="$2"
  if [[ "$val" == *$'\n'* || "$val" == *$'\r'* ]]; then
    die "无效 ${flag}（不允许包含换行符）"
  fi
}

_init_set_validated_image() {
  local var_name="$1" flag_name="$2" val="$3"
  _validate_image_ref "$val" || die "无效 ${flag_name}"
  printf -v "$var_name" '%s' "$val"
}

_init_set_secret_var() {
  local var_name="$1" flag_name="$2" val="$3"
  _init_assert_no_newline "$flag_name" "$val"
  printf -v "$var_name" '%s' "$val"
}

_init_apply_kv_flag() {
  local key="$1" val="$2"
  case "$key" in
    --gh-proxy)
      if [[ -z "$val" || "$val" = "-" ]]; then
        GH_PROXY=""
      else
        GH_PROXY="${val%/}"
        _validate_https_url "$GH_PROXY" || die "无效 --gh-proxy"
      fi
      ;;
    --docker-mirrors)
      # shellcheck disable=SC2034
      DOCKER_MIRRORS_EXPLICIT=1
      if [[ -z "$val" || "$val" = "-" ]]; then
        DOCKER_MIRRORS_STR=""
      else
        DOCKER_MIRRORS_STR="$val"
        local _mirror_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+(,https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+)*$'
        [[ "$DOCKER_MIRRORS_STR" =~ $_mirror_re ]] || die "无效 --docker-mirrors"
      fi
      ;;
    --alpine-mirror)
      if [[ "$val" = "-" ]]; then
        ALPINE_MIRROR=""
      else
        ALPINE_MIRROR="$val"
        [[ -z "$ALPINE_MIRROR" || "$ALPINE_MIRROR" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 --alpine-mirror"
      fi
      ;;
    --php-version)
      PHP_VERSION="$val"
      _validate_php_version "$PHP_VERSION" || die "无效 --php-version: ${PHP_VERSION}（仅 8.2–8.5）"
      ;;
    --extra-php-versions)
      if [[ -z "$val" || "$val" = "-" ]]; then
        # shellcheck disable=SC2034
        EXTRA_PHP_VERSIONS=""
      else
        local _ev_csv="${val//[[:space:]]/}" _ev_one _ev_out=""
        local -a _ev_arr=()
        IFS=',' read -ra _ev_arr <<< "$_ev_csv"
        for _ev_one in ${_ev_arr[@]+"${_ev_arr[@]}"}; do
          [[ -z "$_ev_one" ]] && continue
          _validate_php_version "$_ev_one" || die "无效 --extra-php-versions: ${_ev_one}（仅 8.2–8.5）"
          case ",${_ev_out}," in *,"${_ev_one}",*) continue ;; esac
          _ev_out+="${_ev_out:+,}${_ev_one}"
        done
        # shellcheck disable=SC2034
        EXTRA_PHP_VERSIONS="$_ev_out"
      fi
      ;;
    --node-version)
      NODE_VERSION="$val"
      [[ "$NODE_VERSION" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "无效 --node-version: ${NODE_VERSION}"
      ;;
    --node-mirror)
      if [[ -z "$val" || "$val" = "-" ]]; then
        FNM_NODE_DIST_MIRROR="https://nodejs.org/dist"
      else
        FNM_NODE_DIST_MIRROR="${val%/}"
        _validate_https_url "$FNM_NODE_DIST_MIRROR" || die "无效 --node-mirror"
      fi
      ;;
    --java-image)       _init_set_validated_image JAVA_IMAGE "$key" "$val" ;;
    --java-jdk-image)   _init_set_validated_image JAVA_JDK_IMAGE "$key" "$val" ;;
    --maven-image)      _init_set_validated_image MAVEN_IMAGE "$key" "$val" ;;
    --gradle-image)     _init_set_validated_image GRADLE_IMAGE "$key" "$val" ;;
    --php-image)
      if [[ -z "$val" || "$val" = "-" ]]; then
        # shellcheck disable=SC2034
        PHP_IMAGE=""
      else
        _init_set_validated_image PHP_IMAGE "$key" "$val"
      fi
      ;;
    --caddy-image|--nginx-image) _init_set_validated_image CADDY_IMAGE "$key" "$val" ;;
    --mysql-image)      _init_set_validated_image MYSQL_IMAGE "$key" "$val" ;;
    --postgres-image)   _init_set_validated_image POSTGRES_IMAGE "$key" "$val" ;;
    --redis-image)      _init_set_validated_image REDIS_IMAGE "$key" "$val" ;;
    --acme-image)       _init_set_validated_image ACME_IMAGE "$key" "$val" ;;
    --phpmyadmin-image) _init_set_validated_image PHPMYADMIN_IMAGE "$key" "$val" ;;
    --npm-registry)
      if [[ -z "$val" || "$val" = "-" ]]; then
        # shellcheck disable=SC2034
        NPM_REGISTRY=""
      else
        val="${val%/}"
        _validate_https_url "$val" || die "无效 --npm-registry: ${val}"
        # shellcheck disable=SC2034
        NPM_REGISTRY="$val"
      fi
      ;;
    --php-ext)
      PHP_EXTENSIONS="$val"
      [[ "$PHP_EXTENSIONS" =~ ^[A-Za-z0-9_][A-Za-z0-9_,-]*$ && "$PHP_EXTENSIONS" != *,-* ]] || die "无效 --php-ext"
      ;;
    --phpmyadmin-bind)
      PHPMYADMIN_BIND="$val"
      _validate_ipv4_addr "$PHPMYADMIN_BIND" || die "无效 --phpmyadmin-bind"
      ;;
    --phpmyadmin-port)
      PHPMYADMIN_PORT="$val"
      _validate_port "$PHPMYADMIN_PORT" || die "无效 --phpmyadmin-port"
      ;;
    --mysql-pwd)                  _init_set_secret_var MYSQL_ROOT_PWD "$key" "$val" ;;
    --postgres-pwd)               _init_set_secret_var POSTGRES_PWD "$key" "$val" ;;
    --redis-pwd|--redis-password) _init_set_secret_var REDIS_PASSWORD "$key" "$val" ;;
    --devops-pwd)                 _init_set_secret_var DEVOPS_PWD "$key" "$val" ;;
    --wheel-pwd)                  _init_set_secret_var WHEEL_PWD "$key" "$val" ;;
    --acme-email)
      ACME_EMAIL="$val"
      [[ "$ACME_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "无效 --acme-email"
      ;;
    --acme-dns-default)
      case "$val" in
        webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent)
          # shellcheck disable=SC2034
          ACME_SSL_DNS_DEFAULT="$val"
          ;;
        *) die "无效 --acme-dns-default: ${val}" ;;
      esac
      ;;
    --ssh-port)
      SSH_PORT="$val"
      _validate_port "$SSH_PORT" || die "无效 --ssh-port: ${SSH_PORT}"
      ;;
    --root-login)
      case "$val" in
        no)
          # shellcheck disable=SC2034
          ROOT_LOGIN="no"
          ;;
        key|prohibit-password)
          # shellcheck disable=SC2034
          ROOT_LOGIN="prohibit-password"
          ;;
        *) die "无效 --root-login: ${val}（no|key）" ;;
      esac
      ;;
    --devops-user)
      DEVOPS_USER="$val"
      _account_valid_login "$DEVOPS_USER" || die "无效 --devops-user"
      ;;
    --wheel-user)
      WHEEL_USER="$val"
      [[ -z "$WHEEL_USER" ]] || _account_valid_login "$WHEEL_USER" || die "无效 --wheel-user"
      ;;
    *)
      return 1
      ;;
  esac
  INIT_SET_FLAGS+=" ${key#--}"
  return 0
}

_init_flag_takes_value() {
  case "$1" in
    --gh-proxy|--docker-mirrors|--alpine-mirror|--php-version|--extra-php-versions|--php-image|--node-version|--node-mirror|--java-image|--java-jdk-image|--maven-image|--gradle-image|--npm-registry|--php-ext|--caddy-image|--nginx-image|--mysql-image|--postgres-image|--redis-image|--acme-image|--phpmyadmin-image|--phpmyadmin-bind|--phpmyadmin-port|--mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password|--devops-pwd|--wheel-pwd|--acme-email|--acme-dns-default|--ssh-port|--root-login|--devops-user|--wheel-user)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

_init_is_secret_flag() {
  case "$1" in
    --mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password|--devops-pwd|--wheel-pwd) return 0 ;;
    *) return 1 ;;
  esac
}

_init_need_flag_value() {
  local flag="$1" argc="$2" next_val="${3:-}"
  _require_opt_val "$flag" "$argc" "$next_val"
  if ! _init_is_secret_flag "$flag" && [[ "$next_val" == --* ]]; then
    die "${flag} 需要参数"
  fi
}

_init_parse_cli_args() {
  INIT_POS_ARGS=()
  local arg key val
  while [[ $# -gt 0 ]]; do
    arg="$1"
    case "$arg" in
      -h|--help)
        INIT_WANT_HELP=1
        shift
        ;;
      -y|--yes)
        # shellcheck disable=SC2034
        YES=1
        shift
        ;;
      --json)
        # shellcheck disable=SC2034
        INIT_JSON=1
        # shellcheck disable=SC2034
        DOCTOR_JSON=1
        export DEPLOY_LOG_QUIET_STDOUT=1
        shift
        ;;
      --fix)
        # shellcheck disable=SC2034
        INIT_FIX=1
        # shellcheck disable=SC2034
        DOCTOR_FIX=1
        shift
        ;;
      --remove)
        # shellcheck disable=SC2034
        INIT_REMOVE=1
        shift
        ;;
      --no-pull)
        # shellcheck disable=SC2034
        LNMP_NO_PULL=1
        shift
        ;;
      --no-apply)
        # shellcheck disable=SC2034
        INIT_NO_APPLY=1
        shift
        ;;
      --*=*)
        key="${arg%%=*}"
        val="${arg#*=}"
        _init_apply_kv_flag "$key" "$val" || die "未知选项: ${arg}"
        shift
        ;;
      --*)
        if _init_flag_takes_value "$arg"; then
          _init_need_flag_value "$arg" "$#" "${2:-}"
          _init_apply_kv_flag "$arg" "$2"
          shift 2
        else
          die "未知选项: ${arg}"
        fi
        ;;
      -*)
        die "未知选项: ${arg}"
        ;;
      *)
        INIT_POS_ARGS+=("$arg")
        shift
        ;;
    esac
  done
}

# ═══════════════════════════════════════════════
#  主函数
# ═══════════════════════════════════════════════
main() {
  if [[ "${1:-}" = "-h" || "${1:-}" = "--help" || "${1:-}" = "help" ]]; then usage; exit 0; fi

  if [[ "${1:-}" = "account" && ( "${2:-}" = "help" || "${2:-}" = "-h" || "${2:-}" = "--help" ) ]]; then
    shift
    cmd_account_cli "$@"
    exit 0
  fi

  INIT_WANT_HELP=0
  local cmd=""
  local -a orig_args=("$@")
  if [[ $# -gt 0 ]]; then
    _init_parse_cli_args "$@"
    cmd="${INIT_POS_ARGS[0]:-}"
    if [[ "$INIT_WANT_HELP" -eq 1 ]]; then
      if [[ "$cmd" = "account" ]]; then
        cmd_account_cli help
      else
        usage
      fi
      exit 0
    fi
  fi

  if ( ! declare -F _init_allows_nonroot_boot >/dev/null 2>&1 || ! _init_allows_nonroot_boot ${orig_args[@]+"${orig_args[@]}"} ) && [[ "$(id -u)" -ne 0 ]]; then
    die "请使用 root 执行"
  fi

  conf_load
  # shellcheck disable=SC2034
  _INIT_CONF_DEVOPS_USER="${DEVOPS_USER:-devops}"
  export -n MYSQL_ROOT_PWD POSTGRES_PWD REDIS_PASSWORD 2>/dev/null || true
  DATA_DIR="${LNMP_DATA_DIR:-${DATA_DIR}}"
  # shellcheck disable=SC2034
  COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
  _init_ensure_logs_dir_perms
  LOG_FILE="${DATA_DIR}/logs/init.log"
  [[ "$(id -u)" -eq 0 ]] && _fix_alinux4_docker_repo

  if [[ -z "$cmd" ]]; then
    interactive_setup
    exit 0
  fi

  # 重放 CLI 参数以覆盖 conf_load 加载的落盘旧值，并剥离首项子命令保留子位置参数
  INIT_SET_FLAGS=""
  _init_parse_cli_args ${orig_args[@]+"${orig_args[@]}"}
  INIT_POS_ARGS=("${INIT_POS_ARGS[@]:1}")

  [[ -z "${ALPINE_MIRROR:-}" || "$ALPINE_MIRROR" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 ALPINE_MIRROR"

  case "$cmd" in
    status)
      show_status
      ;;
    config)
      cmd_init_config ${INIT_POS_ARGS[@]+"${INIT_POS_ARGS[@]}"}
      ;;
    doctor)
      # shellcheck disable=SC2034
      DOCTOR_JSON="${INIT_JSON:-0}"
      # shellcheck disable=SC2034
      DOCTOR_FIX="${INIT_FIX:-0}"
      run_init_doctor
      ;;
    link)
      local link_mode="install"
      if [[ "${INIT_REMOVE:-0}" = "1" || "${INIT_POS_ARGS[0]:-}" = "remove" ]]; then
        link_mode="remove"
      elif [[ -n "${INIT_POS_ARGS[0]:-}" && "${INIT_POS_ARGS[0]}" != "install" ]]; then
        die "未知 link 参数: ${INIT_POS_ARGS[0]}（用法: $0 link [--remove]）"
      fi
      lnmp_install_cli_links "${SCRIPT_DIR}" "$link_mode" || die "全局命令软链操作失败 (${link_mode})"
      ;;
    install)
      if [[ ${#INIT_POS_ARGS[@]} -eq 0 || -z "${INIT_POS_ARGS[0]:-}" ]]; then
        usage
        die "请指定要安装的组件"
      fi
      if declare -F install_components_dispatch >/dev/null 2>&1; then
        install_components_dispatch "${INIT_POS_ARGS[@]}"
      else
        local target="${INIT_POS_ARGS[0]}"
        case "$target" in
          bbr)      install_bbr ;;
          firewall) install_firewall ;;
          docker)   install_docker ;;
          zsh)      install_zsh ;;
          ssh)      install_ssh ;;
          lnmp)     [[ -n "${LNMP_SERVICES:-}" ]] || LNMP_SERVICES="php"; install_lnmp ;;
          nginx|caddy)
            _php_service_deployed && die "已部署 php（FrankenPHP 内含 Caddy），与独立 caddy 容器冲突；如需切换请先执行 uninstall php"
            _lnmp_service_remove "php"; _append_service "caddy"; install_lnmp "caddy" ;;
          php)      _append_service "php"; install_lnmp "php" ;;
          mysql)    [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "安装 MySQL 需要 --mysql-pwd="; _append_service "mysql"; install_lnmp "mysql" ;;
          postgres) [[ -n "${POSTGRES_PWD:-}" ]] || die "安装 PostgreSQL 需要 --postgres-pwd="; _append_service "postgres"; install_lnmp "postgres" ;;
          redis)    [[ -n "${REDIS_PASSWORD:-}" ]] || die "安装 Redis 需要 --redis-pwd="; _append_service "redis"; install_lnmp "redis" ;;
          acme)     _append_service "acme"; install_lnmp "acme" ;;
          phpmyadmin) _append_service "phpmyadmin"; install_lnmp "phpmyadmin" ;;
          node)     install_node ;;
          pm2)      install_pm2 ;;
          java)     install_java ;;
          wheel)    setup_wheel_user ;;
          cyber)    setup_cyber_users ;;
          devops)   setup_devops_user ;;
          saferm)   install_saferm ;;
          watchdog) install_watchdog ;;
          *)        die "未知组件: $target" ;;
        esac
        conf_save
      fi
      ;;
    update)
      local u_target="${INIT_POS_ARGS[0]:-}" sub="${INIT_POS_ARGS[1]:-}"
      [[ -z "$u_target" ]] && { usage; die "请指定 update 目标: lnmp | java"; }
      case "$u_target" in
        lnmp)
          if [[ -n "$sub" ]]; then
            update_lnmp "$sub"
          else
            update_lnmp
          fi
          ;;
        java)
          install_java update
          conf_save
          ;;
        *) die "未知 update 目标: $u_target（仅支持 lnmp | java）" ;;
      esac
      ;;
    uninstall)
      local target="${INIT_POS_ARGS[0]:-}"
      if [[ -z "$target" ]]; then usage; die "请指定要卸载的组件"; fi

      case "$target" in
        bbr)      uninstall_bbr ;;
        firewall) uninstall_firewall ;;
        docker)   uninstall_docker ;;
        zsh)      uninstall_zsh ;;
        ssh)      uninstall_ssh ;;
        lnmp)     uninstall_lnmp "all" ;;
        nginx|caddy) uninstall_lnmp "caddy" ;;
        php)      uninstall_lnmp "php" ;;
        php-*)    uninstall_lnmp "$target" ;;
        mysql)    uninstall_lnmp "mysql" ;;
        postgres) uninstall_lnmp "postgres" ;;
        redis)    uninstall_lnmp "redis" ;;
        acme)     uninstall_lnmp "acme" ;;
        phpmyadmin) uninstall_lnmp "phpmyadmin" ;;
        node)     uninstall_node ;;
        pm2)      uninstall_pm2 ;;
        java)     uninstall_java ;;
        saferm)   uninstall_saferm ;;
        watchdog) uninstall_watchdog ;;
        wheel)    uninstall_wheel ;;
        cyber)    uninstall_cyber ;;
        devops)   uninstall_devops ;;
        *)        die "未知组件: $target" ;;
      esac
      conf_save
      ;;
    account)
      cmd_account_cli ${INIT_POS_ARGS[@]+"${INIT_POS_ARGS[@]}"}
      ;;
    watchdog)
      watchdog_cmd "${INIT_POS_ARGS[0]:-status}" "${INIT_POS_ARGS[1]:-30m}"
      ;;
    *)
      usage
      die "未知命令: $cmd"
      ;;
  esac
}

main "$@"
