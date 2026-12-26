#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# shellcheck disable=SC1091
. "${ROOT}/lib/common.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/detect.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/docker.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/java.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/lnmp.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/node.sh"
# shellcheck disable=SC1091
. "${ROOT}/lib/init/pm2.sh"

fail=0
assert_ok() {
  local msg="$1"
  shift
  if "$@"; then
    return 0
  fi
  echo "FAIL: ${msg}" >&2
  fail=1
}

assert_fail() {
  local msg="$1"
  shift
  if "$@"; then
    echo "FAIL: ${msg}" >&2
    fail=1
  fi
}

assert_eq() {
  local msg="$1" got="$2" want="$3"
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: ${msg} (got '${got}', want '${want}')" >&2
    fail=1
  fi
}

file_mode() {
  local m
  m="$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Mp%Lp' "$1")"
  m="${m#0}"
  printf '%s' "${m:-0}"
}

assert_mode_any() {
  local msg="$1" got="$2" w1="$3" w2="${4:-}"
  if [[ "$got" = "$w1" || ( -n "$w2" && "$got" = "$w2" ) ]]; then
    return 0
  fi
  echo "FAIL: ${msg} (got '${got}', want '${w1}'${w2:+ or '${w2}'})" >&2
  fail=1
}

# ═══════════════════════════════════════════════
# 1. scripts/lnmp-docker 参数走私、提权与白名单测试
# ═══════════════════════════════════════════════
MOCK_DATA="${TMP_ROOT}/data/docker-lnmp"
MOCK_CONF="${TMP_ROOT}/lnmp-env.conf"
mkdir -p "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/logs" \
  "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/storage" \
  "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/uploads" \
  "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/data" \
  "${MOCK_DATA}/cache/home" "${MOCK_DATA}/cache/maven" "${MOCK_DATA}/cache/gradle" \
  "${MOCK_DATA}/nginx/conf.d"
printf 'SERVER_PORT=8080\n' > "${MOCK_DATA}/nginx/conf.d/api.example.com.spring-env"
cat > "$MOCK_CONF" <<EOF
LNMP_DATA_DIR=${MOCK_DATA}
DEVOPS_USER=devops
JAVA_IMAGE=eclipse-temurin:21.0.6_7-jre
JAVA_JDK_IMAGE=eclipse-temurin:21.0.6_7-jdk
MAVEN_IMAGE=maven:3.9.11-eclipse-temurin-21
GRADLE_IMAGE=gradle:8.14.3-jdk21
EOF

run_lnmp_docker_check() {
  LNMP_CONF_FILE="$MOCK_CONF" \
    LNMP_DOCKER_TEST_UID=1001 \
    LNMP_DOCKER_TEST_GID=1001 \
    bash "${ROOT}/scripts/lnmp-docker" --check "$@" >/dev/null 2>&1
}

# P0-13: 拦截未知短选项 -l / 未知长选项参数走私 --privileged
assert_fail "reject -l flag smuggling with --privileged" \
  run_lnmp_docker_check run -l eclipse-temurin:21.0.6_7-jre --privileged -v /:/host --name lnmp-x ubuntu sh
assert_fail "reject exec --detach-keys flag smuggling" \
  run_lnmp_docker_check exec --detach-keys lnmp-php --privileged evil-ctr sh
assert_fail "reject unknown --add-host option on run" \
  run_lnmp_docker_check run --name lnmp-spring-x --add-host=foo:1.2.3.4 eclipse-temurin:21.0.6_7-jre
assert_fail "reject arbitrary non-lnmp --label" \
  run_lnmp_docker_check run --name lnmp-spring-x --label evil=1 eclipse-temurin:21.0.6_7-jre

# P0-13: 拦截 -u 0 / -u root / 0:* 提权
assert_fail "reject exec -u root" \
  run_lnmp_docker_check exec -u root lnmp-php id
assert_fail "reject exec -u 0" \
  run_lnmp_docker_check exec -u 0 lnmp-php id
assert_fail "reject exec -u 0:0" \
  run_lnmp_docker_check exec -u 0:0 lnmp-php id
assert_fail "reject exec -u 0:33" \
  run_lnmp_docker_check exec -u 0:33 lnmp-php id
assert_fail "reject run --user=root" \
  run_lnmp_docker_check run --name lnmp-spring-x --user=root eclipse-temurin:21.0.6_7-jre
assert_fail "reject run --user=0" \
  run_lnmp_docker_check run --name lnmp-spring-x --user=0 eclipse-temurin:21.0.6_7-jre
assert_fail "reject clustered -itu0" \
  run_lnmp_docker_check exec -itu0 lnmp-php id

# P0-13: 拦截双 --name 绕过与镜像后伪 --name
assert_fail "reject duplicate --name second invalid" \
  run_lnmp_docker_check run --name lnmp-spring-ok --name evil-container eclipse-temurin:21.0.6_7-jre
assert_fail "reject duplicate --name first invalid" \
  run_lnmp_docker_check run --name evil-container --name lnmp-spring-ok eclipse-temurin:21.0.6_7-jre
assert_fail "reject --name placed after image operand" \
  run_lnmp_docker_check run eclipse-temurin:21.0.6_7-jre --name lnmp-spring-ok

# 拦截多容器位置参数越界与宿主机挂载越界
assert_fail "reject multi-container inspect with non-lnmp target" \
  run_lnmp_docker_check inspect lnmp-php other-secret-container
assert_fail "reject multi-container rm with non-lnmp target" \
  run_lnmp_docker_check rm -f lnmp-spring-ok other-container
assert_fail "reject mount outside LNMP_DATA_DIR" \
  run_lnmp_docker_check run --name lnmp-spring-x -v /tmp:/work eclipse-temurin:21.0.6_7-jre
# P2-4: 非 root run 仅允许挂载 ${DATA_DIR}/www/* 与 ${DATA_DIR}/cache/*
mkdir -p "${MOCK_DATA}/ssl/api.example.com" "${MOCK_DATA}/mysql" "${MOCK_DATA}/redis"
printf 'MYSQL_ROOT_PASSWORD=x\n' > "${MOCK_DATA}/compose.env"
ln -sfn "${MOCK_DATA}/ssl" "${MOCK_DATA}/www/api.example.com/ssl-link"
assert_fail "P2-4 reject run mount of DATA_DIR/ssl" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}/ssl:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run mount of DATA_DIR/compose.env" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}/compose.env:/work/x.env:ro" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run mount of DATA_DIR root" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run mount of DATA_DIR/mysql (clustered -v)" \
  run_lnmp_docker_check run --name lnmp-spring-x "-dv${MOCK_DATA}/mysql:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run mount of DATA_DIR/nginx via --volume=" \
  run_lnmp_docker_check run --name lnmp-spring-x "--volume=${MOCK_DATA}/nginx/conf.d:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run mount of bare DATA_DIR/www root" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}/www:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject www symlink escaping to DATA_DIR/ssl" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}/www/api.example.com/ssl-link:/work" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject --mount even for www source" \
  run_lnmp_docker_check run --name lnmp-spring-x --mount "type=bind,src=${MOCK_DATA}/www/api.example.com,dst=/work" eclipse-temurin:21.0.6_7-jre
assert_ok "P2-4 allow run mount of DATA_DIR/www/<site>" \
  run_lnmp_docker_check run --name lnmp-spring-x -v "${MOCK_DATA}/www/api.example.com:/work:ro" eclipse-temurin:21.0.6_7-jre
assert_ok "P2-4 allow run mount of DATA_DIR/cache/<sub>" \
  run_lnmp_docker_check run --name lnmp-spring-x "--volume=${MOCK_DATA}/cache/maven:/cache/maven" eclipse-temurin:21.0.6_7-jre
# P2-4: --env-file 仅允许 ${DATA_DIR}/nginx/conf.d/*.spring-env
printf 'X=1\n' > "${MOCK_DATA}/nginx/conf.d/api.example.com.webhook"
assert_fail "P2-4 reject run --env-file compose.env" \
  run_lnmp_docker_check run --name lnmp-spring-x --env-file "${MOCK_DATA}/compose.env" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject run --env-file=*.webhook" \
  run_lnmp_docker_check run --name lnmp-spring-x "--env-file=${MOCK_DATA}/nginx/conf.d/api.example.com.webhook" eclipse-temurin:21.0.6_7-jre
assert_fail "P2-4 reject exec --env-file compose.env" \
  run_lnmp_docker_check exec --env-file "${MOCK_DATA}/compose.env" lnmp-php env
assert_ok "P2-4 allow run --env-file *.spring-env" \
  run_lnmp_docker_check run --name lnmp-spring-x "--env-file=${MOCK_DATA}/nginx/conf.d/api.example.com.spring-env" eclipse-temurin:21.0.6_7-jre
assert_fail "reject container: network namespace sharing" \
  run_lnmp_docker_check run --name lnmp-spring-x --network=container:lnmp-mysql eclipse-temurin:21.0.6_7-jre

# 合法 Spring 运行、构建、数据库与站点运维命令必须全部放行
assert_ok "allow legitimate Spring runtime docker run" \
  run_lnmp_docker_check run -d \
    --name lnmp-spring-api_dot_example_dot_com \
    --restart unless-stopped \
    --network docker-lnmp_lnmp-net \
    --label "lnmp.site=api.example.com" \
    --label "lnmp.role=spring" \
    --env-file "${MOCK_DATA}/nginx/conf.d/api.example.com.spring-env" \
    --user 1001:1001 \
    --entrypoint java \
    -v "${MOCK_DATA}/www/api.example.com:/app" \
    -v "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/logs:/app/logs" \
    -v "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/storage:/app/storage" \
    -v "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/uploads:/app/uploads" \
    -v "${MOCK_DATA}/www/api.example.com/.lnmp-spring-data/data:/data" \
    -w /app \
    eclipse-temurin:21.0.6_7-jre \
    -Xmx512m -jar /app/target/demo.jar

assert_ok "allow legitimate Spring Maven build docker run" \
  run_lnmp_docker_check run --rm \
    --name lnmp-spring-build-api_example_com \
    --user 1001:1001 \
    --entrypoint /bin/sh \
    -e HOME=/cache/home \
    -e GRADLE_USER_HOME=/cache/gradle/home \
    -v "${MOCK_DATA}/cache/home:/cache/home" \
    -v "${MOCK_DATA}/cache/maven:/cache/maven" \
    -v "${MOCK_DATA}/cache/gradle:/cache/gradle" \
    -v "${MOCK_DATA}/www/api.example.com:/work" \
    -w /work \
    eclipse-temurin:21.0.6_7-jdk \
    -c "./mvnw -B -s /cache/maven/settings.xml clean package -DskipTests"

assert_ok "allow inspect with trailing --format" \
  run_lnmp_docker_check inspect lnmp-php --format '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}'

acme_tmp="$(mktemp /tmp/lnmp-acme-dns.XXXXXX)"
printf 'CF_Token=abc\n' > "$acme_tmp"
assert_ok "allow acme exec with /tmp/lnmp-acme-dns.* env-file" \
  run_lnmp_docker_check exec --env-file "$acme_tmp" lnmp-acme acme.sh --issue -d api.example.com
assert_ok "allow acme --install-cert with --reloadcmd true" \
  run_lnmp_docker_check exec lnmp-acme acme.sh --install-cert -d api.example.com --reloadcmd true
assert_fail "reject non-acme.sh command on lnmp-acme" \
  run_lnmp_docker_check exec lnmp-acme sh -c 'id'
assert_fail "reject arbitrary --reloadcmd shell hook on lnmp-acme" \
  run_lnmp_docker_check exec lnmp-acme acme.sh --install-cert -d api.example.com --reloadcmd 'cp /bin/sh /www/suid'
assert_fail "reject --post-hook shell command on lnmp-acme" \
  run_lnmp_docker_check exec lnmp-acme acme.sh --issue -d api.example.com --post-hook 'id'
rm -f "$acme_tmp"

run_lnmp_docker_argv() {
  LNMP_CONF_FILE="$MOCK_CONF" \
    LNMP_DOCKER_TEST_UID=1001 \
    LNMP_DOCKER_TEST_GID=1001 \
    bash "${ROOT}/scripts/lnmp-docker" --dry-run-argv "$@" | tr '\n' ' '
}

mysql_exec_argv="$(run_lnmp_docker_argv exec lnmp-mysql cat /proc/1/environ)"
assert_eq "exec without -u forces non-root --user 1001:1001 on lnmp-mysql" \
  "$mysql_exec_argv" "exec --user 1001:1001 lnmp-mysql cat /proc/1/environ "

caddy_sh_argv="$(run_lnmp_docker_argv exec lnmp-caddy sh -c id)"
assert_eq "exec without -u forces non-root --user 1001:1001 on lnmp-caddy arbitrary command" \
  "$caddy_sh_argv" "exec --user 1001:1001 lnmp-caddy sh -c id "

caddy_env_reload_argv="$(run_lnmp_docker_argv exec -e LD_PRELOAD=/evil.so lnmp-caddy /usr/bin/caddy reload --config /etc/caddy/Caddyfile)"
assert_eq "exec with -e on lnmp-caddy still forces non-root --user 1001:1001" \
  "$caddy_env_reload_argv" "exec --user 1001:1001 -e LD_PRELOAD=/evil.so lnmp-caddy /usr/bin/caddy reload --config /etc/caddy/Caddyfile "

