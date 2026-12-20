#!/bin/bash
set -euo pipefail

VERSION="2.0.0"
CONF_FILE="/etc/lnmp-env.conf"
DATA_DIR="${LNMP_DATA_DIR:-/data/docker-lnmp}"
COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
CYBERSEC_MARKER="/etc/cybersecurity-init.done"

# 出厂默认（/etc/lnmp-env.conf 与 CLI 会覆盖；NPM_REGISTRY 空 = 官方）
FNM_NODE_DIST_MIRROR_DEFAULT="https://npmmirror.com/mirrors/node"
NPM_REGISTRY_DEFAULT="https://registry.npmmirror.com"
JAVA_IMAGE_DEFAULT="eclipse-temurin:21.0.6_7-jre"
JAVA_JDK_IMAGE_DEFAULT="eclipse-temurin:21.0.6_7-jdk"
MAVEN_IMAGE_DEFAULT="maven:3.9.11-eclipse-temurin-21"
GRADLE_IMAGE_DEFAULT="gradle:8.14.3-jdk21"

if [[ "${1:-}" != "-h" && "${1:-}" != "--help" && "$(id -u)" -ne 0 ]]; then
  echo "✗ 请使用 root 执行" >&2
  exit 1
fi

if [[ "${1:-}" != "-h" && "${1:-}" != "--help" ]]; then
  mkdir -p "${DATA_DIR}/logs" 2>/dev/null || true
  LOG_FILE="${DATA_DIR}/logs/init.log"
  chmod 700 "${DATA_DIR}/logs" 2>/dev/null || true
  # stdout/stderr 进 tee 时变为管道，菜单与 read -p 易不刷到终端；同时写 log 与 /dev/tty
  if [[ -e /dev/tty ]] && [[ -w /dev/tty ]]; then
    if command -v stdbuf &>/dev/null; then
      exec > >(stdbuf -oL tee -a "$LOG_FILE" >/dev/tty) 2>&1
    else
      exec > >(tee -a "$LOG_FILE" >/dev/tty) 2>&1
    fi
  else
    exec > >(tee -a "$LOG_FILE") 2>&1
  fi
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
      --mysql-pwd=*|--postgres-pwd=*|--redis-pwd=*|--redis-password=*)
        key="${tok%%=*}"
        out+="${key}=*** "
        ;;
      --mysql-pwd|--postgres-pwd|--redis-pwd|--redis-password)
        out+="${tok} "
        skip_next=1
        ;;
      *) out+="${tok} " ;;
    esac
  done
  printf '%s' "${out% }"
}
if [[ "${1:-}" != "-h" && "${1:-}" != "--help" ]]; then
  echo "===== $(date '+%Y-%m-%d %H:%M:%S') START $0 $(_redact_boot_args "$@") pid=$$ ====="
  chmod 600 "$LOG_FILE" 2>/dev/null || true
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
_source_lib lib/init/lnmp.sh
_source_lib lib/init/node.sh
_source_lib lib/init/pm2.sh
_source_lib lib/init/java.sh
_source_lib lib/init/status.sh
_source_lib lib/init/interactive.sh
_source_lib lib/init/saferm.sh

