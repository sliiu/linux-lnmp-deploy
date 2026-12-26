# shellcheck shell=bash
# 服务器异常/崩溃巡检守护（watchdog）安装与卸载：
# 生成自包含脚本 /usr/local/bin/server-watchdog.sh 并配置每 2 分钟 root cron。
# 检测项：服务器异常重启、内核 OOM Killer、Docker/LNMP 容器崩溃或重启循环、
# 关键 systemd 服务停止、PM2 进程异常、磁盘/内存/CPU 负载告警，带分级标记与恢复通知。

_watchdog_bin_path() {
  printf '%s' "${LNMP_WATCHDOG_BIN:-/usr/local/bin/server-watchdog.sh}"
}

_setup_watchdog_cron() {
  local wd_bin data_q conf_q devops_q grp_q
  wd_bin="$(_watchdog_bin_path)"
  data_q="$(printf '%q' "${DATA_DIR:-/data/docker-lnmp}")"
  conf_q="$(printf '%q' "${CONF_FILE:-/etc/lnmp-env.conf}")"
  devops_q="$(printf '%q' "${DEVOPS_USER:-devops}")"
  grp_q="$(printf '%q' "$(id -gn "${DEVOPS_USER:-devops}" 2>/dev/null || true)")"
  mkdir -p "$(dirname "$wd_bin")"

  cat > "$wd_bin" <<SH
#!/bin/bash
# LNMP Server Watchdog v1 (self-contained)
set -uo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\${PATH:-}"
DATA_DIR=${data_q}
CONF_FILE=${conf_q}
DEVOPS_USER=${devops_q}
LOG_GROUP=${grp_q}

STATE_DIR="\${WATCHDOG_STATE_DIR:-\${DATA_DIR}/watchdog/state}"
DISK_WARN_PCT="\${WATCHDOG_DISK_WARN_PCT:-85}"
DISK_CRIT_PCT="\${WATCHDOG_DISK_CRIT_PCT:-95}"
MEM_WARN_PCT="\${WATCHDOG_MEM_WARN_PCT:-90}"
MEM_CRIT_PCT="\${WATCHDOG_MEM_CRIT_PCT:-95}"
COOLDOWN_CRIT="\${WATCHDOG_COOLDOWN_CRIT:-1800}"
COOLDOWN_WARN="\${WATCHDOG_COOLDOWN_WARN:-3600}"

_wd_log() {
  local msg="[\$(date '+%Y-%m-%d %H:%M:%S')] [watchdog] \$*"
  local log_dir="\${DATA_DIR}/logs/_global" log_file
  log_file="\${log_dir}/\$(date '+%Y-%m-%d').log"
  (
    umask 0007
    mkdir -p "\$log_dir" 2>/dev/null || true
    { printf '%s\n' "\$msg" >> "\$log_file"; } 2>/dev/null || true
  )
  if [[ -n "\$LOG_GROUP" && -f "\$log_file" ]]; then
    chgrp "\$LOG_GROUP" "\$log_file" 2>/dev/null || true
    chmod 0660 "\$log_file" 2>/dev/null || true
  fi
  printf '%s\n' "\$msg"
}

_wd_conf_get() {
  local key="\$1" val="" line f envf="\${DATA_DIR}/webhook/listener.env"
  for f in "\$CONF_FILE" "\$envf"; do
    [[ -f "\$f" ]] || continue
    line="\$(grep -E "^\${key}=" "\$f" 2>/dev/null | tail -n 1 || true)"
    if [[ -n "\$line" ]]; then
      val="\${line#*=}"
      if [[ "\$val" == \'*\' || "\$val" == \"*\" ]]; then
        val="\${val:1:\${#val}-2}"
      fi
      [[ -n "\$val" ]] && { printf '%s' "\$val"; return 0; }
    fi
  done
  return 0
}

_wd_notify() {
  local level="\$1" title="\$2" detail="\$3"
  local url="\${WEBHOOK_NOTIFY_URL:-}" at_all="0"
  [[ -n "\$url" ]] || url="\$(_wd_conf_get WEBHOOK_NOTIFY_URL)"
  [[ -n "\$url" ]] || return 0
  command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || return 0
  if [[ "\$level" = "critical" ]]; then
    local cfg_at="\${WEBHOOK_NOTIFY_AT_ALL_CRITICAL:-}"
    [[ -n "\$cfg_at" ]] || cfg_at="\$(_wd_conf_get WEBHOOK_NOTIFY_AT_ALL_CRITICAL)"
    [[ "\$cfg_at" = "1" || "\$cfg_at" = "true" ]] && at_all="1"
  fi
  local host now payload
  host="\$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  now="\$(date '+%Y-%m-%d %H:%M:%S')"
  payload="\$(NOTIFY_URL="\$url" NOTIFY_AT_ALL="\$at_all" python3 -c '
import json, os, sys
level, title, detail, host, now = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
url = os.environ.get("NOTIFY_URL", "")
at_all = os.environ.get("NOTIFY_AT_ALL", "0") == "1"
meta = {
    "critical": ("🚨 【紧急】", "紧急 (P0)", "warning", True),
    "error":    ("❌ 【严重】", "严重 (P1)", "warning", True),
    "warning":  ("⚠️ 【告警】", "告警 (P2)", "warning", False),
    "info":     ("✅ 【恢复】", "已恢复 (INFO)", "info", False),
}.get(level, ("⚠️ 【告警】", "告警 (P2)", "warning", False))
badge, label, color, urgent = meta
if "dingtalk.com" in url:
    if urgent:
        text = "### %s %s\n> **%s**\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (badge, title, detail, label, host, now)
    else:
        text = "**%s %s**\n> %s\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (badge, title, detail, label, host, now)
    dt_title = "%s %s · %s" % (badge, title, host)
    body = {"msgtype": "markdown", "markdown": {"title": dt_title[:80], "text": text}}
    if at_all:
        body["at"] = {"isAtAll": True}
else:
    if urgent:
        text = "### <font color=\"%s\">%s %s</font>\n> **<font color=\"%s\">%s</font>**\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (color, badge, title, color, detail, label, host, now)
    else:
        text = "**%s %s**\n> <font color=\"%s\">%s</font>\n\n- 级别: **%s**\n- 主机: \`%s\`\n- 时间: \`%s\`" % (badge, title, color, detail, label, host, now)
    body = {"msgtype": "markdown", "markdown": {"content": text}}
print(json.dumps(body, ensure_ascii=False))
' "\$level" "\$title" "\$detail" "\$host" "\$now" 2>/dev/null)" || return 0
  curl -fsS --connect-timeout 8 --max-time 15 -H 'Content-Type: application/json' -d "\$payload" "\$url" >/dev/null 2>&1 || true
}

_wd_level_rank() {
  case "\$1" in
    critical) printf '3' ;;
    error)    printf '2' ;;
    warning)  printf '1' ;;
    *)        printf '0' ;;
  esac
}

