#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

BASH_BIN="${BASH:-bash}"
for _cand in /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash bash; do
  if command -v "$_cand" >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    _v="$("$_cand" -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
    if [[ "$_v" -ge 4 ]]; then
      BASH_BIN="$(command -v "$_cand")"
      break
    fi
  fi
done

if [[ "${BASH_VERSINFO[0]:-0}" -lt 4 && "$BASH_BIN" != "$BASH" ]]; then
  exec "$BASH_BIN" "$0" "$@"
fi

fail=0
assert_ok() {
  local msg="$1"; shift
  if "$@"; then
    return 0
  fi
  echo "FAIL: ${msg}" >&2
  fail=1
}
assert_fail() {
  local msg="$1"; shift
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

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# ── 1. 无控制终端（setsid / 无 /dev/tty）执行 init.sh --help 与 status 不触发 SIGPIPE(141) ──
if command -v python3 >/dev/null 2>&1; then
  rc_help="$(python3 - "$BASH_BIN" "${ROOT}/init.sh" <<'PY'
import subprocess, sys
bash_bin, script = sys.argv[1], sys.argv[2]
p = subprocess.run([bash_bin, script, "--help"], start_new_session=True, capture_output=True, text=True)
sys.stdout.write(f"{p.returncode}:{'用法:' in p.stdout}")
PY
)"
  assert_eq "no-pty init.sh --help exits 0 with usage" "$rc_help" "0:True"

  fakebin="${TMP_ROOT}/fakebin_nopty"
  mkdir -p "$fakebin" "${TMP_ROOT}/nopty_data"
  cat > "${fakebin}/id" <<'EOF'
#!/bin/sh
if [ "$#" -eq 1 ] && [ "${1:-}" = "-u" ]; then echo 0; exit 0; fi
exec /usr/bin/id "$@"
EOF
  cat > "${fakebin}/docker" <<'EOF'
#!/bin/sh
exit 1
EOF
  cat > "${fakebin}/systemctl" <<'EOF'
#!/bin/sh
exit 1
EOF
  chmod +x "${fakebin}/id" "${fakebin}/docker" "${fakebin}/systemctl"

  rc_status="$(python3 - "$BASH_BIN" "${ROOT}/init.sh" "$fakebin" "${TMP_ROOT}/nopty_data" "${TMP_ROOT}/nopty.conf" "${TMP_ROOT}/nopty.secrets" <<'PY'
import os, subprocess, sys
bash_bin, script, fakebin, ddir, cfile, sfile = sys.argv[1:7]
env = os.environ.copy()
env["PATH"] = fakebin + ":" + env.get("PATH", "")
env["LNMP_DATA_DIR"] = ddir
env["LNMP_CONF_FILE"] = cfile
env["LNMP_SECRETS_FILE"] = sfile
p = subprocess.run([bash_bin, script, "status"], start_new_session=True, capture_output=True, text=True, env=env)
sys.stdout.write(f"{p.returncode}:{'环境状态' in p.stdout}")
PY
)"
  assert_eq "no-pty init.sh status tee redirection exits 0 without SIGPIPE" "$rc_status" "0:True"
  assert_ok "no-pty init.log created and non-empty" test -s "${TMP_ROOT}/nopty_data/logs/init.log"
fi

# ── 2. 软链接（含多级相对软链接）解析 SCRIPT_DIR ──
mkdir -p "${TMP_ROOT}/usr_local_bin"
ln -s "${ROOT}/init.sh" "${TMP_ROOT}/usr_local_bin/init-real-link.sh"
ln -s "./init-real-link.sh" "${TMP_ROOT}/usr_local_bin/init.sh"
symlink_out="$("$BASH_BIN" "${TMP_ROOT}/usr_local_bin/init.sh" --help)"
[[ "$symlink_out" == *"update java"* ]] || { echo "FAIL: symlink init.sh --help missing update java" >&2; fail=1; }

# ── 3. CLI 参数解析（空格传参、--yes、--redis-password、--devops-pwd、--node-mirror=-、去尾斜杠、非法值拦截）──
cli_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/accounts.sh"
    . "${ROOT}/lib/init/interactive.sh"
    eval "$(awk "/^_init_assert_no_newline\(\)/,/^main\(\) \{/" "${ROOT}/init.sh" | sed "\$d")"
    YES=0
    _init_parse_cli_args install lnmp \
      --yes \
      --ssh-port 22022 \
      --mysql-pwd "my secret" \
      --redis-password "redis secret" \
      --devops-pwd "devops secret" \
      --gh-proxy "https://ghfast.top/" \
      --node-mirror - \
      --npm-registry - \
      --docker-mirrors -
    printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" \
      "$YES" "$SSH_PORT" "$MYSQL_ROOT_PWD" "$REDIS_PASSWORD" "$DEVOPS_PWD" \
      "$GH_PROXY" "$FNM_NODE_DIST_MIRROR" "${NPM_REGISTRY:-<empty>}" \
      "${DOCKER_MIRRORS_STR:-<empty>}" "${INIT_POS_ARGS[*]}"
  ' _ "$ROOT"
)"
assert_eq "CLI space-form and reset flags parsed" "$cli_probe" \
  "1|22022|my secret|redis secret|devops secret|https://ghfast.top|https://nodejs.org/dist|<empty>|<empty>|install lnmp"

assert_fail "reject invalid --npm-registry scheme" "$BASH_BIN" -c '
  set -euo pipefail
  ROOT="$1"
  . "${ROOT}/lib/common.sh"
  . "${ROOT}/lib/init/accounts.sh"
  . "${ROOT}/lib/init/interactive.sh"
  eval "$(awk "/^_init_assert_no_newline\(\)/,/^main\(\) \{/" "${ROOT}/init.sh" | sed "\$d")"
  _init_parse_cli_args install node --npm-registry ftp://bad.example.com 2>/dev/null
' _ "$ROOT"

assert_fail "reject missing value before next flag" "$BASH_BIN" -c '
  set -euo pipefail
  ROOT="$1"
  . "${ROOT}/lib/common.sh"
  . "${ROOT}/lib/init/accounts.sh"
  . "${ROOT}/lib/init/interactive.sh"
  eval "$(awk "/^_init_assert_no_newline\(\)/,/^main\(\) \{/" "${ROOT}/init.sh" | sed "\$d")"
  _init_parse_cli_args install ssh --ssh-port --yes 2>/dev/null
' _ "$ROOT"

update_java_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    DATA_DIR="${TMP}/java-upd-data"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/accounts.sh"
    . "${ROOT}/lib/init/interactive.sh"
    eval "$(awk "/^_init_assert_no_newline\(\)/,/^main \"\\\$@\"/" "${ROOT}/init.sh" | sed "\$d")"
    id() { if [[ "${1:-}" = "-u" ]]; then echo 0; else command id "$@"; fi; }
    conf_load() { return 0; }
    conf_save() { return 0; }
    _init_ensure_logs_dir_perms() { return 0; }
    _fix_alinux4_docker_repo() { return 0; }
    JAVA_CALL_ARG="<none>"
    install_java() { JAVA_CALL_ARG="${1:-<empty>}"; }
    main update java
    printf "%s" "$JAVA_CALL_ARG"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "init.sh update java dispatches install_java update" "$update_java_probe" "update"

# 测试 --php-image（含空格传参与 - 清空）与 update lnmp --no-pull 参数解析与落盘
php_img_cli_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    CONF_FILE="${TMP}/php-img-env.conf"
    LNMP_SECRETS_FILE="${TMP}/php-img-secrets.conf"
    DATA_DIR="${TMP}/php-img-data"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    . "${ROOT}/lib/init/accounts.sh"
    . "${ROOT}/lib/init/interactive.sh"
    eval "$(awk "/^_init_assert_no_newline\(\)/,/^main \"\\\$@\"/" "${ROOT}/init.sh" | sed "\$d")"
    id() { if [[ "${1:-}" = "-u" ]]; then echo 0; else command id "$@"; fi; }
    _init_ensure_logs_dir_perms() { return 0; }
    _fix_alinux4_docker_repo() { return 0; }
    CAPTURED_NOPULL="0"
    CAPTURED_PHP_IMG=""
    CAPTURED_SUB=""
    update_lnmp() {
      CAPTURED_NOPULL="${LNMP_NO_PULL:-0}"
      CAPTURED_PHP_IMG="${PHP_IMAGE:-}"
      CAPTURED_SUB="${1:-<all>}"
      conf_save
    }
    LNMP_NO_PULL=0
    main update lnmp php --no-pull --php-image registry.cn-hangzhou.aliyuncs.com/myacr/frankenphp:1.14.2-php8.5
    c1="${CAPTURED_NOPULL}|${CAPTURED_SUB}|${CAPTURED_PHP_IMG}"
    saved1="$(_conf_get "$CONF_FILE" PHP_IMAGE)"
    LNMP_NO_PULL=0
    main update lnmp --php-image=-
    c2="${CAPTURED_NOPULL}|${CAPTURED_SUB}|${CAPTURED_PHP_IMG:-<empty>}"
    saved2="$(_conf_get "$CONF_FILE" PHP_IMAGE)"
    printf "%s|%s|%s|%s" "$c1" "$saved1" "$c2" "${saved2:-<empty>}"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "CLI --no-pull and --php-image parsed, dispatched, persisted, and cleared with -" "$php_img_cli_probe" \
  "1|php|registry.cn-hangzhou.aliyuncs.com/myacr/frankenphp:1.14.2-php8.5|registry.cn-hangzhou.aliyuncs.com/myacr/frankenphp:1.14.2-php8.5|0|<all>|<empty>|<empty>"