caddy_admin_argv="$(run_lnmp_docker_argv exec lnmp-caddy /usr/bin/caddy reload --config /etc/caddy/Caddyfile)"
assert_eq "exact lnmp-caddy reload --config /etc/caddy/Caddyfile preserves container user" \
  "$caddy_admin_argv" "exec lnmp-caddy /usr/bin/caddy reload --config /etc/caddy/Caddyfile "

php_validate_argv="$(run_lnmp_docker_argv exec lnmp-php /usr/local/bin/frankenphp validate --config /etc/caddy/Caddyfile)"
assert_eq "exact lnmp-php frankenphp validate --config /etc/caddy/Caddyfile preserves 33:33 container user" \
  "$php_validate_argv" "exec lnmp-php /usr/local/bin/frankenphp validate --config /etc/caddy/Caddyfile "

php_reload_argv="$(run_lnmp_docker_argv exec lnmp-php /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile)"
assert_eq "exact lnmp-php frankenphp reload --config /etc/caddy/Caddyfile preserves 33:33 container user" \
  "$php_reload_argv" "exec lnmp-php /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile "

php82_reload_argv="$(run_lnmp_docker_argv exec lnmp-php82 /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile)"
assert_eq "exact lnmp-php82 frankenphp reload --config /etc/caddy/Caddyfile preserves 33:33 container user" \
  "$php82_reload_argv" "exec lnmp-php82 /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile "

php_cli_argv="$(run_lnmp_docker_argv exec lnmp-php php -v)"
assert_eq "lnmp-php php -v still forces non-root --user 1001:1001" \
  "$php_cli_argv" "exec --user 1001:1001 lnmp-php php -v "

php_env_reload_argv="$(run_lnmp_docker_argv exec -e LD_PRELOAD=/evil.so lnmp-php /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile)"
assert_eq "exec with -e on lnmp-php reload still forces non-root --user 1001:1001" \
  "$php_env_reload_argv" "exec --user 1001:1001 -e LD_PRELOAD=/evil.so lnmp-php /usr/local/bin/frankenphp reload --config /etc/caddy/Caddyfile "

php82_workdir_validate_argv="$(run_lnmp_docker_argv exec -w /tmp lnmp-php82 /usr/local/bin/frankenphp validate --config /etc/caddy/Caddyfile)"
assert_eq "exec with -w on lnmp-php82 validate still forces non-root --user 1001:1001" \
  "$php82_workdir_validate_argv" "exec --user 1001:1001 -w /tmp lnmp-php82 /usr/local/bin/frankenphp validate --config /etc/caddy/Caddyfile "

# ═══════════════════════════════════════════════
# 2. scripts/lnmp-horizon 提权拦截与配置归一化测试
# ═══════════════════════════════════════════════
run_lnmp_horizon_check() {
  local dom="$1" body="$2"
  printf '%s\n' "$body" | LNMP_CONF_FILE="$MOCK_CONF" \
    LNMP_HORIZON_TEST_UID=1001 \
    LNMP_HORIZON_TEST_GID=1001 \
    bash "${ROOT}/scripts/lnmp-horizon" --check write "$dom" >/dev/null 2>&1
}

valid_horizon_conf="[program:laravel-horizon-api.example.com]
command=docker exec -u 1001:1001 -w \"${MOCK_DATA}/www/api.example.com\" lnmp-php /bin/sh -c 'umask 0002; php artisan horizon'
process_name=%(program_name)s
autostart=true
autorestart=true
user=root
numprocs=1
redirect_stderr=true
stdout_logfile=${MOCK_DATA}/www/api.example.com/storage/logs/horizon.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=3
stopwaitsecs=60
stopsignal=TERM"

root_horizon_conf="${valid_horizon_conf/-u 1001:1001/-u 0:0}"
web_horizon_conf="${valid_horizon_conf/-u 1001:1001/-u 33:33}"
other_horizon_conf="${valid_horizon_conf/-u 1001:1001/-u 1002:1002}"
rootname_horizon_conf="${valid_horizon_conf/-u 1001:1001/-u root}"
mixed_horizon_conf="${valid_horizon_conf/-u 1001:1001/-u 33:0}"

assert_ok "horizon accepts exact DEVOPS UID:GID config (backward compatible)" \
  run_lnmp_horizon_check "api.example.com" "$valid_horizon_conf"
assert_fail "horizon rejects -u 0:0 root escalation" \
  run_lnmp_horizon_check "api.example.com" "$root_horizon_conf"
assert_ok "P1-2 horizon accepts -u 33:33 runtime worker" \
  run_lnmp_horizon_check "api.example.com" "$web_horizon_conf"
assert_fail "P1-2 horizon rejects -u of other non-devops uid" \
  run_lnmp_horizon_check "api.example.com" "$other_horizon_conf"
assert_fail "P1-2 horizon rejects -u root" \
  run_lnmp_horizon_check "api.example.com" "$rootname_horizon_conf"
assert_fail "P1-2 horizon rejects -u 33:0" \
  run_lnmp_horizon_check "api.example.com" "$mixed_horizon_conf"
assert_fail "horizon rejects dotdot domain" \
  run_lnmp_horizon_check ".." "$valid_horizon_conf"
# P2-18: 写入使用目标目录 mktemp + mv + restorecon，不再经 /tmp 中转
assert_ok "P2-18 horizon write mktemp lives in destination dir" \
  grep -qF 'mktemp "${dest_dir}/.${domain}-horizon.tmp.XXXXXX"' "${ROOT}/scripts/lnmp-horizon"
assert_ok "P2-18 horizon write restorecon after mv" \
  grep -qF 'restorecon -F "$dest"' "${ROOT}/scripts/lnmp-horizon"

# ═══════════════════════════════════════════════
# 3. lnmp.sh umask 零污染、文件权限、OPcache、Caddy admin 与卷名契约测试
# ═══════════════════════════════════════════════
DATA_DIR="${TMP_ROOT}/lnmp-umask-case/My.LNMP.Prod"
COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
CONTAINER_WWW="${DATA_DIR}/www"
LNMP_SERVICES="php,mysql,postgres,redis,acme"
PHP_VERSION="8.3"
EXTRA_PHP_VERSIONS="8.4"
PHP_EXTENSIONS="pdo_mysql,opcache,redis"
MYSQL_IMAGE="mariadb:11.4"
POSTGRES_IMAGE="postgres:16.6"
REDIS_IMAGE="redis:7.4.2-alpine"
ACME_IMAGE="neilpang/acme.sh:3.1.1"
CADDY_IMAGE="caddy:2.9.1-alpine"
PHPMYADMIN_IMAGE="phpmyadmin:5.2.2"
PHPMYADMIN_BIND="127.0.0.1"
PHPMYADMIN_PORT="8080"
ACME_EMAIL="ops@example.com"
MYSQL_ROOT_PWD='Strong$Pass123'
POSTGRES_PWD='Pg$Pass123'
REDIS_PASSWORD='Redis$Pass123'

umask 0022
before_umask="$(umask)"
lnmp_gen_compose
after_umask="$(umask)"
assert_eq "lnmp_gen_compose must not mutate caller umask" "$after_umask" "$before_umask"

assert_eq "compose.env mode is 600" "$(file_mode "${DATA_DIR}/compose.env")" "600"
assert_eq "lnmp-redis.conf mode is 600" "$(file_mode "${DATA_DIR}/redis-docker/lnmp-redis.conf")" "600"
assert_eq "Caddyfile mode is 644" "$(file_mode "${DATA_DIR}/caddy/Caddyfile")" "644"
assert_eq "Caddyfile.internal mode is 644" "$(file_mode "${DATA_DIR}/caddy/Caddyfile.internal")" "644"
assert_eq "99-laravel.ini mode is 644" "$(file_mode "${DATA_DIR}/php/conf.d/99-laravel.ini")" "644"
assert_eq "lnmp-umask.php mode is 644" "$(file_mode "${DATA_DIR}/php/conf.d/lnmp-umask.php")" "644"
assert_eq "extra php 99-laravel.ini mode is 644" "$(file_mode "${DATA_DIR}/php-84/conf.d/99-laravel.ini")" "644"
assert_eq "99-lnmp-low-memory.cnf mode is 644" "$(file_mode "${DATA_DIR}/mysql-docker/conf.d/99-lnmp-low-memory.cnf")" "644"

# 即便主进程预设严苛 umask 077，挂载给 33:33 读取的配置仍须显式为 0644
(
  umask 0077
  _write_caddy_global
  _write_php_laravel_conf "php"
)
assert_eq "Caddyfile stays 644 under umask 077" "$(file_mode "${DATA_DIR}/caddy/Caddyfile")" "644"
assert_eq "99-laravel.ini stays 644 under umask 077" "$(file_mode "${DATA_DIR}/php/conf.d/99-laravel.ini")" "644"
assert_eq "lnmp-umask.php stays 644 under umask 077" "$(file_mode "${DATA_DIR}/php/conf.d/lnmp-umask.php")" "644"

# P1-9: Caddyfile.internal 移除 admin off；99-laravel.ini 开启 opcache.validate_timestamps = 1
assert_fail "Caddyfile.internal must not disable admin API" \
  grep -qE '^[[:space:]]*admin[[:space:]]+off' "${DATA_DIR}/caddy/Caddyfile.internal"
assert_ok "99-laravel.ini enables opcache.validate_timestamps = 1" \
  grep -qE '^opcache\.validate_timestamps[[:space:]]*=[[:space:]]*1$' "${DATA_DIR}/php/conf.d/99-laravel.ini"
assert_ok "99-laravel.ini sets opcache.revalidate_freq = 2" \
  grep -qE '^opcache\.revalidate_freq[[:space:]]*=[[:space:]]*2$' "${DATA_DIR}/php/conf.d/99-laravel.ini"

# P0-7 & P2-7 & P1-17: Compose 项目名/卷名归一化、conf.d 卷持久化、MariaDB 11+ 健康检查
assert_eq "normalized compose project name for My.LNMP.Prod" "$(_compose_project_name)" "mylnmpprod"
assert_eq "normalized ext volume name" "$(_php_ext_vol_docker "8.3")" "mylnmpprod_php-extensions"
assert_eq "normalized extra confd volume name" "$(_php_confd_vol_docker "8.4")" "mylnmpprod_php-confd-84"
assert_eq "default /data/docker-lnmp project name unchanged" \
  "$(DATA_DIR=/data/docker-lnmp COMPOSE_PROJECT_NAME="" _compose_project_name)" "docker-lnmp"
assert_eq "all frankenphp services explicitly pass --config /etc/caddy/Caddyfile" \
  "$(grep -Fc 'command: ["frankenphp", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]' "${DATA_DIR}/docker-compose.yml")" "2"
assert_ok "compose mounts php-confd volume" \
  grep -q 'php-confd:/usr/local/etc/php/conf.d' "$COMPOSE_FILE"
assert_ok "compose mysql healthcheck supports MariaDB 11+ healthcheck.sh / mariadb-admin" \
  grep -q 'mariadb-admin' "$COMPOSE_FILE"

# P2-7: _redis_conf_quote 与 _compose_env_quote 拒绝换行注入
assert_fail "redis quote rejects newline injection" \
  bash -c '. "$1"; . "$2"; _redis_conf_quote "$3"' bash "${ROOT}/lib/common.sh" "${ROOT}/lib/init/lnmp.sh" $'bad\nconfig'
assert_fail "compose env quote rejects newline injection" \
  bash -c '. "$1"; . "$2"; _compose_env_quote "$3"' bash "${ROOT}/lib/common.sh" "${ROOT}/lib/init/lnmp.sh" $'bad\rpass'

# P1-17: Postgres Debian vs Alpine UID 推断（隔离宿主 docker，验证离线 tag 启发式推断）
assert_eq "Alpine postgres expected UID:GID" \
  "$(docker() { return 1; }; POSTGRES_IMAGE=postgres:16.6-alpine _postgres_expected_uid_gid)" "70:70"
assert_eq "Debian postgres expected UID:GID" \
  "$(docker() { return 1; }; POSTGRES_IMAGE=postgres:16.6 _postgres_expected_uid_gid)" "999:999"

# ═══════════════════════════════════════════════
# 4. docker.sh daemon.json 保留已有 registry-mirrors 与非法 URL 拦截测试
# ═══════════════════════════════════════════════
DAEMON_JSON="${TMP_ROOT}/daemon.json"
cat > "$DAEMON_JSON" <<'EOF'
{
  "data-root": "/data/docker-root",
  "registry-mirrors": [
    "https://existing-mirror.example.com"
  ]
}
EOF

# 未传 --docker-mirrors（DOCKER_MIRRORS_STR 为空且未显式清空）时必须保留已有 registry-mirrors 与 data-root
DOCKER_MIRRORS_STR=""
DOCKER_MIRRORS_CLEAR=0
DOCKER_MIRRORS_EXPLICIT=0
assert_ok "merge daemon.json preserves existing mirrors when unset" \
  _merge_docker_daemon_json "$DAEMON_JSON"
assert_ok "existing mirror preserved in daemon.json" \
  grep -q 'https://existing-mirror.example.com' "$DAEMON_JSON"
assert_ok "existing data-root preserved in daemon.json" \
  grep -q '/data/docker-root' "$DAEMON_JSON"

# 非法 mirror（如 "-" 或无协议头）必须被拦截且不破坏现有 daemon.json
DOCKER_MIRRORS_STR="https://ok.example.com, -"
assert_fail "reject '-' in DOCKER_MIRRORS_STR" \
  _merge_docker_daemon_json "$DAEMON_JSON"