_wd_raise() {
  local key="\$1" level="\$2" title="\$3" detail="\$4"
  local sf="\${STATE_DIR}/\${key}" now prev_level="" prev_ts=0 cooldown should_send=0
  now="\$(date +%s)"
  cooldown="\$COOLDOWN_WARN"
  [[ "\$level" = "critical" ]] && cooldown="\$COOLDOWN_CRIT"
  if [[ -f "\$sf" ]]; then
    IFS='|' read -r prev_level prev_ts _ < "\$sf" || true
    [[ "\$prev_ts" =~ ^[0-9]+$ ]] || prev_ts=0
    if (( \$(_wd_level_rank "\$level") > \$(_wd_level_rank "\$prev_level") )); then
      should_send=1
    elif (( now - prev_ts >= cooldown )); then
      should_send=1
    fi
  else
    should_send=1
  fi
  if [[ "\$should_send" -eq 1 ]]; then
    _wd_log "[\${level}] \${title}: \${detail}"
    _wd_notify "\$level" "\$title" "\$detail"
    printf '%s|%s|%s\n' "\$level" "\$now" "\$title" > "\$sf"
  fi
}

_wd_clear() {
  local key="\$1" title="\$2" detail="\$3"
  local sf="\${STATE_DIR}/\${key}"
  if [[ -f "\$sf" ]]; then
    rm -f "\$sf"
    _wd_log "[recovered] \${title}: \${detail}"
    _wd_notify "info" "\$title" "\$detail"
  fi
}

