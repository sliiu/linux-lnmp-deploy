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
if [ "${1:-}" = "-u" ]; then echo 0; exit 0; fi
exec /usr/bin/id "$@"
EOF
  chmod +x "${fakebin}/id"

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

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "init-sys tests ok"