assert_fail "reject invalid --php-image reference" "$BASH_BIN" -c '
  set -euo pipefail
  ROOT="$1"
  . "${ROOT}/lib/common.sh"
  . "${ROOT}/lib/init/accounts.sh"
  . "${ROOT}/lib/init/interactive.sh"
  eval "$(awk "/^_init_assert_no_newline\(\)/,/^main\(\) \{/" "${ROOT}/init.sh" | sed "\$d")"
  _init_parse_cli_args update lnmp --php-image "../evil:tag" 2>/dev/null
' _ "$ROOT"

# ── 4. config.sh 契约：LNMP_SERVICES 默认为空、环境变量 LNMP_DATA_DIR 优先级、secrets 0600、不污染 umask ──
conf_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    CONF_FILE="${TMP}/lnmp-env.conf"
    LNMP_SECRETS_FILE="${TMP}/lnmp-secrets.conf"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    umask 0022
    unset LNMP_SERVICES LNMP_DATA_DIR
    DATA_DIR="${TMP}/default-data"
    conf_load
    initial_svcs="${LNMP_SERVICES:-<empty>}"
    MYSQL_ROOT_PWD="root_db_secret"
    conf_save
    um_after="$(umask)"
    sec_mode="$(stat -c "%a" "$LNMP_SECRETS_FILE" 2>/dev/null || stat -f "%Lp" "$LNMP_SECRETS_FILE")"

    # 模拟调用方显式传 LNMP_DATA_DIR 覆盖已保存配置
    _CALLER_LNMP_DATA_DIR="${TMP}/override-data"
    LNMP_DATA_DIR="${TMP}/override-data"
    conf_load
    override_dd="$DATA_DIR"

    # 测试 _append_service 去重及 php 自动移除残留 caddy，且 install caddy 不被空默认绑架
    _append_service "caddy"
    _append_service "caddy"
    after_caddy="$LNMP_SERVICES"
    _append_service "php"
    _append_service "php"
    after_php="$LNMP_SERVICES"

    printf "%s|%s|%s|%s|%s|%s" "$initial_svcs" "$um_after" "$sec_mode" "$override_dd" "$after_caddy" "$after_php"
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "config.sh contract (empty default LNMP_SERVICES, umask, 600 secrets, DATA_DIR priority, _append_service)" \
  "$conf_probe" "<empty>|0022|600|${TMP_ROOT}/override-data|caddy|php"

# 验证全新机器先 install docker（触发 conf_save）再 install caddy 不会误判已部署 php
caddy_flow_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    CONF_FILE="${TMP}/flow-env.conf"
    LNMP_SECRETS_FILE="${TMP}/flow-secrets.conf"
    DATA_DIR="${TMP}/flow-data"
    COMPOSE_FILE="${DATA_DIR}/docker-compose.yml"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    docker() { return 1; }
    conf_load
    conf_save
    conf_load
    if _php_service_deployed; then
      echo "HIJACKED_BY_PHP"
    else
      _lnmp_service_remove "php"
      _append_service "caddy"
      echo "CADDY_OK:${LNMP_SERVICES}"
    fi
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "install caddy not hijacked after initial conf_save" "$caddy_flow_probe" "CADDY_OK:caddy"

# ── 5. SSH / Accounts / Firewall / BBR / Detect 关键逻辑断言 ──
ssh_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/ssh.sh"
    . "${ROOT}/lib/init/firewall.sh"
    . "${ROOT}/lib/init/bbr.sh"
    . "${ROOT}/lib/init/detect.sh"

    # 5a. 注释主配置累加的 Port 与 AllowUsers
    sc="${TMP}/sshd_config"
    cat > "$sc" <<EOF
Port 22
#Port 2222
AllowUsers legacyuser
UsePAM yes
EOF
    _ssh_comment_directives_in_file "$sc" both
    grep -qE "^[[:space:]]*Port " "$sc" && exit 11
    grep -qE "^[[:space:]]*AllowUsers " "$sc" && exit 12

    # 5b. ss -lnt 端口监听精确匹配（22 不误匹配 2222/1022）
    ss() {
      cat <<EOF
State  Recv-Q Send-Q Local Address:Port Peer Address:Port
LISTEN 0      128    0.0.0.0:22         0.0.0.0:*
LISTEN 0      128    [::]:1022          [::]:*
EOF
    }
    _ssh_port_is_listening 22 || exit 13
    _ssh_port_is_listening 22022 && exit 14

    # 5c. 直连路由无 via 时正确提取 dev 后的网卡名，且新版 firewalld active-zones 带括号后缀可解析
    ip() { echo "1.1.1.1 dev eth0 src 10.0.0.5 uid 0"; }
    firewall-cmd() {
      case "$*" in
        *--get-zone-of-interface=eth0*) echo "no zone" ;;
        *--get-active-zones*) printf "external (default, active)\n  interfaces: eth0\n" ;;
      esac
    }
    z="$(_firewall_target_zones)"
    [[ "$z" = "external" ]] || exit 15

    # 5d. BBR 清理 sysctl.conf 中的覆盖项
    sysf="${TMP}/sysctl.conf"
    cat > "$sysf" <<EOF
vm.swappiness = 10
net.core.default_qdisc = pfifo_fast
net.ipv4.tcp_congestion_control = cubic
EOF
    _bbr_strip_sysctl_conf "$sysf"
    grep -q "tcp_congestion_control" "$sysf" && exit 16
    grep -q "vm.swappiness = 10" "$sysf" || exit 17

    # 5e. compose_cmd 拒绝 docker-compose v1，接受 v2
    docker() { return 1; }
    docker-compose() { echo "docker-compose version 1.29.2"; }
    if _docker_compose_v2_standalone_ok; then exit 18; fi
    docker-compose() { echo "2.29.2"; }
    _docker_compose_v2_standalone_ok || exit 19

    # 5f. chage 策略：常规/root/devops/wheel 为 -M 99999，专用等保账号为 -M 90
    CHAGE_LOG="${TMP}/chage.log"
    id() { return 0; }
    chage() { echo "$*" >> "$CHAGE_LOG"; }
    DEVOPS_USER="devops"
    WHEEL_USER="admin"
    _account_passwd_ready "devops"
    _account_passwd_cyber_policy "root"
    _account_passwd_cyber_policy "devops"
    _account_passwd_cyber_policy "admin"
    _account_passwd_cyber_policy "cyber_audit"
    grep -q -- "-M 90.*devops" "$CHAGE_LOG" && exit 20
    grep -q -- "-M 90.*root" "$CHAGE_LOG" && exit 21
    grep -q -- "-M 90.*admin" "$CHAGE_LOG" && exit 22
    grep -q -- "-M 90.*cyber_audit" "$CHAGE_LOG" || exit 23

    # 5g. ROOT_LOGIN=no 直连 root：无带公钥 sudo 管理员时拒绝，有 wheel+公钥时放行
    SUDO_USER=""
    ROOT_LOGIN="no"
    WHEEL_USER="opsadmin"
    _ssh_user_has_key() { [[ "$1" = "opsadmin" ]]; }
    _ssh_user_has_sudo() { [[ "$1" = "opsadmin" ]]; }
    if ( _ssh_assert_operator_can_login "devops" >/dev/null 2>&1 ); then exit 24; fi
    _ssh_assert_operator_can_login "devops opsadmin" >/dev/null 2>&1 || exit 25

    # 5h. _sudo_keep_cloud_nopasswd 拒绝 usermod -L 的 !* 哈希，仅保留 ! / * / !!
    SUDOERS_CAPTURED=""
    _write_sudoers_file() { SUDOERS_CAPTURED="$2"; }
    DEVOPS_USER="devops"
    WHEEL_USER="admin"
    getent() {
      if [[ "$1" = "shadow" ]]; then
        case "$2" in
          ubuntu) echo "ubuntu:!:19000:0:99999:7:::" ;;
          ecs-user) printf "%s\n" "ecs-user:!\$6\$lockedhashvalue:19000:0:99999:7:::" ;;
          admin) echo "admin:!:19000:0:99999:7:::" ;;
        esac
      fi
    }
    _sudo_keep_cloud_nopasswd
    [[ "$SUDOERS_CAPTURED" == *"ubuntu ALL=(ALL) NOPASSWD:ALL"* ]] || exit 26
    [[ "$SUDOERS_CAPTURED" == *"ecs-user"* ]] && exit 27
    [[ "$SUDOERS_CAPTURED" == *"admin"* ]] && exit 28

    # 5i. _firewall_allow_port 先 --query-port 再按需 --add-port，对已开启端口跳过重复放行且零 ALREADY_ENABLED 告警
    FW_PERM=" 80/tcp 443/tcp "
    FW_RUN=" 80/tcp "
    FW_ADD_LOG="${TMP}/fw_add.log"
    FW_WARN_LOG="${TMP}/fw_warn.log"
    : > "$FW_ADD_LOG"
    : > "$FW_WARN_LOG"
    _firewall_port_zones() { echo "public"; }
    systemctl() { [[ "${1:-}" = "is-active" ]] && return 0; return 0; }
    firewall-cmd() {
      local all=" $* " is_perm=0 p=""
      [[ "$all" == *" --permanent "* ]] && is_perm=1
      case "$all" in
        *" --query-port="*)
          p="${all#* --query-port=}"
          p="${p%% *}"
          if [[ "$is_perm" -eq 1 ]]; then
            [[ "$FW_PERM" == *" ${p} "* ]]
          else
            [[ "$FW_RUN" == *" ${p} "* ]]
          fi
          return $?
          ;;
        *" --add-port="*)
          p="${all#* --add-port=}"
          p="${p%% *}"
          if [[ "$is_perm" -eq 1 ]]; then
            printf "perm:%s\n" "$p" >> "$FW_ADD_LOG"
            if [[ "$FW_PERM" == *" ${p} "* ]]; then
              printf "Warning: ALREADY_ENABLED: %s already in public\n" "$p" >&2
            else
              FW_PERM+="${p} "
            fi
          else
            printf "run:%s\n" "$p" >> "$FW_ADD_LOG"
            if [[ "$FW_RUN" == *" ${p} "* ]]; then
              printf "Warning: ALREADY_ENABLED: %s already in public\n" "$p" >&2
            else
              FW_RUN+="${p} "
            fi
          fi
          return 0
          ;;
      esac
      return 0
    }
    # 80/tcp 在 permanent 与 runtime 均已放行 -> 0 次 --add-port，0 stderr
    _firewall_allow_port 80 2>>"$FW_WARN_LOG" || exit 29
    [[ ! -s "$FW_ADD_LOG" && ! -s "$FW_WARN_LOG" ]] || exit 30
    # 443/tcp 仅在 permanent 已放行、runtime 未放行 -> 仅补调 run:443/tcp，0 stderr
    _firewall_allow_port 443 2>>"$FW_WARN_LOG" || exit 31
    [[ "$(cat "$FW_ADD_LOG")" = "run:443/tcp" && ! -s "$FW_WARN_LOG" ]] || exit 32
    # 22022/tcp 全新放行后再重复放行一次 -> 首次 perm+run 各一次，二次 0 新增且 0 ALREADY_ENABLED
    : > "$FW_ADD_LOG"
    _firewall_allow_port 22022 2>>"$FW_WARN_LOG" || exit 33
    _firewall_allow_port 22022 2>>"$FW_WARN_LOG" || exit 34
    [[ "$(tr "\n" "," < "$FW_ADD_LOG")" = "perm:22022/tcp,run:22022/tcp," && ! -s "$FW_WARN_LOG" ]] || exit 35

    echo "SSH_SYS_OK"
  ' _ "$ROOT" "$TMP_ROOT" || echo "PROBE_ERR:$?"
)"
assert_eq "SSH/Firewall/BBR/Detect/Chage unit checks" "$ssh_probe" "SSH_SYS_OK"

# ── 6. saferm 提取测试：含换行文件名容量清理不越界 + 跨文件系统选 n 跳过不 mv + EOF 不死循环 ──
SAFERM_BIN="${TMP_ROOT}/saferm"
awk '/^  cat > \/usr\/local\/bin\/saferm <<'\''SAFEEOF'\''$/{flag=1; next} /^SAFEEOF$/{flag=0} flag' \
  "${ROOT}/lib/init/saferm.sh" > "$SAFERM_BIN"
chmod +x "$SAFERM_BIN"

TRASH_TEST="${TMP_ROOT}/trash"
VICTIM_DIR="${TMP_ROOT}/victim_data"
mkdir -p "${TRASH_TEST}/files" "${TRASH_TEST}/logs" "$VICTIM_DIR"
echo "DO_NOT_DELETE" > "${VICTIM_DIR}/keep.txt"

# 构造含换行符的恶意文件名与超限填充文件（阈值设为 1MB）
evil_name=$'evil\n0 ..'
: > "${TRASH_TEST}/files/${evil_name}"
dd if=/dev/zero of="${TRASH_TEST}/files/filler.bin" bs=1048576 count=2 >/dev/null 2>&1

(
  cd "$VICTIM_DIR"
  SAFERM_TRASH_DIR="$TRASH_TEST" SAFERM_MAX_TRASH_SIZE_MB=1 "$BASH_BIN" "$SAFERM_BIN" -c >/dev/null
)
assert_ok "victim file untouched after newline-filename trash cleanup" test -f "${VICTIM_DIR}/keep.txt"
assert_fail "oversized filler removed by trash cleanup" test -f "${TRASH_TEST}/files/filler.bin"

