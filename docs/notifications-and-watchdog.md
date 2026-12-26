# 服务器异常/崩溃监控（Watchdog）与分级通知

本文档说明本仓库统一的 Webhook 通知分级体系与 `/usr/local/bin/server-watchdog.sh` 服务器异常巡检守护。

## 1. 通知渠道配置

所有通知入口（`lib/common.sh`、`acme-renew.sh`、`server-watchdog.sh`）都会按以下优先级自动读取 Webhook URL：

1. 环境变量 `WEBHOOK_NOTIFY_URL`
2. `/etc/lnmp-env.conf` 中的 `WEBHOOK_NOTIFY_URL`
3. `${DATA_DIR}/webhook/listener.env` 中的 `WEBHOOK_NOTIFY_URL`（通过 `deploy-site webhook setup` 配置）

根据 URL 自动识别推送格式：

- **钉钉机器人**（包含 `dingtalk.com`）：自动移除 `<font>` 标签，使用 `markdown.title` + `markdown.text`；标题自动附带级别徽章、站点（如有）与主机名。
- **企业微信机器人**（默认）：使用 `markdown.content`，结合 `<font color="warning">` / `<font color="info">` 高亮区分严重程度。

> 所有通知正文都会包含 `- 级别`、`- 主机`（`hostname -s`）与 `- 时间`，即使直接调用底层 `ops_notify` 也会自动兜底追加 `- 主机`。

## 2. 严重级别规范

| 级别 | 徽章 | 正文标识 | 视觉呈现 | 典型事件 |
| --- | --- | --- | --- | --- |
| `critical` | `🚨 【紧急】` | `紧急 (P0)` | `###` 大标题 + 红色/加粗引用；钉钉配置 `WEBHOOK_NOTIFY_AT_ALL_CRITICAL=1` 时自动 `@所有人` | 服务器重启/崩溃、内核 OOM Killer、Docker/容器宕机或崩溃重启、核心 systemd 服务停止、Caddy reload 失败、磁盘/内存 ≥ 95%、CPU 负载 ≥ 4×核 |
| `error` | `❌ 【严重】` | `严重 (P1)` | `###` 大标题 + 红色/加粗引用 | 部署异常、Webhook 处理失败、ACME 签发/续期失败、容器 `unhealthy`、PM2 进程 `errored`/`stopped` |
| `warning` | `⚠️ 【告警】` | `告警 (P2)` | `**⚠️ 【告警】**` 橙色提示 | 磁盘 ≥ 85%、内存 ≥ 90%、CPU 负载 ≥ 2×核 |
| `info` | `✅ 【正常】` / `✅ 【恢复】` | `正常 (INFO)` / `已恢复 (INFO)` | 绿色提示 | Webhook 更新成功、Watchdog 异常项恢复正常 |

开启钉钉紧急事件 `@所有人`（可选）：

```bash
# 写入 /etc/lnmp-env.conf 或 /data/docker-lnmp/webhook/listener.env
WEBHOOK_NOTIFY_AT_ALL_CRITICAL=1
```

## 3. Watchdog 安装、升级与卸载

```bash
# 手动安装或卸载
sudo lnmp-init install watchdog
sudo lnmp-init uninstall watchdog

# 推荐：已配置 WEBHOOK_NOTIFY_URL 的服务器执行 doctor --fix 一键安装/升级
sudo lnmp-init doctor --fix

# 计划维护 / 手动重启前静默管理
sudo lnmp-init watchdog mute 30m    # 静默 30 分钟（支持 s/m/h/d，期间重启/停服不发告警）
sudo lnmp-init watchdog unmute      # 提前解除静默
sudo lnmp-init watchdog status      # 查看安装与静默状态
```

安装后生成：

- 自包含脚本：`/usr/local/bin/server-watchdog.sh`（不依赖外部仓库文件）
- 定时任务：root crontab `*/2 * * * * /usr/local/bin/server-watchdog.sh >> /var/log/server-watchdog.log 2>&1`
- 状态目录：`${DATA_DIR}/watchdog/state/`（`root 0700`）
- 审计日志：`/data/docker-lnmp/logs/_global/YYYY-MM-DD.log` 与 `/var/log/server-watchdog.log`

## 4. 巡检项目与默认阈值