DOCKER_MIRRORS_STR="not-a-valid-url"
assert_fail "reject schemeless mirror URL" \
  _merge_docker_daemon_json "$DAEMON_JSON"
assert_ok "existing mirror intact after rejected merge" \
  grep -q 'https://existing-mirror.example.com' "$DAEMON_JSON"

# 显式传入合法镜像源时正确覆盖更新
DOCKER_MIRRORS_STR="https://mirror1.example.com/, https://mirror2.example.com"
assert_ok "merge daemon.json updates explicit valid mirrors" \
  _merge_docker_daemon_json "$DAEMON_JSON"
assert_ok "new mirror1 written" \
  grep -q 'https://mirror1.example.com' "$DAEMON_JSON"
assert_fail "old mirror replaced when explicit mirrors set" \
  grep -q 'https://existing-mirror.example.com' "$DAEMON_JSON"

# 显式传入 "-" 时清空 registry-mirrors 并保留 data-root
DOCKER_MIRRORS_STR="-"
assert_ok "explicit '-' clears registry-mirrors" \
  _merge_docker_daemon_json "$DAEMON_JSON"
assert_fail "registry-mirrors removed on explicit clear" \
  grep -q 'registry-mirrors' "$DAEMON_JSON"
assert_ok "data-root still preserved after clearing mirrors" \
  grep -q '/data/docker-root' "$DAEMON_JSON"

# P1-3: Docker Compose v2 版本号识别（拒绝 v1）
assert_ok "accept Docker Compose v2.29.2" \
  _compose_version_is_v2_output "Docker Compose version v2.29.2"
assert_ok "accept standalone Compose 2.24.5" \
  _compose_version_is_v2_output "Docker Compose version 2.24.5"
assert_fail "reject legacy docker-compose 1.29.2" \
  _compose_version_is_v2_output "docker-compose version 1.29.2, build 5becea4c"

# ═══════════════════════════════════════════════
# 5. node.sh 单行 index.json 解析与 pm2.sh 单元路径净化测试
# ═══════════════════════════════════════════════
IDX_MINIFIED="${TMP_ROOT}/index.min.json"
printf '%s' '[{"version":"v24.1.0","lts":false},{"version":"v22.16.0","lts":"Jod"},{"version":"v22.15.0","lts":"Jod"},{"version":"v20.19.2","lts":"Iron"}]' > "$IDX_MINIFIED"
assert_eq "parse Node 22 from single-line minified index.json" \
  "$(_node_parse_index_version "22" "$IDX_MINIFIED")" "v22.16.0"
assert_eq "parse Node 20 from single-line minified index.json" \
  "$(_node_parse_index_version "20" "$IDX_MINIFIED")" "v20.19.2"
assert_eq "parse Node 22.15 minor from single-line minified index.json" \
  "$(_node_parse_index_version "22.15" "$IDX_MINIFIED")" "v22.15.0"

PM2_UNIT_TMP="${TMP_ROOT}/pm2-devops.service"
cat > "$PM2_UNIT_TMP" <<'EOF'
[Service]
Environment=PATH=/run/user/0/fnm_multishells/1234_999/bin:/tmp/fnm_multishells/222_333/bin:/var/run/user/1001/fnm_multishells/444_555/bin:/home/devops/.local/state/fnm_multishells/5678_111/bin:/root/.local/state/fnm_multishells/777_888/bin:/home/devops/.local/share/fnm/node-versions/v22.16.0/installation/bin:/usr/bin:/bin
ExecStart=/run/user/0/fnm_multishells/1234_999/lib/node_modules/pm2/bin/pm2 resurrect
ExecReload=/tmp/fnm_multishells/222_333/lib/node_modules/pm2/bin/pm2 reload all
ExecStop=/home/devops/.local/share/fnm/node-versions/v22.16.0/installation/lib/node_modules/pm2/bin/pm2 dump
EOF
_pm2_sanitize_unit_file "$PM2_UNIT_TMP" "/home/devops"
assert_fail "pm2 unit no longer references fnm_multishells anywhere" \
  grep -q 'fnm_multishells' "$PM2_UNIT_TMP"
assert_fail "pm2 unit no longer pins node-versions/vX.Y.Z" \
  grep -q 'node-versions/v22.16.0' "$PM2_UNIT_TMP"
assert_ok "pm2 unit ExecStart rewritten from /run/.../fnm_multishells/.../lib/... to stable aliases/default" \
  grep -qxF 'ExecStart=/home/devops/.local/share/fnm/aliases/default/lib/node_modules/pm2/bin/pm2 resurrect' "$PM2_UNIT_TMP"
assert_ok "pm2 unit ExecReload rewritten from /tmp/fnm_multishells/.../lib/... to stable aliases/default" \
  grep -qxF 'ExecReload=/home/devops/.local/share/fnm/aliases/default/lib/node_modules/pm2/bin/pm2 reload all' "$PM2_UNIT_TMP"

# 验证 _node_write_devops_shell 重跑完全幂等且不向 zshenv 注入交互 fnm env 块
_test_node_zshenv_idempotent() {
  local nbox="${TMP_ROOT}/node-shell-box"
  mkdir -p "${nbox}/home" "${nbox}/etc/zsh"
  printf 'zsh-newuser-install() { return 0 }\n' > "${nbox}/etc/zshenv"
  (
    set -euo pipefail
    DEVOPS_USER="$(id -un)"
    LNMP_ETC_DIR="${nbox}/etc"
    _lookup_user_home() { printf '%s' "${nbox}/home"; }
    _node_write_devops_shell >/dev/null
    cp "${nbox}/home/.bashrc" "${nbox}/bashrc.1"
    cp "${nbox}/home/.zshrc" "${nbox}/zshrc.1"
    cp "${nbox}/home/.zshenv" "${nbox}/zshenv.1"
    cp "${nbox}/etc/zshenv" "${nbox}/etc_zshenv.1"
    cp "${nbox}/etc/zsh/zshenv" "${nbox}/etc_zsh_zshenv.1"

    # 第二次重跑
    _node_write_devops_shell >/dev/null
    cmp -s "${nbox}/bashrc.1" "${nbox}/home/.bashrc"
    cmp -s "${nbox}/zshrc.1" "${nbox}/home/.zshrc"
    cmp -s "${nbox}/zshenv.1" "${nbox}/home/.zshenv"
    cmp -s "${nbox}/etc_zshenv.1" "${nbox}/etc/zshenv"
    cmp -s "${nbox}/etc_zsh_zshenv.1" "${nbox}/etc/zsh/zshenv"

    # zshenv 绝不含交互 fnm env，仅含单份静态 node-path 块
    ! grep -q 'fnm env' "${nbox}/home/.zshenv"
    ! grep -q 'fnm env' "${nbox}/etc/zshenv"
    ! grep -q 'fnm env' "${nbox}/etc/zsh/zshenv"
    [[ "$(grep -c '^# >>> node-path init\.sh >>>$' "${nbox}/etc/zshenv")" -eq 1 ]]
    [[ "$(grep -c '^# >>> node-path init\.sh >>>$' "${nbox}/etc/zsh/zshenv")" -eq 1 ]]
  )
}
assert_ok "_node_write_devops_shell is idempotent and keeps zshenv static-only" _test_node_zshenv_idempotent

# ═══════════════════════════════════════════════
# 6. lnmp.sh 目录组写权限（2775/2770）、非空 Postgres 保护与 acme-renew.sh 自包含测试
# ═══════════════════════════════════════════════
PERM_DATA="${TMP_ROOT}/perm-case"
mkdir -p "${PERM_DATA}/postgres" "${PERM_DATA}/caddy/sites" "${PERM_DATA}/nginx/conf.d"
printf '16\n' > "${PERM_DATA}/postgres/PG_VERSION"
chmod 0640 "${PERM_DATA}/postgres/PG_VERSION"
printf '# site\n' > "${PERM_DATA}/caddy/sites/demo.example.com.caddy"
printf 'spring\n' > "${PERM_DATA}/nginx/conf.d/demo.example.com.site-type"
printf 'SECRET=1\n' > "${PERM_DATA}/nginx/conf.d/demo.example.com.spring-env"

DATA_DIR="$PERM_DATA" DEVOPS_USER="$(id -un)" LNMP_SERVICES="php,postgres" _lnmp_restore_special_perms
assert_eq "non-empty PG_VERSION mode untouched by _lnmp_restore_special_perms" \
  "$(file_mode "${PERM_DATA}/postgres/PG_VERSION")" "640"
assert_mode_any "caddy/sites is 2775/775 for devops group write" \
  "$(file_mode "${PERM_DATA}/caddy/sites")" "2775" "775"
assert_mode_any "nginx/conf.d is 2775/775 for devops group write" \
  "$(file_mode "${PERM_DATA}/nginx/conf.d")" "2775" "775"
assert_mode_any "logs dir is 2770/770 for devops group write" \
  "$(file_mode "${PERM_DATA}/logs")" "2770" "770"
assert_mode_any "webhook/logs dir is 2770/770 for devops group write" \
  "$(file_mode "${PERM_DATA}/webhook/logs")" "2770" "770"
assert_eq "spring-env is 640 (readable by devops group, not world)" \
  "$(file_mode "${PERM_DATA}/nginx/conf.d/demo.example.com.spring-env")" "640"

assert_ok "lnmp.sh schedules daily 15 3 * * * acme cron" \
  grep -q '15 3 \* \* \* /usr/local/bin/acme-renew.sh' "${ROOT}/lib/init/lnmp.sh"
assert_fail "acme-renew.sh template no longer depends on external lib/common.sh" \
  grep -q 'common_q' "${ROOT}/lib/init/lnmp.sh"

# 验证 _chown_caddy_volumes 覆盖额外 PHP 卷、update_lnmp 自动恢复 composer 并升级旧版 acme-renew.sh
_test_update_lnmp_extra_chown_composer_acme() {
  local ubox="${TMP_ROOT}/update-lnmp-box"
  mkdir -p "${ubox}/data/php-82/caddy-data" "${ubox}/data/php-82/caddy-config" "${ubox}/bin"
  cat > "${ubox}/data/docker-compose.yml" <<'EOF'
services: {}
EOF
  # 模拟旧版依赖 lib/common.sh 的 acme-renew.sh 与每月一次 0 3 1 * * cron
  cat > "${ubox}/bin/acme-renew.sh" <<'EOF'
#!/bin/bash
source /opt/alibaba-cloud-ecs-deployment/lib/common.sh
EOF
  chmod 0755 "${ubox}/bin/acme-renew.sh"

  (
    set -euo pipefail
    DATA_DIR="${ubox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONF_FILE="${ubox}/lnmp-env.conf"
    CONTAINER_WWW="${DATA_DIR}/www"
    LNMP_ACME_RENEW_BIN="${ubox}/bin/acme-renew.sh"
    LNMP_SERVICES="php"
    PHP_VERSION="8.3"
    EXTRA_PHP_VERSIONS="8.2"
    PHP_EXTENSIONS=""
    DEVOPS_USER="$(id -un)"
    CHOWN_LOG="${ubox}/chown.log"
    COMPOSER_INSTALLS="${ubox}/composer.log"
    CRON_FILE="${ubox}/mock_root.cron"
    printf "0 3 1 * * %s/bin/acme-renew.sh >> /var/log/acme-renew.log 2>&1\n" "$ubox" > "$CRON_FILE"

    chown() { printf '%s\n' "$*" >> "$CHOWN_LOG"; }
    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    _drop_devops_docker_group() { return 0; }
    _lnmp_pull_images() { return 0; }
    _seed_all_php_ext_volumes() { return 0; }
    _seed_php_ext_volume() { return 0; }
    _ensure_php_ext_swap() { return 0; }
    _compose_lnmp_up_recreate() { return 0; }
    _wait_container() { return 0; }
    _install_php_extensions() { return 0; }
    conf_save() { return 0; }
    ensure_crontab() { return 0; }
    crontab() {
      if [[ "${1:-}" = "-l" ]]; then
        cat "$CRON_FILE" 2>/dev/null || true
      elif [[ "${1:-}" = "-" ]]; then
        cat > "$CRON_FILE"
      fi
    }
    _docker_name_running() {
      [[ "$1" = "lnmp-php" || "$1" = "lnmp-php82" ]]
    }
    docker() {
      if [[ "${1:-}" = "exec" ]]; then
        if [[ "${2:-}" = "-u" && "${3:-}" = "root" ]]; then
          printf 'composer:%s\n' "${4:-}" >> "$COMPOSER_INSTALLS"
          return 0
        fi
        # 模拟容器重建后缺少 /usr/local/bin/composer
        if [[ "$*" == *"composer"* ]]; then
          return 1
        fi
      fi
      return 0
    }

    update_lnmp >/dev/null
    grep -q "33:33 .*php-82/caddy-data" "$CHOWN_LOG"
    grep -q "33:33 .*php-82/caddy-config" "$CHOWN_LOG"
    grep -qxF "composer:lnmp-php" "$COMPOSER_INSTALLS"
    grep -qxF "composer:lnmp-php82" "$COMPOSER_INSTALLS"
    ! grep -q 'lib/common\.sh' "${ubox}/bin/acme-renew.sh"
    grep -q "15 3 \* \* \* ${ubox}/bin/acme-renew.sh" "$CRON_FILE"
    ! grep -q "0 3 1 \* \*" "$CRON_FILE"
  )
}
assert_ok "update_lnmp chowns php-*/caddy-{data,config}, restores composer, and upgrades legacy acme-renew.sh" \
  _test_update_lnmp_extra_chown_composer_acme