# 跨文件系统选 n 时必须跳过且不执行跨盘 mv
CROSS_FILE="${TMP_ROOT}/cross_disk_file.txt"
echo "STAY_ON_DATA_DISK" > "$CROSS_FILE"
printf 'n\n' | SAFERM_TRASH_DIR="$TRASH_TEST" SAFERM_AUTO_CLEANUP="" SAFERM_TEST_CROSS_DEV=1 \
  "$BASH_BIN" "$SAFERM_BIN" "$CROSS_FILE" >/dev/null
assert_ok "cross-device answer n keeps original file in place" test -f "$CROSS_FILE"
trash_count="$(find "${TRASH_TEST}/files" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]')"
assert_eq "cross-device answer n did not move file into trash" "$trash_count" "0"

# 跨文件系统非交互 EOF 立即退出不死循环，且原文件保留
assert_fail "cross-device EOF exits non-zero without infinite loop" \
  env SAFERM_TRASH_DIR="$TRASH_TEST" SAFERM_AUTO_CLEANUP="" SAFERM_TEST_CROSS_DEV=1 \
  "$BASH_BIN" "$SAFERM_BIN" "$CROSS_FILE" </dev/null >/dev/null 2>&1
assert_ok "cross-device EOF keeps original file untouched" test -f "$CROSS_FILE"

# ── 7. init.sh status --json 纯净 JSON 输出与特殊字符转义校验 ──
SPECIAL_DATA_DIR="${TMP_ROOT}/status \"quote\" \\dir"
mkdir -p "$SPECIAL_DATA_DIR"
status_json_out="$(
  LNMP_DATA_DIR="$SPECIAL_DATA_DIR" \
    LNMP_CONF_FILE="${TMP_ROOT}/nonexistent-status.conf" \
    LNMP_SECRETS_FILE="${TMP_ROOT}/nonexistent-status.secrets" \
    LNMP_BIN_DIR="${TMP_ROOT}/status-empty-bin" \
    "$BASH_BIN" "${ROOT}/init.sh" status --json
)"
assert_ok "status --json parses strictly with python3 -m json.tool" \
  python3 -m json.tool <<< "$status_json_out" >/dev/null

status_keys_check="$(
  python3 - "$status_json_out" "$SPECIAL_DATA_DIR" <<'PY'
import json, sys
raw, expected_dir = sys.argv[1], sys.argv[2]
data = json.loads(raw)
required = [
    "version", "os", "kernel", "bbr", "firewall", "ssh_port", "root_login",
    "docker", "compose_v2", "data_dir", "disk_free_pct", "lnmp_services",
    "containers", "node", "pm2", "accounts", "cli_links",
]
missing = [k for k in required if k not in data]
assert not missing, f"missing keys: {missing}"
assert data["data_dir"] == expected_dir, f"data_dir mismatch: {data['data_dir']} != {expected_dir}"
assert isinstance(data["bbr"], bool)
assert isinstance(data["compose_v2"], bool)
assert isinstance(data["lnmp_services"], list)
assert isinstance(data["containers"], dict) and "lnmp-php" in data["containers"]
assert "devops" in data["accounts"] and "wheel" in data["accounts"]
assert data["cli_links"]["ready"] is False
print("STATUS_JSON_OK")
PY
)"
assert_eq "status --json includes all required schema keys and escapes special paths" "$status_keys_check" "STATUS_JSON_OK"

# ── 8. init.sh link 与 init.sh link --remove 全局软链创建/移除/防误删校验 ──
CLI_LINK_DIR="${TMP_ROOT}/cli_links_bin"
mkdir -p "$CLI_LINK_DIR"
LNMP_BIN_DIR="$CLI_LINK_DIR" \
  LNMP_DATA_DIR="${TMP_ROOT}/link_data" \
  LNMP_CONF_FILE="${TMP_ROOT}/link.conf" \
  "$BASH_BIN" "${ROOT}/init.sh" link >/dev/null

assert_ok "lnmp-init symlink created" test -L "${CLI_LINK_DIR}/lnmp-init"
assert_ok "deploy-site.sh symlink created" test -L "${CLI_LINK_DIR}/deploy-site.sh"
assert_ok "deploy-site symlink created" test -L "${CLI_LINK_DIR}/deploy-site"
assert_fail "dangerous /usr/local/bin/init symlink must never be created" test -e "${CLI_LINK_DIR}/init"
assert_fail "dangerous /usr/local/bin/init dangling symlink must never be created" test -L "${CLI_LINK_DIR}/init"

link_help_out="$("$BASH_BIN" "${CLI_LINK_DIR}/lnmp-init" --help)"
[[ "$link_help_out" == *"doctor [--fix] [--json]"* && "$link_help_out" == *"link [--remove]"* ]] \
  || { echo "FAIL: lnmp-init --help missing doctor/link usage" >&2; fail=1; }

LNMP_BIN_DIR="$CLI_LINK_DIR" \
  LNMP_DATA_DIR="${TMP_ROOT}/link_data" \
  LNMP_CONF_FILE="${TMP_ROOT}/link.conf" \
  "$BASH_BIN" "${ROOT}/init.sh" link --remove >/dev/null

assert_fail "lnmp-init symlink removed" test -L "${CLI_LINK_DIR}/lnmp-init"
assert_fail "deploy-site.sh symlink removed" test -L "${CLI_LINK_DIR}/deploy-site.sh"
assert_fail "deploy-site symlink removed" test -L "${CLI_LINK_DIR}/deploy-site"

# 非软链常规文件绝不能被 link --remove 误删
printf '#!/bin/sh\necho custom\n' > "${CLI_LINK_DIR}/deploy-site"
LNMP_BIN_DIR="$CLI_LINK_DIR" \
  LNMP_DATA_DIR="${TMP_ROOT}/link_data" \
  LNMP_CONF_FILE="${TMP_ROOT}/link.conf" \
  "$BASH_BIN" "${ROOT}/init.sh" link --remove >/dev/null
assert_ok "link --remove preserves non-symlink regular file" test -f "${CLI_LINK_DIR}/deploy-site"

# ── 9. init.sh doctor [--json] [--fix] 漂移检出、安全自愈与二次幂等全绿校验 ──
DOC_BOX="${TMP_ROOT}/doctor_sandbox"
CUR_USER="$(id -un)"
mkdir -p \
  "${DOC_BOX}/etc/docker" \
  "${DOC_BOX}/etc/systemd/system" \
  "${DOC_BOX}/data/docker-lnmp/logs" \
  "${DOC_BOX}/data/docker-lnmp/caddy/sites" \
  "${DOC_BOX}/data/docker-lnmp/nginx/conf.d" \
  "${DOC_BOX}/usr/local/fnm" \
  "${DOC_BOX}/usr/local/bin" \
  "${DOC_BOX}/usr/local/libexec"

cat > "${DOC_BOX}/etc/lnmp-env.conf" <<EOF
DEVOPS_USER=${CUR_USER}
LNMP_DATA_DIR=${DOC_BOX}/data/docker-lnmp
LNMP_SERVICES=''
EOF
chmod 0640 "${DOC_BOX}/etc/lnmp-env.conf"

# 构造多处配置与权限漂移：
# 1) lnmp-secrets.conf 漂移为 0644
printf 'MYSQL_ROOT_PWD=secret\n' > "${DOC_BOX}/etc/lnmp-secrets.conf"
chmod 0644 "${DOC_BOX}/etc/lnmp-secrets.conf"
# 2) logs 目录漂移为 0755，.spring-env 漂移为 0644
chmod 0755 "${DOC_BOX}/data/docker-lnmp/logs"
printf 'SERVER_PORT=8080\n' > "${DOC_BOX}/data/docker-lnmp/nginx/conf.d/api.example.com.spring-env"
chmod 0644 "${DOC_BOX}/data/docker-lnmp/nginx/conf.d/api.example.com.spring-env"
# 3) fnm 目录漂移为 0700
: > "${DOC_BOX}/etc/node-init.done"
printf '#!/bin/sh\nexit 0\n' > "${DOC_BOX}/usr/local/fnm/fnm"
chmod 0700 "${DOC_BOX}/usr/local/fnm" "${DOC_BOX}/usr/local/fnm/fnm"
# 4) PM2 缺少 After=docker.service override 且单元 ExecStart 含 /run/.../fnm_multishells/.../lib/node_modules/pm2/bin/pm2
: > "${DOC_BOX}/etc/pm2-init.done"
cat > "${DOC_BOX}/etc/systemd/system/pm2-${CUR_USER}.service" <<EOF
[Service]
Environment=PATH=/tmp/fnm_multishells/888_999/bin:/usr/bin:/bin
ExecStart=/run/user/0/fnm_multishells/123_456/lib/node_modules/pm2/bin/pm2 resurrect
EOF
# 5) daemon.json 含非法 "-" 镜像源（同时含合法源与自定义 data-root）
cat > "${DOC_BOX}/etc/docker/daemon.json" <<'EOF'
{
  "data-root": "/data/docker-custom",
  "registry-mirrors": ["https://docker.m.daocloud.io", "-"]
}
EOF
# 6) 全局软链与特权包装器缺失，且沙箱 /etc/group 中 DEVOPS_USER 误处于高危 docker 组（隔离宿主机真实组状态）
printf '%s:x:1001:1001::/home/%s:/bin/bash\n' "$CUR_USER" "$CUR_USER" > "${DOC_BOX}/etc/passwd"
printf 'docker:x:999:%s\n' "$CUR_USER" > "${DOC_BOX}/etc/group"

doc_first_rc=0
doc_first_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DOCTOR_DISK_FREE_PCT=50 LNMP_DOCTOR_INODE_FREE_PCT=80 \
    "$BASH_BIN" "${ROOT}/init.sh" doctor --json
)" || doc_first_rc=$?
assert_eq "initial doctor --json exits 1 on drifted secrets/fnm/daemon.json" "$doc_first_rc" "1"
assert_ok "initial doctor --json output is valid JSON" \
  python3 -m json.tool <<< "$doc_first_json" >/dev/null

doc_first_check="$(
  python3 - "$doc_first_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
by_id = {c["id"]: c["status"] for c in d["checks"]}
assert d["scope"] == "init"
assert d["fail"] >= 3, d
assert by_id.get("conf_secrets") == "fail", by_id
assert by_id.get("node_fnm_perms") == "fail", by_id
assert by_id.get("docker_daemon_json") == "fail", by_id
assert by_id.get("devops_groups") == "fail", by_id
assert by_id.get("cli_links") == "warn", by_id
assert by_id.get("priv_wrappers") == "warn", by_id
assert by_id.get("pm2_systemd_override") == "warn", by_id
assert by_id.get("data_dirs") == "warn", by_id
print("DRIFT_DETECTED_OK")
PY
)"
assert_eq "initial doctor --json detects all simulated drifts" "$doc_first_check" "DRIFT_DETECTED_OK"

# 执行 doctor --fix --json 自动修复（同时验证 --fix --json 下 stdout 仍为 100% 纯净 JSON）
doc_fix_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DOCTOR_DISK_FREE_PCT=50 LNMP_DOCTOR_INODE_FREE_PCT=80 \
    "$BASH_BIN" "${ROOT}/init.sh" doctor --fix --json
)"
assert_ok "doctor --fix --json output is valid pure JSON" \
  python3 -m json.tool <<< "$doc_fix_json" >/dev/null

doc_fix_check="$(
  python3 - "$doc_fix_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["fail"] == 0, d