_wd_check_reboot() {
  local boot_src="\${WATCHDOG_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
  [[ -r "\$boot_src" ]] || return 0
  local cur_id prev_id sf="\${STATE_DIR}/boot_id"
  cur_id="\$(tr -d '[:space:]' < "\$boot_src" 2>/dev/null || true)"
  [[ -n "\$cur_id" ]] || return 0
  if [[ -f "\$sf" ]]; then
    prev_id="\$(tr -d '[:space:]' < "\$sf" 2>/dev/null || true)"
    if [[ -n "\$prev_id" && "\$prev_id" != "\$cur_id" ]]; then
      local up_info
      up_info="\$(uptime -p 2>/dev/null || uptime 2>/dev/null || echo 'unknown')"
      _wd_log "[critical] 服务器发生重启/崩溃恢复: \${up_info}"
      _wd_notify "critical" "服务器发生重启/崩溃恢复" "检测到内核 boot_id 变更，服务器可能发生过崩溃或重启（当前状态: \${up_info}）"
    fi
  fi
  printf '%s\n' "\$cur_id" > "\$sf"
}

_wd_check_oom() {
  local oom_line="" sig_file="\${STATE_DIR}/last_oom_sig" prev_sig=""
  if [[ -n "\${WATCHDOG_OOM_FILE:-}" && -r "\${WATCHDOG_OOM_FILE}" ]]; then
    oom_line="\$(grep -Ei 'Out of memory: Killed process|oom-kill:' "\${WATCHDOG_OOM_FILE}" 2>/dev/null | tail -n 1 || true)"
  elif command -v journalctl >/dev/null 2>&1; then
    oom_line="\$(journalctl -k --since '-5 min' --no-pager 2>/dev/null | grep -Ei 'Out of memory: Killed process|oom-kill:' | tail -n 1 || true)"
  elif command -v dmesg >/dev/null 2>&1; then
    oom_line="\$(dmesg -T 2>/dev/null | grep -Ei 'Out of memory: Killed process|oom-kill:' | tail -n 1 || true)"
  fi
  [[ -n "\$oom_line" ]] || return 0
  [[ -f "\$sig_file" ]] && prev_sig="\$(cat "\$sig_file" 2>/dev/null || true)"
  if [[ "\$oom_line" != "\$prev_sig" ]]; then
    printf '%s\n' "\$oom_line" > "\$sig_file"
    _wd_log "[critical] 触发内核 OOM Killer: \${oom_line}"
    _wd_notify "critical" "触发内核 OOM Killer" "\${oom_line}"
  fi
}