# ═══════════════════════════════════════════════
# 7. 国内失效镜像源容错回退、不覆写损坏原有编排、--no-pull 与 PHP_IMAGE 测试
# ═══════════════════════════════════════════════

# 7a. 模拟存量服务器本机仅有旧版 dunglas/frankenphp:php8.5，且 daemon.json 含 1hdd0hae(403)+tencentyun(404) 导致 pull 1.14.2-php8.5 失败：
#     update_lnmp 自动回退复用本机 dunglas/frankenphp:php8.5 生成含 php-confd 的 docker-compose.yml，
#     _seed_php_ext_volume（含 _install_php_extensions_one 内二次调用）全程使用回退后的本地镜像，且 conf_save 不污染 PHP_IMAGE
_test_update_lnmp_fallback_legacy_php85() {
  local fbox="${TMP_ROOT}/fallback-php85-box"
  mkdir -p "${fbox}/data" "${fbox}/etc/docker"
  cat > "${fbox}/data/docker-compose.yml" <<'EOF'
services:
  php:
    image: dunglas/frankenphp:php8.5
    container_name: lnmp-php
EOF
  cat > "${fbox}/etc/docker/daemon.json" <<'EOF'
{
  "registry-mirrors": [
    "https://1hdd0hae.mirror.aliyuncs.com",
    "https://ccr.ccs.tencentyun.com"
  ]
}
EOF
  (
    set -euo pipefail
    # shellcheck disable=SC1091
    . "${ROOT}/lib/init/config.sh"
    DATA_DIR="${fbox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONF_FILE="${fbox}/etc/lnmp-env.conf"
    LNMP_SECRETS_FILE="${fbox}/etc/lnmp-secrets.conf"
    LNMP_DOCKER_DAEMON_JSON="${fbox}/etc/docker/daemon.json"
    CONTAINER_WWW="${DATA_DIR}/www"
    LNMP_SERVICES="php"
    PHP_VERSION="8.5"
    PHP_IMAGE=""
    EXTRA_PHP_VERSIONS=""
    PHP_EXTENSIONS=""
    DEVOPS_USER="$(id -un)"
    SEED_RUN_IMGS="${fbox}/seed_imgs.log"
    OUT_LOG="${fbox}/update.out"

    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    _drop_devops_docker_group() { return 0; }
    _ensure_php_ext_swap() { return 0; }
    _compose_lnmp_up_recreate() { return 0; }
    _wait_container() { return 0; }
    _php_ext_restart_satisfied() { return 0; }
    _docker_name_running() { [[ "$1" = "lnmp-php" ]]; }
    chown() { return 0; }

    docker() {
      case "${1:-}" in
        pull)
          echo "Error response from daemon: failed to resolve reference \"docker.io/${2:-}\": docker.io/${2:-}: not found" >&2
          return 1
          ;;
        image)
          if [[ "${2:-}" = "inspect" && "${3:-}" = "dunglas/frankenphp:php8.5" ]]; then
            return 0
          fi
          return 1
          ;;
        inspect)
          # 模拟容器尚未绑定或已被移除，验证第 3 级遗留 tag dunglas/frankenphp:php8.5 回退同样命中
          return 1
          ;;
        volume)
          return 0
          ;;
        run)
          # 提取 _seed_php_dir_volume: docker run --rm -v vol:/dest --entrypoint sh "$img" -c ...
          local a prev=""
          for a in "$@"; do
            if [[ "$prev" = "sh" && "$a" != "-c" ]]; then
              printf '%s\n' "$a" >> "$SEED_RUN_IMGS"
              if [[ "$a" != "dunglas/frankenphp:php8.5" ]]; then
                echo "UNEXPECTED_SEED_IMG:$a" >&2
                return 1
              fi
              break
            fi
            prev="$a"
          done
          return 0
          ;;
        exec)
          return 0
          ;;
      esac
      return 0
    }

    update_lnmp > "$OUT_LOG" 2>&1
    grep -q '1hdd0hae\.mirror\.aliyuncs\.com' "$OUT_LOG"
    grep -q '回退复用本机现有镜像 dunglas/frankenphp:php8.5' "$OUT_LOG"
    grep -q 'image: dunglas/frankenphp:php8.5' "$COMPOSE_FILE"
    ! grep -q '1\.14\.2-php8\.5' "$COMPOSE_FILE"
    grep -q 'php-confd:/usr/local/etc/php/conf.d' "$COMPOSE_FILE"
    [[ -f "${DATA_DIR}/php/conf.d/99-laravel.ini" ]]
    [[ -f "${DATA_DIR}/caddy/Caddyfile.internal" ]]
    # _seed_all_php_ext_volumes (2 卷) + _install_php_extensions_one (2 卷) = 4 次，全部必须使用回退后的 php8.5
    [[ "$(wc -l < "$SEED_RUN_IMGS" | tr -d '[:space:]')" -eq 4 ]]
    ! grep -qvFx 'dunglas/frankenphp:php8.5' "$SEED_RUN_IMGS"
    # conf_save 持久化的 PHP_IMAGE 必须保持为空，绝不把临时回退 tag 固化进配置
    saved_php_img="$(_conf_get "$CONF_FILE" PHP_IMAGE)"
    [[ -z "$saved_php_img" ]]
  )
}
assert_ok "update_lnmp falls back to local dunglas/frankenphp:php8.5 on mirror 403/404 and seeds php-confd cleanly" \
  _test_update_lnmp_fallback_legacy_php85

# 7b. 模拟本机无任何镜像且 docker pull 失败时：update_lnmp 报错退出且绝不覆盖破坏原有的 docker-compose.yml
_test_update_lnmp_no_local_preserves_compose() {
  local nbox="${TMP_ROOT}/no-local-img-box"
  mkdir -p "${nbox}/data"
  cat > "${nbox}/data/docker-compose.yml" <<'EOF'
# SENTINEL_ORIGINAL_COMPOSE_DO_NOT_OVERWRITE
services:
  php:
    image: dunglas/frankenphp:php8.5
    container_name: lnmp-php
EOF
  cp "${nbox}/data/docker-compose.yml" "${nbox}/compose.orig"

  local rc=0
  (
    set -euo pipefail
    DATA_DIR="${nbox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    LNMP_DOCKER_DAEMON_JSON="${nbox}/nonexistent-daemon.json"
    CONTAINER_WWW="${DATA_DIR}/www"
    LNMP_SERVICES="php"
    PHP_VERSION="8.5"
    PHP_IMAGE=""
    EXTRA_PHP_VERSIONS=""
    PHP_EXTENSIONS=""
    DEVOPS_USER="$(id -un)"

    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    _drop_devops_docker_group() { return 0; }
    docker() { return 1; }

    update_lnmp >/dev/null 2>&1
  ) || rc=$?

  [[ "$rc" -ne 0 ]] && cmp -s "${nbox}/compose.orig" "${nbox}/data/docker-compose.yml"
}
assert_ok "update_lnmp aborts without overwriting existing docker-compose.yml when pull fails and no local image exists" \
  _test_update_lnmp_no_local_preserves_compose

# 7c. 测试 update lnmp --no-pull、容器运行中同版本自定义镜像回退（及跨版本拦截）与 PHP_IMAGE 优先级
_test_update_lnmp_nopull_and_php_image() {
  local pbox="${TMP_ROOT}/nopull-phpimg-box"
  mkdir -p "${pbox}/data"
  cat > "${pbox}/data/docker-compose.yml" <<'EOF'
services:
  php:
    image: registry.cn-hangzhou.aliyuncs.com/team/frankenphp:custom-v1
EOF
  (
    set -euo pipefail
    # shellcheck disable=SC1091
    . "${ROOT}/lib/init/config.sh"
    DATA_DIR="${pbox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONF_FILE="${pbox}/lnmp-env.conf"
    LNMP_SECRETS_FILE="${pbox}/lnmp-secrets.conf"
    CONTAINER_WWW="${DATA_DIR}/www"
    LNMP_SERVICES="php"
    PHP_VERSION="8.4"
    PHP_IMAGE=""
    EXTRA_PHP_VERSIONS=""
    PHP_EXTENSIONS=""
    DEVOPS_USER="$(id -un)"
    LNMP_NO_PULL=1
    PULL_COUNT_FILE="${pbox}/pulls.log"
    : > "$PULL_COUNT_FILE"

    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    _drop_devops_docker_group() { return 0; }
    _ensure_php_ext_swap() { return 0; }
    _compose_lnmp_up_recreate() { return 0; }
    _wait_container() { return 0; }
    _php_ext_restart_satisfied() { return 0; }
    _docker_name_running() { [[ "$1" = "lnmp-php" ]]; }
    chown() { return 0; }

    docker() {
      case "${1:-}" in
        pull)
          echo "pull" >> "$PULL_COUNT_FILE"
          return 1
          ;;
        inspect)
          # docker inspect -f '{{.Config.Image}}' lnmp-php
          if [[ "$*" == *"Config.Image"* && "$*" == *"lnmp-php"* ]]; then
            printf 'registry.cn-hangzhou.aliyuncs.com/team/frankenphp:custom-v1\n'
            return 0
          fi
          return 1
          ;;
        image)
          if [[ "${2:-}" = "inspect" && "${3:-}" = "registry.cn-hangzhou.aliyuncs.com/team/frankenphp:custom-v1" ]]; then
            return 0
          fi
          return 1
          ;;
        run)
          # 校验 PHP 主次版本探测分支（镜像 tag 不含 php8.4 时通过 php -r 探测）
          if [[ "$*" == *"PHP_MAJOR_VERSION"* ]]; then
            printf '8.4'
            return 0
          fi
          return 0
          ;;
        volume|exec)
          return 0
          ;;
      esac
      return 0
    }

    update_lnmp >/dev/null 2>&1
    [[ ! -s "$PULL_COUNT_FILE" ]]
    grep -q 'image: registry.cn-hangzhou.aliyuncs.com/team/frankenphp:custom-v1' "$COMPOSE_FILE"
    grep -q 'php-confd:/usr/local/etc/php/conf.d' "$COMPOSE_FILE"

    # 验证 PHP_IMAGE 仅覆盖主 PHP_VERSION，不影响额外 PHP 版本
    PHP_VERSION="8.5"
    PHP_IMAGE="registry.cn-hangzhou.aliyuncs.com/myacr/frankenphp:1.14.2-php8.5"
    [[ "$(_php_franken_image "8.5")" = "registry.cn-hangzhou.aliyuncs.com/myacr/frankenphp:1.14.2-php8.5" ]]
    [[ "$(_php_franken_image "8.2")" = "dunglas/frankenphp:1.14.2-php8.2" ]]

    # 验证容器绑定的是 PHP 8.2 镜像时，绝不会被误当作 PHP 8.5 的回退镜像
    docker() {
      case "${1:-}" in
        inspect) printf 'dunglas/frankenphp:php8.2\n'; return 0 ;;
        image) [[ "${3:-}" = "dunglas/frankenphp:php8.2" ]] && return 0 || return 1 ;;
        run) [[ "$*" == *"PHP_MAJOR_VERSION"* ]] && { printf '8.2'; return 0; } || return 1 ;;
      esac
      return 1
    }
    ! _lnmp_find_local_fallback_image "dunglas/frankenphp:1.14.2-php8.5" "lnmp-php" "8.5" >/dev/null
  )
}
assert_ok "update_lnmp --no-pull skips docker pull, validates container PHP version, and respects PHP_IMAGE" \
  _test_update_lnmp_nopull_and_php_image

# 7d. 模拟生产 PHP 8.5（no-debug-zts-20250925）执行 update_lnmp --no-pull：
#     get_loaded_extensions 仅含 "Zend OPcache"（extension_loaded("opcache") 为 false），
#     断言 opcache 不被误判重装、redis 安装重启后校验 100% 通过且完整执行 composer/acme/conf_save；
#     同时断言预清理探测使用 zend_extension= 与别名匹配，绝不误删完好的 opcache.so / xdebug.so / zend_test.so，仅清理真正损坏的 .so
_test_php85_opcache_and_zend_so_probe() {
  local obox="${TMP_ROOT}/php85-opcache-box"
  local fakebin="${obox}/fakebin"
  local ext_dir="${obox}/ext/no-debug-zts-20250925"
  local state_dir="${obox}/state"
  mkdir -p "${obox}/data" "$fakebin" "$ext_dir" "${obox}/conf.d" "$state_dir"
  cat > "${obox}/data/docker-compose.yml" <<'EOF'
services:
  php:
    image: dunglas/frankenphp:1.14.2-php8.5
    container_name: lnmp-php
EOF

  # 写入模拟容器内 php 命令：真实还原 PHP 8.5 "Zend OPcache"（不含 "opcache" 字符串）及 Zend 扩展仅接受 -d zend_extension= 的行为
  cat > "${fakebin}/php" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
STATE_DIR="${MOCK_PHP_STATE_DIR:?}"
EXT_DIR="${MOCK_PHP_EXT_DIR:?}"

d_exts=()
d_zends=()
code=""
args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -d)
      val="${2:-}"; shift 2
      case "$val" in
        extension=*) d_exts+=("${val#extension=}") ;;
        zend_extension=*) d_zends+=("${val#zend_extension=}") ;;
      esac
      ;;
    -d*)
      val="${1#-d}"; shift
      case "$val" in
        extension=*) d_exts+=("${val#extension=}") ;;
        zend_extension=*) d_zends+=("${val#zend_extension=}") ;;
      esac
      ;;
    -r)
      code="${2:-}"; shift 2
      args=("$@")
      break
      ;;
    *)
      shift
      ;;
  esac