assert d["fixed"] >= 6, d
print("DRIFT_FIXED_OK")
PY
)"
assert_eq "doctor --fix heals all drifted items with 0 remaining failures" "$doc_fix_check" "DRIFT_FIXED_OK"

sec_fixed_mode="$(stat -c '%a' "${DOC_BOX}/etc/lnmp-secrets.conf" 2>/dev/null || stat -f '%Lp' "${DOC_BOX}/etc/lnmp-secrets.conf")"
fnm_fixed_mode="$(stat -c '%a' "${DOC_BOX}/usr/local/fnm" 2>/dev/null || stat -f '%Lp' "${DOC_BOX}/usr/local/fnm")"
senv_fixed_mode="$(stat -c '%a' "${DOC_BOX}/data/docker-lnmp/nginx/conf.d/api.example.com.spring-env" 2>/dev/null || stat -f '%Lp' "${DOC_BOX}/data/docker-lnmp/nginx/conf.d/api.example.com.spring-env")"
assert_eq "doctor --fix repaired lnmp-secrets.conf to 600" "$sec_fixed_mode" "600"
assert_eq "doctor --fix repaired /usr/local/fnm to 755" "$fnm_fixed_mode" "755"
assert_eq "doctor --fix repaired .spring-env to 640" "$senv_fixed_mode" "640"
assert_ok "doctor --fix created lnmp-init symlink" test -L "${DOC_BOX}/usr/local/bin/lnmp-init"
assert_ok "doctor --fix created deploy-site symlink" test -L "${DOC_BOX}/usr/local/bin/deploy-site"
assert_ok "doctor --fix synced lnmp-docker wrapper" cmp -s "${ROOT}/scripts/lnmp-docker" "${DOC_BOX}/usr/local/libexec/lnmp-docker"
assert_ok "doctor --fix synced lnmp-horizon wrapper" cmp -s "${ROOT}/scripts/lnmp-horizon" "${DOC_BOX}/usr/local/libexec/lnmp-horizon"
assert_ok "doctor --fix wrote PM2 After=docker.service override" \
  grep -q 'After=network-online.target docker.service' "${DOC_BOX}/etc/systemd/system/pm2-${CUR_USER}.service.d/override.conf"
assert_fail "doctor --fix purged fnm_multishells from PM2 ExecStart & Environment" \
  grep -q 'fnm_multishells' "${DOC_BOX}/etc/systemd/system/pm2-${CUR_USER}.service"
assert_ok "doctor --fix preserved custom data-root in daemon.json" \
  grep -q '/data/docker-custom' "${DOC_BOX}/etc/docker/daemon.json"

# 再次运行 doctor --json 验证完全幂等全绿通过
doc_after_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DOCTOR_DISK_FREE_PCT=50 LNMP_DOCTOR_INODE_FREE_PCT=80 \
    "$BASH_BIN" "${ROOT}/init.sh" doctor --json
)"
doc_after_check="$(
  python3 - "$doc_after_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["fail"] == 0 and d["warn"] == 0 and d["fixed"] == 0 and d["ok"] > 0, d
print("IDEMPOTENT_GREEN_OK")
PY
)"
assert_eq "second doctor run after --fix is 100% green and idempotent" "$doc_after_check" "IDEMPOTENT_GREEN_OK"

# 显式传入 LNMP_DATA_DIR 且直接通过 ./init.sh（走 #!/bin/bash，macOS 为 Bash 3.2）执行时，
# logs 目录权限不被启动逻辑打回 700，且 status/doctor 均无 unbound variable stderr 噪音
direct_err_file="${TMP_ROOT}/direct_init_shebang.err"
LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DATA_DIR="${DOC_BOX}/data/docker-lnmp" \
  LNMP_DOCTOR_DISK_FREE_PCT=50 LNMP_DOCTOR_INODE_FREE_PCT=80 \
  "${ROOT}/init.sh" doctor --fix --json >/dev/null 2>"$direct_err_file"
assert_ok "direct ./init.sh doctor --fix --json produces 0 stderr under #!/bin/bash" test ! -s "$direct_err_file"

doc_explicit_dd_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DATA_DIR="${DOC_BOX}/data/docker-lnmp" \
    LNMP_DOCTOR_DISK_FREE_PCT=50 LNMP_DOCTOR_INODE_FREE_PCT=80 \
    "${ROOT}/init.sh" doctor --json 2>"$direct_err_file"
)"
assert_ok "direct ./init.sh doctor --json produces 0 stderr under #!/bin/bash" test ! -s "$direct_err_file"
doc_explicit_dd_check="$(
  python3 - "$doc_explicit_dd_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
by_id = {c["id"]: c["status"] for c in d["checks"]}
assert d["fail"] == 0 and d["warn"] == 0 and d["fixed"] == 0, d
assert by_id.get("data_dirs") == "ok", d
print("EXPLICIT_DATADIR_IDEMPOTENT_OK")
PY
)"
assert_eq "doctor --fix -> doctor with explicit LNMP_DATA_DIR keeps logs perms idempotent" \
  "$doc_explicit_dd_check" "EXPLICIT_DATADIR_IDEMPOTENT_OK"

direct_status_json="$(
  LNMP_DATA_DIR="${DOC_BOX}/data/docker-lnmp" \
    LNMP_CONF_FILE="${DOC_BOX}/etc/lnmp-env.conf" \
    LNMP_SECRETS_FILE="${DOC_BOX}/etc/lnmp-secrets.conf" \
    LNMP_BIN_DIR="${DOC_BOX}/usr/local/bin" \
    "${ROOT}/init.sh" status --json 2>"$direct_err_file"
)"
assert_ok "direct ./init.sh status --json with empty EXTRA_PHP_VERSIONS has 0 stderr under #!/bin/bash" \
  test ! -s "$direct_err_file"
assert_ok "direct ./init.sh status --json output parses with json.tool" \
  python3 -m json.tool <<< "$direct_status_json" >/dev/null

# 验证磁盘空间阈值（<15% warn，<5% fail）
disk_low_rc=0
disk_low_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DOCTOR_DISK_FREE_PCT=3 "$BASH_BIN" "${ROOT}/init.sh" doctor --json
)" || disk_low_rc=$?
assert_eq "doctor exits 1 when disk free < 5%" "$disk_low_rc" "1"
assert_ok "doctor <5% disk fail output is valid JSON" \
  python3 -m json.tool <<< "$disk_low_json" >/dev/null
disk_warn_json="$(
  LNMP_DOCTOR_ROOT="$DOC_BOX" LNMP_DOCTOR_DISK_FREE_PCT=12 "$BASH_BIN" "${ROOT}/init.sh" doctor --json
)"
disk_warn_check="$(
  python3 - "$disk_warn_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["fail"] == 0 and d["warn"] >= 1, d
print("DISK_WARN_OK")
PY
)"
assert_eq "doctor emits warn with exit 0 when disk free is 12% (<15%)" "$disk_warn_check" "DISK_WARN_OK"

# ── 10. doctor 守护进程巡检分支（SSH 端口/防火墙放行/Docker 容器自愈/php-confd 卷/ACME 续期脚本）──
daemon_doc_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    SCRIPT_DIR="$ROOT"
    BOX="${TMP}/daemon_doc_box"
    mkdir -p "${BOX}/etc" "${BOX}/data/docker-lnmp/logs" "${BOX}/data/docker-lnmp/caddy/sites" \
      "${BOX}/data/docker-lnmp/nginx/conf.d" "${BOX}/usr/local/bin" "${BOX}/usr/local/libexec"
    cp "${ROOT}/scripts/lnmp-docker" "${BOX}/usr/local/libexec/lnmp-docker"
    cp "${ROOT}/scripts/lnmp-horizon" "${BOX}/usr/local/libexec/lnmp-horizon"
    chmod 0755 "${BOX}/usr/local/libexec/lnmp-docker" "${BOX}/usr/local/libexec/lnmp-horizon"

    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    . "${ROOT}/lib/init/docker.sh"
    . "${ROOT}/lib/init/ssh.sh"
    . "${ROOT}/lib/init/firewall.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/init/doctor.sh"

    LNMP_BIN_DIR="${BOX}/usr/local/bin" lnmp_install_cli_links "$ROOT" install >/dev/null
    cat > "${BOX}/etc/lnmp-env.conf" <<EOF
DEVOPS_USER=$(id -un)
LNMP_DATA_DIR=${BOX}/data/docker-lnmp
LNMP_SERVICES=php,acme
SSH_PORT=22022
EOF
    chmod 0640 "${BOX}/etc/lnmp-env.conf"
    cat > "${BOX}/data/docker-lnmp/docker-compose.yml" <<EOF
services:
  php:
    container_name: lnmp-php
    volumes:
      - php-confd:/usr/local/etc/php/conf.d
EOF
    printf "#!/bin/sh\nexit 0\n" > "${BOX}/usr/local/bin/acme-renew.sh"
    chmod 0644 "${BOX}/usr/local/bin/acme-renew.sh"

    # Mock sshd, ss, firewalld, docker
    FW_OPEN=" "
    CTR_STATE="exited"
    sshd() {
      if [[ "${1:-}" = "-t" ]]; then return 0; fi
      if [[ "${1:-}" = "-T" ]]; then printf "port 22022\npermitrootlogin prohibit-password\n"; return 0; fi
      return 0
    }
    ss() {
      printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:22022 0.0.0.0:*\n"
    }
    is_firewall_on() { return 0; }
    _firewall_target_zones() { echo "public"; }
    _firewall_port_zones() { echo "public"; }
    firewall-cmd() {
      case "$*" in
        *--query-port=*)
          local p="${*#*--query-port=}"
          p="${p%% *}"
          [[ "$FW_OPEN" == *" ${p} "* ]]
          return $?
          ;;
        *--add-port=*)
          local ap="${*#*--add-port=}"
          ap="${ap%% *}"
          FW_OPEN+="${ap} "
          return 0
          ;;
        *--reload*) return 0 ;;
        *) return 1 ;;
      esac
    }
    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    docker() {
      case "${1:-}" in
        ps)
          [[ "$CTR_STATE" = "running" ]] && printf "lnmp-php\nlnmp-acme\n"
          return 0
          ;;
        inspect)
          printf "%s|healthy\n" "$CTR_STATE"
          return 0
          ;;
        start)
          CTR_STATE="running"
          return 0
          ;;
        volume)
          return 0
          ;;
      esac
      return 0
    }

    LNMP_DOCTOR_ROOT="$BOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=0 run_init_doctor > "${BOX}/d1.json" || true

    LNMP_DOCTOR_ROOT="$BOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=1 run_init_doctor > "${BOX}/d2.json"

    python3 - "${BOX}/d1.json" "${BOX}/d2.json" <<PY
import json, sys
d1 = json.load(open(sys.argv[1]))
d2 = json.load(open(sys.argv[2]))
m1 = {c["id"]: c["status"] for c in d1["checks"]}
m2 = {c["id"]: c["status"] for c in d2["checks"]}
assert m1["sshd_syntax"] == "ok", m1
assert m1["ssh_port_consistency"] == "ok", m1
assert m1["firewall_ports"] == "fail", m1
assert m1["container_lnmp-php"] == "fail", m1
assert m1["acme_cron"] == "warn", m1
assert m1["php_confd_volume"] == "ok", m1
assert m2["firewall_ports"] == "fixed", m2
assert m2["container_lnmp-php"] == "fixed", m2
assert m2["acme_cron"] == "fixed", m2
assert d2["fail"] == 0, d2
print("DAEMON_DOCTOR_OK")
PY
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "doctor daemon checks (sshd/firewall/containers/php-confd/acme) detect and self-heal" "$daemon_doc_probe" "DAEMON_DOCTOR_OK"

