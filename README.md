# 阿里云 ECS 部署工具（LNMP / FrankenPHP / Multi-Site）

面向阿里云 ECS（及同类 Alibaba Cloud Linux / CentOS / Rocky / Debian / Ubuntu）的 **主机初始化** 与 **多站点自动化部署** 工具集。

- **Web 入口**：安装 PHP 时为 **FrankenPHP**（容器 `lnmp-php`，内含 Caddy，PHP 支持 **8.2–8.5**）；未安装 PHP 时为独立 Caddy 容器 `lnmp-caddy`。
- **支持站点类型**：`laravel`、`frontend`（静态前端 / 可选服务端构建）、`pm2`（宿主机 Node.js）、`spring`（Docker 容器内 Java）、`proxy`（反向代理）。
- **运维闭环**：声明式配置、秒级改配、快照备份与回滚、聚合日志、原子 `503` 维护模式、基础设施与站点双向 `doctor --fix` 自愈、分级 Webhook 通知与 2 分钟服务器异常/崩溃巡检守护（Watchdog）。

---

## 目录

- [仓库地址与文档索引](#仓库地址与文档索引)
- [快速开始](#快速开始)
- [存量环境与已部署站点平滑升级](#存量环境与已部署站点平滑升级)
- [架构与脚本一览](#架构与脚本一览)
- [主机初始化：`init.sh`（`lnmp-init`）](#主机初始化initshlnmp-init)
- [服务器异常/崩溃监控与分级通知](#服务器异常崩溃监控与分级通知)
- [多站点部署与运维：`deploy-site.sh`（`deploy-site`）](#多站点部署与运维deploy-siteshdeploy-site)
- [SSL 证书与 DNS-01](#ssl-证书与-dns-01)
- [全局配置与日志路径](#全局配置与日志路径)

---

## 仓库地址与文档索引

同一套代码同步维护于两个远程（下文默认示例使用 Gitee，GitHub 用户替换为 `https://github.com/sliiu/linux-lnmp-deploy` 或设置 `REPO_URL`）：

| 平台 | 仓库地址 |
| --- | --- |
| Gitee | [sliiu/alibaba-cloud-ecs-deployment](https://gitee.com/sliiu/alibaba-cloud-ecs-deployment) |
| GitHub | [sliiu/linux-lnmp-deploy](https://github.com/sliiu/linux-lnmp-deploy) |

延伸文档：

- [docs/README.md](docs/README.md) — 专题文档与架构决策记录（ADR）总览
- [docs/notifications-and-watchdog.md](docs/notifications-and-watchdog.md) — 服务器异常/崩溃监控（Watchdog）与 Webhook 分级通知详解
- [GLOSSARY.md](GLOSSARY.md) — 项目核心术语表
- [docs/pm2-process-name.md](docs/pm2-process-name.md) — PM2 进程名规则说明
- [docs/npm-registry-config.md](docs/npm-registry-config.md) — npm registry 可配置化说明

---

## 快速开始

> **前提**：`init.sh` 与 `deploy-site.sh` 均需以 **root** 执行（`deploy-site` 只读命令 `list`、`status`、`config`、`doctor`、`logs` 除外）。入口脚本依赖同级 `lib/` 与 `scripts/`，请保留完整仓库目录，通过软链接注册到 `/usr/local/bin`（不要单独拷贝脚本）。

### 方式 1：clone 仓库后执行（推荐）

完整仓库由 Git 校验完整性，**禁止** `curl ... | bash` 或 `bash <(curl ...)` 管道直跑。

```bash
# Gitee（默认推荐）
sudo git clone --depth 1 https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git /opt/alibaba-cloud-ecs-deployment
sudo bash /opt/alibaba-cloud-ecs-deployment/bootstrap.sh init.sh

# GitHub
# sudo git clone --depth 1 https://github.com/sliiu/linux-lnmp-deploy.git /opt/linux-lnmp-deploy
# sudo bash /opt/linux-lnmp-deploy/bootstrap.sh init.sh
```

若只能先下载单个 `bootstrap.sh`，请先校验 SHA-256 并固定 40 位 `REPO_COMMIT` 再运行：

```bash
curl -fsSL https://gitee.com/sliiu/alibaba-cloud-ecs-deployment/raw/main/bootstrap.sh -o /tmp/lnmp-bootstrap.sh
sha256sum /tmp/lnmp-bootstrap.sh
sudo BOOTSTRAP_SHA256='<发布的sha256>' REPO_COMMIT='<40位提交SHA>' bash /tmp/lnmp-bootstrap.sh init.sh
```

### 全局命令软链与 Tab 自动补全

`bootstrap.sh`（未设 `BOOTSTRAP_NO_LINK=1` 时）或 `sudo /opt/alibaba-cloud-ecs-deployment/init.sh link` 会通过 `ln -sfn` 在 `/usr/local/bin`（可用 `LNMP_BIN_DIR` 覆盖）创建软链接，并在存在 `/etc/bash_completion.d` 时自动挂载 `scripts/lnmp-completion.sh`：

```bash
# 一键注册全局命令与 Tab 补全
sudo /opt/alibaba-cloud-ecs-deployment/init.sh link

# 等价手工命令（注意绝不使用 init 作为命令名，以免与 /sbin/init 冲突）
sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/init.sh /usr/local/bin/lnmp-init
sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /usr/local/bin/deploy-site.sh
sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /usr/local/bin/deploy-site

# 当前会话立即启用 Bash / Zsh Tab 补全
source /opt/alibaba-cloud-ecs-deployment/scripts/lnmp-completion.sh

# 移除软链接（仅清理指向仓库的软链接，不触碰普通文件）
sudo lnmp-init link --remove
```

### `bootstrap.sh` 行为与环境变量

- 在 git 工作树内运行时自动执行 `fetch` + `merge --ff-only` 快进更新（不做 `reset --hard`；存在未提交改动或无法快进时直接退出）。
- 在仓库外运行时必须提供 40 位 `REPO_COMMIT`；当该提交即为 `origin/$REPO_BRANCH` 最新提交时直接落到跟踪分支，仅指定历史提交时才 `--detach`。
- 本地缺失 `lib/**/*.sh` 时默认拒绝远程拉取，仅在同时设置 `ALLOW_REMOTE_LIB=1` 与 `_LIB_SHA256_FILE` 时才从 `_LIB_RAW_BASE` 下载并校验 SHA-256。

| 环境变量 | 说明 |
| --- | --- |
| `INSTALL_DIR` | 默认 `/opt/alibaba-cloud-ecs-deployment`（仅允许默认路径或 `/opt/linux-lnmp-deploy`，自定义需设 `ALLOW_CUSTOM_INSTALL_DIR=1`） |
| `REPO_URL` / `REPO_BRANCH` | 远程仓库地址与分支（默认 Gitee `main`） |
| `REPO_COMMIT` | 仓库外运行 `bootstrap.sh` 时必填的 40 位提交 SHA |
| `BOOTSTRAP_SHA256` | 单文件下载 `bootstrap.sh` 时的自校验 SHA-256 |
| `BOOTSTRAP_NO_LINK` | 设为 `1` 时跳过自动注册 `/usr/local/bin/{lnmp-init,deploy-site,deploy-site.sh}` |

---

## 存量环境与已部署站点平滑升级

已运行旧版脚本与线上站点的服务器，拉取最新代码后按以下两阶段以 `root` 平滑升级，无需停机重装：

> **升级前确认**：① 仓库位于 `/opt/alibaba-cloud-ecs-deployment`（勿放 `/root` 下，以便 `devops` 的 Webhook 服务读取）；② 保持当前 SSH 会话不断开；③ 手工在 `lnmp-php` 内装过的 PHP 扩展已写入 `/etc/lnmp-env.conf` 的 `PHP_EXTENSIONS`。

```bash
# ── 第一阶段：主机环境自愈与 LNMP 容器栈平滑升级 ──
sudo git -C /opt/alibaba-cloud-ecs-deployment pull --ff-only
sudo /opt/alibaba-cloud-ecs-deployment/init.sh link

# 自动修复权限/属组/包装器/sudoers/失效镜像源、升级 acme-renew.sh，
# 并在已配置 WEBHOOK_NOTIFY_URL 时自动安装/升级 server-watchdog.sh
sudo lnmp-init doctor --fix

# 重建编排并刷新容器（远端拉取失败自动回退复用本机兼容镜像；离线可加 --no-pull）
sudo lnmp-init update lnmp
sudo lnmp-init doctor && sudo lnmp-init status

# ── 第二阶段：存量站点权限、Webhook 与运行时配置刷新 ──
# 1)（可选）创建升级前快照，支持 deploy-site rollback 一键回退
sudo deploy-site backup --domain=<域名> --note=pre-upgrade --yes

# 2) 修复站点目录/日志/元数据权限与旧版 Caddy/crontab 漂移
sudo deploy-site doctor --fix
# 若已启用 Webhook 自动部署，同步刷新非 root (User=devops) systemd 单元：
# sudo deploy-site webhook setup --yes

# 3) 批量或按站点刷新 Caddy 配置与运行时（自动保留本地证书、自定义片段与维护态）
sudo deploy-site update --all --config-only --yes
# 或按站点完整更新：
# sudo deploy-site update --domain=<域名> --run-migrate=n --yes

# 4) 终验全部站点健康状态
sudo deploy-site doctor && sudo deploy-site status --all
```

---

## 架构与脚本一览

| 入口 / 目录 | 职责 |
| --- | --- |
| `bootstrap.sh` | 仓库快进更新、全局命令软链注册与入口透传 |
| `init.sh`（`lnmp-init`） | 主机初始化、LNMP/PM2/Java/saferm/watchdog 组件安装与卸载、`status`/`config`/`doctor`/`link`/`account` |
| `deploy-site.sh`（`deploy-site`） | 多站点全生命周期：`add`/`update`/`config`/`edit`/`remove`/`list`/`status`/`doctor`/`backup`/`rollback`/`logs`/`restart`/`maintenance`/`ssl`/`webhook` |
| `lib/common.sh` | 共用基础库：日志、交互菜单、RFC 8259 JSON 转义、Doctor 报告框架、软链注册、分级 Webhook 通知 |
| `lib/init/*.sh` | 主机各领域模块：`config`、`cmd-config`、`lnmp`、`lnmp-compose`、`lnmp-php`、`docker`、`pm2`、`java`、`saferm`、`watchdog`、`doctor`、`ssh`、`accounts` 等 |
| `lib/deploy/*.sh` | 站点各领域模块：`state`、`site-conf`、`nginx`（Caddy 生成）、`laravel`、`pm2`、`spring`、`ssl`、`webhook`、`cmd-config`、`cmd-doctor`、`cmd-ops` 等 |

**关键目录约定**（默认数据根 `/data/docker-lnmp`，可在 `/etc/lnmp-env.conf` 通过 `LNMP_DATA_DIR` / `CONTAINER_WWW` 指定）：

- `/data/docker-lnmp/www/<域名>/`：站点代码目录（属主 `DEVOPS_USER`，默认 `devops`）
- `/data/docker-lnmp/caddy/sites/<域名>.caddy`：Caddy 站点配置（自定义片段放 `caddy/sites/custom/<域名>.caddy` 或块内 `# USER CUSTOM BEGIN` … `# USER CUSTOM END`）
- `/data/docker-lnmp/sites/<域名>.conf`：声明式非敏感站点清单（`0664`，与 `nginx/conf.d` 元数据双向同步）
- `/data/docker-lnmp/nginx/conf.d/`：站点元数据（`.site-type`、`.php-version`、`.pm2-port`、`.spring-port`、`.tls-mode`、`.mercure`、`.maintenance`、`.webhook` 等）
- `/data/docker-lnmp/ssl/`：DNS-01 证书与 acme.sh 状态目录（`account.conf` 及 `*_ecc` 严格 `root 0600/0700`）

---

## 主机初始化：`init.sh`（`lnmp-init`）

### 常用命令

```bash
# 交互模式（全功能数字菜单）
sudo lnmp-init

# 查看状态 / 全局配置 / 巡检自愈
sudo lnmp-init status
sudo lnmp-init status --json
sudo ./init.sh config list --json
sudo ./init.sh config get PHP_VERSION
sudo ./init.sh config set EXTRA_PHP_VERSIONS=8.2,8.4 --no-pull   # 加 --no-apply 仅落盘不热应用
sudo lnmp-init doctor
sudo lnmp-init doctor --fix
sudo lnmp-init doctor --json

# 场景预设一键安装（按依赖拓扑顺序安装；--yes 且未指定口令时自动生成随机强密码写入 0600 lnmp-secrets.conf）
sudo lnmp-init install preset:laravel --yes
sudo lnmp-init install preset:pm2 --yes
sudo lnmp-init install preset:spring --yes

# 组合多组件安装（LNMP 子服务自动合并为单次编排拉起）
sudo lnmp-init install docker,devops,php,mysql,redis \
  --php-version=8.3 --extra-php-versions=8.2 \
  --mysql-pwd='你的root密码' --redis-password='你的redis密码' \
  --devops-pwd='你的devops密码' --acme-dns-default=webroot --yes

# 单独安装常用组件
sudo lnmp-init install caddy --acme-email=you@example.com --yes   # 无 PHP 时的纯 Caddy Web 入口
sudo lnmp-init install pm2 --node-version=22 --yes                # Node.js + PM2（fnm，devops 用户）
sudo lnmp-init install java --yes                                 # Spring 容器构建/运行镜像
sudo lnmp-init install saferm --yes                               # 安全删除工具 /usr/local/bin/saferm
sudo lnmp-init install watchdog --yes                             # 服务器异常/崩溃巡检守护

# 更新 LNMP / Java 镜像
sudo lnmp-init update lnmp
sudo lnmp-init update lnmp --no-pull                              # 仅用本机镜像升级编排与卷
sudo lnmp-init update lnmp php --php-image=registry.cn-hangzhou.aliyuncs.com/myorg/frankenphp:1.14.2-php8.5
sudo lnmp-init update java
```

### 核心组件说明

#### 1. LNMP 容器栈（FrankenPHP / Caddy）
- **全新安装回车默认**：**Docker + FrankenPHP** 栈（容器 `lnmp-php`，PHP 8.3；可选附加 `lnmp-mysql`、`lnmp-postgres`、`lnmp-redis`、`lnmp-acme`、`lnmp-phpmyadmin`）。
- **多 PHP 版本**：PHP 仅支持 **8.2–8.5**。通过 `--extra-php-versions=8.2,8.4`（写入 `EXTRA_PHP_VERSIONS`）会生成独立容器 `lnmp-php82`、`lnmp-php84`，供站点 `--php-version=` 按需选用。
- **自定义镜像**：支持 `--php-image=`（`PHP_IMAGE`）、`--caddy-image=`（`CADDY_IMAGE`）、`--mysql-image=`、`--postgres-image=`（`POSTGRES_IMAGE`）、`--redis-image=`、`--acme-image=`、`--phpmyadmin-image=`（`PHPMYADMIN_IMAGE` / `PHPMYADMIN_BIND` / `PHPMYADMIN_PORT`），参数支持 `--flag=value` 与 `--flag value`。
- **国内镜像源 `not found` 处理**：若旧版 `daemon.json` 残留失效源（如 `1hdd0hae.mirror.aliyuncs.com`），运行 `sudo lnmp-init doctor --fix` 会自动剔除；`update lnmp` 在远端拉取失败时也会自动回退复用本机兼容镜像。

#### 2. PM2 环境（Node.js）
- 在 `DEVOPS_USER` 下安装 `fnm` + Node.js（默认 22）+ 全局 `pm2`，配置 systemd 开机自启（含 `After=docker.service` override）。
- 支持 `--node-version=`、`--node-mirror=`（默认 npmmirror，`-` 切回官方）、`--npm-registry=`（默认 npmmirror，`-` 切回官方，详见 [docs/npm-registry-config.md](docs/npm-registry-config.md)）。

#### 3. Java 运行时（Spring 容器镜像）
- 不在宿主机安装 JDK/Maven/Gradle，仅拉取 4 张容器镜像（`JAVA_IMAGE`、`JAVA_JDK_IMAGE`、`MAVEN_IMAGE`、`GRADLE_IMAGE`，均可用同名参数覆盖），运行与构建全在容器内完成。

#### 4. `saferm`（安全删除）
- `sudo lnmp-init install saferm` 安装到 `/usr/local/bin/saferm`，默认将删除项移入 `/var/trash/files` 并在 `/var/trash/logs/*.trashinfo` 记录原路径与时间（**不会**为系统 `rm` 设置全局别名，需显式调用 `saferm`）。
- 常用参数：`-r`（目录）、`-a`（顺带清理回收站）、`-c`（仅清理回收站）、`-u`（绕过回收站直接永久删除）、`--`（处理 `-` 开头文件名）。

#### 5. 账户与安全
- `devops` 为站点文件属主，**不加入 `docker` 组**，也不加入 `%lnmp-deploy` sudoers 组（避免 Webhook 进程提权）。
- `%lnmp-deploy` 运维组拥有 `NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site`（wheel 运维账号可加入该组使用）。
- `sudo lnmp-init account [list|groups|allowusers|resync-allow]` 管理用户与 SSH `AllowUsers`。

---

## 服务器异常/崩溃监控与分级通知

所有 Webhook 通知（部署成功/失败、ACME 续期失败、Webhook 处理异常、Watchdog 巡检告警）均统一通过企业微信或钉钉机器人推送（读取 `/etc/lnmp-env.conf` 或 `${DATA_DIR}/webhook/listener.env` 中的 `WEBHOOK_NOTIFY_URL`），**强制携带主机名（`hostname -s`）、严重级别与时间**。

### 统一严重级别

| 级别 | 徽章 | 视觉样式 | 典型场景 |
| --- | --- | --- | --- |
| `critical` | `🚨 【紧急】` | 大标题 + 红色/加粗突出（`紧急 (P0)`）；钉钉配置 `WEBHOOK_NOTIFY_AT_ALL_CRITICAL=1` 时自动 `@所有人` | 服务器重启/崩溃、内核 OOM Killer、Docker/容器宕机或崩溃重启、核心 systemd 服务停止、Caddy reload 失败、磁盘/内存 ≥ 95%、CPU 负载 ≥ 4×核 |
| `error` | `❌ 【严重】` | 大标题 + 红色/加粗突出（`严重 (P1)`） | 部署失败、ACME 签发/续期失败、容器 `unhealthy`、PM2 进程 `errored`/`stopped` |
| `warning` | `⚠️ 【告警】` | 橙色提示（`告警 (P2)`） | 磁盘 ≥ 85%、内存 ≥ 90%、CPU 负载 ≥ 2×核 |
| `info` | `✅ 【正常】` / `✅ 【恢复】` | 绿色提示（`INFO`） | Webhook 部署成功、异常项恢复正常 |

### Watchdog 安装与巡检能力

```bash
sudo lnmp-init install watchdog    # 安装 /usr/local/bin/server-watchdog.sh 与 */2 * * * * cron
sudo lnmp-init uninstall watchdog  # 卸载脚本与 cron
sudo lnmp-init doctor --fix        # 已配置 WEBHOOK_NOTIFY_URL 时自动安装/升级 watchdog 与 acme-renew.sh
sudo lnmp-init watchdog mute 30m   # 计划维护/手动重启前静默 30 分钟（支持 30m / 2h / 1d）
sudo lnmp-init watchdog unmute     # 立即解除静默
sudo lnmp-init watchdog status     # 查看运行与静默状态
```

- **巡检项**：服务器异常重启（`boot_id` 变更）、内核 OOM Killer、Docker 守护进程与 LNMP 容器（含 `OOMKilled` 与重启次数突增）、关键 systemd 服务（`lnmp-webhook`、`pm2-<devops>`、Spring `lnmp-*.service`）、PM2 进程状态与崩溃循环、磁盘 / 内存 / CPU 5 分钟负载。
- **防误报与防刷屏**：容器/systemd/PM2 异常先等待 10 秒二次复核（过滤重启瞬态）；自动区分手动正常停止（`docker stop` `exit=0/143`、`systemctl stop` `inactive`、`pm2 stop` 降级为 `⚠️ 【告警】`）与异常崩溃（`🚨 【紧急】`/`❌ 【严重】`）；`update lnmp` 升级与站点部署持锁期间自动跳过瞬态中断；状态落盘于 `${DATA_DIR}/watchdog/state/`（`0700`），同类告警按冷却去重，**级别升级立即推送**，恢复后自动推送 `✅ 【恢复】`。

完整阈值、环境变量与排查说明见 [docs/notifications-and-watchdog.md](docs/notifications-and-watchdog.md)。

---

## 多站点部署与运维：`deploy-site.sh`（`deploy-site`）

### 子命令速查

| 子命令 | 说明 |
| --- | --- |
| `add` | 新增站点；支持 `--from-file=<配置文件>` 导入声明式清单，支持 `--auto-init` 按需自动补装缺失运行时 |
| `update` | 更新站点代码、依赖、构建并刷新配置；支持 `--config-only` 仅刷配置与 Caddy，支持 `--all` 批量更新 |
| `config` | 秒级查看/修改站点配置与环境变量（`--env`、`--unset-env`、`--json`、`--export`、`--no-restart`），不拉代码不重装构建 |
| `edit` | 用 `$VISUAL`/`$EDITOR` 编辑 `sites/<域名>.conf`，安全校验后轻量刷新运行时与 Caddy |
| `webhook` | `setup` / `enable` / `disable` / `list`；支持 GitHub/Gitee push、tag、release 自动部署与分级通知 |
| `backup` / `rollback` | `backup --domain=<域名> [--note=<备注>]` 创建代码+数据库快照；`rollback` 一键回退 |
| `logs` | `logs [--domain=<域名>] [--source=all\|deploy\|caddy\|app\|webhook] [--lines=100] [-f\|--follow]` 聚合日志 |
| `restart` | 按站点类型优雅重启（Laravel Horizon/OPcache、PM2 reload、Spring 容器重启、Caddy reload） |
| `maintenance` | `maintenance --domain=<域名> <on\|off\|status>` 网关级原子 `503` 维护模式（放行 `@deploy_site_webhook`） |
| `doctor` | `doctor [--domain=<域名>] [--fix] [--json]` 检查权限、端口冲突、证书有效期与运行时就绪度并自愈 |
| `list` / `status` | 列表与健康状态查询，均支持 `--json`（`status` 支持 `--all` 或 `--domain`） |
| `ssl` | 重新签发/续期证书（支持 `--force-ssl`、`--ssl-staging`、`--skip-dns-check`） |
| `remove` | 移除站点配置、SSL（含 acme.sh `*_ecc` 续期记录）、定时任务、PM2/Spring 运行时；`--yes` **默认保留数据库与代码**，需删时显式加 `--drop-db` / `--purge-code` |

### 站点类型与部署示例

#### 1. Laravel（FrankenPHP）
- Web 根目录 `public`，使用**按站点创建的数据库用户**（支持 `--db-connection=mysql|pgsql`；默认 `NEED_DB=y`，省略 `--db-name`/`--db-password` 时自动生成安全库名与 24 位随机强密码）。
- 权限契约：`composer` 与写代码树的 `key:generate`/`storage:link` 以 `DEVOPS_USER` 执行；运行期 `migrate`、`optimize`、`schedule:run` 与 Horizon 队列统一以 `-u 33:33` 在容器内执行，与 FrankenPHP 同 UID 读写 `storage` 与 `bootstrap/cache`。
- 支持 `--php-version=`（多 PHP 容器路由）、`--sse-prefixes=`（SSE 长连接前缀，默认 `wave`）、FrankenPHP 原生 **Mercure**（`--mercure=y|n`、`--mercure-cors=`、`--mercure-compat=`，元数据存 `nginx/conf.d/<域名>.mercure`，不含密钥）。

```bash
sudo deploy-site add \
  --domain=api.example.com \
  --git=git@github.com:org/laravel-app.git \
  --git-branch=main \
  --type=laravel \
  --db-connection=pgsql \
  --mercure=y --mercure-cors=https://app.example.com --mercure-compat=8
```

#### 2. 静态前端（`frontend`）
- 未指定 `--frontend-root` 时自动检测 `dist/`，否则以站点根目录为静态根。
- 需要服务端编译时加 `--frontend-build=y`（可选 `--frontend-build-cmd=`），自动识别 `pnpm`/`yarn`/`npm`。

```bash
sudo deploy-site add \
  --domain=www.example.com \
  --git=git@github.com:org/web.git \
  --type=frontend --frontend-build=y
```

#### 3. PM2 Node.js（`pm2`）
- 进程运行在宿主机 `DEVOPS_USER` 的 PM2 下，Web 容器通过 Docker 网关 IP 反代（内置 `110MB` 请求体上限与 WebSocket 支持）。
- 进程名优先取 `ecosystem.config.cjs`/`.js` 中的 `name`，无则使用 `lnmp-<域名点号替换为 _dot_>`（如 `lnmp-api_dot_example_dot_com`）。排查日志请以 `pm2 status` 列出的进程名为准（详见 [docs/pm2-process-name.md](docs/pm2-process-name.md)）。

```bash
sudo deploy-site add \
  --domain=api.example.com \
  --git=git@github.com:org/node-api.git \
  --type=pm2 --pm2-port=3000 --pm2-build=y
```

#### 4. Spring Boot（`spring`）
- 运行在与 Web 容器（`lnmp-php` 或 `lnmp-caddy`）同一 Docker 网络的应用容器内（容器名 `lnmp-spring-<域名点号替换为 _dot_>`，如 `lnmp-spring-api_dot_example_dot_com`），站点目录可写挂到 `/app`，容器内默认端口 `8080`（不映射宿主机端口）。
- 构建在容器内执行（自动识别 `gradlew`/`mvnw`/Maven/Gradle，Maven Central 走阿里云镜像），应用可通过容器主机名 `mysql`/`postgres`/`redis` 直连同网数据库。

```bash
sudo deploy-site add \
  --domain=svc.example.com \
  --git=git@github.com:org/spring-app.git \
  --type=spring --spring-port=8080 --spring-profiles=prod --env=DB_PASSWORD=secret
```

#### 5. 反向代理（`proxy`）与 Caddy 自定义片段
- `deploy-site add --domain=proxy.example.com --type=proxy --proxy-pass=http://127.0.0.1:8080`
- 如需追加自定义 Caddy 指令且不被后续 `update`/`ssl` 覆盖：写入 `caddy/sites/custom/<域名>.caddy`，或在站点 `.caddy` 内使用 `# USER CUSTOM BEGIN` 与 `# USER CUSTOM END` 包裹。

### 日常运维示例

```bash
# 秒级修改环境变量或配置（不拉代码、不跑构建/migrate）
sudo deploy-site config --domain=api.example.com --env=FEATURE_X=true --unset-env=OLD_KEY
sudo deploy-site config --domain=api.example.com --export > /tmp/api.example.com.conf
sudo deploy-site edit --domain=api.example.com

# 状态、巡检、备份、日志、重启、维护模式
sudo deploy-site list --json
sudo deploy-site status --all --json
sudo deploy-site doctor --fix
sudo deploy-site doctor --domain=api.example.com --json
sudo deploy-site backup --domain=api.example.com --note=before-release
sudo deploy-site logs --domain=api.example.com --source=all --lines=100 --follow
sudo deploy-site restart --domain=api.example.com
# 维护模式：deploy-site maintenance --domain=<域名> <on|off|status>
sudo deploy-site maintenance --domain=api.example.com on
sudo deploy-site maintenance --domain=api.example.com status
sudo deploy-site maintenance --domain=api.example.com off

# 移除站点（默认保留库与代码；需要删除时显式加 --drop-db / --purge-code）
sudo deploy-site remove --domain=api.example.com --yes
```

---

## SSL 证书与 DNS-01

- **`webroot`（默认）**：HTTP-01，由 **Caddy 自动 HTTPS** 签发，需域名解析指向本机且 80 端口可达（阿里云 VPC EIP/NAT 或 CDN/SLB 场景下解析 IP 不在本机网卡时仅告警并继续，亦可加 `--skip-dns-check` 跳过预检）。
- **DNS-01**：由 `lnmp-acme`（acme.sh）调用 DNS API 写入 `_acme-challenge.<域名>` TXT 记录，不要求已有 A 记录。首次签发失败会自动清理未签发的 `*_ecc` 目录，避免后续定时续期误报；`remove` 删站时也会同步注销 acme.sh 续期记录并清理 `*_ecc` 目录。

| `--dns` 值 | DNS 服务商 | 对应密钥参数 |
| --- | --- | --- |
| `webroot` | Caddy 自动 HTTPS（HTTP-01） | 无需密钥 |
| `dns_cf` | Cloudflare | `--cf-token` |
| `dns_ali` | 阿里云解析 | `--ali-key` / `--ali-secret` |
| `dns_dp` | DNSPod 国际版 | `--dp-id` / `--dp-key` |
| `dns_gd` | GoDaddy | `--gd-key` / `--gd-secret` |
| `dns_aws` | AWS Route53 | `--aws-access-key` / `--aws-secret-key` |
| `dns_tencent` | 腾讯云 DNS / DNSPod | `--tencent-secret-id` / `--tencent-secret-key` |

> Let's Encrypt 正式环境同一域名 7 天内约 5 张速率限制；调试时可加 `--ssl-staging`。

---

## 全局配置与日志路径

- **全局配置**：`/etc/lnmp-env.conf`（非敏感）与 `/etc/lnmp-secrets.conf`（`0600` 敏感口令）。常见键：`LNMP_SERVICES`、`PHP_VERSION`、`PHP_IMAGE`、`PHP_EXTENSIONS`、`PHP_MEM_LIMIT_MB`、`FRANKENPHP_NUM_THREADS`、`FRANKENPHP_MAX_THREADS`、`CADDY_ENABLE_FULL_DUPLEX`、`EXTRA_PHP_VERSIONS`、`CADDY_IMAGE`、`MYSQL_IMAGE`、`POSTGRES_IMAGE`、`REDIS_IMAGE`、`ACME_IMAGE`、`PHPMYADMIN_IMAGE`、`ACME_EMAIL`、`ACME_SSL_DNS_DEFAULT`、`NODE_VERSION`、`FNM_NODE_DIST_MIRROR`、`NPM_REGISTRY`、`WEBHOOK_NOTIFY_URL`、`WEBHOOK_NOTIFY_AT_ALL_CRITICAL`、`CONTAINER_WWW`、`LNMP_DATA_DIR`。
- **日志路径**：
  - 主机初始化：`/data/docker-lnmp/logs/init.log`
  - 站点部署/运维：`/data/docker-lnmp/logs/<域名>/YYYY-MM-DD.log`
  - 全局任务（ACME 续期 / Watchdog / 无站点上下文）：`/data/docker-lnmp/logs/_global/YYYY-MM-DD.log`、`/var/log/acme-renew.log`、`/var/log/server-watchdog.log`
- **版本**：脚本内版本号以 `VERSION=` 为准（当前 `2.0.0`）。