done

if [[ "$code" == *"extension_dir"* ]]; then
  printf '%s' "$EXT_DIR"
  exit 0
fi

# 组装当前进程可见的普通模块与 Zend 模块列表（绝不注入小写 "opcache"）
std_mods=("Core" "date" "pdo_mysql")
zend_mods=()
if [[ -f "${STATE_DIR}/zend_opcache" ]]; then
  std_mods+=("Zend OPcache")
  zend_mods+=("Zend OPcache")
fi
[[ -f "${STATE_DIR}/redis" ]] && std_mods+=("redis")
if [[ -f "${STATE_DIR}/xdebug" ]]; then
  std_mods+=("Xdebug")
  zend_mods+=("Xdebug")
fi
[[ -f "${STATE_DIR}/zend_test" ]] && std_mods+=("zend-test")
[[ -f "${STATE_DIR}/zip" ]] && std_mods+=("zip")

# 处理 -d extension=...：Zend 扩展（opcache.so / xdebug.so）与损坏扩展（zip.so）在 extension= 下均不能加载
for so in "${d_exts[@]}"; do
  base="$(basename "$so")"
  [[ -f "${EXT_DIR}/${base}" ]] || continue
  case "$base" in
    opcache.so|xdebug.so|zip.so) ;;
    zend_test.so) std_mods+=("zend-test") ;;
    redis.so) std_mods+=("redis") ;;
  esac
done

# 处理 -d zend_extension=...：完好的 opcache.so / xdebug.so 正常注册为 "Zend OPcache" / "Xdebug"；损坏的 zip.so 仍失败
for zso in "${d_zends[@]}"; do
  zpath="$zso"
  [[ "$zpath" != /* ]] && zpath="${EXT_DIR}/${zso}"
  [[ -f "$zpath" ]] || continue
  case "$(basename "$zpath")" in
    opcache.so)
      std_mods+=("Zend OPcache")
      zend_mods+=("Zend OPcache")
      ;;
    xdebug.so)
      std_mods+=("Xdebug")
      zend_mods+=("Xdebug")
      ;;
  esac
done

if command -v /opt/homebrew/bin/php >/dev/null 2>&1; then
  REAL_PHP="/opt/homebrew/bin/php"
elif command -v /usr/bin/php >/dev/null 2>&1; then
  REAL_PHP="/usr/bin/php"
elif command -v php >/dev/null 2>&1 && [[ "$(command -v php)" != "${BASH_SOURCE[0]}" ]]; then
  REAL_PHP="$(command -v php)"
else
  REAL_PHP=""
fi

if [[ -n "$REAL_PHP" ]]; then
  to_php_arr() {
    local out="" item
    for item in "$@"; do
      out+="${out:+,}\"${item}\""
    done
    printf '[%s]' "$out"
  }
  std_php="$(to_php_arr "${std_mods[@]}")"
  zend_php="[]"
  if [[ "${#zend_mods[@]}" -gt 0 ]]; then
    zend_php="$(to_php_arr "${zend_mods[@]}")"
  fi
  exec "$REAL_PHP" -n -r "namespace LnmpRuntimeMock;
function get_loaded_extensions(\$z = false) {
  return \$z ? ${zend_php} : ${std_php};
}
function extension_loaded(\$n) {
  return in_array(strtolower(\$n), array_map('strtolower', get_loaded_extensions(false)), true);
}
${code}" -- "${args[@]}"
fi

{
  printf '%s\n' "${std_mods[@]}"
  if [[ "${#zend_mods[@]}" -gt 0 ]]; then
    printf '%s\n' "${zend_mods[@]}"
  fi
} | python3 - "$code" "${args[0]:-}" <<'PY'
import sys
code, ext_arg = sys.argv[1:3]
assert "get_loaded_extensions(true)" in code
loaded = {line.strip().lower() for line in sys.stdin if line.strip()}
e = ext_arg.lower()
aliases = {
    "opcache": ["opcache", "zend opcache"],
    "ioncube": ["ioncube", "ioncube_loader", "ioncube loader"],
    "ioncube_loader": ["ioncube", "ioncube_loader", "ioncube loader"],
    "libsodium": ["sodium", "libsodium"],
    "sodium": ["sodium", "libsodium"],
    "pecl_http": ["http", "pecl_http"],
    "http": ["http", "pecl_http"],
    "datadog_trace": ["ddtrace", "datadog_trace"],
    "ddtrace": ["ddtrace", "datadog_trace"],
    "zend_test": ["zend-test", "zend_test"],
    "zend-test": ["zend-test", "zend_test"],
}
sys.exit(0 if any(c in loaded for c in aliases.get(e, [e])) else 1)
PY
EOF
  chmod +x "${fakebin}/php"

  (
    set -euo pipefail
    # shellcheck disable=SC1091
    . "${ROOT}/lib/init/config.sh"
    CONF_FILE="${obox}/lnmp-env.conf"
    LNMP_SECRETS_FILE="${obox}/lnmp-secrets.conf"
    DATA_DIR="${obox}/data"
    conf_load
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    LNMP_ACME_RENEW_BIN="${obox}/acme-renew.sh"
    CONTAINER_WWW="${DATA_DIR}/www"
    LNMP_SERVICES="php"
    PHP_VERSION="8.5"
    PHP_IMAGE=""
    EXTRA_PHP_VERSIONS=""
    DEVOPS_USER="$(id -un)"
    LNMP_NO_PULL=1
    INSTALL_CALLS="${obox}/ipe_calls.log"
    : > "$INSTALL_CALLS"

    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    _drop_devops_docker_group() { return 0; }
    _ensure_php_ext_swap() { return 0; }
    _php_container_os_mirror() { return 0; }
    _php_apt_clear() { return 0; }
    _php_apt_wait() { return 0; }
    _compose_lnmp_up_recreate() { return 0; }
    _wait_container() { return 0; }
    _php_ext_restart_satisfied() { return 0; }
    _docker_name_running() { [[ "$1" = "lnmp-php" ]]; }
    ensure_crontab() { return 0; }
    crontab() {
      if [[ "${1:-}" = "-l" ]]; then cat "${obox}/cron" 2>/dev/null || true
      elif [[ "${1:-}" = "-" ]]; then cat > "${obox}/cron"
      fi
    }
    chown() { return 0; }

    docker() {
      case "${1:-}" in
        image)
          [[ "${2:-}" = "inspect" && "${3:-}" = "dunglas/frankenphp:1.14.2-php8.5" ]] && return 0
          return 1
          ;;
        volume|run|restart|update)
          return 0
          ;;
        exec)
          shift
          while [[ $# -gt 0 ]]; do
            case "$1" in
              -u|-e|-w) shift 2 ;;
              -*) shift ;;
              *) break ;;
            esac
          done
          local ctr="${1:-}"; shift || true
          [[ "$ctr" = "lnmp-php" ]] || return 1
          case "${1:-}" in
            php)
              shift
              MOCK_PHP_STATE_DIR="$state_dir" MOCK_PHP_EXT_DIR="$ext_dir" "${fakebin}/php" "$@"
              return $?
              ;;
            sh)
              shift
              if [[ "${1:-}" = "-c" ]]; then
                local sc="$2"; shift 2
                if [[ "$sc" == *"command -v composer"* ]]; then
                  return 0
                fi
                PATH="${fakebin}:${PATH}" MOCK_PHP_STATE_DIR="$state_dir" MOCK_PHP_EXT_DIR="$ext_dir" sh -c "$sc" "$@"
                return $?
              fi
              return 0
              ;;
            install-php-extensions)
              shift
              printf '%s\n' "$*" >> "$INSTALL_CALLS"
              local target_ext
              for target_ext in "$@"; do
                case "$target_ext" in
                  opcache) : > "${state_dir}/zend_opcache" ;;
                  redis) : > "${state_dir}/redis" ;;
                  xdebug) : > "${state_dir}/xdebug" ;;
                  zend_test|zend-test) : > "${state_dir}/zend_test" ;;
                  zip) : > "${state_dir}/zip" ;;
                esac
              done
              return 0
              ;;
          esac
          return 0
          ;;
      esac
      return 0
    }

    # 场景 1：PHP 8.5 内置 Zend OPcache 已就绪、redis 待装 -> update_lnmp --no-pull 仅安装 redis（绝不重装 opcache），重启后校验通过并完成落盘
    : > "${state_dir}/zend_opcache"
    rm -f "${state_dir}/redis"
    PHP_EXTENSIONS="pdo_mysql,opcache,redis"
    update_lnmp >/dev/null
    [[ "$(cat "$INSTALL_CALLS")" = "redis" ]]
    [[ -f "$CONF_FILE" && -f "$LNMP_ACME_RENEW_BIN" ]]
    [[ "$(_conf_get "$CONF_FILE" PHP_EXTENSIONS)" = "pdo_mysql,opcache,redis" ]]

    # 再次运行 _install_php_extensions_one：全部扩展（含 Zend OPcache）已齐全，0 次安装
    : > "$INSTALL_CALLS"
    _install_php_extensions_one "lnmp-php" >/dev/null
    [[ ! -s "$INSTALL_CALLS" ]]

    # 场景 2：模拟 PHP 8.4 卷残留完好的 opcache.so / xdebug.so / zend_test.so 与缺依赖库损坏的 zip.so（均尚未写入 .ini 加载）
    rm -f "${state_dir}/zend_opcache" "${state_dir}/xdebug" "${state_dir}/zend_test" "${state_dir}/zip"
    : > "${ext_dir}/opcache.so"
    : > "${ext_dir}/xdebug.so"
    : > "${ext_dir}/zend_test.so"
    : > "${ext_dir}/zip.so"
    : > "$INSTALL_CALLS"
    PHP_EXTENSIONS="opcache,xdebug,zend_test,zip"
    _install_php_extensions_one "lnmp-php" >/dev/null

    # 完好的 Zend 扩展与别名扩展 .so 绝不能被预清理误删；损坏无法 dlopen 的 zip.so 必须被预清理删除
    [[ -f "${ext_dir}/opcache.so" ]]
    [[ -f "${ext_dir}/xdebug.so" ]]
    [[ -f "${ext_dir}/zend_test.so" ]]
    [[ ! -f "${ext_dir}/zip.so" ]]
  )
}
assert_ok "PHP 8.5 Zend OPcache recognized in update_lnmp --no-pull and pre-cleanup preserves Zend/aliased .so" \
  _test_php85_opcache_and_zend_so_probe

# ── 10. 权限专项回归：P0-1 /data 嵌套穿透、P1-1 logrotate+保留 cron、P1-3/P2-9 SSL 与 acme-renew、P1-5/P2-2/P2-3/P2-17/P2-18 ──
_test_perm_audit_lnmp_and_pm2() {
  local pbox="${TMP_ROOT}/perm_lnmp_box"
  mkdir -p "${pbox}/data" "${pbox}/etc/logrotate.d" "${pbox}/etc/cron.d" "${pbox}/bin" "${pbox}/systemd" "${pbox}/home/.pm2"
  (
    set -euo pipefail
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/init/pm2.sh"

    CONF_FILE="${pbox}/no-env.conf" LNMP_SECRETS_FILE="${pbox}/no-sec.conf" conf_load
    DATA_DIR="${pbox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONTAINER_WWW="/data/docker-lnmp/www"
    DEVOPS_USER="$(id -un)"
    PHP_VERSION="8.3"
    EXTRA_PHP_VERSIONS="8.2"
    LNMP_SERVICES="php,mysql,redis,acme"
    MYSQL_ROOT_PWD="mpwd"
    REDIS_PASSWORD="rpwd"
    ACME_EMAIL="ops@example.com"

    local chown_log="${pbox}/chown.log"
    mkdir -p "${pbox}/fakebin"
    cat > "${pbox}/fakebin/chown" <<MOCK
#!/bin/sh
printf '%s\n' "\$*" >> "${chown_log}"
exit 0
MOCK
    printf '#!/bin/sh\nexit 0\n' > "${pbox}/fakebin/docker"
    chmod 0755 "${pbox}/fakebin/chown" "${pbox}/fakebin/docker"
    export PATH="${pbox}/fakebin:${PATH}"
    chgrp() { return 0; }

    # 1) P1-5 group_add + P2-3 COMPOSER_HOME in generated compose for both php and php-82
    lnmp_gen_compose
    local exp_gid
    exp_gid="$(id -g "$DEVOPS_USER")"
    [[ "$(grep -c 'COMPOSER_HOME=/tmp/composer-cache' "$COMPOSE_FILE")" -eq 2 ]] || exit 11
    if [[ "$exp_gid" != "0" && "$exp_gid" != "33" ]]; then
      [[ "$(grep -c "group_add: \\[\"${exp_gid}\"\\]" "$COMPOSE_FILE")" -eq 2 ]] || exit 12
    fi

    # 2) P0-1 + P1-3 + P2-2 in _lnmp_restore_special_perms
    mkdir -p "${DATA_DIR}/caddy/data/caddy" "${DATA_DIR}/caddy/config/caddy" \
      "${DATA_DIR}/php-82/caddy-data/caddy" "${DATA_DIR}/php-82/caddy-config/caddy" \
      "${DATA_DIR}/ssl/ca" "${DATA_DIR}/ssl/shop.example.com_ecc" "${DATA_DIR}/ssl/shop.example.com" \
      "${DATA_DIR}/redis"
    printf 'acme-secret' > "${DATA_DIR}/caddy/data/caddy/acme.json"
    printf 'SAVED_Ali_Secret=topsecret\n' > "${DATA_DIR}/ssl/account.conf"
    printf 'hdr' > "${DATA_DIR}/ssl/http.header"
    printf 'cakey' > "${DATA_DIR}/ssl/ca/ca.key"
    printf 'ecc' > "${DATA_DIR}/ssl/shop.example.com_ecc/shop.example.com.key"
    printf 'cert' > "${DATA_DIR}/ssl/shop.example.com/fullchain.cer"
    printf 'key' > "${DATA_DIR}/ssl/shop.example.com/shop.example.com.key"
    chmod 0644 "${DATA_DIR}/ssl/account.conf" "${DATA_DIR}/ssl/http.header" \
      "${DATA_DIR}/ssl/ca/ca.key" "${DATA_DIR}/ssl/shop.example.com_ecc/shop.example.com.key"

    : > "$chown_log"
    _lnmp_restore_special_perms

    m_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
    # P0-1: store root & docker-lnmp stub 0711, real caddy/ dir 0700, acme.json 0600
    [[ "$(m_of "${DATA_DIR}/caddy/data")" = "711" ]] || exit 21
    [[ "$(m_of "${DATA_DIR}/caddy/data/docker-lnmp")" = "711" ]] || exit 22
    [[ "$(m_of "${DATA_DIR}/caddy/data/caddy")" = "700" ]] || exit 23
    [[ "$(m_of "${DATA_DIR}/caddy/data/caddy/acme.json")" = "600" ]] || exit 24
    [[ "$(m_of "${DATA_DIR}/php-82/caddy-data")" = "711" ]] || exit 25
    [[ "$(m_of "${DATA_DIR}/php-82/caddy-data/docker-lnmp")" = "711" ]] || exit 26
    [[ "$(m_of "${DATA_DIR}/php-82/caddy-data/caddy")" = "700" ]] || exit 27
    [[ "$(m_of "${DATA_DIR}/caddy/config")" = "711" && "$(m_of "${DATA_DIR}/php-82/caddy-config")" = "711" ]] || exit 28

    # P2-2: empty redis dir chowned to 999:999 and mode 0750
    [[ "$(m_of "${DATA_DIR}/redis")" = "750" ]] || exit 29
    grep -q "999:999 ${DATA_DIR}/redis" "$chown_log" || exit 30

    # P1-3: account.conf, http.header, ca/, *_ecc/ locked down to 0600/0700; site cert 0644, site key 0640 (33:33)
    [[ "$(m_of "${DATA_DIR}/ssl/account.conf")" = "600" ]] || exit 31
    [[ "$(m_of "${DATA_DIR}/ssl/http.header")" = "600" ]] || exit 32
    [[ "$(m_of "${DATA_DIR}/ssl/ca")" = "700" && "$(m_of "${DATA_DIR}/ssl/ca/ca.key")" = "600" ]] || exit 33
    [[ "$(m_of "${DATA_DIR}/ssl/shop.example.com_ecc")" = "700" && "$(m_of "${DATA_DIR}/ssl/shop.example.com_ecc/shop.example.com.key")" = "600" ]] || exit 34
    [[ "$(m_of "${DATA_DIR}/ssl/shop.example.com")" = "755" ]] || exit 35
    [[ "$(m_of "${DATA_DIR}/ssl/shop.example.com/fullchain.cer")" = "644" ]] || exit 36
    [[ "$(m_of "${DATA_DIR}/ssl/shop.example.com/shop.example.com.key")" = "640" ]] || exit 37
    grep -q "33:33 .*shop.example.com/shop.example.com.key" "$chown_log" || exit 38

    # 3) P1-3 & P2-9 in generated acme-renew.sh
    local acme_sh="${pbox}/bin/acme-renew.sh"
    LNMP_ACME_RENEW_BIN="$acme_sh" LNMP_ACME_SKIP_CRONTAB=1 _setup_acme_cron >/dev/null
    bash -n "$acme_sh" || exit 81
    chmod 0644 "${DATA_DIR}/ssl/account.conf"
    "$acme_sh" >/dev/null
    [[ "$(m_of "${DATA_DIR}/ssl/account.conf")" = "600" ]] || exit 39
    local glog
    glog="$(find "${DATA_DIR}/logs/_global" -maxdepth 1 -type f -name '*.log' | head -n 1)"
    [[ -n "$glog" && "$(m_of "$glog")" = "660" ]] || exit 40

    # Verify acme-renew.sh _notify_err includes hostname in both WeCom & DingTalk payloads
    local acme_cap="${pbox}/acme-notify.json" acme_host acme_defs="${pbox}/acme-defs.sh"
    acme_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
    mkdir -p "${DATA_DIR}/webhook"
    sed '/^rc=0$/,$d' "$acme_sh" > "$acme_defs"
    printf 'WEBHOOK_NOTIFY_URL=https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=test\n' > "${DATA_DIR}/webhook/listener.env"
    (
      # shellcheck disable=SC1090
      . "$acme_defs"
      curl() {
        local p=""
        while [[ $# -gt 0 ]]; do
          if [[ "$1" = "-d" ]]; then p="$2"; shift 2; continue; fi
          shift
        done
        printf '%s' "$p" > "$acme_cap"
      }
      _notify_err "ACME 续期失败" "acme.sh --renew-all exit=1"
    )
    grep -Fq -- "- 主机: \`${acme_host}\`" "$acme_cap" || exit 82
    grep -Fq -- "- 时间: \`" "$acme_cap" || exit 83
    grep -Fq -- "级别: **严重 (P1)**" "$acme_cap" || exit 86
    rm -f "$acme_cap"
    printf 'WEBHOOK_NOTIFY_URL=https://oapi.dingtalk.com/robot/send?access_token=test\n' > "${DATA_DIR}/webhook/listener.env"
    (
      # shellcheck disable=SC1090
      . "$acme_defs"
      curl() {
        local p=""
        while [[ $# -gt 0 ]]; do
          if [[ "$1" = "-d" ]]; then p="$2"; shift 2; continue; fi
          shift
        done
        printf '%s' "$p" > "$acme_cap"
      }
      _notify_err "ACME 续期失败" "acme.sh --renew-all exit=1" "error"
    )
    grep -Fq -- "\"title\": \"❌ 【严重】 ACME 续期失败 · ${acme_host}\"" "$acme_cap" || exit 84
    grep -Fq -- "- 主机: \`${acme_host}\`" "$acme_cap" || exit 85
    rm -f "${DATA_DIR}/webhook/listener.env" "$acme_cap" "$acme_defs"

    # 4) P1-1: _setup_logrotate separates fixed logs (su root root) from date-named logs (cron.d retention)
    local lr_f="${pbox}/etc/logrotate.d/lnmp" ret_f="${pbox}/etc/cron.d/lnmp-log-retention"
    LNMP_LOGROTATE_FILE="$lr_f" LNMP_LOG_RETENTION_CRON="$ret_f" LNMP_LOGROTATE_FORCE=1 _setup_logrotate >/dev/null
    grep -q '^[[:space:]]*su root root$' "$lr_f" || exit 41
    grep -q "${DATA_DIR}/php/log/\*\.log" "$lr_f" && grep -q "${DATA_DIR}/php-\*/log/\*\.log" "$lr_f" || exit 42
    ! grep -q '/logs/_global/' "$lr_f" && ! grep -q '/webhook/logs/' "$lr_f" || exit 43
    [[ "$(m_of "$ret_f")" = "644" ]] && grep -q -- "-mtime +14 -delete" "$ret_f" || exit 44

    # 5) P2-17 & P2-18: pm2.sh same-dir mktemp + restorecon + ~/.pm2 chown to du:primary_group
    local unit_f="${pbox}/systemd/pm2-test.service" rcon_log="${pbox}/rcon.log"
    printf 'ExecStart=/home/devops/.local/state/fnm_multishells/123/bin/pm2 resurrect\n' > "$unit_f"
    restorecon() { printf '%s\n' "$*" >> "$rcon_log"; return 0; }
    _pm2_sanitize_unit_file "$unit_f" "/home/devops"
    grep -q '/home/devops/.local/share/fnm/aliases/default/bin/pm2' "$unit_f" || exit 45
    grep -q -- "-F ${unit_f}" "$rcon_log" || exit 46
    : > "$chown_log"
    _pm2_fix_home_owner "${pbox}/home"
    grep -q -- "-R ${DEVOPS_USER}:$(id -gn "$DEVOPS_USER") ${pbox}/home/.pm2" "$chown_log" || exit 47
  )
}
assert_ok "P0-1/P1-1/P1-3/P1-5/P2-2/P2-3/P2-9/P2-17/P2-18 LNMP compose, SSL, logrotate & PM2 regressions" \
  _test_perm_audit_lnmp_and_pm2

