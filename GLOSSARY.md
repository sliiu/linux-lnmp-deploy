# 阿里云 ECS 部署

这套脚本用来初始化一台 ECS，并在上面按域名部署多个站点。

## Language

**组件**:
`init.sh` 可以单独安装或卸掉的一块主机能力。
_Avoid_: 模块, 基础环境, 环境

**站点**:
`deploy-site.sh` 按域名管理的一份部署，包含该域名的站点目录和 Caddy 站点配置。
_Avoid_: 网站, 项目, 应用

**站点类型**:
站点的分类，决定它如何构建，以及 Caddy 如何把请求转到它。
_Avoid_: 框架, 模板

**Web 入口**:
对外提供 HTTP/HTTPS 的容器。装了 PHP 时是 `lnmp-php`（FrankenPHP，内含 Caddy）；未装 PHP 时是 `lnmp-caddy`。`lnmp-nginx` 是遗留容器，安装时会停止。
_Avoid_: Nginx, lnmp-nginx

**FrankenPHP**:
默认 PHP Web 运行时。容器名 `lnmp-php`，镜像 `dunglas/frankenphp:1.14.2-php<版本>`，PHP 仅 8.2–8.5。Caddy 跑在这个容器里（UID/GID `33:33`）；Laravel 运行期 CLI（`migrate`、`optimize`、`schedule:run`、Horizon）同样以 `-u 33:33` 在该容器内执行，`composer` 及修改代码树的 `key:generate`/`storage:link` 则以 `DEVOPS_USER` 执行。
_Avoid_: php-fpm, Nginx + PHP

**Caddy 站点配置**:
写在数据目录 `caddy/sites` 的站点文件。`nginx/conf.d` 只存放端口、PHP 版本、TLS 模式等元数据。
_Avoid_: Nginx 配置, conf.d 站点配置

**Caddy 自定义片段**:
写在数据目录 `caddy/sites/custom/<域名>.caddy`（或站点 `.caddy` 文件内 `# USER CUSTOM BEGIN` 与 `# USER CUSTOM END` 标记块之间）的用户自定义 Caddy 指令。`deploy-site` 重生成 Caddy 站点配置时会自动保留内联块并按需注入 `import /etc/caddy/sites/custom/<域名>.caddy`。
_Avoid_: 直接手改 `.caddy` 托管区

**声明式站点配置**:
写在数据目录 `sites/<域名>.conf`（权限 `0664`）的非敏感 `KEY=VALUE` 站点清单，与 `nginx/conf.d` 元数据双向同步，供 `deploy-site config --export`、`deploy-site edit` 及 `--from-file` 使用；数据库密码、Webhook Secret 与自定义敏感变量仍保存在 `0640` 密钥文件中。
_Avoid_: 在 `.conf` 清单中明文写入密码

**Java 运行时**:
用来构建和运行 Spring 站点的容器镜像。
_Avoid_: JRE, Java 环境, 基础环境

**Spring 站点**:
一种站点类型：应用跑在当前 Web 容器（`lnmp-caddy` 或 `lnmp-php`）所在 Docker 网络里的一个容器中，Caddy 通过反代访问它。
_Avoid_: Java 站点

**全局命令软链**:
指向仓库内 `init.sh` 与 `deploy-site.sh` 的系统路径软链接（`/usr/local/bin/lnmp-init`、`deploy-site`、`deploy-site.sh`），由 `bootstrap.sh` 或 `init.sh link` 维护。不使用 `init` 作为命令名，以免与系统 `/sbin/init` 混淆。
_Avoid_: `/usr/local/bin/init`, 拷贝脚本到 `/usr/local/bin`

**巡检（Doctor）**:
`init.sh doctor`（主机基础设施级）与 `deploy-site.sh doctor`（站点与运行时级）执行的配置漂移、权限契约、端口冲突、证书有效期与服务就绪度检查；加 `--fix` 时仅执行幂等且不删用户数据的安全自愈，加 `--json` 输出结构化巡检报告。
_Avoid_: 重装修复

**维护模式**:
由 `deploy-site.sh maintenance <on|off|status>` 切换的网关级原子 `503` 响应状态（状态持久化在 `nginx/conf.d/<域名>.maintenance`），对普通请求返回 JSON 或 HTML `503`，同时放行 `@deploy_site_webhook` 自动部署路径并在后续 `update` 时自动保持。
_Avoid_: 停站删配置

**Mercure**:
FrankenPHP 内置的实时推送协议（基于 SSE），通过 `deploy-site --mercure=y` 在站点 `.caddy` 中注入 `handle /.well-known/mercure` 路由，元数据存放在 `nginx/conf.d/<域名>.mercure`（`0664`，不含密钥），JWT 密钥由宿主机 `mercure.env` 与站点 `.env` 同步管理。
_Avoid_: 在 `.mercure` 或 `.caddy` 中明文硬编码 JWT 密钥

**服务器巡检守护（Watchdog）**:
由 `init.sh install watchdog`（或 `init.sh doctor --fix`）安装的自包含脚本 `/usr/local/bin/server-watchdog.sh` 与每 2 分钟 root cron，负责检测服务器异常重启、内核 OOM Killer、Docker/LNMP 容器宕机或重启循环、关键 systemd 服务停止、PM2 进程异常及磁盘/内存/CPU 负载，并按严重级别（`🚨 【紧急】`/`❌ 【严重】`/`⚠️ 【告警】`/`✅ 【恢复】`）带主机名推送到 Webhook 机器人。
_Avoid_: 无状态无冷却的刷屏告警脚本
