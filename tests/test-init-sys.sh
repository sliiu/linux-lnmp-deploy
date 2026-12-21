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
# 4) PM2 缺少 After=docker.service override 且单元含 fnm_multishells 临时路径
: > "${DOC_BOX}/etc/pm2-init.done"
cat > "${DOC_BOX}/etc/systemd/system/pm2-${CUR_USER}.service" <<EOF
[Service]
ExecStart=/run/user/0/fnm_multishells/123_456/bin/pm2 resurrect
EOF
# 5) daemon.json 含非法 "-" 镜像源（同时含合法源与自定义 data-root）
cat > "${DOC_BOX}/etc/docker/daemon.json" <<'EOF'
{
  "data-root": "/data/docker-custom",
  "registry-mirrors": ["https://docker.m.daocloud.io", "-"]
}
EOF
# 6) 全局软链与特权包装器缺失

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

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "init-sys tests ok"