# ── 10b. Server watchdog: severity tagging, reboot/OOM detection, escalation & recovery ──
_test_server_watchdog() {
  local wbox="${TMP_ROOT}/watchdog_box"
  mkdir -p "${wbox}/bin" "${wbox}/data/webhook" "${wbox}/state"
  (
    set -euo pipefail
    . "${ROOT}/lib/init/watchdog.sh"
    DATA_DIR="${wbox}/data"
    CONF_FILE="${wbox}/lnmp-env.conf"
    DEVOPS_USER="$(id -un)"
    local wd_sh="${wbox}/bin/server-watchdog.sh"
    local wd_defs="${wbox}/wd-defs.sh"
    local wd_log="${wbox}/notifies.jsonl"
    local boot_f="${wbox}/boot_id"
    local oom_f="${wbox}/oom.log"
    local mem_f="${wbox}/meminfo"

    LNMP_WATCHDOG_BIN="$wd_sh" LNMP_WATCHDOG_SKIP_CRONTAB=1 install_watchdog >/dev/null
    bash -n "$wd_sh" || exit 11
    sed '/^mkdir -p "\$STATE_DIR"/,$d' "$wd_sh" > "$wd_defs"

    printf 'WEBHOOK_NOTIFY_URL=https://oapi.dingtalk.com/robot/send?access_token=test\n' > "${DATA_DIR}/webhook/listener.env"
    export WATCHDOG_STATE_DIR="${wbox}/state"
    export WATCHDOG_BOOT_ID_FILE="$boot_f"
    export WATCHDOG_OOM_FILE="$oom_f"
    export WATCHDOG_MEMINFO_FILE="$mem_f"
    export WATCHDOG_COOLDOWN_WARN=3600
    export WATCHDOG_COOLDOWN_CRIT=1800

    # shellcheck disable=SC1090
    . "$wd_defs"
    curl() {
      local p=""
      while [[ $# -gt 0 ]]; do
        if [[ "$1" = "-d" ]]; then p="$2"; shift 2; continue; fi
        shift
      done
      printf '%s\n' "$p" >> "$wd_log"
    }

    # 1) Reboot detection: first run records boot_id silently, second run with changed boot_id fires critical
    printf 'boot-aaa\n' > "$boot_f"
    _wd_check_reboot
    [[ ! -s "$wd_log" ]] || exit 12
    printf 'boot-bbb\n' > "$boot_f"
    _wd_check_reboot
    grep -Fq "🚨 【紧急】 服务器发生重启/崩溃恢复" "$wd_log" || exit 13
    grep -Fq "级别: **紧急 (P0)**" "$wd_log" || exit 14

    # 2) OOM Killer detection + dedup
    : > "$wd_log"
    printf '[12345.678] Out of memory: Killed process 9999 (node) total-vm:4096000kB\n' > "$oom_f"
    _wd_check_oom
    grep -Fq "🚨 【紧急】 触发内核 OOM Killer" "$wd_log" || exit 15
    local cnt1 cnt2
    cnt1="$(wc -l < "$wd_log" | tr -d ' ')"
    _wd_check_oom
    cnt2="$(wc -l < "$wd_log" | tr -d ' ')"
    [[ "$cnt1" = "$cnt2" ]] || exit 16

    # 3) Memory warning -> dedup -> escalation to critical -> recovery
    : > "$wd_log"
    printf 'MemTotal:       1000000 kB\nMemAvailable:     80000 kB\n' > "$mem_f"
    _wd_check_memory
    grep -Fq "⚠️ 【告警】 内存使用率偏高" "$wd_log" || exit 17
    cnt1="$(wc -l < "$wd_log" | tr -d ' ')"
    _wd_check_memory
    cnt2="$(wc -l < "$wd_log" | tr -d ' ')"
    [[ "$cnt1" = "$cnt2" ]] || exit 18
    # Escalate 92% -> 97% must send immediately even inside cooldown
    printf 'MemTotal:       1000000 kB\nMemAvailable:     30000 kB\n' > "$mem_f"
    _wd_check_memory
    grep -Fq "🚨 【紧急】 内存使用率极高" "$wd_log" || exit 19
    # Recover 97% -> 50% must send recovery info
    printf 'MemTotal:       1000000 kB\nMemAvailable:    500000 kB\n' > "$mem_f"
    _wd_check_memory
    grep -Fq "✅ 【恢复】 内存使用率已恢复正常" "$wd_log" || exit 20

    # 4) Docker double-check debounce: 1st probe exited, 2nd probe running -> no alert
    : > "$wd_log"
    export WATCHDOG_RETRY_DELAY=0
    export WATCHDOG_LNMP_SERVICES="php"
    local probe_cnt_f="${wbox}/probe_cnt"
    printf '0\n' > "$probe_cnt_f"
    docker() {
      if [[ "$1" = "info" ]]; then return 0; fi
      local n
      n="$(cat "$probe_cnt_f")"
      n="$((n + 1))"
      printf '%s\n' "$n" > "$probe_cnt_f"
      if [[ "$n" -eq 1 ]]; then
        printf 'restarting|none|0|false|0\n'
      else
        printf 'running|healthy|0|false|0\n'
      fi
    }
    _wd_check_docker
    [[ ! -s "$wd_log" ]] || exit 21

    # 5) Clean manual docker stop (exit=0, non-OOM) -> warning (not critical)
    : > "$wd_log"
    docker() {
      if [[ "$1" = "info" ]]; then return 0; fi
      printf 'exited|none|0|false|0\n'
    }
    _wd_check_docker
    grep -Fq "⚠️ 【告警】 容器已停止（正常退出）: lnmp-php" "$wd_log" || exit 22

    # 6) OOM crash (exit=137, OOMKilled=true) -> escalates immediately to critical
    : > "$wd_log"
    docker() {
      if [[ "$1" = "info" ]]; then return 0; fi
      printf 'exited|none|1|true|137\n'
    }
    _wd_check_docker
    grep -Fq "🚨 【紧急】 容器异常停止/崩溃: lnmp-php" "$wd_log" || exit 23
    grep -Fq "OOMKilled=true" "$wd_log" || exit 24

    # 7) lnmp-updating lock suppresses docker check
    : > "$wd_log"
    mkdir -p "${DATA_DIR}/watchdog"
    printf '%s\n' "$(( $(date +%s) + 300 ))" > "${DATA_DIR}/watchdog/lnmp-updating"
    rm -f "${WATCHDOG_STATE_DIR}/ctr_lnmp-php"
    _wd_check_docker
    [[ ! -s "$wd_log" ]] || exit 25
    rm -f "${DATA_DIR}/watchdog/lnmp-updating"

    # 8) Manual mute / unmute CLI
    watchdog_cmd mute 30m >/dev/null
    _wd_is_muted || exit 26
    watchdog_cmd unmute >/dev/null
    ! _wd_is_muted || exit 27

    # 9) printf %q escaped LNMP_SERVICES=php\,acme unescapes cleanly & missing container reports status=missing
    : > "$wd_log"
    printf 'LNMP_SERVICES=php\\,acme\nEXTRA_PHP_VERSIONS=8.4\n' > "$CONF_FILE"
    unset WATCHDOG_LNMP_SERVICES WATCHDOG_EXTRA_PHP
    docker() {
      if [[ "$1" = "info" ]]; then return 0; fi
      local target="${*: -1}"
      if [[ "$target" = "lnmp-php" || "$target" = "lnmp-acme" || "$target" = "lnmp-php84" ]]; then
        printf 'running|healthy|0|false|0\n'
        return 0
      fi
      # Simulate real docker inspect printing empty line on stdout before exit 1
      printf '\n'
      return 1
    }
    _wd_check_docker
    [[ ! -s "$wd_log" ]] || exit 28
    [[ "$(_wd_inspect_container "lnmp-nonexistent")" = "missing|none|0|false|0" ]] || exit 29
  )
}
assert_ok "server watchdog severity alerts, reboot/OOM detection, escalation & recovery" \
  _test_server_watchdog

# ── 11. FrankenPHP 线程池 / enable_full_duplex / 独立 mercure.env / config set 与 doctor 检查 ──
_test_frankenphp_mercure_support() {
  local mbox="${TMP_ROOT}/mercure_box"
  mkdir -p "${mbox}/data" "${mbox}/etc"
  (
    set -euo pipefail
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/init/doctor.sh"

    local conf="${mbox}/etc/lnmp-env.conf"
    local sec="${mbox}/etc/lnmp-secrets.conf"
    DATA_DIR="${mbox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONTAINER_WWW="${DATA_DIR}/www"
    DEVOPS_USER="$(id -un)"
    LNMP_SERVICES="php,mysql,redis"
    PHP_VERSION="8.3"
    EXTRA_PHP_VERSIONS="8.4"
    PHP_EXTENSIONS="pdo_mysql,opcache,redis"
    MYSQL_IMAGE="mysql:8.0.40"
    REDIS_IMAGE="redis:7.4.2-alpine"
    CADDY_IMAGE="caddy:2.9.1-alpine"
    ACME_EMAIL="ops@example.com"
    MYSQL_ROOT_PWD="MysqlRootSecret123"
    REDIS_PASSWORD="RedisRootSecret123"
    CADDY_ENABLE_FULL_DUPLEX=""
    FRANKENPHP_NUM_THREADS=""
    FRANKENPHP_MAX_THREADS=""
    MERCURE_PUBLISHER_JWT_KEY=""
    MERCURE_SUBSCRIBER_JWT_KEY=""

    # 1) 默认空配置：Caddyfile 仅含裸 frankenphp，无 servers/threads 块；无 mercure.env；php 不挂 env_file
    lnmp_gen_compose
    grep -q $'^\tfrankenphp$' "${DATA_DIR}/caddy/Caddyfile" || exit 11
    ! grep -q 'enable_full_duplex' "${DATA_DIR}/caddy/Caddyfile" || exit 12
    ! grep -q 'num_threads' "${DATA_DIR}/caddy/Caddyfile" || exit 13
    ! grep -q 'max_threads' "${DATA_DIR}/caddy/Caddyfile" || exit 14
    [[ ! -e "${DATA_DIR}/mercure.env" ]] || exit 15

    # 2) 开启 full_duplex + 线程池 + 独立 mercure.env：校验 Caddyfile、0600 权限与主/副 php 容器隔离
    CADDY_ENABLE_FULL_DUPLEX="1"
    FRANKENPHP_NUM_THREADS="16"
    FRANKENPHP_MAX_THREADS="64"
    MERCURE_PUBLISHER_JWT_KEY="PubJwtKey_0123456789abcdef0123456789abcdef"
    MERCURE_SUBSCRIBER_JWT_KEY="SubJwtKey_0123456789abcdef0123456789abcdef"
    lnmp_gen_compose

    grep -q $'^\tservers {$' "${DATA_DIR}/caddy/Caddyfile" || exit 21
    grep -q $'^\t\tenable_full_duplex$' "${DATA_DIR}/caddy/Caddyfile" || exit 22
    grep -q $'^\tfrankenphp {$' "${DATA_DIR}/caddy/Caddyfile" || exit 23
    grep -q $'^\t\tnum_threads 16$' "${DATA_DIR}/caddy/Caddyfile" || exit 24
    grep -q $'^\t\tmax_threads 64$' "${DATA_DIR}/caddy/Caddyfile" || exit 25

    [[ -f "${DATA_DIR}/mercure.env" ]] || exit 26
    [[ "$(file_mode "${DATA_DIR}/mercure.env")" = "600" ]] || exit 27
    grep -qxF "MERCURE_PUBLISHER_JWT_KEY=${MERCURE_PUBLISHER_JWT_KEY}" "${DATA_DIR}/mercure.env" || exit 28
    grep -qxF "MERCURE_SUBSCRIBER_JWT_KEY=${MERCURE_SUBSCRIBER_JWT_KEY}" "${DATA_DIR}/mercure.env" || exit 29
    ! grep -q 'MYSQL_ROOT_PASSWORD' "${DATA_DIR}/mercure.env" || exit 30
    ! grep -q 'REDIS_PASSWORD' "${DATA_DIR}/mercure.env" || exit 31

    # 校验 docker-compose.yml：主 php 仅挂 mercure.env 绝不挂 compose.env；额外 php84 不挂任何 env_file
    python3 - "$COMPOSE_FILE" "${DATA_DIR}/mercure.env" <<'PY' || exit 32
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
mercure_path = sys.argv[2]

def extract_block(svc):
    m = re.search(rf'(?m)^  {svc}:\n(.*?)(?=^  \S|^networks:|\Z)', text, re.S)
    assert m, f"missing service {svc}"
    return m.group(1)

php_blk = extract_block("php")
php84_blk = extract_block("php84")
assert f"- {mercure_path}" in php_blk, php_blk
assert "env_file:" in php_blk, php_blk
assert "compose.env" not in php_blk, php_blk
assert "env_file:" not in php84_blk, php84_blk
assert "mercure.env" not in php84_blk, php84_blk
assert "compose.env" not in php84_blk, php84_blk
PY

    # 3) _lnmp_restore_special_perms 与 doctor 检查 mercure.env 权限漂移并自动收紧为 0600
    chmod 0644 "${DATA_DIR}/mercure.env"
    _lnmp_restore_special_perms
    [[ "$(file_mode "${DATA_DIR}/mercure.env")" = "600" ]] || exit 33

    chmod 0644 "${DATA_DIR}/mercure.env"
    DOCTOR_JSON=1
    DOCTOR_FIX=0
    doctor_reset
    _doctor_check_lnmp_perms "$DATA_DIR" "${mbox}/etc" 1
    [[ "${DOCTOR_FAIL_COUNT:-0}" -ge 1 ]] || exit 34

    DOCTOR_JSON=1
    DOCTOR_FIX=1
    doctor_reset
    _doctor_check_lnmp_perms "$DATA_DIR" "${mbox}/etc" 1
    [[ "$(file_mode "${DATA_DIR}/mercure.env")" = "600" ]] || exit 35
    [[ "${DOCTOR_FIXED_COUNT:-0}" -ge 1 ]] || exit 36

    # 4) 清空 Mercure 密钥后重生成编排自动清理 mercure.env
    MERCURE_PUBLISHER_JWT_KEY=""
    MERCURE_SUBSCRIBER_JWT_KEY=""
    lnmp_gen_compose
    [[ ! -e "${DATA_DIR}/mercure.env" ]] || exit 37

    # 5) lnmp-init config set/get/list 校验、auto 48 位密钥生成、脱敏与生效提示
    local set_out list_txt list_json
    set_out="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" \
      bash "${ROOT}/init.sh" config set \
        CADDY_ENABLE_FULL_DUPLEX=1 \
        FRANKENPHP_NUM_THREADS=16 \
        FRANKENPHP_MAX_THREADS=64 \
        MERCURE_PUBLISHER_JWT_KEY=auto \
        MERCURE_SUBSCRIBER_JWT_KEY=auto \
        --no-apply)"
    [[ "$set_out" == *"sudo lnmp-init update lnmp --no-pull"* ]] || exit 41

    local saved_pub saved_sub
    saved_pub="$(_conf_get "$sec" MERCURE_PUBLISHER_JWT_KEY)"
    saved_sub="$(_conf_get "$sec" MERCURE_SUBSCRIBER_JWT_KEY)"
    [[ ${#saved_pub} -eq 48 && "$saved_pub" =~ ^[A-Za-z0-9]{48}$ ]] || exit 42
    [[ ${#saved_sub} -eq 48 && "$saved_sub" =~ ^[A-Za-z0-9]{48}$ ]] || exit 43
    ! grep -q "$saved_pub" "$conf" || exit 44
    ! grep -q "$saved_sub" "$conf" || exit 45

    [[ "$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get CADDY_ENABLE_FULL_DUPLEX)" = "1" ]] || exit 46
    [[ "$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get FRANKENPHP_NUM_THREADS)" = "16" ]] || exit 47
    [[ "$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get FRANKENPHP_MAX_THREADS)" = "64" ]] || exit 48

    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get MERCURE_PUBLISHER_JWT_KEY >/dev/null 2>&1 || exit 49
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get MERCURE_SUBSCRIBER_JWT_KEY >/dev/null 2>&1 || exit 50

    list_txt="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config list)"
    [[ "$list_txt" == *"MERCURE_PUBLISHER_JWT_KEY"* && "$list_txt" == *"<已设置>"* ]] || exit 51
    [[ "$list_txt" != *"$saved_pub"* && "$list_txt" != *"$saved_sub"* ]] || exit 52

    list_json="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config list --json)"
    python3 - "$list_json" "$saved_pub" "$saved_sub" <<'PY' || exit 53
import json, sys
raw, pub, sub = sys.argv[1:4]
assert pub not in raw and sub not in raw
d = json.loads(raw)
assert d["config"]["CADDY_ENABLE_FULL_DUPLEX"] == "1"
assert d["config"]["FRANKENPHP_NUM_THREADS"] == "16"
assert d["config"]["FRANKENPHP_MAX_THREADS"] == "64"
assert d["secrets_configured"]["MERCURE_PUBLISHER_JWT_KEY"] is True
assert d["secrets_configured"]["MERCURE_SUBSCRIBER_JWT_KEY"] is True
PY

    # 参数校验拦截：非法值、max < num、短密钥、含引号密钥
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set CADDY_ENABLE_FULL_DUPLEX=2 --no-apply >/dev/null 2>&1 || exit 54
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set FRANKENPHP_NUM_THREADS=0 --no-apply >/dev/null 2>&1 || exit 55
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set FRANKENPHP_MAX_THREADS=2048 --no-apply >/dev/null 2>&1 || exit 56
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set FRANKENPHP_NUM_THREADS=32 FRANKENPHP_MAX_THREADS=16 --no-apply >/dev/null 2>&1 || exit 57
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set MERCURE_PUBLISHER_JWT_KEY=too_short_key --no-apply >/dev/null 2>&1 || exit 58
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set "MERCURE_SUBSCRIBER_JWT_KEY=bad'quote_012345678901234567890123456789" --no-apply >/dev/null 2>&1 || exit 59

    # 通过 - 清空配置并验证落盘
    LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" \
      bash "${ROOT}/init.sh" config set \
        CADDY_ENABLE_FULL_DUPLEX=0 \
        FRANKENPHP_NUM_THREADS=- \
        FRANKENPHP_MAX_THREADS=- \
        MERCURE_PUBLISHER_JWT_KEY=- \
        MERCURE_SUBSCRIBER_JWT_KEY=- \
        --no-apply >/dev/null
    [[ "$(_conf_get "$conf" CADDY_ENABLE_FULL_DUPLEX)" = "0" ]] || exit 60
    [[ -z "$(_conf_get "$conf" FRANKENPHP_NUM_THREADS)" ]] || exit 61
    [[ -z "$(_conf_get "$conf" FRANKENPHP_MAX_THREADS)" ]] || exit 62
    [[ -z "$(_conf_get "$sec" MERCURE_PUBLISHER_JWT_KEY)" ]] || exit 63
    [[ -z "$(_conf_get "$sec" MERCURE_SUBSCRIBER_JWT_KEY)" ]] || exit 64
  )
}
assert_ok "FrankenPHP threads/full-duplex, isolated mercure.env, config set/get/list & doctor checks" \
  _test_frankenphp_mercure_support

# ── 12. PHP_MEM_LIMIT_MB 智能默认、线程建议、扩展批量安装与预清理、Composer 本地缓存秒恢复与生效摘要 ──
_test_lnmp_adaptive_mem_batch_ext_composer_summary() {
  local abox="${TMP_ROOT}/adaptive_box"
  mkdir -p "${abox}/data" "${abox}/etc"
  (
    set -euo pipefail
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/lnmp.sh"

    local conf="${abox}/etc/lnmp-env.conf"
    local sec="${abox}/etc/lnmp-secrets.conf"
    DATA_DIR="${abox}/data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    CONTAINER_WWW="${DATA_DIR}/www"
    DEVOPS_USER="$(id -un)"

    # 1) _lnmp_php_mem_limit_mb: 无本机 DB 按 50% (512..4096)，有本机 DB 按 20% (512..2048)，显式 PHP_MEM_LIMIT_MB 优先
    _lnmp_host_mem_mb() { printf '3554'; }
    _lnmp_host_cpus() { printf '2'; }
    PHP_MEM_LIMIT_MB=""
    LNMP_SERVICES="php,redis"
    [[ "$(_lnmp_php_mem_limit_mb)" = "1777" ]] || exit 11
    [[ "$(_lnmp_auto_php_num_threads)" = "4" ]] || exit 12
    [[ "$(_lnmp_auto_php_max_threads)" = "12" ]] || exit 13

    LNMP_SERVICES="php,mysql,redis"
    [[ "$(_lnmp_php_mem_limit_mb)" = "710" ]] || exit 14

    LNMP_SERVICES="php,postgres"
    [[ "$(_lnmp_php_mem_limit_mb)" = "710" ]] || exit 15

    # 上下限钳制：无本机 DB 上限 4096，有本机 DB 上限 2048，低配下限 512
    _lnmp_host_mem_mb() { printf '16384'; }
    LNMP_SERVICES="php"
    [[ "$(_lnmp_php_mem_limit_mb)" = "4096" ]] || exit 16
    LNMP_SERVICES="php,mysql"
    [[ "$(_lnmp_php_mem_limit_mb)" = "2048" ]] || exit 17

    _lnmp_host_mem_mb() { printf '512'; }
    LNMP_SERVICES="php"
    [[ "$(_lnmp_php_mem_limit_mb)" = "512" ]] || exit 18
    LNMP_SERVICES="php,mysql"
    [[ "$(_lnmp_php_mem_limit_mb)" = "512" ]] || exit 19

    # 显式 PHP_MEM_LIMIT_MB 优先于自动计算
    PHP_MEM_LIMIT_MB="2560"
    LNMP_SERVICES="php,mysql"
    [[ "$(_lnmp_php_mem_limit_mb)" = "2560" ]] || exit 20

    # 2) _install_php_extensions_one：先清理全部缺失扩展 .ini，再单次批量调用 install-php-extensions ext1 ext2
    local ext_log="${abox}/ext_ops.log"
    : > "$ext_log"
    local ext_done="${abox}/ext_done"
    mkdir -p "$ext_done"
    _seed_php_ext_volume() { return 0; }
    _ensure_php_ext_swap() { return 0; }
    _php_container_os_mirror() { return 0; }
    _php_apt_clear() { return 0; }
    _php_apt_wait() { return 0; }
    _wait_container() { return 0; }
    _php_ext_clear_restart_needed() { return 0; }
    _php_ext_loaded() {
      local _c="$1" _e="$2"
      [[ -f "${ext_done}/${_e}" ]]
    }
    docker() {
      case "${1:-}" in
        restart|update) return 0 ;;
        exec)
          shift
          while [[ $# -gt 0 ]]; do
            case "$1" in
              -u|-e|-w) shift 2 ;;
              -*) shift ;;
              *) break ;;
            esac
          done
          local ctr="${1:-}"; shift || true
          [[ "$ctr" = "lnmp-php" ]] || return 1
          case "${1:-}" in
            sh)
              # 预清理调用：sh -c <script> sh <ext> <check_code>
              if [[ "${2:-}" = "-c" && "${4:-}" = "sh" && -n "${5:-}" ]]; then
                printf 'CLEAN:%s\n' "${5}" >> "$ext_log"
              fi
              return 0
              ;;
            install-php-extensions)
              shift
              printf 'BATCH:%s\n' "$*" >> "$ext_log"
              local _x
              for _x in "$@"; do
                : > "${ext_done}/${_x}"
              done
              return 0
              ;;
          esac
          ;;
      esac
      return 0
    }
    PHP_EXTENSIONS="gd,zip,redis"
    : > "${ext_done}/redis"
    _install_php_extensions_one "lnmp-php" >/dev/null
    # 必须先清理 gd 和 zip，再单次批量安装 "gd zip"
    [[ "$(cat "$ext_log")" = $'CLEAN:gd\nCLEAN:zip\nBATCH:gd zip' ]] || exit 21

    # 3) _ensure_php_container_composer：命中本地缓存秒恢复不联网；未命中联网安装后写入缓存
    local comp_log="${abox}/comp.log"
    : > "$comp_log"
    _docker_name_running() { [[ "$1" = "lnmp-php" ]]; }
    _install_composer_in_php_container() {
      printf 'ONLINE_INSTALL:%s\n' "$1" >> "$comp_log"
      return 0
    }
    # 3a) 命中 /tmp/composer-cache/composer.phar
    docker() {
      if [[ "${1:-}" = "exec" ]]; then
        if [[ "$*" == *"command -v composer"* ]]; then
          return 1
        fi
        if [[ "$*" == *"composer.phar --version"* ]]; then
          printf 'CACHE_CHECK\n' >> "$comp_log"
          return 0
        fi
        if [[ "$*" == *"install -m 0755 /tmp/composer-cache/composer.phar /usr/local/bin/composer"* ]]; then
          printf 'CACHE_RESTORE\n' >> "$comp_log"
          return 0
        fi
      fi
      return 0
    }
    local comp_out
    comp_out="$(_ensure_php_container_composer "lnmp-php")"
    [[ "$comp_out" == *"Composer 已从本地缓存恢复（lnmp-php）"* ]] || exit 31
    grep -qxF "CACHE_CHECK" "$comp_log" || exit 32
    grep -qxF "CACHE_RESTORE" "$comp_log" || exit 33
    ! grep -q "ONLINE_INSTALL" "$comp_log" || exit 34

    # 3b) 未命中缓存：走联网安装并回写缓存
    : > "$comp_log"
    docker() {
      if [[ "${1:-}" = "exec" ]]; then
        if [[ "$*" == *"command -v composer"* ]]; then
          return 1
        fi
        if [[ "$*" == *"composer.phar --version"* ]]; then
          return 1
        fi
        if [[ "$*" == *"cp -f /usr/local/bin/composer /tmp/composer-cache/composer.phar"* ]]; then
          printf 'CACHE_WRITE\n' >> "$comp_log"
          return 0
        fi
      fi
      return 0
    }
    comp_out="$(_ensure_php_container_composer "lnmp-php")"
    [[ "$comp_out" == *"Composer 已恢复就绪（lnmp-php）"* ]] || exit 35
    grep -qxF "ONLINE_INSTALL:lnmp-php" "$comp_log" || exit 36
    grep -qxF "CACHE_WRITE" "$comp_log" || exit 37

    # 4) _lnmp_print_effective_summary 输出校验（含宿主机规格、内存 auto/manual、线程建议、Mercure 脱敏、扩展与 Composer）
    _lnmp_host_mem_mb() { printf '3554'; }
    _lnmp_host_cpus() { printf '2'; }
    LNMP_SERVICES="php,redis"
    PHP_VERSION="8.3"
    EXTRA_PHP_VERSIONS=""
    PHP_EXTENSIONS="gd,zip,redis"
    PHP_MEM_LIMIT_MB=""
    FRANKENPHP_NUM_THREADS=""
    FRANKENPHP_MAX_THREADS=""
    CADDY_ENABLE_FULL_DUPLEX="1"
    MERCURE_PUBLISHER_JWT_KEY="SecretPubKey_0123456789abcdef0123456789abcdef"
    MERCURE_SUBSCRIBER_JWT_KEY="SecretSubKey_0123456789abcdef0123456789abcdef"
    docker() {
      if [[ "${1:-}" = "exec" ]]; then
        if [[ "$*" == *"command -v composer"* ]]; then return 0; fi
        if [[ "$*" == *"composer --version"* ]]; then printf 'Composer version 2.8.6\n'; return 0; fi
      fi
      return 0
    }
    local sum_out
    sum_out="$(_lnmp_print_effective_summary)"
    [[ "$sum_out" == *"2 vCPU / 3554 MB"* ]] || exit 41
    [[ "$sum_out" == *"1777 MB (auto: 无本机 DB 按 50%)"* ]] || exit 42
    [[ "$sum_out" == *"num_threads=auto (建议 4)"* ]] || exit 43
    [[ "$sum_out" == *"max_threads=auto (建议 12)"* ]] || exit 44
    [[ "$sum_out" == *"enable_full_duplex : 已开启 (1)"* ]] || exit 45
    [[ "$sum_out" == *"Mercure JWT 密钥   : 已就绪"* ]] || exit 46
    [[ "$sum_out" != *"SecretPubKey"* && "$sum_out" != *"SecretSubKey"* ]] || exit 47
    [[ "$sum_out" == *"3/3 已就绪"* ]] || exit 48
    [[ "$sum_out" == *"Composer version 2.8.6"* ]] || exit 49

    # 5) cmd-config.sh set/get/list PHP_MEM_LIMIT_MB 校验、生效汇总与 (auto: ...) 友好标注
    local set_out list_txt list_json
    set_out="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" \
      bash "${ROOT}/init.sh" config set PHP_MEM_LIMIT_MB=2048 --no-apply)"
    [[ "$set_out" == *"sudo lnmp-init update lnmp --no-pull"* ]] || exit 51
    [[ "$set_out" == *"PHP_MEM_LIMIT_MB=2048 MB (manual)"* ]] || exit 52
    [[ "$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config get PHP_MEM_LIMIT_MB)" = "2048" ]] || exit 53

    # 非法范围拦截
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set PHP_MEM_LIMIT_MB=128 --no-apply >/dev/null 2>&1 || exit 54
    ! LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config set PHP_MEM_LIMIT_MB=99999 --no-apply >/dev/null 2>&1 || exit 55

    # 传 - 恢复自动计算后，config list 显示 (auto: ...)，--json 保持原值 ""
    set_out="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" \
      bash "${ROOT}/init.sh" config set PHP_MEM_LIMIT_MB=- --no-apply)"
    [[ "$set_out" == *"PHP_MEM_LIMIT_MB="* && "$set_out" == *"(auto:"* ]] || exit 56
    list_txt="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config list)"
    [[ "$list_txt" == *"PHP_MEM_LIMIT_MB"* && "$list_txt" == *"(auto:"* ]] || exit 57
    [[ "$list_txt" == *"FRANKENPHP_NUM_THREADS"* && "$list_txt" == *"FRANKENPHP_MAX_THREADS"* ]] || exit 58
    list_json="$(LNMP_CONF_FILE="$conf" LNMP_SECRETS_FILE="$sec" LNMP_DATA_DIR="$DATA_DIR" bash "${ROOT}/init.sh" config list --json)"
    python3 - "$list_json" <<'PY' || exit 59
import json, sys
d = json.loads(sys.argv[1])
assert "PHP_MEM_LIMIT_MB" in d["config"]
assert d["config"]["PHP_MEM_LIMIT_MB"] == ""
PY
  )
}
assert_ok "PHP_MEM_LIMIT_MB adaptive defaults, batch ext install, composer local cache & effective summary" \
  _test_lnmp_adaptive_mem_batch_ext_composer_summary

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "init-runtimes ok"