# ═══════════════════════════════════════════════
#  CLI 用法
# ═══════════════════════════════════════════════
usage() {
  cat <<EOF
用法: $0 [命令] [选项]

命令:
  (无参数)              交互模式
  status                查看当前状态
  install <组件>        安装指定组件
  uninstall <组件>      卸载指定组件
  update lnmp [组件]    拉取镜像并重建容器；省略组件则全部；组件: caddy|php|mysql|postgres|redis|acme|phpmyadmin
  account [子命令]      账户/组/AllowUsers（见 account help）

组件:
  bbr         TCP BBR 加速
  firewall    Firewalld 防火墙
  docker      Docker 引擎
  zsh         Oh-My-Zsh
  ssh         SSH 安全策略
  lnmp        LNMP 全部容器
  nginx       兼容别名，转 caddy（无 php 时）或忽略（php 已含 Caddy）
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

安装选项:
  --gh-proxy=URL          GitHub 代理
  --docker-mirrors=URL,.. Docker 镜像源（逗号分隔）
  --alpine-mirror=HOST    PHP 系统源主机名（Debian/Alpine，如 mirrors.cloud.aliyuncs.com）
  --node-version=VER     Node.js 主版本（fnm，默认 22）
  --node-mirror=URL      Node 二进制镜像 [${FNM_NODE_DIST_MIRROR_DEFAULT}]
  --npm-registry=URL     npm registry [${NPM_REGISTRY_DEFAULT}；空或 - = 官方]
  --java-image=IMG       Spring 运行镜像 [${JAVA_IMAGE_DEFAULT}]
  --java-jdk-image=IMG   Spring 构建 JDK 镜像 [${JAVA_JDK_IMAGE_DEFAULT}]
  --maven-image=IMG      无 mvnw 时的 Maven 镜像 [${MAVEN_IMAGE_DEFAULT}]
  --gradle-image=IMG     无 gradlew 时的 Gradle 镜像 [${GRADLE_IMAGE_DEFAULT}]
  --php-version=VER       PHP 主版本，对应 dunglas/frankenphp:1.14.2-phpVER（8.2–8.5）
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
  --redis-pwd=PWD         Redis 密码
  --acme-email=EMAIL      ACME 邮箱
  --ssh-port=PORT         SSH 端口
  --root-login=no|key     SSH root 策略
  --devops-user=NAME      Devops 用户名
  --wheel-user=NAME       Wheel 管理员用户名

示例:
  $0                                    # 交互模式
  $0 status                             # 查看状态
  $0 install docker --docker-mirrors=https://docker.m.daocloud.io
  $0 install node --node-version=22
  $0 install node --npm-registry=-
  $0 install pm2
  $0 install java
  $0 install java --java-image=eclipse-temurin:21.0.6_7-jre
  # PM2 网关栈（无 php）：caddy 反代 + 宿主机 PM2；postgres/redis 按需另装
  $0 install docker --docker-mirrors=https://docker.m.daocloud.io
  $0 install devops
  $0 install caddy --acme-email=a@b.com
  $0 install pm2 --node-version=20
  $0 install lnmp --php-version=8.3 --mysql-pwd=secret --postgres-pwd=secret --acme-email=a@b.com
  $0 install postgres --postgres-image=postgres:16.6-alpine --postgres-pwd=secret
  $0 update lnmp
  $0 update lnmp php
  $0 install ssh --ssh-port=2222 --root-login=no
  $0 uninstall redis
  $0 account list
  $0 account resync-allow
EOF
}