| 巡检项 | 检测方式 | 告警阈值 | 紧急阈值 |
| --- | --- | --- | --- |
| 异常重启 / 崩溃恢复 | 对比 `/proc/sys/kernel/random/boot_id` | — | 变更即触发 `critical` |
| 内核 OOM Killer | `journalctl -k --since '-5 min'`（回退 `dmesg`）匹配 `Out of memory: Killed process` / `oom-kill:` | — | 新事件即触发 `critical`（按行签名去重） |
| Docker 守护进程 | `docker info`（仅当 `LNMP_SERVICES` 非空） | — | 失败即触发 `critical` |
| LNMP 容器栈 | `docker inspect` 检查 `LNMP_SERVICES` 与 `EXTRA_PHP_VERSIONS` 对应容器 | `unhealthy` → `error` | 非 `running`（含 `OOMKilled`/退出码）或重启次数突增 → `critical` |
| 关键 systemd 服务 | 已启用的 `lnmp-webhook.service`、`pm2-<devops>.service`、`lnmp-*.service` | — | `is-active != active` → `critical` |
| PM2 进程 | `pm2 jlist` | `errored` / `stopped` → `error` | 2 分钟内重启 ≥ 3 次 → `critical` |
| 磁盘空间 | `df -P` 检查 `/` 与 `DATA_DIR`（同盘去重） | ≥ 85% (`WATCHDOG_DISK_WARN_PCT`) | ≥ 95% (`WATCHDOG_DISK_CRIT_PCT`) |
| 内存使用率 | `/proc/meminfo` (`MemTotal` / `MemAvailable`) | ≥ 90% (`WATCHDOG_MEM_WARN_PCT`) | ≥ 95% (`WATCHDOG_MEM_CRIT_PCT`) |
| CPU 负载 | `/proc/loadavg` 5 分钟均值对比 `nproc` | ≥ 2×核 | ≥ 4×核 |

## 5. 防误报、防刷屏与恢复通知机制

- **二次复核防抖（`WATCHDOG_RETRY_DELAY=10`）**：检测到容器、systemd 服务或 PM2 进程非正常状态时，等待 10 秒再复查一次，确认仍异常才告警，消除 `docker restart` / `systemctl restart` / `pm2 reload` 撞上巡检点的瞬时误报。
- **区分正常手动停止与异常崩溃**：
  - **Docker 容器**：`status=exited` 且 `OOMKilled=false`、`ExitCode` 为 `0` 或 `143`（常见于手动 `docker stop`）降级为 `⚠️ 【告警】 容器已停止（正常退出）`；非 0/143 退出码、`OOMKilled=true`、`dead`/`restarting`/`missing` 或重启次数突增才触发 `🚨 【紧急】`。
  - **systemd 服务**：自动忽略 `activating` / `reloading` / `deactivating` 过渡状态；`inactive`（手动 `systemctl stop`）降级为 `⚠️ 【告警】`；`failed` 等异常态触发 `🚨 【紧急】`。
  - **PM2 进程**：`stopped`（手动 `pm2 stop`）降级为 `⚠️ 【告警】`；`errored` 触发 `❌ 【严重】`；2 分钟内重启 ≥ 3 次触发 `🚨 【紧急】`；自动忽略 `launching`/`stopping` 过渡态。
- **升级与部署期间静默**：`lnmp-init update lnmp` 运行期间自动写入 `${DATA_DIR}/watchdog/lnmp-updating`（最长 10 分钟自过期），跳过容器/systemd 瞬态告警；`deploy-site` 持锁部署时跳过 PM2 瞬态检查。
- **人工维护静默**：执行 `sudo lnmp-init watchdog mute 30m` 后，静默期内跳过全部告警并同步刷新 `boot_id` 基线（计划内 `reboot` 不会误报崩溃）。
- **冷却去重与升级推送**：同一告警项在冷却期内不重复推送（默认紧急 `WATCHDOG_COOLDOWN_CRIT=1800` 秒 / 30 分钟，告警与严重 `WATCHDOG_COOLDOWN_WARN=3600` 秒 / 60 分钟）；级别升级（如 `warning → critical`）无视冷却立即推送；恢复正常后自动清理状态并推送 `✅ 【恢复】`。
