# 阿里云 ECS 部署脚本说明

面向阿里云 ECS（及同类 CentOS/Debian/Alibaba Cloud Linux）的 **主机初始化** 与
**FrankenPHP / Caddy 多站点部署** 工具。Web 入口是 **FrankenPHP**（容器 `lnmp-php`，内含 Caddy），未装 PHP 时是独立 Caddy 容器 `lnmp-caddy`。

## 仓库地址

同一套代码有两个远程：

| 平台 | 仓库 |
| --- | --- |
| Gitee | [sliiu/alibaba-cloud-ecs-deployment](https://gitee.com/sliiu/alibaba-cloud-ecs-deployment) |
| GitHub | [sliiu/linux-lnmp-deploy](https://github.com/sliiu/linux-lnmp-deploy) |

下文默认示例用 Gitee。GitHub 用户把 URL 换成 `https://github.com/sliiu/linux-lnmp-deploy`（raw 文件用 `https://raw.githubusercontent.com/sliiu/linux-lnmp-deploy/main/...`），或设置 `REPO_URL`。

## 快速使用

`init.sh` / `deploy-site.sh` 依赖同级的 `**lib/load.sh**`，并按顺序 `source` 仓库内 `**lib/**/*.sh`**（共享逻辑在 `**lib/common.sh**`）。请将入口脚本与同级的 `**lib/**`、`scripts/` 目录一并保留（`bootstrap.sh` / `git clone` 即可获得完整 tree；需要放入 `/usr/local/bin` 时请用 `ln -sf` 软链接，见下文）。

若本地保留了 `lib/load.sh` 但缺少其余 `lib/**/*.sh` 文件，默认拒绝远程下载。只有同时设置 `**ALLOW_REMOTE_LIB=1**` 和 `**_LIB_SHA256_FILE**`（sha256 清单，兼容 `sha256sum -b` `*` 前缀与 CRLF）时，才会用 **curl** 或 **wget** 从 `**_LIB_RAW_BASE**`（仓库内按 `origin` 自动推导 GitHub / Gitee raw 地址，非 `.git` 环境默认指向 Gitee `REPO_BRANCH`）下载到带相对子目录结构的临时目录并校验后再继续。

可选环境变量（与脚本内默认值一致时可省略）：`**_LIB_RAW_BASE**`、`INSTALL_DIR`、`REPO_URL`、`REPO_BRANCH`。

### 方式 1：先 clone 仓库再执行（推荐）

完整仓库由 git 校验内容。不要把远程脚本直接 `curl | bash`。

```bash
# Gitee
git clone --depth 1 https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git /opt/alibaba-cloud-ecs-deployment
sudo bash /opt/alibaba-cloud-ecs-deployment/bootstrap.sh init.sh

# GitHub
# git clone --depth 1 https://github.com/sliiu/linux-lnmp-deploy.git /opt/linux-lnmp-deploy
# sudo bash /opt/linux-lnmp-deploy/bootstrap.sh init.sh
```

若只能下载单个 `bootstrap.sh`，先保存到本地，并用发布页或仓库给出的 SHA-256 核对后再运行：

```bash
curl -fsSL https://gitee.com/sliiu/alibaba-cloud-ecs-deployment/raw/main/bootstrap.sh -o /tmp/lnmp-bootstrap.sh
sha256sum /tmp/lnmp-bootstrap.sh
sudo BOOTSTRAP_SHA256='<发布的sha256>' REPO_COMMIT='<40位提交SHA>' bash /tmp/lnmp-bootstrap.sh init.sh
```

若 `bootstrap.sh` 已在 git 工作树中运行，它会先对该仓库执行快进更新（`fetch` 完整分支 refspec + `merge --ff-only`；若此前处于游离 HEAD 且可快进则自动切回 `REPO_BRANCH` 跟踪分支），再执行本地 `init.sh` / `deploy-site.sh`。工作树有未提交内容改动、当前分支不是 `REPO_BRANCH`、或无法快进时，更新会失败并退出（`bootstrap.sh` / `init.sh` / `deploy-site.sh` / `scripts/*` 的纯权限位变更会自动还原）。若需要由仓库外的 bootstrap 从远程 clone 或更新 `/opt/alibaba-cloud-ecs-deployment`，必须设置 `REPO_COMMIT` 为 40 位提交 SHA（大小写均可）：当该提交即为 `origin/$REPO_BRANCH` 最新提交时会直接落到跟踪分支（后续可直接 `git pull --ff-only`），仅当指定历史旧提交时才使用 `--detach` 固定在该提交。禁止 `curl | bash` 或 `bash <(curl ...)` 管道/进程替换直跑。站点部署参数原样透传给 `deploy-site.sh`。

可通过环境变量覆盖：

- `**INSTALL_DIR**`：安装目录（默认 `/opt/alibaba-cloud-ecs-deployment`；仅允许该路径或 `/opt/linux-lnmp-deploy`，除非设置 `ALLOW_CUSTOM_INSTALL_DIR=1`）
- `**REPO_URL**` / `**REPO_BRANCH**`：仓库地址与分支
- `**REPO_COMMIT**`：远程 clone/更新时必须提供的 40 位提交 SHA
- `**BOOTSTRAP_NO_LINK**`：设为 `1` 时跳过自动注册 `/usr/local/bin/{lnmp-init,deploy-site,deploy-site.sh}` 全局软链接（默认 `root` 执行安装/更新后自动同步软链；可通过 `LNMP_BIN_DIR` 覆盖目标目录）

### 方式 2：git clone 后执行

```bash
# Gitee
sudo git clone --depth=1 https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git /opt/alibaba-cloud-ecs-deployment

# GitHub
# sudo git clone --depth=1 https://github.com/sliiu/linux-lnmp-deploy.git /opt/alibaba-cloud-ecs-deployment

cd /opt/alibaba-cloud-ecs-deployment

sudo bash init.sh
sudo bash deploy-site.sh add --domain=example.com ...
```

### 升级到最新版

```bash
# 方式 1 用户：再次运行仓库内的 bootstrap.sh，内部 fetch 后快进到 origin/main
sudo bash /opt/alibaba-cloud-ecs-deployment/bootstrap.sh init.sh

# 方式 2 用户：
sudo git -C /opt/alibaba-cloud-ecs-deployment pull --ff-only
```

#### 存量环境与已部署站点平滑升级

已运行旧版脚本与线上站点的服务器拉取新版仓库后，按以下两阶段以 `root`（或 `sudo`）平滑迁移，无需停机重装：

> **升级前确认**：① 确保仓库位于 `/opt/alibaba-cloud-ecs-deployment`（勿放在 `/root` 下，以便 `devops` 运行的 Webhook 服务读取）；② 保留当前 SSH 会话不断开；③ 若曾手工在 `lnmp-php` 内装过额外 PHP 扩展，先确认已写入 `/etc/lnmp-env.conf` 的 `PHP_EXTENSIONS`。

```bash
# 第一阶段：主机环境自愈与 LNMP 容器栈平滑升级
sudo git -C /opt/alibaba-cloud-ecs-deployment pull --ff-only
sudo /opt/alibaba-cloud-ecs-deployment/init.sh link
# 自动清理旧版 profile.d 与 /usr/local/bin 过时目录副本、将 devops 移出 docker 组并收敛 devops-deploy sudoers、
# 解除 root/wheel/devops 90 天口令过期、注释 sshd_config 冲突的旧 Port/AllowUsers、清理 zz-cloud-nopasswd 锁定账号、
# 安全剔除 daemon.json 中已失效的旧版硬编码源 1hdd0hae.mirror.aliyuncs.com、同步特权包装器/fnm/corepack/PM2 单元及 ACME 自包含每日续期任务
sudo lnmp-init doctor --fix
# 先解析/拉取镜像（若国内旧镜像源返回 403/404 导致远端拉取失败，会自动回退复用本机现有兼容镜像如 dunglas/frankenphp:php8.5，绝不写坏编排），
# 再重生成编排（自动拆分落盘 0600 lnmp-secrets.conf）并挂载 php-confd 持久化卷，恢复全部 PHP_EXTENSIONS 与 Composer、修正全部 PHP 容器卷属主并刷新 ACME cron
# （离线或已知镜像源不可达时可直接加 --no-pull：sudo lnmp-init update lnmp --no-pull；或指定自建 ACR 镜像：--php-image=<ACR镜像>）
sudo lnmp-init update lnmp
sudo lnmp-init doctor && sudo lnmp-init status

# 第二阶段：存量站点权限、Webhook 服务与运行时配置平滑刷新
# 1)（可选）为核心站点创建升级前快照（支持 deploy-site rollback 一键回退）
sudo deploy-site backup --domain=<域名> --note=pre-upgrade --yes
# 2) 递归迁移存量 logs / deploy-history / backups / 元数据权限，自动升级旧版前端/独立 Webhook Caddy 配置与 crontab
sudo deploy-site doctor --fix
#    若已启用 Webhook 自动部署，同步刷新非 root (User=devops) systemd 单元与受限 sudoers：
#    sudo deploy-site webhook setup --yes
# 3) 按站点类型刷新运行时与 Caddy 站点配置（自动保留本地证书、端口、前端子目录、Webhook 反代块与维护模式）
sudo deploy-site update --domain=<前端或反代域名> --yes
sudo deploy-site update --domain=<Laravel域名> --run-migrate=n --yes
sudo deploy-site update --domain=<PM2域名> --pm2-build=n --yes
sudo deploy-site update --domain=<Spring域名> --spring-build=n --yes
# 4) 终验全部站点健康状态
sudo deploy-site doctor && sudo deploy-site status --all
```

## 脚本一览

- `**bootstrap.sh**`：在仓库内运行时快进更新当前仓库；从仓库外运行时按 `**REPO_COMMIT**` 克隆/更新 `**INSTALL_DIR**`。在 `root` 下完成后（除非 `BOOTSTRAP_NO_LINK=1`）自动在 `/usr/local/bin` 创建/刷新 `**lnmp-init**`、`**deploy-site**`、`**deploy-site.sh**` 软链接，随后 `**exec**` 运行 `**init.sh**` 或 `**deploy-site.sh**`（参数透传）。拒绝 `curl | bash`，也不做 `reset --hard`。
- `**init.sh**`（全局命令 `**lnmp-init**`）：以 **root** 安装/配置 BBR、防火墙、Docker、LNMP 容器、SSH、用户与可选等保加固；
写入 `/etc/lnmp-env.conf`；支持 `**status [--json]**` 状态查询、`**config [list|get|set] [--json] [--no-apply]**` 非交互配置查看与热更新、`**doctor [--fix] [--json]**` 主机基础设施与权限漂移巡检自愈、`**link [--remove]**` 全局命令软链与命令补全（`scripts/lnmp-completion.sh`）管理，以及逗号分隔多组件与场景预设（`preset:laravel`、`preset:pm2`、`preset:spring`）拓扑顺序安装；可选安装 **PM2 环境**（fnm + Node.js + pm2，见下文「PM2 环境」）、**Java 运行时**（Spring 用的容器镜像，见下文「Java 运行时」）、**saferm**（见下文「saferm」）。实现按领域拆在 `**lib/init/*.sh`**（如 `**config**`、`**cmd-config**`、`**lnmp**`、`**lnmp-compose**`、`**lnmp-php**`、`**docker**`、`**pm2**`、`**java**`、`**saferm**`、`**doctor**` 等），由 `**init.sh**` 统一加载。
- `**deploy-site.sh**`（全局短命令 `**deploy-site**`）：以 **root** 在已有 LNMP 栈上 **新增/更新/轻量改配/交互编辑/删除/列举/状态/巡检/备份/日志/重启/维护模式/SSL** 站点：Caddy 站点配置（支持 `caddy/sites/custom/<域名>.caddy` 与 `# USER CUSTOM BEGIN` 自定义指令保留）、声明式站点配置 `sites/<域名>.conf`（支持 `--from-file` / `--export` / `edit`）、可选 Git、SSL
（HTTP-01 走 Caddy 自动 HTTPS；DNS-01 走 `lnmp-acme` / acme.sh）、Laravel（含未传库名/密码时自动推导库名与生成随机强密码、可选多 PHP 版本、SSE 路径规则）、静态前端（含可选 `--frontend-build=y` 服务端构建）、**PM2 Node.js 应用**（Caddy 反代宿主机进程）、**Spring Boot**（加入当前 Web 容器所在 Docker 网络的应用容器，Caddy 反代）、**proxy** 反代、**Webhook** 自动部署、**config / edit** 秒级改配（不触发拉代码与重装构建）、**backup / rollback** 快照与回滚、**logs** 聚合日志、**restart** 优雅重启、**maintenance** 网关级原子 `503` 维护模式与 **doctor** 站点健康巡检自愈。子命令实现在 `**lib/deploy/*.sh`**（含 `**state.sh**`、`**laravel.sh**`、`**site-conf.sh**`、`**cmd-config.sh**`、`**cmd-update.sh**`、`**cmd-doctor.sh**`、`**cmd-ops.sh**` 等），由 `**deploy-site.sh**` 加载 `**lib/common.sh**` 与各模块。

`**lib/common.sh**`：`die`、菜单、确认、无外部依赖 RFC 8259 JSON 转义（`_json_escape`）、统一巡检报告框架（`doctor_*`）、全局软链注册器（`lnmp_install_cli_links`）及日志初始化等共用函数，供两个入口脚本共用。

---

## 环境与前提

- **执行用户**：两个脚本均须 **root**。
- **顺序**：先在本机完成 `init.sh`（至少 Docker + LNMP 相关容器、devops 用户），再执行
`deploy-site.sh`。部署 `**--type=pm2**` 站点前还须 `**init.sh install pm2**`（或交互向导勾选 PM2）。部署 `**--type=spring**` 站点前还须 `**init.sh install java**`。
- **数据目录**：默认 `/data/docker-lnmp`（站点代码在 `www/<域名>/`）。`deploy-site.sh` 会
source `/etc/lnmp-env.conf`：`CONTAINER_WWW` 由 `init.sh` 写入该文件；若需改主机上的数据根目录，
`init.sh` 会把 `LNMP_DATA_DIR` 写入配置；若需改主机上的数据根目录，设置该键并保证与现有
`docker-compose` 卷路径一致。
- **Git**：使用仓库时由 `DEVOPS_USER`（默认 `devops`）执行 clone/pull，需 `~/.ssh/` 下
**id_ed25519** 或 **id_rsa** 能访问远程；`**--git` 留空或省略**则跳过 clone/pull，请事先把代码放到
`www/<域名>/`。`**update`**：有 `.git` 才 pull，无则跳过 Git、仍可做 composer / migrate 等（Laravel）
或 reload Caddy（前端）。
- **域名**：**webroot**（HTTP-01）由 **Caddy 自动 HTTPS** 完成，需域名指向本机且 **80** 可达。**DNS-01**（`dns_cf`、`dns_ali` 等）
走 `lnmp-acme` / acme.sh，不要求站点主机名已有 A 记录：只需该区域的 API 凭证，由 DNS API 写入 `_acme-challenge` TXT，A 记录可稍后添加
（见 deploy-site 一节）。`init.sh` 可将
`**ACME_SSL_DNS_DEFAULT`** 写入 `/etc/lnmp-env.conf`，作为 `deploy-site.sh` 交互时的默认
`--dns`（不含密钥）。

---

## init.sh 操作说明

### 功能概要（init.sh）

- 生成/更新 `**/etc/lnmp-env.conf**`（权限 600），保存 Devops 用户、GitHub 代理、Docker 镜像、
**LNMP 各容器镜像**（`PHP_IMAGE`、`CADDY_IMAGE`、`MYSQL_IMAGE`、`POSTGRES_IMAGE`、`REDIS_IMAGE`、`ACME_IMAGE`、phpMyAdmin 相关键）、`**PHP_VERSION`**
与扩展、ACME 邮箱、`**ACME_SSL_DNS_DEFAULT**`（`deploy-site` 交互默认 SSL 模式）、SSH 端口与 root
策略、LNMP 组件列表等。`NGINX_IMAGE` 是遗留键，Web 镜像以 `CADDY_IMAGE` 为准。
- 可选模块：**SSH 加固**、**等保三权用户**、**BBR**、**Oh-My-Zsh**、**Firewalld**、
**Docker**、**LNMP（docker-compose）**、**PM2 环境**（fnm + Node.js + pm2，供 `deploy-site --type=pm2`）、**Java 运行时**（容器镜像，供 `deploy-site --type=spring`）、
**wheel 管理员**、**devops 用户**（站点文件属主；`%lnmp-deploy` sudoers 为 `NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site`，供 wheel 等运维账号使用。`DEVOPS_USER` 不加入该组，避免 webhook handle 借 sudo 回到 root）、
**saferm**（安全删除脚本，见「saferm」一节）。
- LNMP：`/data/docker-lnmp/docker-compose.yml`。装了 PHP 时 Web 入口是 `lnmp-php`（FrankenPHP，内含 Caddy）；未装 PHP 时是 `lnmp-caddy`。其它容器按勾选为 `lnmp-mysql`、`lnmp-postgres`、`lnmp-redis`、`lnmp-acme`、`lnmp-phpmyadmin`。`lnmp-nginx` 是遗留容器，安装时会停止并移除。PHP 仅支持 **8.2–8.5**。`**EXTRA_PHP_VERSIONS`**（CSV，如 `8.2,8.4`）会再生成与 compose 一致的容器名 `**lnmp-php82`、`lnmp-php84**`（数字为无点号主版本），供 `**deploy-site.sh` `--php-version**` 选用。站点 Caddy 配置在 `caddy/sites`；`nginx/conf.d` 存放站点元数据（端口、PHP 版本、TLS 模式等）。

### 推荐用法

1. 按上文「快速使用」用 `bootstrap.sh` 或 `git clone` 把仓库放到 `/opt/alibaba-cloud-ecs-deployment`。下文示例均假设当前目录为该仓库根目录。
2. **交互模式**（无参数，菜单操作）：
  ```bash
   sudo bash init.sh
  ```
   - **仅 PM2 网关**（SlimPPT API 等）：选 **「PM2 网关栈」**（Docker + caddy + PM2；postgres/redis 可选，可用第三方）
   - **Laravel 全栈**：选 **「全新安装」** 并勾选 LNMP + 按需 PM2
   - **安装单个组件 → PM2 (Node.js)**：在已有 Docker 与 Web 入口（`lnmp-php` 或 `lnmp-caddy`）的机器上单独补 PM2
3. **非交互 — PM2 网关最小栈**（无 php/mysql；支持 `--flag=value` 与 `--flag value`）：
  ```bash
  sudo ./init.sh install docker --docker-mirrors=https://docker.m.daocloud.io --yes
  sudo ./init.sh install devops --devops-pwd='你的devops密码' --yes
  sudo ./init.sh install caddy --acme-email=you@example.com --yes
  sudo ./init.sh install pm2 --node-version=20 --yes
  # 本机需要时再装：install postgres --postgres-pwd='...' / install redis --redis-password='...'
  ```
4. **查看状态、非交互改配、基础设施巡检自愈与全局命令软链**：
  ```bash
   sudo ./init.sh status                 # 终端面板查看系统、磁盘、容器、Node/PM2、账户与软链状态
   sudo ./init.sh status --json          # 输出纯净 JSON（便于监控/自动化采集）
   sudo ./init.sh config list --json     # 查看全局配置与密钥就绪状态（自动隐藏敏感口令）
   sudo ./init.sh config get PHP_VERSION # 查询单项非敏感配置
   sudo ./init.sh config set EXTRA_PHP_VERSIONS=8.2,8.4 --no-pull  # 非交互修改配置并热应用（加 --no-apply 仅落盘）
   sudo ./init.sh doctor                 # 全面巡检磁盘/inode、密钥与目录权限、SSH/防火墙、Docker/LNMP、PM2 与特权包装器
   sudo ./init.sh doctor --fix           # 自动修复安全的权限/属组/包装器/软链/systemd override 漂移
   sudo ./init.sh doctor --json          # 输出结构化 JSON 巡检报告（存在 fail 项时退出码为 1）
   sudo ./init.sh link                   # 注册 /usr/local/bin/{lnmp-init,deploy-site,deploy-site.sh} 全局软链与 Tab 自动补全
   sudo ./init.sh link --remove          # 安全移除上述全局命令软链与补全软链（不触碰非软链接文件）
  ```
5. **非交互安装示例**（支持单条命令组合多个组件或场景预设 `preset:laravel` / `preset:pm2` / `preset:spring`）：
  ```bash
   # 一条命令按依赖拓扑顺序安装预设栈（未指定数据库/Redis 密码且带 --yes 时自动生成随机强密码写入 0600 lnmp-secrets.conf）
   sudo ./init.sh install preset:laravel --yes
   # 或显式组合多个组件，LNMP 子服务将自动合并为单次编排拉起：
   sudo ./init.sh install docker,devops,php,mysql,redis --php-version=8.3 --extra-php-versions=8.2 --mysql-pwd='你的root密码' --redis-password='你的redis密码' --acme-dns-default=webroot --yes
   sudo ./init.sh install docker --docker-mirrors=https://docker.m.daocloud.io --yes
   sudo ./init.sh install devops --devops-pwd='你的devops密码' --yes
   sudo ./init.sh install lnmp --php-version=8.3 --mysql-pwd='你的root密码' --redis-password='你的redis密码' --acme-email=you@example.com --yes
   sudo ./init.sh install ssh --ssh-port=22 --root-login=key --yes
   sudo ./init.sh install pm2 --node-version=22 --yes   # Node.js 站点：fnm + pm2（依赖 devops 用户）
   sudo ./init.sh install saferm --yes   # 可选：安装安全删除到 /usr/local/bin/saferm
  ```
6. **更新 LNMP / Java 容器镜像**（`update lnmp` 会先按 `/etc/lnmp-env.conf` 解析或拉取镜像：远端拉取失败时自动按优先级回退复用本机兼容镜像而不会写坏原有 `docker-compose.yml`，加 `--no-pull` 则完全跳过远端拉取仅用本机镜像升级编排配置与持久化卷；镜像全部就绪后再重写 `docker-compose.yml` 并执行 `up --force-recreate`。`update java` 重新拉取 Java 构建/运行镜像）：
  ```bash
  sudo ./init.sh update lnmp
  sudo ./init.sh update lnmp --no-pull
  sudo ./init.sh update lnmp php --php-image=registry.cn-hangzhou.aliyuncs.com/myorg/frankenphp:1.14.2-php8.5
  sudo ./init.sh update java
  ```

### LNMP 版本与镜像（init.sh）

- **交互向导**：全新安装 / PM2 网关 / 「LNMP 全部」会按所选模块依次确认 devops 账户与 SSH 公钥、GitHub 代理、Docker 镜像源、LNMP 组件与镜像预设（PHP 默认 **8.3**、Node 默认 **22**、PHP 系统源默认阿里云内网 `mirrors.cloud.aliyuncs.com` 且不可达时自动回退公网 `mirrors.aliyun.com`；直接按回车即可采用默认值），以及已勾选数据库/Redis 的密码与 ACME 邮箱。若需完全跳过问询按既有 `/etc/lnmp-env.conf` 重装，请选 **「一键重装 LNMP」**；单独调整某项配置请用 **「更新配置」**。
- **全新安装回车默认**：模块 **Docker + FrankenPHP 栈**；LNMP 组件 **php**（含 Caddy；mysql/postgres/redis/acme 回车不装）。
- **非交互**：支持 `--yes`（非交互跳过确认，缺必填项直接报错）、`**--devops-pwd=**`、`**--php-version=`**、`**--php-image=**`（覆盖主 FrankenPHP 镜像，如转存到自建阿里云 ACR 的镜像；传 `-` 清空恢复默认 `dunglas/frankenphp:1.14.2-php<VER>`）、`**--php-ext=**`、`**--no-pull**`（配合 `update lnmp` 跳过 `docker pull`，仅复用本机已有镜像升级编排），以及
`**--caddy-image=**`、`**--mysql-image=**`、`**--postgres-image=**`、`**--redis-image=**`、`**--acme-image=**`、
`**--phpmyadmin-image=**`、`**--phpmyadmin-bind=**`、`**--phpmyadmin-port=**`、`**--redis-pwd=**`（或等价别名 `**--redis-password=**`），以及 Java 的
`**--java-image=**`、`**--java-jdk-image=**`、`**--maven-image=**`、`**--gradle-image=**`（镜像值须为
Docker Hub / 阿里云 ACR 等可拉取的镜像引用，与 `docker-compose` 中 `image:` 一致）。`**--nginx-image=**` 是兼容别名，写入 `CADDY_IMAGE`。所有参数均支持 `--flag=value` 或 `--flag value` 空格传参。
- **国内 Docker 镜像源 `not found`（403/404）说明**：若宿主机 `/etc/docker/daemon.json` 残留旧版脚本硬编码的 `https://1hdd0hae.mirror.aliyuncs.com`（现返回 HTTP 403）或非腾讯云环境下的 `https://ccr.ccs.tencentyun.com`（对第三方命名空间 `dunglas/frankenphp` 返回 HTTP 404 `image repo not found`），Docker 会误报 `dunglas/frankenphp:...: not found`。可执行 `sudo lnmp-init doctor --fix`（自动剔除报废的 `1hdd0hae.mirror.aliyuncs.com`）、`sudo lnmp-init install docker --docker-mirrors=-` 清空失效源、使用 `--php-image=<自建ACR镜像>`，或直接运行 `sudo lnmp-init update lnmp [--no-pull]` 自动回退复用本机已有兼容镜像（如 `dunglas/frankenphp:php8.5`）完成编排升级。
- **组件安装**：`install php`（FrankenPHP）、`install caddy`（无 PHP 时的 Web 入口）、`install postgres`、`install phpmyadmin`、`install node`。
- `**sudo ./init.sh status**`：在 LNMP 区域会按已启用服务打印当前配置的镜像与 PHP 版本。
- **菜单「更新配置」**：含 **LNMP 组件镜像**；若本机已有 `docker-compose.yml`，改完后会执行与
`**update lnmp`** 相同的拉取与重建流程（未安装 LNMP 时仅写入配置，待后续 `install lnmp` 生效）。安装 / 配置 / 卸载子菜单均循环至 **「返回主菜单」**。

### PM2 环境（init.sh）

为 **Node.js 应用站点**（`deploy-site.sh --type=pm2`）在 **`DEVOPS_USER`**（默认 `devops`）下安装运行时：`**fnm**`、`**Node.js**`、全局 `**pm2**`，并配置 **systemd 开机自启**（`pm2 startup` + `pm2 save`）。逻辑在 `**lib/init/pm2.sh**`。

**安装 / 卸载**：

```bash
sudo ./init.sh install pm2                    # 默认 Node 主版本 22
sudo ./init.sh install pm2 --node-version=20
sudo ./init.sh install pm2 --node-mirror=https://npmmirror.com/mirrors/node
sudo ./init.sh install node --npm-registry=https://registry.npmmirror.com
sudo ./init.sh install node --npm-registry=-   # 官方 registry.npmjs.org
sudo ./init.sh uninstall pm2
```

- **前提**：`install pm2` 若 `devops` 用户不存在会先创建；全新安装 / PM2 网关勾选 **PM2** 时用 Node **22**（改版本走「更新配置」）。
- **配置写入**：`NODE_VERSION`、`FNM_NODE_DIST_MIRROR`、`NPM_REGISTRY` 会写入 `/etc/lnmp-env.conf`；`devops` 的 `~/.bashrc` 写入 fnm env 块（login shell 经 `~/.bash_profile` 加载）。
- **镜像**：Node 二进制默认从 `FNM_NODE_DIST_MIRROR` 拉取；npm 走 `NPM_REGISTRY`（空 = 官方，安装时 `npm config set/delete` 写入 devops `~/.npmrc`）。出厂默认在 `init.sh` 顶部的 `FNM_NODE_DIST_MIRROR_DEFAULT` / `NPM_REGISTRY_DEFAULT`（国内均为 npmmirror）；CLI `--node-mirror=`（传 `-` 或留空重置回官方 Node 源）与 `--npm-registry=`（`-` 或空 = 官方 `registry.npmjs.org`）可覆盖，交互「更新配置」也可修改 Node.js 版本与 `npm registry`。
- **状态**：`sudo ./init.sh status` 显示 Node / pm2 版本、Node 镜像源、npm registry；交互菜单 **「查看状态」** 同理。
- **GitHub**：下载 fnm 可走 `**--gh-proxy=**`（与 zsh / lnmp 相同）。

### Java 运行时（init.sh）

为 **Spring 站点**（`deploy-site.sh --type=spring`）拉取构建和运行用的容器镜像。不在宿主机安装 JDK、Maven 或 Gradle。逻辑在 `**lib/init/java.sh**`。需要已经装好 **Docker**。

**安装 / 卸载**：

```bash
sudo ./init.sh install java
sudo ./init.sh uninstall java
```

默认镜像（写入 `/etc/lnmp-env.conf`，可用同名参数覆盖）：

- `JAVA_IMAGE`：`eclipse-temurin:21.0.6_7-jre`（运行）
- `JAVA_JDK_IMAGE`：`eclipse-temurin:21.0.6_7-jdk`（wrapper 构建）
- `MAVEN_IMAGE`：`maven:3.9.11-eclipse-temurin-21`（有 `pom.xml` 但没有 `mvnw`）
- `GRADLE_IMAGE`：`gradle:8.14.3-jdk21`（有 Gradle 构建文件但没有 `gradlew`）

```bash
sudo ./init.sh install java --java-image=eclipse-temurin:21.0.6_7-jre
```

- **全新安装**：多选里 Java 运行时默认不勾。回车仍是 Docker + FrankenPHP。主菜单还提供 **「Laravel 全栈预设」**、**「PM2 网关栈预设」** 与 **「Spring 容器栈预设」**（以及极速推荐默认模式），勾选 Java 且本机还没有 Docker 时会自动补上 Docker。
- **状态**：`sudo ./init.sh status` 用 `docker image inspect` 显示这四张镜像是否已在本机。
- **卸载**：删掉 Spring 容器（`lnmp.role=spring` 或名称 `lnmp-spring-*`），清掉配置里的镜像名和 `/etc/java-init.done`。若历史目录 `/opt/java`、`/opt/maven`、`/opt/gradle` 带有本工具写入的 `.lnmp-managed` 归属标记则一并清理（不触碰无标记的宿主机自建目录），并停掉带 `# lnmp-spring-site` 标记的旧 systemd 单元。不 `docker rmi`，不删站点代码。

### saferm（安全删除）

**作用**：在服务器上用「回收站」方式处理删除——默认把路径 **移动到** `**/var/trash/files`**，而不是直接
`rm`，降低误删不可恢复的风险。与桌面环境的 GNOME/KDE 回收站无关，是 **本机固定目录** 的集中暂存区。

**安装 / 卸载**（逻辑在 `**lib/init/saferm.sh`**，安装时写入 `**/usr/local/bin/saferm**`）：

```bash
sudo ./init.sh install saferm      # 写入 /usr/local/bin/saferm 并 chmod +x
sudo ./init.sh uninstall saferm    # 删除 /usr/local/bin/saferm（不自动清空 /var/trash）
```

交互模式：**「安装单个组件」** 中选 **saferm 安全删除**；卸载在 **「卸载单个组件」** 中选 **saferm**。
`sudo ./init.sh status` 中会显示 saferm 是否已安装。

**目录与权限**：`**install saferm`** 时会直接创建 `**/var/trash**`、`**files**`、`**logs**` 并 `**chmod 1777**`；若目录被删，**首次再执行 `saferm`** 时脚本内仍会尝试创建（可能 `sudo`）。


| 路径                            | 用途                                              |
| ----------------------------- | ----------------------------------------------- |
| `/var/trash`                  | 回收站根                                            |
| `/var/trash/files`            | 被删除文件/目录的实际存放处（`mv` 目标）                         |
| `/var/trash/logs/*.trashinfo` | 元数据：原始路径、删除时间（类似 FreeDesktop Trash 的 trashinfo） |


**默认行为概要**：

- **普通文件**：直接 `mv` 进 `/var/trash/files`；若同名已存在，会把已有项改名为带时间戳的后缀，避免覆盖。
- **目录**：须加 `**-r`** 才处理目录，否则报错提示。
- **设备文件等特殊类型**：默认拒绝；加 `**-f`** 才允许（随后若未开 `-u`，仍会尝试进回收站，视权限而定）。
- **跨文件系统**：`mv` 不能跨设备完成「移动」时，脚本用 `**stat` 设备号**判断与回收站是否同盘；不同盘时会 **提示** 是否改为 **永久删除**（`rm`）。若坚持进回收站，需自行先拷贝到同盘再删，或接受提示走 `rm`。
- `**-u`（unsafe）**：绕过回收站，等同 `rm -rf`，请谨慎使用。

**常用选项**（可合并，如 `-rv`；`--` 之后按字面路径处理）：


| 选项          | 含义                    |
| ----------- | --------------------- |
| `-r`        | 递归处理目录                |
| `-f`        | 允许特殊文件等               |
| `-u`        | 永久删除，不进回收站            |
| `-v` / `-q` | 详细输出（默认偏详细）/ 安静       |
| `-n`        | 不写 `.trashinfo`       |
| `-a`        | 本次运行顺带按策略清理回收站        |
| `-c`        | **仅清理回收站**，不删命令行给出的路径 |


**回收站清理**（在已安装的 `**/usr/local/bin/saferm` 脚本开头** 改常量即可，改后即时生效）：

- `cleanup_days`：超过若干天的 **文件和目录** 可被清理（`0` 表示不按天清理）。
- `max_trash_size`：回收站总大小上限（MB，`0` 表示不限制）；超出时按文件时间删最旧的。
- `auto_cleanup`：非空时，**每次**执行 saferm 都会尝试执行上述清理；否则仅在使用 `**-a`** 或 `**-c**` 时清理。

清理实现依赖 **GNU** `find`（如 `-printf`）、`stat -c` 等，适用于常见 **Linux** ECS 环境。

**使用示例**：

```bash
saferm /tmp/foo.txt
saferm -r /path/to/dir
saferm -a /data/tmp/old.log          # 删除并触发清理（若脚本里开启了 auto_cleanup 则不必 -a）
saferm -c                             # 只跑清理逻辑
saferm -- ./-starts-with-dash        # 路径以 - 开头时用 --
```

`install saferm` 只安装 `**/usr/local/bin/saferm**`，**不会**把系统 `rm` 全局别名到 saferm。需要安全删除时显式执行 `saferm`。安装时会清掉旧的 `saferm-rm.sh` 与 shell 启动文件里的标记块。脚本内真实删除统一走 `**/bin/rm**`。

### 菜单项对照

选单：**回车 = 第 1 项**；非法输入会重问（不会悄悄落到第 1 项）。操作完成后直接回到当前菜单，无需再确认「返回」。

- **查看状态**
- **巡检与自愈 (Doctor)**：全面检查主机基础设施与权限契约，可选自动修复漂移
- **PM2 网关栈**：Docker + caddy + PM2（postgres/redis 可选，回车不装；Caddy 自动 HTTPS）
- **全新安装**：多选模块（回车= Docker + FrankenPHP；含可选 **PM2**、**saferm**、SSH、等保等）后一次性执行
- **一键重装 LNMP**：沿用 `/etc/lnmp-env.conf`，跳过问询
- **更新配置**：代理、Docker/Alpine 源、PHP 版本/扩展、**Node.js 版本（PM2）**、**npm registry**、**LNMP 各组件镜像**、SSH、ACME 邮箱、**ACME SSL 默认方式**、devops 用户等
- **安装单个组件**：LNMP 全量或单容器 / Docker / **PM2** / devops / wheel / SSH / **saferm** 等
- **账户管理**：见下节
- **注册全局命令软链**：在 `/usr/local/bin` 注册或移除 `lnmp-init`、`deploy-site`、`deploy-site.sh`
- **卸载单个组件**：高危项二次确认（默认 N）；firewall / BBR / zsh / saferm 同样确认

### 账户相关

交互：**改密码 / 删用户 / SSH 公钥 / 加组** 从 UID≥1000、家目录在 `/home`、且不是 nologin/false 的登录用户列表选择；SSH 公钥选完用户后循环操作直至返回。校验失败只提示并回到菜单，不会退出整个 `init.sh`。

- 新建用户：自动加入已启用的 **AllowUsers**。devops/wheel **不会**加入 `docker` 组；部署由 root 执行 `deploy-site.sh`。
- 删除 **DEVOPS_USER / WHEEL_USER / 等保** 账户会二次确认，并从 `/etc/lnmp-env.conf` 清除对应变量。
- **AllowUsers 重建**：仅包含配置中的 root（若允许 root 密钥登录）、`WHEEL_USER`（未配置则不写入）、`DEVOPS_USER`、等保三权；**不会默认塞入不存在的 `admin`**。

```bash
sudo ./init.sh account list          # 用户列表
sudo ./init.sh account groups
sudo ./init.sh account allowusers
sudo ./init.sh account resync-allow  # 按 lnmp-env 重建 AllowUsers（覆盖）
```

### 日志路径（init.sh）

- `/data/docker-lnmp/logs/init.log`（stdout/stderr 经 tee 追加）

### 注意事项（init.sh）

- 修改 **SSH 端口** 前确认防火墙/安全组已放行新端口，避免锁死。
- **install ssh** 会关闭密码登录、启用密钥；务必先保证 **AllowUsers** 中用户能密钥登录（列表来自当前 `DEVOPS_USER` / `WHEEL_USER` / 等保配置，见上节）。
- **等保**流程会创建三权账户并可选择将普通用户设为 `DEVOPS_USER`。
- `/etc/sudoers.d/devops-deploy` 仅对 `%lnmp-deploy` 运维组授予 `NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site`（`DEVOPS_USER` 不在该组内）；推荐通过 `ln -sfn` 将仓库脚本软链接到 `/usr/local/bin/deploy-site.sh` 与 `/usr/local/bin/deploy-site`（见下文「安装到系统路径」）。

---

## deploy-site.sh 操作说明

### 功能概要（deploy-site.sh）

- 依赖当前 Web 容器已运行：装了 PHP 时是 `**lnmp-php**`（及按站点选用的 `**lnmp-phpNN**`，`NN` = 无主版本点小写，与 init 生成的 `container_name` 一致）；未装 PHP 时是 `**lnmp-caddy**`。HTTP-01 / webroot 由 Caddy 自动 HTTPS 签发。`**lnmp-acme**` 只用于 DNS-01；该模式下 acme 未运行时 `add` 会跳过 SSL 签发并告警，`**ssl**` 子命令要求 acme 运行。
- **Laravel**：`public` 为 Web 根目录；Caddy 站点配置、HTTP-01 自动 HTTPS 或 DNS-01（acme.sh）、`.env` 合并、
**composer**（容器内以 `DEVOPS_USER` 维护 `vendor/` 代码树，与站点目录属主一致）、**artisan / schedule:run / Horizon**（写代码树的 `key:generate` / `storage:link` 以 `DEVOPS_USER` 执行以保持 `.env` `0640` 与 `public/` 对 Web 只读；`migrate`、`optimize`、`schedule:run` 定时任务与 Horizon 队列运行期统一以容器 Web 身份 `-u 33:33` 执行，与 FrankenPHP 同 UID 读写 `storage` 与 `bootstrap/cache`）。**默认**：`NEED_DB` / `RUN_SEED` / `NEED_HORIZON` 为 **y**；未传 `**--db-name**` 或 `**--db-password**`（含 `--yes` 模式及交互直接回车）时会自动按域名生成规范库名并生成 24 位随机强密码写入站点 `.env`；不需要数据库时用 `**--need-db=n**`。
- **数据库类型**：`**--db-connection=mysql|pgsql**`（默认按运行中的 `lnmp-mysql` / `lnmp-postgres` 自动检测；两者并存时交互可选）。PostgreSQL 默认 `DB_HOST=postgres`、`DB_PORT=5432`；MySQL 默认 `mysql` / `3306`。Laravel 使用按站点创建的数据库用户，不再默认用 `root` / `postgres` 超级用户连接。`init.sh install postgres` 后可用 `pgsql`；建库通过 `psql` / `mysql` 自动执行。
- **PHP 版本（每站点）**：`**--php-version=`**（如 `8.2`、`8.4`）须为 **8.2–8.5**，且在 `**init.sh**` 所写配置里的 `**EXTRA_PHP_VERSIONS**` 中已声明（或即为默认 `**PHP_VERSION**`）；会写入 `**nginx/conf.d/<域名>.php-version**`，Caddy 与 **composer / artisan / cron / Horizon** 路由到对应 `**lnmp-php`** + **无点号主版本** 容器（如 **8.2 → `lnmp-php82`**）。`**update**` 时可改该项以切换站点所用 PHP 镜像。
- **Laravel SSE（长连接）**：环境变量 `**LARAVEL_SSE_PREFIXES`** 为全局默认前缀列表（空格或逗号分隔，默认 `**wave**`）；`**--sse-prefixes=**` 写入 `**nginx/conf.d/<域名>.sse-prefixes**`；亦可事后编辑该文件。`**update**` 交互只展示当前规则，不追问修改。
- **FrankenPHP 原生 Mercure**：`**--mercure=y|n**` 为 Laravel 站点启用/关闭内置 Mercure Hub（`/.well-known/mercure` 位于兜底 `handle` 之前），支持 `**--mercure-cors=**`（允许的跨域 Origin，逗号或空格分隔）与 `**--mercure-compat=**`（`protocol_version_compatibility`，正整数默认 `8`）。站点元数据落在 `**nginx/conf.d/<域名>.mercure**`（`0664`，**不含 JWT 密钥**）；部署/改配时自动将 `MERCURE_URL`、`MERCURE_PUBLIC_URL` 及宿主机 `MERCURE_PUBLISHER_JWT_KEY` / `MERCURE_SUBSCRIBER_JWT_KEY`（来自 `/etc/lnmp-env.conf` 或 `${DATA_DIR}/mercure.env`）同步写入站点 `.env`，并支持 `sites/<域名>.conf` 声明式导出/导入与 `deploy-site doctor [--fix]` 巡检自愈。
- **frontend**：Caddy 站点配置在 **代码就绪后**生成。未指定 `**--frontend-root`** 时：若站点目录下存在
`**dist/**` 则用 `dist`，否则 **站点根目录**即静态根。默认不要求宿主机安装 Node；若源码仓需在服务器编译，可加 `**--frontend-build=y**`（可选 `**--frontend-build-cmd=...**`）以 `DEVOPS_USER` 自动识别 `pnpm`/`yarn`/`npm` 构建后再生成 Caddy 配置。
- **pm2**：Node.js 应用在 **宿主机**由 `**DEVOPS_USER**` 的 PM2 管理，当前 Web 容器（`lnmp-php` 或 `lnmp-caddy`）通过 Docker 网关 IP **反代**到宿主机监听端口（支持 WebSocket）。部署流程：Git clone/pull → 检测包管理器（pnpm / yarn / npm）→ `install` → 可选 `build` → PM2 启动/reload → 生成 Caddy 站点配置与 SSL。
  - **前提**：已执行 `**init.sh install pm2**`；仍需 **Docker + Web 入口**（`lnmp-php` 或 `lnmp-caddy`）。HTTP-01 由 Caddy 自动 HTTPS；**DNS-01** 才需要 **lnmp-acme**。
  - **端口**：写入 `**nginx/conf.d/<域名>.pm2-port**`；`**--pm2-port**` 可指定，留空或 `-` 则从 **3000** 起自动分配。交互部署默认自动分配。
  - **启动命令**：写入 `**nginx/conf.d/<域名>.pm2-cmd**`；未指定时按顺序检测 `ecosystem.config.cjs` → `ecosystem.config.js` → `package.json` 的 `scripts.start`（`npm start`）；可用 `**--pm2-cmd**` 覆盖。交互默认自动检测。
  - **进程名**：有 `ecosystem.config.cjs` / `.js` 且其中写了 `name` 时，用该名字（如 `slimppt-gateway`）。`pm2 start ecosystem --name` 不会改掉这个字段。没有 ecosystem 名字时才用 `lnmp-<域名中点换成 _dot_>`（如 `api.example.com` → `lnmp-api_dot_example_dot_com`）。启动时注入 `PORT`、`HOST`（Docker 网关地址）、`NODE_ENV=production`。看日志时用 `pm2 status` 里的进程名，或 ecosystem 里的 `name`。
- **构建**：`**--pm2-build=y|n**`（默认 y）；交互默认执行 build。`package.json` 无 `build` 脚本则跳过。
- **proxy**：Caddy 反代到已有上游（`**--proxy-pass=**`，如 `http://127.0.0.1:8080`）；不 clone 代码。
- **Caddy**：反代块内置请求体上限（PM2 / Spring 为 `110MB`，Gateway PPTX 上传）；`update`、`config` 或 webhook 部署后会 reload Caddy。站点配置写在 `caddy/sites/<域名>.caddy`。如需追加自定义反代路由、Header、限流或重定向规则且不被后续 `update`/`ssl` 覆盖，可将片段写入 `**caddy/sites/custom/<域名>.caddy**`（重生成时自动注入 `import`），或在 `<域名>.caddy` 站点块内使用 `# USER CUSTOM BEGIN` 与 `# USER CUSTOM END` 包裹自定义指令。
- **update**：`git pull`（若有 `.git`）→ 依赖安装 → build → `pm2 reload`；可 `**--pm2-port**` / `**--pm2-cmd**` / `**--pm2-build**` 更新行为。
  - **remove**：删除 PM2 进程及 `**.pm2-port**`、`**.pm2-cmd**`、`**.site-type**` 等元数据。
  - **无数据库 / PHP / crontab**：PM2 站点跳过 Laravel 的 DB、composer、Horizon 等步骤。
- **spring**：Spring Boot 是 **一个容器**，加入当前正在跑的 Web 容器（`lnmp-caddy` 或 `lnmp-php`）所在的 Docker 网络。Caddy 反代到容器名和容器内端口。不是 systemd，也不是 `proxy` 站点。逻辑在 `**lib/deploy/spring.sh**`。
  - **前提**：已执行 `**init.sh install java**`，且 **`lnmp-caddy` 或 `lnmp-php`** 在跑。没有 Java 运行时标记或镜像时直接报错。
  - **端口**：容器内 `SERVER_PORT` 默认 **8080**。每个站点都可以是 8080，因为各有自己的网络命名空间。`**--spring-port**` 只改这个容器内端口（留空或 `-` 仍是 8080），写入 `**nginx/conf.d/<域名>.spring-port**`。同时设置 `SERVER_ADDRESS=0.0.0.0`。**不**把该端口映射到宿主机，也**不**在 firewalld 里放行。
  - **容器名**：`lnmp-spring-<域名中的点换成 _dot_>`（如 `api.example.com` → `lnmp-spring-api_dot_example_dot_com`）。标签 `lnmp.site`、`lnmp.role=spring`。
  - **Jar**：`**--spring-jar=**`（相对站点目录）优先。否则在 `target/*.jar`、`build/libs/*.jar` 和站点根的 `*.jar` 里找，排除 `*-plain.jar`、`*-sources.jar`、`*-javadoc.jar`、`*-tests.jar`。恰好一个就用它；零个或多个则退出，要求传 `--spring-jar=`。运行容器把站点目录可写挂到 `/app`，执行 `java -jar`。
  - **构建**：`**--spring-build=y|n**`。省略时，有 `pom.xml` 或 `build.gradle` / `build.gradle.kts` 则为 y，否则 n。有 `gradlew` 且有 Gradle 构建文件时，在 `JAVA_JDK_IMAGE` 里执行 `./gradlew bootJar -x test`（两边都有时优先 Gradle）。否则有 `mvnw` 时在同一 JDK 镜像里执行 `./mvnw -B package -DskipTests`；只有 `pom.xml` 时用 `MAVEN_IMAGE` 的 `mvn`。只有 Gradle 构建文件、没有 wrapper 时，用 `GRADLE_IMAGE` 执行 `gradle --no-daemon bootJar -x test`。构建容器以 devops 的 uid:gid 运行，缓存放在数据目录的 `cache/maven` 与 `cache/gradle`。Maven Central 走阿里云镜像。宿主机不安装这些工具。
  - **Profile / JVM**：默认 `SPRING_PROFILES_ACTIVE=prod`。`**--spring-profiles=**` 可改；留空或 `-` 表示不设置。`**--spring-java-opts=**` 加在 `java -jar` 前面，默认空，不设堆大小。`**--env=KEY=VALUE**` 写入 root、权限 600 的 env 文件，交给 `docker run --env-file`。
  - **数据库**：不建库，不改 `application.yml` / `application.properties`，也不把 3306 / 5432 / 6379 映射到宿主机。应用容器和 MySQL / Postgres / Redis 在同一 Docker 网络上，配置里若写了主机名 `mysql`、`postgres`、`redis`，可以连到这些容器。
  - **update**：有 `.git` 则 pull；`spring-build=y` 时在构建容器里重新打包；然后删掉旧容器再建一个，并刷新 Caddy。
  - **remove**：`docker rm -f` 该容器，删 Spring 元数据和 Caddy 站点。不删镜像。若还留着旧的 systemd 单元，一并停掉并删除。
  - **list / status**：显示容器内端口，以及容器是否在跑。失败时提示 `docker logs lnmp-spring-<名称>`。
  - **Webhook**：不走 PM2 / 前端的 release 压缩包。`**--webhook=tag**` 的 git 更新会在容器里重新构建，并重建应用容器。
- **Git**：`**--git=` 留空或省略**跳过 clone/pull；`**--git-branch`** 指定分支/标签（clone 使用
完整历史，便于之后切分支；已有仓库时 fetch + checkout + pull）。`**list**`：有 `.git`、或有 `artisan`、
或站点目录非空则状态为「已部署」。

#### SSL：`--dns` 与主流 DNS

- `**webroot**`：HTTP-01，由 **Caddy 自动 HTTPS** 完成，需域名指向本机且本机 80 可达；无额外密钥参数（默认）。不走 `lnmp-acme`。在阿里云 VPC（网卡仅绑私网 IP、通过 EIP/NAT 映射）或接入 CDN/SLB 场景下，解析 IP 不在本机网卡时仅告警并继续交由 Caddy 签发校验，也可显式加 `**--skip-dns-check**` 跳过 DNS 解析预检。
- **DNS-01**（下面的 `dns_*`）：由 `lnmp-acme` / acme.sh 签发，不要求域名解析到本机。acme.sh 用 API 写入 `_acme-challenge.<域名>` TXT；没有 A 记录也可以签发，A 记录可以之后再加。
- `**dns_cf**`（Cloudflare）：`--cf-token` → `CF_Token`。Token 传给 `acme.sh --dns dns_cf`，由 Cloudflare API 创建挑战 TXT。
- `**dns_ali**`（阿里云解析）：`--ali-key` / `--ali-secret` → `Ali_Key` / `Ali_Secret`。
- `**dns_dp**`（DNSPod 国际版 API）：`--dp-id` / `--dp-key` → `DP_Id` / `DP_Key`。
- `**dns_gd**`（GoDaddy）：`--gd-key` / `--gd-secret` → `GD_Key` / `GD_Secret`。
- `**dns_aws**`（AWS Route53）：`--aws-access-key` / `--aws-secret-key` →
`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`。
- `**dns_tencent**`（腾讯云 DNS / DNSPod API）：`--tencent-secret-id` /
`--tencent-secret-key` → `Tencent_SecretId` / `Tencent_SecretKey`。

更多 DNS 插件见 [acme.sh DNS API](https://github.com/acmesh-official/acme.sh/wiki/dnsapi)。未内置的供应商可在
`lnmp-acme` 容器内按官方文档自行调用 `acme.sh --dns dns_xxx`。

### 安装到系统路径（与 init 中 sudoers 一致）

`init.sh` 与 `deploy-site.sh` 会自动通过 `readlink -f` 解析软链接真实目录来加载同级的 `**lib/**` 与 `**scripts/**`。运行 `**bootstrap.sh**`（未设 `BOOTSTRAP_NO_LINK=1`）或执行 `**sudo ./init.sh link**` 会通过 `**ln -sfn**` 自动在 `**/usr/local/bin**`（可通过 `LNMP_BIN_DIR` 覆盖）创建以下 3 个软链接，后续在 `/opt/alibaba-cloud-ecs-deployment` 执行 `git pull` 或 `bootstrap.sh` 升级时自动同步生效，无需重复拷贝（注意绝不使用 `init` 作为命令名，以免与系统 `/sbin/init` 冲突）：

```bash
# 一键注册（推荐，等价于下方 3 条 ln -sfn，并在存在 /etc/bash_completion.d 时自动挂载 scripts/lnmp-completion.sh 自动补全）：
sudo /opt/alibaba-cloud-ecs-deployment/init.sh link
# 如需在当前会话立即启用 Bash / Zsh Tab 补全（自动补全子命令、选项、组件名与已部署 --domain=）：
# source /opt/alibaba-cloud-ecs-deployment/scripts/lnmp-completion.sh
# 如需移除软链接（仅清理指向仓库脚本的软链接，不误删普通文件）：
# sudo lnmp-init link --remove

sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/init.sh /usr/local/bin/lnmp-init
sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /usr/local/bin/deploy-site.sh
sudo ln -sfn /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /usr/local/bin/deploy-site
```

### 子命令

- `**add**`：新站点；无参数时进入交互。支持 `**--from-file=<配置文件>**` 从声明式站点文件导入参数（命令行显式参数优先级更高），以及 `**--auto-init**` 在检测到缺失运行时组件（如 `php`/`caddy`/`pm2`/`java`/`acme`）时按需调用 `init.sh install` 自动补装。
- `**config**`：`**--domain=<域名> [--json] [--export] [配置参数...]**` 轻量级查看或秒级修改站点配置与环境变量（支持 `**--env=KEY=VALUE**`、`**--unset-env=KEY**`、`**--add-crontab=y|n**`、`**--need-horizon=y|n**`、`**--php-version**`、`**--pm2-port**`、`**--spring-java-opts**`、`**--frontend-root**`、`**--proxy-pass**`、`**--from-file**`、`**--no-restart**` 等），**不执行**全量代码/数据库备份、`git pull`、`composer install`、`npm/mvn build` 或 `artisan migrate`；只读查看、`--json`（敏感值自动脱敏）与 `--export` 支持非 root 执行。
- `**edit**`：`**[--domain=<域名>]**` 调用编辑器（`$VISUAL` / `$EDITOR`，默认 `vi`）打开站点的声明式配置文件 `sites/<域名>.conf`，保存退出后使用零 `eval` 安全解析器做白名单语法校验并自动以轻量模式刷新 Caddy 与对应运行时（校验失败拒绝落盘）。
- `**update**`：要求 `**www/<域名>/` 目录已存在**（`proxy` 除外）。支持 `**--config-only**`（仅刷新配置元数据并重生成/重载 Caddy）与 `**--all**`（批量更新全部已部署站点，如 `deploy-site update --all --config-only --yes`）。常规模式下若存在 `**.git`**：`git pull`（可选
`**--git-branch**` / `**--git-ref**`）；若无 `.git`：跳过 Git 并提示。Laravel：**composer install**、可选 **migrate**、
**optimize**、动态启停或重载 crontab/Horizon；前端：可选服务端构建、检查静态目录、**Caddy reload**；**pm2**：依赖安装、build、**pm2 reload** 并刷新 Caddy 反代；**spring**：按构建标记在容器里重新打包、重建应用容器并刷新 Caddy。自动化可加 `**--run-migrate=y|n`**（及同类 y/n）避免交互。`**--webhook`** / `**--webhook-only**` 可写/只写 webhook 配置（交互 **update 不再追问**是否启用 webhook）。
- `**webhook**`：`enable` / `disable` / `setup` / `list` 等。`setup` 已有 `listener.env` 时第一项为 **保持当前**（仍可改通知 URL）；首次默认 **Caddy 反代**，路径 `/hooks`，bind 时默认 **127.0.0.1:9080**，需要外网直连时再显式设为 `0.0.0.0`。配置 `--webhook-notify-url` 后，站点 webhook 更新成功与处理失败都会推送到企业微信/钉钉机器人，通知包含站点、仓库、分支与 Tag。Release 未指定附件名则取第一个 asset。
- `**backup**`：`**--domain=<域名>**`（可选 `**--note=<备注>**`）加站点部署锁，手动创建完整代码 + 数据库快照并写入 `deploy-history/<域名>/history.tsv`（自动按保留份数裁剪），可直接通过 `**rollback**` 一键恢复。
- `**rollback**`：回退到 `**backup**` 手动快照或 webhook 部署前快照；确认默认 **N**。
- `**logs**`：`**[--domain=<域名>] [--source=all|deploy|caddy|app|webhook] [--lines=<N>] [-f|--follow]**` 一站式聚合查看站点部署日志、Caddy 访问/错误日志、应用日志（Laravel `storage/logs` 与 Horizon / PM2 进程日志 / Spring 容器日志）及 Webhook 历史与服务日志；默认 `--lines=100`，支持 `-f` / `--follow` 实时追踪（交互终端下省略 `--domain` 可菜单选站）。
- `**restart**`：`**--domain=<域名>**` 加站点锁后按站点类型优雅重启/重载（Laravel 终止 Horizon 队列进程使 supervisor 拉起并刷新 OPcache + 重载 FrankenPHP/Caddy；PM2 `pm2 reload/restart` 并校验 `online` + 重载 Caddy；Spring `docker restart` 容器等待就绪 + 重载 Caddy；前端/反代校验并重载 Caddy）。
- `**maintenance**`：`**--domain=<域名> <on|off|status>**` 跨全部站点类型（`laravel`/`pm2`/`spring`/`frontend`/`proxy`）的网关级原子 `503` 维护模式。状态持久化于 `nginx/conf.d/<域名>.maintenance`；开启时在 Caddy 站点配置注入优先响应块（放行 `@deploy_site_webhook` 确保维护期仍可接收 Webhook 自动部署，其余请求按 `Accept: application/json` 返回 `503` JSON 或 UTF-8 HTML 维护页并附 `Retry-After: 60`），在后续 `update` / `ssl` / `webhook` 重写 `.caddy` 时自动保持维护态，直至 `maintenance off` 原子校验并恢复流量。
- `**doctor**`：`**[--domain=<域名>] [--fix] [--json]**` 全局或单站点深度健康巡检与自愈：检查目录与元数据权限漂移（`caddy/sites`、`nginx/conf.d`、`*.caddy` `0664`、`*.spring-env` `0640`、`*.webhook` `0640`、Caddy 数据卷嵌套挂载 `0711` 穿透权限、站点 `.env*` `0640`）、跨站点 PM2/Spring 端口冲突、孤儿站点元数据、Caddy 配置合法性、本地 SSL 证书私钥权限（`33:33 0640`）、ACME `ssl/account.conf` 凭据权限（`0600`）与证书到期预警（`<14` 天告警、已过期报错）以及各类型站点运行时就绪度。`**--fix**` 自动修复安全权限漂移；`**--json**` 输出结构化 JSON 报告。
- `**remove**`：删除 Caddy 站点配置、SSL 目录、**.sse-prefixes**、crontab/Horizon、**PM2 进程**与 `**.pm2-port**`、**Spring 容器**与 `**.spring-***`、Webhook 历史、部署日志与备份。交互模式下数据库与代码目录默认选 **N（保留）**；非交互 `**--yes**` 同样**默认保留数据库与代码目录**，仅在显式传入 `**--drop-db**`（删库前会检查其他站点 `.env` 是否共享该库）或 `**--purge-code**` 时才删除。不删 Java 镜像。
- `**list**`（支持 `**--json**`）：列出 `caddy/sites` 下站点及类型、SSL、Cron、维护态（`[维护中]`）、部署状态等；PM2 显示宿主机端口，Spring 显示容器内端口和容器是否在跑；`**--json**` 输出纯净 JSON。
- `**status**`（支持 `**--json**`）：`**--domain=<域名>**` 检查该站证书（含剩余有效天数）、容器、维护态、Git 分支/短 SHA、Webhook 状态、**PM2 进程**或 **Spring 容器**、日志与健康结论；`**--all**` 遍历 `caddy/sites` 全部站点；`**--json**` 输出纯净 JSON。
- `**ssl**`：对已有站点重新签发/续期证书。
- **（无参数）**：数字菜单（列表 / 部署 / 更新 / Webhook / 备份 / 回退 / 状态 / 巡检 / 日志 / 重启 / 维护模式 / SSL / 移除）。做完一项直接回主菜单。

### 交互约定（deploy-site.sh）

- 选单：**回车 = 第 1 项（推荐）**；非法输入重问。
- **add**：按站点类型依次询问域名、类型、代码来源（Git 仓库与分支，回车=默认分支；frontend/pm2 可选 Webhook Release）及类型专属项：Laravel（存在多 PHP 容器时选版本、数据库开关/库名/密码/建库迁移动作、无本机 Redis 时可选第三方、队列/定时任务、`APP_NAME`；`DB_HOST` 按 mysql/postgres 容器自动设置，本机 `lnmp-redis` 已启用密码时自动读取 `REDIS_PASSWORD`）、frontend（子目录，支持 `apps/web/dist` 等多级相对目录，回车=存在 `dist/` 用 `dist` 否则站点根）、pm2（端口与启动命令回车=自动分配/检测，以及是否 build）、spring（容器内端口、jar 路径、是否构建、`SPRING_PROFILES_ACTIVE`），最后选择 SSL 模式（先问是否沿用 `ACME_SSL_DNS_DEFAULT`，默认 webroot）。传入 `--yes` 时跳过交互确认。
- **update**：Laravel 默认执行 migrate（`--run-migrate=n` 跳过）。
- **frontend / pm2**：回车默认 **Git clone**；第二项才是 Webhook Release（不 clone）。
- 站点类型含 **proxy**（仅反代，须填上游）。
- 交互校验失败只提示并回菜单，不会退出整个脚本。

### 常用示例

```bash
sudo /usr/local/bin/deploy-site.sh add \
  --domain=api.example.com \
  --git=git@github.com:org/repo.git \
  --git-branch=main \
  --type=laravel \
  --db-connection=pgsql \
  --db-name=myapp \
  --db-password='数据库密码' \
  --redis-password='redis密码或留空'

# MySQL（默认，可省略 --db-connection）
# sudo ... add --domain=api.example.com --git=... --db-name=myapp --db-password=secret

# 不使用数据库时
# sudo ... add --domain=api.example.com --git=... --need-db=n ...

# 不通过 Git，事先把代码放到 /data/docker-lnmp/www/api.example.com/
# sudo ... add --domain=api.example.com --git=

sudo /usr/local/bin/deploy-site.sh update --domain=api.example.com
# sudo ... update --domain=api.example.com --git-branch=develop
# 仅秒级修改环境变量/配置（不拉代码、不跑构建或 migrate）：
sudo deploy-site config --domain=api.example.com --env=FEATURE_X=true --unset-env=LEGACY_KEY --need-horizon=n
sudo deploy-site config --domain=api.example.com --json
sudo deploy-site config --domain=api.example.com --export > /tmp/api.example.com.conf
sudo deploy-site edit --domain=api.example.com
# 批量刷新所有已部署站点的 Caddy 模板与声明式配置：
sudo deploy-site update --all --config-only --yes

sudo /usr/local/bin/deploy-site.sh list
sudo deploy-site list --json

sudo /usr/local/bin/deploy-site.sh status --domain=api.example.com
# sudo deploy-site status --all --json

sudo deploy-site doctor --fix
# sudo deploy-site doctor --domain=api.example.com --json

sudo deploy-site backup --domain=api.example.com --note=pre-upgrade
sudo deploy-site logs --domain=api.example.com --source=all --lines=100
# sudo deploy-site logs --domain=api.example.com --source=app --follow
sudo deploy-site restart --domain=api.example.com
sudo deploy-site maintenance --domain=api.example.com on
sudo deploy-site maintenance --domain=api.example.com status
sudo deploy-site maintenance --domain=api.example.com off

sudo /usr/local/bin/deploy-site.sh ssl --domain=api.example.com --force-ssl

sudo /usr/local/bin/deploy-site.sh remove --domain=api.example.com --yes
# 同时删除站点数据库与代码目录时显式加上 --drop-db / --purge-code：
# sudo /usr/local/bin/deploy-site.sh remove --domain=api.example.com --yes --drop-db --purge-code
```

前端站点示例：

```bash
sudo /usr/local/bin/deploy-site.sh add \
  --domain=www.example.com \
  --git=git@github.com:org/spa.git \
  --type=frontend
# 未写 --frontend-root 时：有 dist/ 用 dist，否则站点根为静态根
# sudo ... add --domain=www.example.com --type=frontend --frontend-root=build
```

PM2（Node.js API / SSR）站点示例：

```bash
# 1. 初始化 PM2 运行时（每台机器一次）
sudo ./init.sh install pm2 --node-version=22

# 2. 部署站点
sudo /usr/local/bin/deploy-site.sh add \
  --domain=api.example.com \
  --git=git@github.com:org/node-api.git \
  --git-branch=main \
  --type=pm2 \
  --pm2-port=3000

# 自动端口、自定义启动命令、跳过 build
# sudo ... add --domain=api.example.com --type=pm2 --git=... --pm2-port=-
# sudo ... add --domain=api.example.com --type=pm2 --git=... --pm2-cmd='node dist/main.js'
# sudo ... add --domain=api.example.com --type=pm2 --git=... --pm2-build=n

sudo /usr/local/bin/deploy-site.sh update --domain=api.example.com --pm2-build=y

# 查看 PM2 日志（devops 用户）：进程名以 pm2 status 或 ecosystem 的 name 为准
su - devops -c 'pm2 status'
su - devops -c 'pm2 logs <pm2-status-或-ecosystem-中的进程名>'
```

Spring Boot 站点示例：

```bash
# 1. 拉取 Java 镜像（每台机器一次；需要 Docker，不在宿主机装 JDK）
sudo ./init.sh install java

# 2. 部署站点（有 pom.xml 或 build.gradle 时默认在容器里构建）
sudo /usr/local/bin/deploy-site.sh add \
  --domain=api.example.com \
  --git=git@github.com:org/demo.git \
  --git-branch=main \
  --type=spring

# 容器内端口、指定 jar、跳过构建
# sudo ... add --domain=api.example.com --type=spring --git=... --spring-port=8080
# sudo ... add --domain=api.example.com --type=spring --git=... --spring-build=n --spring-jar=app.jar
# sudo ... add --domain=api.example.com --type=spring --git=... --spring-profiles=prod --env=DB_PASSWORD=secret

sudo /usr/local/bin/deploy-site.sh update --domain=api.example.com --spring-build=y

# 查看日志
docker logs lnmp-spring-api_dot_example_dot_com
```

Spring 容器和 Caddy、MySQL、Postgres、Redis 在同一个 Docker 网络上。3306 / 5432 / 6379 **仍然不映射到宿主机**。应用配置里如果写了主机名 `mysql`、`postgres` 或 `redis`，可以从这个容器连过去。脚本不会建库，也不会改 `application.yml` / `application.properties`。

### 主要参数（add/ssl 等）

- `**--domain**`、`**--git**`（可空=跳过 Git）、`**--git-branch**`、`--type=laravel|frontend|pm2|spring|proxy`
- **PM2**：`**--pm2-port**`（留空或 `-` = 自动分配）、`**--pm2-cmd**`、`**--pm2-build=y|n**`（默认 y）
- **Spring**：`**--spring-port**`（容器内端口，留空或 `-` = 8080，不映射宿主机）、`**--spring-jar**`、`**--spring-build=y|n**`、`**--spring-profiles**`（默认 prod，`-` = 不设置）、`**--spring-java-opts**`
- `**--php-version**`：仅当 init 已为该主版本配置 `**EXTRA_PHP_VERSIONS**`（或该版本即为默认 `**lnmp-php**`）时有效（见上文）。
- **SSE**：`**--sse-prefixes=**`、环境变量 `**LARAVEL_SSE_PREFIXES**`
- **Mercure**：`**--mercure=y|n**`、`**--mercure-cors=**`（逗号或空格分隔 Origin，`-` 清空）、`**--mercure-compat=N**`（1..99 正整数，默认 `8`）
- `**status**`：`**--all**` 或 `**--domain**`，可选 `**--json**`（`list` 与 `doctor` 同样支持 `**--json**`）
- `**doctor**`：可选 `**--domain**`（省略则巡检全部站点与全局目录）、`**--fix**`（自动修复安全权限/元数据漂移）、`**--json**`
- `**backup**`：`**--domain**`、可选 `**--note=<备注>**`
- `**logs**`：可选 `**--domain**`、`**--source=all|deploy|caddy|app|webhook**`、`**--lines=<正整数>**`（默认 100）、`**-f**` / `**--follow**`
- `**restart**`：`**--domain**`
- `**maintenance**`：`**--domain**` 与位置参数 `**on|off|status**`
- Laravel：`**--app-name**`、`**--db-connection=mysql|pgsql**`、`**--db-host**`、`**--db-port**`、`**--db-user**`、
`**--redis-host**`、`**--redis-port**`、`**--redis-password**`（本机没有 `lnmp-redis` 时，`--redis-host` 填非 `redis` 的地址即接第三方；PHP 容器须能访问，脚本不探测连通性。都不指定则队列降为 `sync`，不启用 Horizon）、
`**--need-db**`（默认 y）、`**--db-name**`、`**--db-password**`、
`**--create-db**`、`**--run-migrate**`、`**--run-seed**`（默认 y）、`**--add-crontab**`、
`**--need-horizon**`（默认 y）
- `**--frontend-root**`：相对站点目录（支持 `dist`、`apps/web/dist` 等多级子目录，禁止 `..` 与 `.git`）；留空则按是否存在 `**dist/**` 自动选择（见上文）
- `**--proxy-pass**`：`--type=proxy` 的上游 URL
- `**webhook**`：`**--webhook=release|tag**`、`**--webhook-only**`、`**--webhook-proxy-domain**`、`**--webhook-notify-url**` 等（见 `--help`）
- `**rollback**`：`**--rollback-to**` / `**--rollback-index**`
- 自定义环境：`**--env=KEY=VALUE**`（可多次）、`**--unset-env=KEY**`（删除指定环境变量，可多次）
- 声明式配置与轻量改配：`**--from-file=<文件>**`、`**--export**`、`**--config-only**`、`**--no-restart**`、`**--auto-init**`
- 前端可选服务端构建：`**--frontend-build=y|n**`（默认 n）、`**--frontend-build-cmd=<命令>**`
- SSL：`**--dns**`（见上文 DNS 列表）、各云密钥、`**--force-ssl**`、`**--ssl-staging**`、`**--skip-dns-check**`
- `**remove**`：`**--yes**` 跳过确认（默认保留数据库与代码目录）、`**--drop-db**` 删除站点数据库、`**--purge-code**` 删除站点代码目录

完整列表见：`sudo /usr/local/bin/deploy-site.sh --help`（未安装到该路径时改为
`sudo ./deploy-site.sh --help`）

### 日志路径（deploy-site.sh）

- 按域名分目录、按天一个文件：`/data/docker-lnmp/logs/<域名>/YYYY-MM-DD.log`（行首带时间戳）
- 无站点上下文（主菜单、`list` 等）：`/data/docker-lnmp/logs/_global/YYYY-MM-DD.log`

### 注意事项（deploy-site.sh）

- Let's Encrypt **速率限制**：同一域名 7 天内正式证书约 5 张；遇 429 可等待重试或临时
`--ssl-staging`。
- **非 root** 执行会失败（只读子命令 `list`、`status`、`config`、`doctor`、`logs` 除外）；`init.sh` 写入 `/etc/sudoers.d/devops-deploy`，对 **组
`lnmp-deploy**` 授予 `NOPASSWD: /usr/local/bin/deploy-site.sh, /usr/local/bin/deploy-site`。wheel 等运维账号可加入该组后执行
`sudo deploy-site ...` 或 `sudo /usr/local/bin/deploy-site.sh ...`。`DEVOPS_USER` 不加入该组；webhook handle 以该用户运行，只能 sudo 受限的 Docker/Horizon 助手。
- 默认 `**NEED_DB=y**` 的 Laravel 部署若省略 `**--db-name**` 或 `**--db-password**` 会自动生成安全库名与随机密码写入 `.env`；`**update**` 对无
`**.git**` 的目录不会执行 pull，请在主机上先同步好代码再执行（仅改环境变量或端口请优先用 `**deploy-site config**` 或 `**deploy-site edit**`）。
- **PM2 502**：多为进程未运行或端口与 `**nginx/conf.d/<域名>.pm2-port**` 不一致；`su - devops -c 'pm2 status'` 排查；日志命令用 `pm2 status` 或 ecosystem 里的进程名。应用须监听 `**PORT**` 环境变量（脚本已注入）或 `0.0.0.0`。

---

## 典型流程

1. 控制台用 root 或密钥登录 ECS，按「快速使用」一节执行 `bootstrap.sh` 或 `git clone` 仓库到
  `/opt/alibaba-cloud-ecs-deployment`。
2. `cd /opt/alibaba-cloud-ecs-deployment && sudo bash init.sh`（若已是 root 可省略 `sudo`），完成
  Docker、LNMP、devops、SSH、防火墙、ACME 邮箱等；**Node.js 站点**另勾选或执行 `install pm2`；**Spring 站点**另执行 `install java`。
3. 若使用 Git：为 devops 配置 SSH 公钥，保证能 clone/pull 私有仓库。
4. `sudo bash deploy-site.sh add`（或通过 `sudo ln -sf /opt/alibaba-cloud-ecs-deployment/deploy-site.sh /usr/local/bin/deploy-site.sh` 软链接后调用）添加站点（Laravel / frontend / **pm2** / **spring** / **proxy**）；浏览器访问 `https://域名` 验证。

---

## 配置文件与版本

- **全局配置**：`/etc/lnmp-env.conf`（由 `init.sh` 维护；`deploy-site.sh` 会 source 以统一数据目录等
变量）。与 LNMP 相关的常见键包括：`LNMP_SERVICES`、`PHP_VERSION`、`PHP_IMAGE`、`PHP_EXTENSIONS`、`PHP_MEM_LIMIT_MB`（留空时无本机 DB 按宿主机内存 50% 自动计算 512–4096 MB、有本机 DB 按 20% 计算 512–2048 MB）、`FRANKENPHP_NUM_THREADS`、`FRANKENPHP_MAX_THREADS`、`CADDY_ENABLE_FULL_DUPLEX`、
`**EXTRA_PHP_VERSIONS`**、
`CADDY_IMAGE`、`MYSQL_IMAGE`、`POSTGRES_IMAGE`、`REDIS_IMAGE`、`ACME_IMAGE`、
`PHPMYADMIN_IMAGE`、`PHPMYADMIN_BIND`、`PHPMYADMIN_PORT`、`ACME_EMAIL`、`ACME_SSL_DNS_DEFAULT`、
`**NODE_VERSION**`、`**FNM_NODE_DIST_MIRROR**`、`**NPM_REGISTRY**`、
`CONTAINER_WWW`、`LNMP_DATA_DIR` 等（完整列表以生成文件或 `sudo ./init.sh --help` 为准）。`NGINX_IMAGE` 是遗留键。站点 Caddy 配置在 `/data/docker-lnmp/caddy/sites`；`/data/docker-lnmp/nginx/conf.d` 存放元数据。
- **仅限 `deploy-site` 进程**：环境变量 `**LARAVEL_SSE_PREFIXES`** 可写入 shell 配置文件或在调用前导出，不写则走脚本内默认值；与 `/etc/lnmp-env.conf` 无必填关联。
- 脚本内版本号均为 **2.0.0**（以脚本内 `VERSION=` 为准）。