# ═══════════════════════════════════════════════
#  主函数
# ═══════════════════════════════════════════════
main() {
  local cmd="${1:-}"
  if [[ "$cmd" = "-h" || "$cmd" = "--help" ]]; then usage; exit 0; fi

  if [[ "$(id -u)" -ne 0 ]]; then die "请使用 root 执行"; fi

  conf_load
  export -n MYSQL_ROOT_PWD POSTGRES_PWD REDIS_PASSWORD 2>/dev/null || true
  DATA_DIR="${LNMP_DATA_DIR:-${DATA_DIR}}"
  COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
  mkdir -p "${DATA_DIR}/logs" 2>/dev/null || true
  chmod 700 "${DATA_DIR}/logs" 2>/dev/null || true
  LOG_FILE="${DATA_DIR}/logs/init.log"
  _fix_alinux4_docker_repo

  if [[ -z "$cmd" ]]; then
    interactive_setup
    exit 0
  fi

  shift

  for arg in "$@"; do
    case "$arg" in
      --gh-proxy=*)
        GH_PROXY="${arg#*=}"
        [[ -z "$GH_PROXY" ]] || _validate_https_url "$GH_PROXY" || die "无效 --gh-proxy"
        ;;
      --docker-mirrors=*)
        DOCKER_MIRRORS_STR="${arg#*=}"
        local _mirror_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+(,https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+)*$'
        [[ "$DOCKER_MIRRORS_STR" =~ $_mirror_re ]] || die "无效 --docker-mirrors"
        ;;
      --alpine-mirror=*)
        ALPINE_MIRROR="${arg#*=}"
        [[ -z "$ALPINE_MIRROR" || "$ALPINE_MIRROR" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 --alpine-mirror"
        ;;
      --php-version=*)
        PHP_VERSION="${arg#*=}"
        _validate_php_version "$PHP_VERSION" || die "无效 --php-version: ${PHP_VERSION}（仅 8.2–8.5）"
        ;;
      --node-version=*)
        NODE_VERSION="${arg#*=}"
        [[ "$NODE_VERSION" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "无效 --node-version: ${NODE_VERSION}"
        ;;
      --node-mirror=*)
        FNM_NODE_DIST_MIRROR="${arg#*=}"
        local _node_mirror_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%[-]+$'
        [[ "$FNM_NODE_DIST_MIRROR" =~ $_node_mirror_re ]] || die "无效 --node-mirror"
        ;;
      --java-image=*)
        JAVA_IMAGE="${arg#*=}"
        _validate_image_ref "$JAVA_IMAGE" || die "无效 --java-image"
        ;;
      --java-jdk-image=*)
        JAVA_JDK_IMAGE="${arg#*=}"
        _validate_image_ref "$JAVA_JDK_IMAGE" || die "无效 --java-jdk-image"
        ;;
      --maven-image=*)
        MAVEN_IMAGE="${arg#*=}"
        _validate_image_ref "$MAVEN_IMAGE" || die "无效 --maven-image"
        ;;
      --gradle-image=*)
        GRADLE_IMAGE="${arg#*=}"
        _validate_image_ref "$GRADLE_IMAGE" || die "无效 --gradle-image"
        ;;
      --npm-registry=*)
        local _npm_reg="${arg#*=}"
        [[ "$_npm_reg" = "-" ]] && NPM_REGISTRY="" || NPM_REGISTRY="${_npm_reg%/}"
        ;;
      --php-ext=*)
        PHP_EXTENSIONS="${arg#*=}"
        [[ "$PHP_EXTENSIONS" =~ ^[A-Za-z0-9_,]+$ ]] || die "无效 --php-ext"
        ;;
      --caddy-image=*)
        CADDY_IMAGE="${arg#*=}"
        _validate_image_ref "$CADDY_IMAGE" || die "无效 --caddy-image"
        ;;
      --nginx-image=*)
        CADDY_IMAGE="${arg#*=}"
        _validate_image_ref "$CADDY_IMAGE" || die "无效 --nginx-image"
        ;;
      --mysql-image=*)
        MYSQL_IMAGE="${arg#*=}"
        _validate_image_ref "$MYSQL_IMAGE" || die "无效 --mysql-image"
        ;;
      --postgres-image=*)
        POSTGRES_IMAGE="${arg#*=}"
        _validate_image_ref "$POSTGRES_IMAGE" || die "无效 --postgres-image"
        ;;
      --redis-image=*)
        REDIS_IMAGE="${arg#*=}"
        _validate_image_ref "$REDIS_IMAGE" || die "无效 --redis-image"
        ;;
      --acme-image=*)
        ACME_IMAGE="${arg#*=}"
        _validate_image_ref "$ACME_IMAGE" || die "无效 --acme-image"
        ;;
      --phpmyadmin-image=*)
        PHPMYADMIN_IMAGE="${arg#*=}"
        _validate_image_ref "$PHPMYADMIN_IMAGE" || die "无效 --phpmyadmin-image"
        ;;
      --phpmyadmin-bind=*)
        PHPMYADMIN_BIND="${arg#*=}"
        [[ "$PHPMYADMIN_BIND" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "无效 --phpmyadmin-bind"
        ;;
      --phpmyadmin-port=*)
        PHPMYADMIN_PORT="${arg#*=}"
        _validate_port "$PHPMYADMIN_PORT" || die "无效 --phpmyadmin-port"
        ;;
      --mysql-pwd=*)      MYSQL_ROOT_PWD="${arg#*=}" ;;
      --postgres-pwd=*)   POSTGRES_PWD="${arg#*=}" ;;
      --acme-email=*)
        ACME_EMAIL="${arg#*=}"
        [[ "$ACME_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "无效 --acme-email"
        ;;
      --ssh-port=*)
        SSH_PORT="${arg#*=}"
        [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || die "无效 --ssh-port: ${SSH_PORT}"
        ;;
      --root-login=*)
        local v="${arg#*=}"
        case "$v" in
          no) ROOT_LOGIN="no" ;;
          key) ROOT_LOGIN="prohibit-password" ;;
          *) die "无效 --root-login: ${v}（no|key）" ;;
        esac
        ;;
      --devops-user=*)
        DEVOPS_USER="${arg#*=}"
        [[ "$DEVOPS_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 --devops-user"
        ;;
      --wheel-user=*)
        WHEEL_USER="${arg#*=}"
        [[ -z "$WHEEL_USER" || "$WHEEL_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$ ]] || die "无效 --wheel-user"
        ;;
      --redis-pwd=*)      REDIS_PASSWORD="${arg#*=}" ;;
      -*) die "未知选项: ${arg}" ;;
    esac
  done

  [[ -z "${ALPINE_MIRROR:-}" || "$ALPINE_MIRROR" =~ ^[A-Za-z0-9.-]+$ ]] || die "无效 ALPINE_MIRROR"

  case "$cmd" in
    status)
      show_status
      ;;
    install)
      local target=""
      for arg in "$@"; do
        [[ "$arg" == -* ]] && continue
        target="$arg"
        break
      done
      if [[ -z "$target" ]]; then usage; die "请指定要安装的组件"; fi

      case "$target" in
        bbr)      install_bbr ;;
        firewall) install_firewall ;;
        docker)   install_docker ;;
        zsh)      install_zsh ;;
        ssh)      install_ssh ;;
        lnmp)
          if [[ ",${LNMP_SERVICES}," = *",mysql,"* ]]; then
            [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "安装 LNMP/MySQL 需要 --mysql-pwd="
          fi
          if [[ ",${LNMP_SERVICES}," = *",postgres,"* ]]; then
            [[ -n "${POSTGRES_PWD:-}" ]] || die "安装 PostgreSQL 需要 --postgres-pwd="
          fi
          if [[ ",${LNMP_SERVICES}," = *",redis,"* ]]; then
            [[ -n "${REDIS_PASSWORD:-}" ]] || die "安装 Redis 需要 --redis-pwd="
          fi
          install_lnmp
          ;;
        nginx|caddy)
          if has_service "php"; then
            info "php（FrankenPHP）已含 Caddy"
            LNMP_SERVICES="${LNMP_SERVICES},php"
            install_lnmp "php"
          else
            LNMP_SERVICES="${LNMP_SERVICES},caddy"
            install_lnmp "caddy"
          fi
          ;;
        php)      LNMP_SERVICES="${LNMP_SERVICES},php";   install_lnmp "php" ;;
        mysql)
          [[ -n "${MYSQL_ROOT_PWD:-}" ]] || die "安装 MySQL 需要 --mysql-pwd="
          LNMP_SERVICES="${LNMP_SERVICES},mysql";  install_lnmp "mysql"
          ;;
        postgres)
          [[ -n "${POSTGRES_PWD:-}" ]] || die "安装 PostgreSQL 需要 --postgres-pwd="
          LNMP_SERVICES="${LNMP_SERVICES},postgres"; install_lnmp "postgres"
          ;;
        redis)
          [[ -n "${REDIS_PASSWORD:-}" ]] || die "安装 Redis 需要 --redis-pwd="
          LNMP_SERVICES="${LNMP_SERVICES},redis";  install_lnmp "redis"
          ;;
        acme)     LNMP_SERVICES="${LNMP_SERVICES},acme";   install_lnmp "acme" ;;
        phpmyadmin) LNMP_SERVICES="${LNMP_SERVICES},phpmyadmin"; install_lnmp "phpmyadmin" ;;
        node)     install_node ;;
        pm2)      install_pm2 ;;
        java)     install_java ;;
        wheel)    setup_wheel_user ;;
        cyber)    setup_cyber_users ;;
        devops)   setup_devops_user ;;
        saferm)   install_saferm ;;
        *)        die "未知组件: $target" ;;
      esac
      conf_save
      ;;
    update)
      local u_target="" sub=""
      for arg in "$@"; do
        [[ "$arg" == -* ]] && continue
        if [[ -z "$u_target" ]]; then u_target="$arg"; else sub="$arg"; break; fi
      done
      [[ -z "$u_target" ]] && { usage; die "请指定 update 目标: lnmp"; }
      case "$u_target" in
        lnmp)
          if [[ -n "$sub" ]]; then
            update_lnmp "$sub"
          else
            update_lnmp
          fi
          ;;
        *) die "未知 update 目标: $u_target（仅支持 lnmp）" ;;
      esac
      ;;
    uninstall)
      local target=""
      for arg in "$@"; do
        [[ "$arg" == -* ]] && continue
        target="$arg"
        break
      done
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
        wheel)    uninstall_wheel ;;
        cyber)    uninstall_cyber ;;
        devops)   uninstall_devops ;;
        *)        die "未知组件: $target" ;;
      esac
      conf_save
      ;;
    account)
      cmd_account_cli "$@"
      ;;
    *)
      usage
      die "未知命令: $cmd"
      ;;
  esac
}

main "$@"