_wd_check_docker() {
  local services="\${WATCHDOG_LNMP_SERVICES:-\$(_wd_conf_get LNMP_SERVICES)}"
  [[ -n "\$services" ]] || return 0
  command -v docker >/dev/null 2>&1 || return 0
  if ! docker info >/dev/null 2>&1; then
    _wd_raise "docker_daemon" "critical" "Docker 服务异常/已崩溃" "docker info 执行失败，容器栈可能全部不可用"
    return 0
  fi
  _wd_clear "docker_daemon" "Docker 服务已恢复" "docker daemon 已恢复正常响应"

  local -a cnames=()
  local s
  IFS=',' read -r -a _svcs <<< "\$services"
  for s in "\${_svcs[@]}"; do
    s="\${s// /}"
    [[ -n "\$s" ]] || continue
    cnames+=("lnmp-\${s}")
  done
  local extra_php="\${WATCHDOG_EXTRA_PHP:-\$(_wd_conf_get EXTRA_PHP_VERSIONS)}"
  if [[ -n "\$extra_php" ]]; then
    IFS=',' read -r -a _ephp <<< "\$extra_php"
    for s in "\${_ephp[@]}"; do
      s="\${s// /}"
      [[ -n "\$s" ]] || continue
      cnames+=("lnmp-php-\${s//./}")
    done
  fi

  local cname info st hl rc oom ec prev_rc_file prev_rc
  for cname in "\${cnames[@]}"; do
    info="\$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}|{{.RestartCount}}|{{.State.OOMKilled}}|{{.State.ExitCode}}' "\$cname" 2>/dev/null || printf 'missing|none|0|false|0')"
    IFS='|' read -r st hl rc oom ec <<< "\$info"
    [[ "\$rc" =~ ^[0-9]+$ ]] || rc=0
    prev_rc_file="\${STATE_DIR}/restarts_\${cname}"
    prev_rc="\$rc"
    [[ -f "\$prev_rc_file" ]] && prev_rc="\$(cat "\$prev_rc_file" 2>/dev/null || printf '%s' "\$rc")"
    [[ "\$prev_rc" =~ ^[0-9]+$ ]] || prev_rc="\$rc"
    printf '%s\n' "\$rc" > "\$prev_rc_file"

    if [[ "\$st" != "running" ]]; then
      local extra="status=\${st}, exit=\${ec}, restarts=\${rc}"
      [[ "\$oom" = "true" ]] && extra="\${extra}, OOMKilled=true"
      _wd_raise "ctr_\${cname}" "critical" "容器异常停止/崩溃: \${cname}" "\${extra}"
    elif [[ "\$hl" = "unhealthy" ]]; then
      _wd_raise "ctr_\${cname}" "error" "容器健康检查失败: \${cname}" "status=\${st}, health=unhealthy, restarts=\${rc}"
    else
      if (( rc > prev_rc )); then
        _wd_log "[critical] 容器发生崩溃重启: \${cname} (restarts: \${prev_rc} -> \${rc})"
        _wd_notify "critical" "容器发生崩溃重启: \${cname}" "重启次数增加（\${prev_rc} -> \${rc}），当前状态 running (health=\${hl})"
      fi
      _wd_clear "ctr_\${cname}" "容器已恢复正常: \${cname}" "当前状态 running (health=\${hl})"
    fi
  done
}

_wd_check_systemd() {
  command -v systemctl >/dev/null 2>&1 || return 0
  local -a units=("lnmp-webhook.service" "pm2-\${DEVOPS_USER}.service")
  local f u
  for f in /etc/systemd/system/lnmp-*.service; do
    [[ -f "\$f" ]] || continue
    u="\$(basename "\$f")"
    [[ "\$u" = "lnmp-webhook.service" ]] && continue
    units+=("\$u")
  done
  for u in "\${units[@]}"; do
    systemctl is-enabled "\$u" >/dev/null 2>&1 || continue
    local active_state
    active_state="\$(systemctl is-active "\$u" 2>/dev/null || true)"
    if [[ "\$active_state" != "active" ]]; then
      _wd_raise "svc_\${u}" "critical" "系统服务异常停止: \${u}" "systemctl is-active=\${active_state:-unknown}"
    else
      _wd_clear "svc_\${u}" "系统服务已恢复: \${u}" "服务已恢复 active 运行状态"
    fi
  done
}