# ── 11. 存量老机器综合迁移回归测试（chage 全覆盖、历史遗留清理、sshd 双端口防重开 22 与回滚、zz-cloud-nopasswd !*、旧 acme、PM2 真实复检、corepack、resync-allow）──
legacy_mig_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    SCRIPT_DIR="$ROOT"
    CUR_U="$(id -un)"
    MBOX="${TMP}/legacy_mig_box"
    mkdir -p \
      "${MBOX}/etc/profile.d" \
      "${MBOX}/etc/zsh" \
      "${MBOX}/etc/ssh/sshd_config.d" \
      "${MBOX}/etc/sudoers.d" \
      "${MBOX}/etc/systemd/system" \
      "${MBOX}/data/docker-lnmp/logs" \
      "${MBOX}/data/docker-lnmp/caddy/sites" \
      "${MBOX}/data/docker-lnmp/nginx/conf.d" \
      "${MBOX}/usr/local/bin/lib" \
      "${MBOX}/usr/local/bin/scripts" \
      "${MBOX}/usr/local/libexec"

    cp "${ROOT}/scripts/lnmp-docker" "${MBOX}/usr/local/libexec/lnmp-docker"
    cp "${ROOT}/scripts/lnmp-horizon" "${MBOX}/usr/local/libexec/lnmp-horizon"
    chmod 0755 "${MBOX}/usr/local/libexec/lnmp-docker" "${MBOX}/usr/local/libexec/lnmp-horizon"

    # 模拟旧版 cp -r deploy-site.sh lib scripts /usr/local/bin 残留（普通文件 + lib/scripts 副本）
    printf "#!/bin/sh\necho old-copy\n" > "${MBOX}/usr/local/bin/deploy-site.sh"
    printf "# old common\n" > "${MBOX}/usr/local/bin/lib/common.sh"
    printf "#!/bin/sh\n" > "${MBOX}/usr/local/bin/scripts/check-shell.sh"

    # 模拟旧版 profile.d 劫持脚本与 Ubuntu /etc/zshenv -> /etc/zsh/zshenv 断层
    printf "exec zsh -l\n" > "${MBOX}/etc/profile.d/lnmp-zsh.sh"
    printf "alias rm=/usr/local/bin/saferm\n" > "${MBOX}/etc/profile.d/saferm-rm.sh"
    printf "export PATH=\"/usr/local/fnm:\$PATH\"\n" > "${MBOX}/etc/zshenv"

    # 模拟 root / devops / wheel 均被旧版设了 90 天过期（而 cyber_audit 保持 90 天不被误改）
    cat > "${MBOX}/etc/shadow" <<EOF
root:\$6\$rootpwd:19500:0:90:7:::
${CUR_U}:\$6\$devpwd:19500:0:90:7:::
wheeladmin:\$6\$wheelpwd:19500:0:90:7:::
cyber_audit:\$6\$cyberpwd:19500:0:90:7:::
ubuntu:!:19500:0:99999:7:::
ecs-user:!\$6\$lockedhash:19500:0:99999:7:::
EOF
    chmod 0600 "${MBOX}/etc/shadow"

    # 模拟 zz-cloud-nopasswd 含锁定账号 (!*) 与受管角色账号 wheeladmin，以及旧版 %devops 免密 sudoers
    cat > "${MBOX}/etc/sudoers.d/zz-cloud-nopasswd" <<EOF
ubuntu ALL=(ALL) NOPASSWD:ALL
ecs-user ALL=(ALL) NOPASSWD:ALL
wheeladmin ALL=(ALL) NOPASSWD:ALL
EOF
    chmod 0440 "${MBOX}/etc/sudoers.d/zz-cloud-nopasswd"
    printf "%%devops ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh\n" > "${MBOX}/etc/sudoers.d/devops-deploy"
    chmod 0440 "${MBOX}/etc/sudoers.d/devops-deploy"

    # 模拟老机器 sshd_config 残留未注释 Port 22 / AllowUsers legacyold + drop-in Port 22022
    cat > "${MBOX}/etc/ssh/sshd_config" <<EOF
Include /etc/ssh/sshd_config.d/*.conf
Port 22
AllowUsers legacyold
UsePAM yes
EOF
    cat > "${MBOX}/etc/ssh/sshd_config.d/99-lnmp-hardening.conf" <<EOF
Port 22022
AllowUsers root ${CUR_U} wheeladmin
EOF

    # 模拟旧版依赖外部 lib/common.sh 的 acme-renew.sh 与每月一次 0 3 1 * * cron
    cat > "${MBOX}/usr/local/bin/acme-renew.sh" <<EOF
#!/bin/bash
. /opt/alibaba-cloud-ecs-deployment/lib/common.sh
EOF
    chmod 0755 "${MBOX}/usr/local/bin/acme-renew.sh"

    cat > "${MBOX}/etc/lnmp-env.conf" <<EOF
DEVOPS_USER=${CUR_U}
WHEEL_USER=wheeladmin
CYBER_AUDIT=cyber_audit
LNMP_DATA_DIR=${MBOX}/data/docker-lnmp
LNMP_SERVICES=acme
SSH_PORT=22022
EOF
    chmod 0640 "${MBOX}/etc/lnmp-env.conf"

    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    . "${ROOT}/lib/init/docker.sh"
    . "${ROOT}/lib/init/ssh.sh"
    . "${ROOT}/lib/init/accounts.sh"
    . "${ROOT}/lib/init/firewall.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/init/node.sh"
    . "${ROOT}/lib/init/pm2.sh"
    . "${ROOT}/lib/init/doctor.sh"

    FW_OPEN=" 22022/tcp 80/tcp 443/tcp "
    FW_ADDED=""
    CRON_FILE="${MBOX}/mock_root.cron"
    printf "0 3 1 * * %s/usr/local/bin/acme-renew.sh >> /var/log/acme-renew.log 2>&1\n" "$MBOX" > "$CRON_FILE"
    COREPACK_FILE="${MBOX}/corepack.ready"
    SSHD_RELOADED=0

    sshd() {
      if [[ "${1:-}" = "-t" ]]; then return 0; fi
      if [[ "${1:-}" = "-T" ]]; then
        if grep -qE "^[[:space:]]*Port[[:space:]]+22" "${MBOX}/etc/ssh/sshd_config" 2>/dev/null; then
          printf "port 22022\nport 22\n"
        else
          printf "port 22022\n"
        fi
        return 0
      fi
      return 0
    }
    ss() {
      printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:22022 0.0.0.0:*\n"
    }
    systemctl() {
      case "${1:-}" in
        try-reload-or-restart|reload) SSHD_RELOADED=1; return 0 ;;
        is-active) return 0 ;;
      esac
      return 0
    }
    visudo() { return 0; }
    is_firewall_on() { return 0; }
    _firewall_target_zones() { echo "public"; }
    _firewall_port_zones() { echo "public"; }
    firewall-cmd() {
      local all="$*"
      case "$all" in
        *--query-port=*)
          local p="${all#*--query-port=}"
          p="${p%% *}"
          [[ "$FW_OPEN" == *" ${p} "* ]]
          return $?
          ;;
        *--add-port=*)
          local ap="${all#*--add-port=}"
          ap="${ap%% *}"
          FW_OPEN+="${ap} "
          FW_ADDED+="${ap} "
          return 0
          ;;
        *--reload*) return 0 ;;
        *) return 1 ;;
      esac
    }
    is_docker_ok() { return 0; }
    _is_docker_compose_v2() { return 0; }
    docker() {
      if [[ "${1:-}" = "ps" ]]; then printf "lnmp-acme\n"; return 0; fi
      if [[ "${1:-}" = "inspect" ]]; then printf "running|healthy\n"; return 0; fi
      return 0
    }
    ensure_crontab() { return 0; }
    crontab() {
      if [[ "${1:-}" = "-l" ]]; then cat "$CRON_FILE" 2>/dev/null || true;
      elif [[ "${1:-}" = "-" ]]; then cat > "$CRON_FILE"; fi
    }
    is_node_ok() { return 0; }
    devops_bash_c() {
      if [[ "$1" == *"pnpm"* ]]; then [[ -f "$COREPACK_FILE" ]]; return $?; fi
      return 0
    }
    _node_enable_corepack() { : > "$COREPACK_FILE"; return 0; }

    # 1) 先跑不带 --fix 的 doctor：检出全部存量迁移隐患，且 firewall_ports 因 22022 已开必须为 ok（绝不要求开 22/tcp）
    LNMP_DOCTOR_ROOT="$MBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=0 run_init_doctor > "${MBOX}/m1.json" || true

    # 2) 跑 doctor --fix：一次性自愈收口，且绝不把 22/tcp 加回防火墙
    LNMP_DOCTOR_ROOT="$MBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=1 run_init_doctor > "${MBOX}/m2.json"

    # 3) 二次跑 doctor 验证 100% 幂等全绿
    LNMP_DOCTOR_ROOT="$MBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=0 run_init_doctor > "${MBOX}/m3.json"

    [[ "$FW_ADDED" != *"22/tcp"* ]] || exit 31
    [[ "$SSHD_RELOADED" -eq 1 ]] || exit 32
    [[ ! -e "${MBOX}/etc/profile.d/lnmp-zsh.sh" && ! -e "${MBOX}/etc/profile.d/saferm-rm.sh" ]] || exit 33
    [[ ! -d "${MBOX}/usr/local/bin/lib" && ! -d "${MBOX}/usr/local/bin/scripts" ]] || exit 34
    [[ -L "${MBOX}/usr/local/bin/deploy-site.sh" ]] || exit 35
    [[ -f "${MBOX}/etc/zsh/zshenv" ]] && grep -q "fnm" "${MBOX}/etc/zsh/zshenv" || exit 36
    grep -q "^root:[^:]*:[^:]*:0:99999:" "${MBOX}/etc/shadow" || exit 37
    grep -q "^${CUR_U}:[^:]*:[^:]*:0:99999:" "${MBOX}/etc/shadow" || exit 38
    grep -q "^wheeladmin:[^:]*:[^:]*:0:99999:" "${MBOX}/etc/shadow" || exit 39
    grep -q "^cyber_audit:[^:]*:[^:]*:0:90:" "${MBOX}/etc/shadow" || exit 40
    grep -qxF "ubuntu ALL=(ALL) NOPASSWD:ALL" "${MBOX}/etc/sudoers.d/zz-cloud-nopasswd" || exit 41
    ! grep -q "ecs-user" "${MBOX}/etc/sudoers.d/zz-cloud-nopasswd" || exit 42
    ! grep -q "wheeladmin" "${MBOX}/etc/sudoers.d/zz-cloud-nopasswd" || exit 43
    grep -qxF "%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site" "${MBOX}/etc/sudoers.d/devops-deploy" || exit 52
    ! grep -qE "^[[:space:]]*Port[[:space:]]+22" "${MBOX}/etc/ssh/sshd_config" || exit 44
    ! grep -qE "^[[:space:]]*AllowUsers[[:space:]]+" "${MBOX}/etc/ssh/sshd_config" || exit 45
    [[ -f "${MBOX}/etc/ssh/sshd_config.d/00-lnmp-hardening.conf" && ! -f "${MBOX}/etc/ssh/sshd_config.d/99-lnmp-hardening.conf" ]] || exit 46
    ! grep -q "lib/common.sh" "${MBOX}/usr/local/bin/acme-renew.sh" || exit 47
    grep -q "15 3 \* \* \*" "$CRON_FILE" && ! grep -q "0 3 1 \* \*" "$CRON_FILE" || exit 48

    # 4) 验证 sshd -t 失败时自动回滚 sshd_config，且 PM2 净化后若仍残留 fnm_multishells 必须真实复检报 fail 而非虚报 fixed
    printf "Port 22\n" >> "${MBOX}/etc/ssh/sshd_config"
    sshd() { [[ "${1:-}" = "-t" ]] && return 1; printf "port 22022\nport 22\n"; }
    : > "${MBOX}/etc/pm2-init.done"
    printf "[Service]\nExecStart=/run/user/0/fnm_multishells/99/lib/node_modules/pm2/bin/pm2 resurrect\n" > "${MBOX}/etc/systemd/system/pm2-${CUR_U}.service"
    _pm2_sanitize_unit_file() { return 0; } # 模拟净化未能清除残留

    LNMP_DOCTOR_ROOT="$MBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=1 run_init_doctor > "${MBOX}/m4.json" || true
    grep -q "^Port 22$" "${MBOX}/etc/ssh/sshd_config" || exit 49

    # 5) 验证 account resync-allow 仅从配置角色重建 AllowUsers，绝不重新并入旧 AllowUsers 中的废弃用户
    _ssh_config_read_allowusers() { echo "root ${CUR_U} deprecated_ghost"; }
    id() {
      case "${1:-}" in
        root|"${CUR_U}"|wheeladmin|deprecated_ghost) return 0 ;;
      esac
      command id "$@"
    }
    _ssh_user_has_key() { return 0; }
    SUDO_USER=""
    ROOT_LOGIN="prohibit-password"
    DEVOPS_USER="${CUR_U}"
    WHEEL_USER="wheeladmin"
    CYBER_ORDINARY=""
    CYBER_AUDIT=""
    CYBER_SAFE=""
    rebuilt_allow="$(_account_build_allowusers_from_conf)"
    [[ "$rebuilt_allow" != *"deprecated_ghost"* ]] || exit 50
    [[ "$rebuilt_allow" == *"root"* && "$rebuilt_allow" == *"wheeladmin"* && "$rebuilt_allow" == *"${CUR_U}"* ]] || exit 51

    python3 - "${MBOX}/m1.json" "${MBOX}/m2.json" "${MBOX}/m3.json" "${MBOX}/m4.json" <<PY
import json, sys
m1, m2, m3, m4 = [json.load(open(p)) for p in sys.argv[1:5]]
s1 = {c["id"]: c["status"] for c in m1["checks"]}
s2 = {c["id"]: c["status"] for c in m2["checks"]}
s3 = {c["id"]: c["status"] for c in m3["checks"]}
s4 = {c["id"]: c["status"] for c in m4["checks"]}

assert s1["devops_chage"] == "warn", s1
assert s1["legacy_migration"] == "warn", s1
assert s1["cloud_sudoers_nopasswd"] == "fail", s1
assert s1["ssh_port_consistency"] == "fail", s1
assert s1["firewall_ports"] == "ok", s1
assert s1["acme_cron"] == "warn", s1
assert s1["node_corepack"] == "warn", s1

assert m2["fail"] == 0, m2
assert s2["devops_chage"] == "fixed", s2
assert s2["legacy_migration"] == "fixed", s2
assert s2["cloud_sudoers_nopasswd"] == "fixed", s2
assert s2["ssh_port_consistency"] == "fixed", s2
assert s2["firewall_ports"] == "ok", s2
assert s2["acme_cron"] == "fixed", s2
assert s2["node_corepack"] == "fixed", s2

assert m3["fail"] == 0 and m3["warn"] == 0 and m3["fixed"] == 0, m3

assert s4["ssh_port_consistency"] == "fail", s4
assert s4["pm2_systemd_override"] == "fail", s4
pm2_hint = [c["fix_hint"] for c in m4["checks"] if c["id"] == "pm2_systemd_override"][0]
assert "install pm2" in pm2_hint, pm2_hint
print("LEGACY_MIG_ALL_OK")
PY
  ' _ "$ROOT" "$TMP_ROOT"
)"
assert_eq "legacy environment migration, ssh multi-port/rollback, sudoers !*, acme, and pm2 recheck" \
  "$legacy_mig_probe" "LEGACY_MIG_ALL_OK"

# ── 12. doctor 对旧版失效镜像源 1hdd0hae.mirror.aliyuncs.com(403) 与非腾讯云 ccr.ccs.tencentyun.com(404) 的精准告警与安全剔除 ──
legacy_mirror_doc_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2" BASH_BIN="$3"
    CUR_U="$(id -un)"
    DBOX="${TMP}/legacy_mirror_doc_box"
    mkdir -p \
      "${DBOX}/etc/docker" \
      "${DBOX}/data/docker-lnmp/logs" \
      "${DBOX}/data/docker-lnmp/caddy/sites" \
      "${DBOX}/data/docker-lnmp/nginx/conf.d" \
      "${DBOX}/usr/local/bin" \
      "${DBOX}/usr/local/libexec"
    cp "${ROOT}/scripts/lnmp-docker" "${DBOX}/usr/local/libexec/lnmp-docker"
    cp "${ROOT}/scripts/lnmp-horizon" "${DBOX}/usr/local/libexec/lnmp-horizon"
    chmod 0755 "${DBOX}/usr/local/libexec/lnmp-docker" "${DBOX}/usr/local/libexec/lnmp-horizon"
    . "${ROOT}/lib/common.sh"
    LNMP_BIN_DIR="${DBOX}/usr/local/bin" lnmp_install_cli_links "$ROOT" install >/dev/null
    cat > "${DBOX}/etc/lnmp-env.conf" <<EOF
DEVOPS_USER=${CUR_U}
LNMP_DATA_DIR=${DBOX}/data/docker-lnmp
LNMP_SERVICES=
EOF
    chmod 0640 "${DBOX}/etc/lnmp-env.conf"

    # 场景 A：同时含旧版硬编码报废源 1hdd0hae.mirror.aliyuncs.com 与用户有效私有加速源 mypriv.mirror.aliyuncs.com
    cat > "${DBOX}/etc/docker/daemon.json" <<EOF
{
  "registry-mirrors": [
    "https://1hdd0hae.mirror.aliyuncs.com",
    "https://mypriv.mirror.aliyuncs.com"
  ]
}
EOF
    LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      "$BASH_BIN" "${ROOT}/init.sh" doctor --fix --json >/dev/null

    # 先重放写入 1hdd0hae 验证不带 --fix 报 warn，带 --fix 仅剔除 1hdd0hae 保留 mypriv，再跑全绿 ok
    cat > "${DBOX}/etc/docker/daemon.json" <<EOF
{
  "registry-mirrors": [
    "https://1hdd0hae.mirror.aliyuncs.com",
    "https://mypriv.mirror.aliyuncs.com"
  ]
}
EOF
    j_warn="$(LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 "$BASH_BIN" "${ROOT}/init.sh" doctor --json)"
    j_fix="$(LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 "$BASH_BIN" "${ROOT}/init.sh" doctor --fix --json)"
    j_ok="$(LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 "$BASH_BIN" "${ROOT}/init.sh" doctor --json)"

    ! grep -q "1hdd0hae.mirror.aliyuncs.com" "${DBOX}/etc/docker/daemon.json"
    grep -q "https://mypriv.mirror.aliyuncs.com" "${DBOX}/etc/docker/daemon.json"

    # 场景 B：阿里云环境含 1hdd0hae + ccr.ccs.tencentyun.com 时，doctor 告警 403/404；--fix 仅剔除 1hdd0hae 而不擅自删除其他源，并对残留 tencentyun 保持 warn
    cat > "${DBOX}/etc/docker/daemon.json" <<EOF
{
  "registry-mirrors": [
    "https://1hdd0hae.mirror.aliyuncs.com",
    "https://ccr.ccs.tencentyun.com"
  ]
}
EOF
    j_both="$(LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 "$BASH_BIN" "${ROOT}/init.sh" doctor --json)"
    j_both_fix="$(LNMP_DOCTOR_ROOT="$DBOX" LNMP_DOCTOR_CLOUD_VENDOR="aliyun" LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 "$BASH_BIN" "${ROOT}/init.sh" doctor --fix --json)"

    ! grep -q "1hdd0hae.mirror.aliyuncs.com" "${DBOX}/etc/docker/daemon.json"
    grep -q "https://ccr.ccs.tencentyun.com" "${DBOX}/etc/docker/daemon.json"

    python3 - "$j_warn" "$j_fix" "$j_ok" "$j_both" "$j_both_fix" <<PY
import json, sys
jw, jf, jok, jb, jbf = [json.loads(x) for x in sys.argv[1:6]]
def get_dj(d):
    return [c for c in d["checks"] if c["id"] == "docker_daemon_json"][0]
assert get_dj(jw)["status"] == "warn" and "1hdd0hae.mirror.aliyuncs.com" in get_dj(jw)["detail"] and "403" in get_dj(jw)["detail"], jw
assert get_dj(jf)["status"] == "fixed", jf
assert get_dj(jok)["status"] == "ok" and jok["warn"] == 0 and jok["fail"] == 0, jok
assert get_dj(jb)["status"] == "warn" and "403" in get_dj(jb)["detail"] and "404" in get_dj(jb)["detail"], jb
assert get_dj(jbf)["status"] == "warn" and "ccr.ccs.tencentyun.com" in get_dj(jbf)["detail"], jbf
print("LEGACY_MIRROR_DOCTOR_OK")
PY
  ' _ "$ROOT" "$TMP_ROOT" "$BASH_BIN"
)"
assert_eq "doctor warns on 1hdd0hae(403)/tencentyun(404) and --fix safely strips only dead 1hdd0hae" \
  "$legacy_mirror_doc_probe" "LEGACY_MIRROR_DOCTOR_OK"

# ── 13. init.sh doctor 检测运行态 lnmp-php / lnmp-php* 缺失 composer 并通过 doctor --fix 自动补齐 ──
doctor_composer_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2" BASH_BIN="$3"
    CUR_U="$(id -un)"
    CBOX="${TMP}/doctor_composer_box"
    FAKEBIN="${CBOX}/fakebin"
    STATE_DIR="${CBOX}/ctr_state"
    mkdir -p \
      "$FAKEBIN" \
      "$STATE_DIR" \
      "${CBOX}/etc/ssh" \
      "${CBOX}/data/docker-lnmp/logs" \
      "${CBOX}/data/docker-lnmp/caddy/sites" \
      "${CBOX}/data/docker-lnmp/nginx/conf.d" \
      "${CBOX}/usr/local/bin" \
      "${CBOX}/usr/local/libexec"

    cp "${ROOT}/scripts/lnmp-docker" "${CBOX}/usr/local/libexec/lnmp-docker"
    cp "${ROOT}/scripts/lnmp-horizon" "${CBOX}/usr/local/libexec/lnmp-horizon"
    chmod 0755 "${CBOX}/usr/local/libexec/lnmp-docker" "${CBOX}/usr/local/libexec/lnmp-horizon"
    . "${ROOT}/lib/common.sh"
    LNMP_BIN_DIR="${CBOX}/usr/local/bin" lnmp_install_cli_links "$ROOT" install >/dev/null

    printf "Port 22022\n" > "${CBOX}/etc/ssh/sshd_config"
    chmod 0600 "${CBOX}/etc/ssh/sshd_config"
    cat > "${CBOX}/etc/lnmp-env.conf" <<EOF
DEVOPS_USER=${CUR_U}
LNMP_DATA_DIR=${CBOX}/data/docker-lnmp
LNMP_SERVICES=php
PHP_VERSION=8.5
EXTRA_PHP_VERSIONS=8.2
SSH_PORT=22022
GH_PROXY=https://ghfast.top
EOF
    chmod 0640 "${CBOX}/etc/lnmp-env.conf"
    cat > "${CBOX}/data/docker-lnmp/docker-compose.yml" <<EOF
services:
  php:
    container_name: lnmp-php
    volumes:
      - php-confd:/usr/local/etc/php/conf.d
EOF

    # 初始状态：lnmp-php82 已有 composer，而 lnmp-php 容器重建后缺失 composer
    : > "${STATE_DIR}/lnmp-php82.has_composer"

    # Mock sshd / ss / firewall-cmd / docker 以支持离线 CLI init.sh doctor [--fix] --json
    cat > "${FAKEBIN}/sshd" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" = "-t" ]]; then exit 0; fi
if [[ "\${1:-}" = "-T" ]]; then printf "port 22022\n"; exit 0; fi
exit 0
EOF
    cat > "${FAKEBIN}/ss" <<EOF
#!/usr/bin/env bash
printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:22022 0.0.0.0:*\n"
EOF
    cat > "${FAKEBIN}/systemctl" <<EOF
#!/usr/bin/env bash
exit 1
EOF
    cat > "${FAKEBIN}/ufw" <<EOF
#!/usr/bin/env bash
printf "Status: inactive\n"
EOF
    cat > "${FAKEBIN}/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
sd="${STATE_DIR}"
case "\${1:-}" in
  info|--version)
    exit 0
    ;;
  compose)
    if [[ "\${2:-}" = "version" ]]; then
      printf "Docker Compose version v2.29.0\n"
      exit 0
    fi
    exit 0
    ;;
  ps)
    printf "lnmp-php\nlnmp-php82\n"
    exit 0
    ;;
  inspect)
    printf "running|healthy\n"
    exit 0
    ;;
  volume)
    exit 0
    ;;
  exec)
    shift
    as_root=0
    if [[ "\${1:-}" = "-u" && "\${2:-}" = "root" ]]; then
      as_root=1
      shift 2
    fi
    ctr="\${1:-}"; shift || true
    if [[ "\$as_root" -eq 1 && "\${1:-}" = "sh" && "\${2:-}" = "-c" ]]; then
      sc="\$3"
      # 断言安装脚本不含 404 死链且包含同域 sha256sum 与阿里云回退
      dead_u="getcomposer.org""/installer.sig"
      [[ "\$sc" != *"\$dead_u"* ]] || exit 91
      [[ "\$sc" == *"composer.phar.sha256sum"* ]] || exit 92
      [[ "\$sc" == *"mirrors.aliyun.com/composer/composer.phar"* ]] || exit 93
      printf "%s|%s|%s\n" "\$ctr" "\${5:-}" "\${6:-}" >> "\${sd}/install_calls.log"
      : > "\${sd}/\${ctr}.has_composer"
      exit 0
    fi
    if [[ "\${1:-}" = "composer" && "\${2:-}" = "--version" ]]; then
      [[ -f "\${sd}/\${ctr}.has_composer" ]] || exit 1
      printf "Composer version 2.8.4 2025-01-01\n"
      exit 0
    fi
    if [[ "\${1:-}" = "sh" && "\${2:-}" = "-c" && "\${3:-}" == *"composer"* ]]; then
      [[ -f "\${sd}/\${ctr}.has_composer" ]]
      exit \$?
    fi
    exit 0
    ;;
esac
exit 0
EOF
    chmod 0755 "${FAKEBIN}/sshd" "${FAKEBIN}/ss" "${FAKEBIN}/systemctl" "${FAKEBIN}/ufw" "${FAKEBIN}/docker"

    j_before="$(
      PATH="${FAKEBIN}:${PATH}" \
        LNMP_DOCTOR_ROOT="$CBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
        LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
        "$BASH_BIN" "${ROOT}/init.sh" doctor --json
    )"
    j_fixed="$(
      PATH="${FAKEBIN}:${PATH}" \
        LNMP_DOCTOR_ROOT="$CBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
        LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
        "$BASH_BIN" "${ROOT}/init.sh" doctor --fix --json
    )"
    j_after="$(
      PATH="${FAKEBIN}:${PATH}" \
        LNMP_DOCTOR_ROOT="$CBOX" LNMP_DOCTOR_TEST_DAEMONS=1 \
        LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
        "$BASH_BIN" "${ROOT}/init.sh" doctor --json
    )"

    grep -qxF "lnmp-php|2|https://ghfast.top" "${STATE_DIR}/install_calls.log"
    ! grep -q "^lnmp-php82|" "${STATE_DIR}/install_calls.log"

    python3 - "$j_before" "$j_fixed" "$j_after" <<PY
import json, sys
jb, jf, ja = [json.loads(x) for x in sys.argv[1:4]]
mb = {c["id"]: c for c in jb["checks"]}
mf = {c["id"]: c for c in jf["checks"]}
ma = {c["id"]: c for c in ja["checks"]}

assert mb["composer_lnmp-php"]["status"] == "warn", mb["composer_lnmp-php"]
assert "lnmp-init doctor --fix" in mb["composer_lnmp-php"]["fix_hint"], mb["composer_lnmp-php"]
assert mb["composer_lnmp-php82"]["status"] == "ok", mb["composer_lnmp-php82"]

assert mf["composer_lnmp-php"]["status"] == "fixed", mf["composer_lnmp-php"]
assert mf["composer_lnmp-php82"]["status"] == "ok", mf["composer_lnmp-php82"]
assert jf["fail"] == 0, jf

assert ma["composer_lnmp-php"]["status"] == "ok", ma["composer_lnmp-php"]
assert ma["composer_lnmp-php82"]["status"] == "ok", ma["composer_lnmp-php82"]
assert ja["fail"] == 0 and ja["warn"] == 0, ja
print("DOCTOR_COMPOSER_FIX_OK")
PY
  ' _ "$ROOT" "$TMP_ROOT" "$BASH_BIN"
)"
assert_eq "init.sh doctor warns on missing container composer and doctor --fix auto-installs cleanly" \
  "$doctor_composer_probe" "DOCTOR_COMPOSER_FIX_OK"

# ── 14. P1-6 / P2-20：.ssh 属主按主组 chown、失败不吞、_ssh_user_has_key 校验属主/权限、deploy sudoers 双入口 ──
ssh_owner_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/ssh.sh"
    . "${ROOT}/lib/init/accounts.sh"
    REAL_UID="$(command id -u)"
    OTHER_UID=0
    [[ "$REAL_UID" -ne 0 ]] || OTHER_UID=99999
    H="${TMP}/owner_box/home/alice"
    mkdir -p "${H}/.ssh"
    chmod 700 "${H}/.ssh"
    printf "ssh-ed25519 AAAAC3Nza alice@test\n" > "${H}/.ssh/authorized_keys"
    chmod 600 "${H}/.ssh/authorized_keys"

    getent() {
      if [[ "${1:-}" = "passwd" && "${2:-}" = "alice" ]]; then
        printf "alice:x:%s:4242::%s:/bin/bash\n" "$REAL_UID" "$H"; return 0
      fi
      command getent "$@" 2>/dev/null
    }
    GN_FAIL=0
    id() {
      if [[ "${*: -1}" = "alice" ]]; then
        case "${1:-}" in
          -gn) [[ "$GN_FAIL" -eq 0 ]] || return 1; printf "staffgrp\n" ;;
          -g)  printf "4242\n" ;;
          -u)  printf "%s\n" "$REAL_UID" ;;
          *)   printf "uid=%s(alice)\n" "$REAL_UID" ;;
        esac
        return 0
      fi
      command id "$@"
    }
    CHOWN_ARGS="" CHOWN_RC=0
    chown() { CHOWN_ARGS="$*"; return "$CHOWN_RC"; }
    STAT_FAKE_PATH=""
    stat() {
      local fmt="${2:-}" p="${3:-}"
      if [[ "$fmt" = "%u" && -n "$STAT_FAKE_PATH" && "$p" = "$STAT_FAKE_PATH" ]]; then
        printf "%s\n" "$OTHER_UID"; return 0
      fi
      command stat "$@"
    }

    # 14a. 主组 != 用户名：chown 目标必须是 alice:staffgrp，而非 alice:alice
    ensure_user_ssh_access alice skip || exit 11
    [[ "$CHOWN_ARGS" = "-R alice:staffgrp ${H}/.ssh" ]] || { echo "14a:${CHOWN_ARGS}"; exit 12; }
    _user_ssh_append_pubkey_line alice "ssh-ed25519 AAAAC3Nzb alice2@test" >/dev/null || exit 13
    [[ "$CHOWN_ARGS" = "-R alice:staffgrp ${H}/.ssh" ]] || exit 14

    # 14b. id -gn 取不到组名时回退数字 gid
    GN_FAIL=1
    ensure_user_ssh_access alice skip || exit 15
    [[ "$CHOWN_ARGS" = "-R alice:4242 ${H}/.ssh" ]] || exit 16
    GN_FAIL=0

    # 14c. chown 失败绝不吞掉：返回非零
    CHOWN_RC=1
    if ensure_user_ssh_access alice skip >/dev/null 2>&1; then exit 17; fi
    if _user_ssh_append_pubkey_line alice "ssh-ed25519 AAAAC3Nzc x@test" >/dev/null 2>&1; then exit 18; fi
    if _ssh_chown_user_ssh alice "${H}/.ssh" >/dev/null 2>&1; then exit 19; fi
    CHOWN_RC=0

    # 14d. _ssh_user_has_key：属主正确且非组/其他可写才算就绪
    _ssh_user_has_key alice || exit 21
    STAT_FAKE_PATH="${H}/.ssh/authorized_keys"
    if _ssh_user_has_key alice; then exit 22; fi
    STAT_FAKE_PATH="${H}/.ssh"
    if _ssh_user_has_key alice; then exit 23; fi
    STAT_FAKE_PATH=""
    chmod 0770 "${H}/.ssh"
    if _ssh_user_has_key alice; then exit 24; fi
    chmod 0700 "${H}/.ssh"
    chmod 0666 "${H}/.ssh/authorized_keys"
    if _ssh_user_has_key alice; then exit 25; fi
    chmod 0600 "${H}/.ssh/authorized_keys"
    _ssh_user_has_key alice || exit 26
    : > "${H}/.ssh/authorized_keys"
    if _ssh_user_has_key alice; then exit 27; fi

    # 14e. setup_devops_user 写入的 %lnmp-deploy sudoers 同时包含 deploy-site.sh 与 deploy-site
    SUDOERS_DEST="" SUDOERS_CAPTURED=""
    _write_sudoers_file() { SUDOERS_DEST="$1"; SUDOERS_CAPTURED="$2"; }
    groupadd() { return 0; }
    gpasswd() { return 0; }
    chage() { return 0; }
    _account_maybe_docker_group() { return 0; }
    ensure_user_ssh_access() { return 0; }
    _ssh_allowusers_add_user() { return 0; }
    _sudo_keep_cloud_nopasswd() { return 0; }
    mkdir() { return 0; }
    DEVOPS_USER=alice DEVOPS_PWD="" DATA_DIR="" YES=1
    setup_devops_user >/dev/null
    [[ "$SUDOERS_DEST" = "/etc/sudoers.d/devops-deploy" ]] || exit 31
    [[ "$SUDOERS_CAPTURED" = "%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site" ]] || { echo "14e:${SUDOERS_CAPTURED}"; exit 32; }
    [[ "$SUDOERS_CAPTURED" == *"/usr/local/bin/deploy-site.sh"* && "$SUDOERS_CAPTURED" == *"/usr/local/bin/deploy-site" ]] || exit 33
    declare -f _write_sudoers_file >/dev/null || exit 34
    echo SSH_OWNER_OK
  ' _ "$ROOT" "$TMP_ROOT" 2>&1 | tail -n 1 || true
)"
assert_eq "ssh chown uses primary group, failures surface, has_key checks owner/perms, deploy sudoers has both paths" \
  "$ssh_owner_probe" "SSH_OWNER_OK"

# 14f. _write_sudoers_file 在 mv 后调用 restorecon（P2-18）
assert_ok "_write_sudoers_file runs restorecon after mv" \
  grep -qE 'restorecon -F "\$dest"' "${ROOT}/lib/init/ssh.sh"

# ── 15. P0-1 / P1-1 / P1-3 / P2-20 / P2-21 doctor 自愈、非 root 配置降级与 DEVOPS_USER 改名迁移 ──
perm_doctor_probe="$(
  "$BASH_BIN" -c '
    set -euo pipefail
    ROOT="$1" TMP="$2"
    SCRIPT_DIR="$ROOT"
    . "${ROOT}/lib/common.sh"
    . "${ROOT}/lib/init/config.sh"
    . "${ROOT}/lib/init/detect.sh"
    . "${ROOT}/lib/init/docker.sh"
    . "${ROOT}/lib/init/ssh.sh"
    . "${ROOT}/lib/init/firewall.sh"
    . "${ROOT}/lib/init/lnmp.sh"
    . "${ROOT}/lib/init/cmd-config.sh"
    . "${ROOT}/lib/init/doctor.sh"

    # P2-20: 非 root 下 CONF_FILE 不可读时 conf_load 优雅降级而非 die
    UNR="${TMP}/unreadable_env.conf"
    printf "SSH_PORT=22999\n" > "$UNR"
    chmod 0000 "$UNR"
    if [[ "$(id -u)" -ne 0 ]]; then
      LNMP_CONF_UNREADABLE=0
      CONF_FILE="$UNR" LNMP_SECRETS_FILE="${TMP}/no_sec.conf" conf_load 2>/dev/null
      [[ "${LNMP_CONF_UNREADABLE:-0}" = "1" ]] || { chmod 0600 "$UNR"; exit 11; }
    fi
    chmod 0600 "$UNR"

    # P0-1 / P1-1 / P1-3: doctor 检出并 --fix 修复挂载穿透、旧版 logrotate、acme.sh 凭据与旧版 acme-renew.sh
    PBOX="${TMP}/perm_doc_box"
    DD="${PBOX}/data/docker-lnmp"
    mkdir -p "${PBOX}/etc/logrotate.d" "${PBOX}/etc/cron.d" "${PBOX}/etc/sudoers.d" \
      "${PBOX}/usr/local/bin" "${PBOX}/usr/local/libexec" \
      "${DD}/caddy/data/docker-lnmp" "${DD}/caddy/data/caddy" \
      "${DD}/php-82/caddy-data/docker-lnmp" "${DD}/php-82/caddy-data/caddy" \
      "${DD}/ssl/ca" "${DD}/ssl/app.example.com_ecc" "${DD}/ssl/app.example.com" "${DD}/www"
    cp "${ROOT}/scripts/lnmp-docker" "${PBOX}/usr/local/libexec/lnmp-docker"
    cp "${ROOT}/scripts/lnmp-horizon" "${PBOX}/usr/local/libexec/lnmp-horizon"
    chmod 0755 "${PBOX}/usr/local/libexec/lnmp-docker" "${PBOX}/usr/local/libexec/lnmp-horizon"
    LNMP_BIN_DIR="${PBOX}/usr/local/bin" lnmp_install_cli_links "$ROOT" install >/dev/null

    # 制造 P0-1 故障：顶层与 docker-lnmp 中间层被锁成 0700
    chmod 0700 "${DD}/caddy/data" "${DD}/caddy/data/docker-lnmp" "${DD}/caddy/data/caddy" \
      "${DD}/php-82/caddy-data" "${DD}/php-82/caddy-data/docker-lnmp" "${DD}/php-82/caddy-data/caddy"

    # 制造 P1-1 故障：旧版含重复 logs/_global/*.log 且无 su 的 logrotate，且缺 cron.d/lnmp-log-retention
    cat > "${PBOX}/etc/logrotate.d/lnmp" <<LR
${DD}/logs/*/*.log
${DD}/logs/_global/*.log
/var/log/acme-renew.log {
    daily
    copytruncate
}
LR

    # 制造 P1-3 故障：account.conf / ca / *_ecc 泄露为 0644/0755，且 acme-renew.sh 为旧版宽泛 _fix_ssl_perms
    printf "SAVED_CF_Token=secret\n" > "${DD}/ssl/account.conf"
    printf "CA_KEY\n" > "${DD}/ssl/ca/ca.key"
    printf "ECC_CONF\n" > "${DD}/ssl/app.example.com_ecc/app.example.com.conf"
    printf "CERT\n" > "${DD}/ssl/app.example.com/fullchain.cer"
    printf "PRIVKEY\n" > "${DD}/ssl/app.example.com/app.example.com.key"
    chmod 0644 "${DD}/ssl/account.conf" "${DD}/ssl/ca/ca.key" "${DD}/ssl/app.example.com_ecc/app.example.com.conf" \
      "${DD}/ssl/app.example.com/fullchain.cer" "${DD}/ssl/app.example.com/app.example.com.key"
    chmod 0755 "${DD}/ssl/ca" "${DD}/ssl/app.example.com_ecc" "${DD}/ssl/app.example.com"
    cat > "${PBOX}/usr/local/bin/acme-renew.sh" <<ACME
#!/bin/bash
_fix_ssl_perms() {
  find "${DD}/ssl" -type f ! -name "*.key" -exec chmod 0644 {} +
}
ACME
    chmod 0755 "${PBOX}/usr/local/bin/acme-renew.sh"

    # 旧版单路径 sudoers 也要被 legacy_migration 升级为双路径
    printf "%%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh\n" > "${PBOX}/etc/sudoers.d/devops-deploy"
    chmod 0440 "${PBOX}/etc/sudoers.d/devops-deploy"

    cat > "${PBOX}/etc/lnmp-env.conf" <<CONF
DEVOPS_USER=$(id -un)
LNMP_DATA_DIR=${DD}
CONTAINER_WWW=/data/docker-lnmp/www
LNMP_SERVICES=php,acme
EXTRA_PHP_VERSIONS=8.2
CONF
    chmod 0640 "${PBOX}/etc/lnmp-env.conf"
    : > "${PBOX}/etc/lnmp-secrets.conf"
    chmod 0600 "${PBOX}/etc/lnmp-secrets.conf"

    LNMP_DOCTOR_ROOT="$PBOX" LNMP_ACME_SKIP_CRONTAB=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=0 run_init_doctor > "${PBOX}/p1.json" || true
    grep -q "\"id\":\"caddy_mount_traverse\",\"status\":\"fail\"" "${PBOX}/p1.json" || exit 21
    grep -q "\"id\":\"log_retention\",\"status\":\"fail\"" "${PBOX}/p1.json" || exit 22
    grep -q "\"id\":\"ssl_secret_perms\",\"status\":\"fail\"" "${PBOX}/p1.json" || exit 23
    grep -q "\"id\":\"acme_cron\",\"status\":\"warn\"" "${PBOX}/p1.json" || exit 24

    LNMP_DOCTOR_ROOT="$PBOX" LNMP_ACME_SKIP_CRONTAB=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=1 run_init_doctor > "${PBOX}/p2.json"

    m_of() { stat -c "%a" "$1" 2>/dev/null || stat -f "%Lp" "$1"; }
    [[ "$(m_of "${DD}/caddy/data")" = "711" && "$(m_of "${DD}/caddy/data/docker-lnmp")" = "711" ]] || exit 25
    [[ "$(m_of "${DD}/caddy/data/caddy")" = "700" ]] || exit 26
    [[ "$(m_of "${DD}/php-82/caddy-data")" = "711" && "$(m_of "${DD}/php-82/caddy-data/docker-lnmp")" = "711" ]] || exit 27
    [[ "$(m_of "${DD}/php-82/caddy-data/caddy")" = "700" ]] || exit 28
    grep -q "^[[:space:]]*su root root" "${PBOX}/etc/logrotate.d/lnmp" || exit 29
    ! grep -q "/logs/_global/" "${PBOX}/etc/logrotate.d/lnmp" || exit 30
    [[ -f "${PBOX}/etc/cron.d/lnmp-log-retention" ]] && grep -q -- "-mtime +14 -delete" "${PBOX}/etc/cron.d/lnmp-log-retention" || exit 31
    [[ "$(m_of "${DD}/ssl/account.conf")" = "600" ]] || exit 32
    [[ "$(m_of "${DD}/ssl/ca")" = "700" && "$(m_of "${DD}/ssl/ca/ca.key")" = "600" ]] || exit 33
    [[ "$(m_of "${DD}/ssl/app.example.com_ecc")" = "700" && "$(m_of "${DD}/ssl/app.example.com_ecc/app.example.com.conf")" = "600" ]] || exit 34
    [[ "$(m_of "${DD}/ssl/app.example.com/fullchain.cer")" = "644" ]] || exit 35
    grep -q "_lnmp_ssl_perms_apply" "${PBOX}/usr/local/bin/acme-renew.sh" || exit 36
    grep -qxF "%lnmp-deploy ALL=(ALL) NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site" "${PBOX}/etc/sudoers.d/devops-deploy" || exit 37

    # 二次复检全绿
    LNMP_DOCTOR_ROOT="$PBOX" LNMP_ACME_SKIP_CRONTAB=1 \
      LNMP_DOCTOR_DISK_FREE_PCT=60 LNMP_DOCTOR_INODE_FREE_PCT=80 \
      DOCTOR_JSON=1 DOCTOR_FIX=0 run_init_doctor > "${PBOX}/p3.json"
    grep -q "\"id\":\"caddy_mount_traverse\",\"status\":\"ok\"" "${PBOX}/p3.json" || exit 38
    grep -q "\"id\":\"log_retention\",\"status\":\"ok\"" "${PBOX}/p3.json" || exit 39
    grep -q "\"id\":\"ssl_secret_perms\",\"status\":\"ok\"" "${PBOX}/p3.json" || exit 40

    # P2-21: _init_migrate_devops_user 给出清晰迁移清单提示
    mig_out="$(_init_migrate_devops_user oldops newops 2>&1)"
    [[ "$mig_out" == *"DEVOPS_USER 已由 oldops 改为 newops"* ]] || exit 41
    echo PERM_DOCTOR_OK
  ' _ "$ROOT" "$TMP_ROOT" 2>&1 | tail -n 1 || true
)"
assert_eq "doctor heals P0-1 mount traverse, P1-1 logrotate, P1-3 ssl creds & legacy acme-renew, P2-20/21 degrade & migrate" \
  "$perm_doctor_probe" "PERM_DOCTOR_OK"

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "init-sys tests ok"