_wd_check_pm2() {
  [[ "\${WATCHDOG_SKIP_PM2:-0}" = "1" ]] && return 0
  local pm2_json=""
  if [[ -n "\${WATCHDOG_PM2_JSON_FILE:-}" && -r "\${WATCHDOG_PM2_JSON_FILE}" ]]; then
    pm2_json="\$(cat "\${WATCHDOG_PM2_JSON_FILE}")"
  else
    local pm2_bin="" home_dir=""
    home_dir="\$(getent passwd "\$DEVOPS_USER" 2>/dev/null | cut -d: -f6 || true)"
    [[ -n "\$home_dir" ]] || return 0
    for pm2_bin in "\${home_dir}/.local/share/fnm/aliases/default/bin/pm2" /usr/local/bin/pm2; do
      [[ -x "\$pm2_bin" ]] && break
      pm2_bin=""
    done
    [[ -n "\$pm2_bin" ]] || return 0
    pm2_json="\$(su -s /bin/bash "\$DEVOPS_USER" -c "\${pm2_bin} jlist" 2>/dev/null || true)"
  fi
  [[ -n "\$pm2_json" ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  local lines
  lines="\$(printf '%s' "\$pm2_json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not isinstance(data, list):
    sys.exit(0)
for p in data:
    name = str(p.get("name", "")).replace("|", "_")
    env = p.get("pm2_env") or {}
    status = str(env.get("status", "unknown"))
    restarts = int(env.get("restart_time", 0) or 0)
    if name:
        print("%s|%s|%d" % (name, status, restarts))
' 2>/dev/null || true)"
  [[ -n "\$lines" ]] || return 0
  local pname pst prc prev_f prev_rc
  while IFS='|' read -r pname pst prc; do
    [[ -n "\$pname" ]] || continue
    local safe_k="\${pname//[^a-zA-Z0-9._-]/_}"
    prev_f="\${STATE_DIR}/pm2_rc_\${safe_k}"
    prev_rc="\$prc"
    [[ -f "\$prev_f" ]] && prev_rc="\$(cat "\$prev_f" 2>/dev/null || printf '%s' "\$prc")"
    [[ "\$prev_rc" =~ ^[0-9]+$ ]] || prev_rc="\$prc"
    printf '%s\n' "\$prc" > "\$prev_f"

    if [[ "\$pst" = "errored" || "\$pst" = "stopped" ]]; then
      _wd_raise "pm2_\${safe_k}" "error" "PM2 进程异常: \${pname}" "status=\${pst}, restarts=\${prc}"
    elif (( prc - prev_rc >= 3 )); then
      _wd_raise "pm2_\${safe_k}" "critical" "PM2 进程频繁崩溃重启: \${pname}" "2 分钟内重启 \$((\$prc - \$prev_rc)) 次（累计 \${prc}，当前 status=\${pst}）"
    else
      _wd_clear "pm2_\${safe_k}" "PM2 进程已恢复: \${pname}" "当前状态 online (restarts=\${prc})"
    fi
  done <<< "\$lines"
}

_wd_check_disk() {
  local -a paths=("/")
  [[ -d "\$DATA_DIR" ]] && paths+=("\$DATA_DIR")
  local p seen="|" dev pct avail key
  for p in "\${paths[@]}"; do
    local line
    line="\$(df -P "\$p" 2>/dev/null | awk 'NR==2 {print \$1 "|" \$5 "|" \$4}' || true)"
    [[ -n "\$line" ]] || continue
    IFS='|' read -r dev pct avail <<< "\$line"
    [[ "\$seen" == *"|\${dev}|"* ]] && continue
    seen="\${seen}\${dev}|"
    pct="\${pct%%%}"
    [[ "\$pct" =~ ^[0-9]+$ ]] || continue
    key="disk_\${dev//[^a-zA-Z0-9._-]/_}"
    if (( pct >= DISK_CRIT_PCT )); then
      _wd_raise "\$key" "critical" "磁盘空间即将耗尽 (\${p})" "使用率 \${pct}%（阈值 \${DISK_CRIT_PCT}%，设备 \${dev}）"
    elif (( pct >= DISK_WARN_PCT )); then
      _wd_raise "\$key" "warning" "磁盘空间不足 (\${p})" "使用率 \${pct}%（阈值 \${DISK_WARN_PCT}%，设备 \${dev}）"
    else
      _wd_clear "\$key" "磁盘空间已恢复正常 (\${p})" "当前使用率 \${pct}%"
    fi
  done
}

_wd_check_memory() {
  local memf="\${WATCHDOG_MEMINFO_FILE:-/proc/meminfo}"
  [[ -r "\$memf" ]] || return 0
  local pct
  pct="\$(awk '/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} END{if(t>0) printf "%d", (t-a)*100/t}' "\$memf" 2>/dev/null || true)"
  [[ "\$pct" =~ ^[0-9]+$ ]] || return 0
  if (( pct >= MEM_CRIT_PCT )); then
    _wd_raise "memory" "critical" "内存使用率极高" "当前内存使用率 \${pct}%（阈值 \${MEM_CRIT_PCT}%），存在 OOM 风险"
  elif (( pct >= MEM_WARN_PCT )); then
    _wd_raise "memory" "warning" "内存使用率偏高" "当前内存使用率 \${pct}%（阈值 \${MEM_WARN_PCT}%）"
  else
    _wd_clear "memory" "内存使用率已恢复正常" "当前内存使用率 \${pct}%"
  fi
}

_wd_check_load() {
  local loadf="\${WATCHDOG_LOADAVG_FILE:-/proc/loadavg}"
  [[ -r "\$loadf" ]] || return 0
  local cores load5 status
  cores="\${WATCHDOG_CPU_CORES:-\$(nproc 2>/dev/null || echo 1)}"
  [[ "\$cores" =~ ^[0-9]+$ && "\$cores" -ge 1 ]] || cores=1
  load5="\$(awk '{print \$2}' "\$loadf" 2>/dev/null || true)"
  [[ -n "\$load5" ]] || return 0
  status="\$(awk -v l="\$load5" -v c="\$cores" 'BEGIN{if(l>=c*4) print "critical"; else if(l>=c*2) print "warning"; else print "ok"}' 2>/dev/null || echo ok)"
  if [[ "\$status" = "critical" ]]; then
    _wd_raise "cpu_load" "critical" "CPU 负载极高" "5 分钟平均负载 \${load5}（CPU 核心数 \${cores}，超过 4x 阈值）"
  elif [[ "\$status" = "warning" ]]; then
    _wd_raise "cpu_load" "warning" "CPU 负载过高" "5 分钟平均负载 \${load5}（CPU 核心数 \${cores}，超过 2x 阈值）"
  else
    _wd_clear "cpu_load" "CPU 负载已恢复正常" "5 分钟平均负载 \${load5}（CPU 核心数 \${cores}）"
  fi
}

mkdir -p "\$STATE_DIR" 2>/dev/null || true
chmod 0700 "\$STATE_DIR" 2>/dev/null || true

_wd_check_reboot
_wd_check_oom
_wd_check_docker
_wd_check_systemd
_wd_check_pm2
_wd_check_disk
_wd_check_memory
_wd_check_load
SH

  chmod 0755 "$wd_bin"
  if [[ "${LNMP_WATCHDOG_SKIP_CRONTAB:-0}" = "1" ]]; then
    return 0
  fi
  if ! ensure_crontab; then
    warn "未安装 crontab，已跳过服务器监控 cron。可稍后: dnf install -y cronie && systemctl enable --now crond"
    return 0
  fi
  local cron_line="*/2 * * * * ${wd_bin} >> /var/log/server-watchdog.log 2>&1"
  local existing
  existing="$(crontab -l 2>/dev/null || true)"
  existing="$(printf '%s\n' "$existing" | { grep -v "server-watchdog" || true; } | { grep -v "^$" || true; })"
  if [[ -n "$existing" ]]; then
    printf '%s\n%s\n' "$existing" "$cron_line" | crontab -
  else
    printf '%s\n' "$cron_line" | crontab -
  fi
  ok "服务器异常/崩溃监控已安装（每 2 分钟巡检: ${wd_bin}）"
}

install_watchdog() {
  _setup_watchdog_cron
}

uninstall_watchdog() {
  local wd_bin
  wd_bin="$(_watchdog_bin_path)"
  rm -f "$wd_bin"
  if command -v crontab &>/dev/null; then
    local existing
    existing="$(crontab -l 2>/dev/null || true)"
    if [[ "$existing" == *"server-watchdog"* ]]; then
      existing="$(printf '%s\n' "$existing" | { grep -v "server-watchdog" || true; } | { grep -v "^$" || true; })"
      if [[ -n "$existing" ]]; then
        printf '%s\n' "$existing" | crontab -
      else
        crontab -r 2>/dev/null || true
      fi
    fi
  fi
  ok "服务器异常/崩溃监控已卸载"
}
