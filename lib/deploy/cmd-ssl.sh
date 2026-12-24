# shellcheck shell=bash

cmd_ssl() {
  prompt_pick_domain "选择要签发/续期的站点"
  [[ -n "$DOMAIN" ]] || { menu_fail "域名不能为空" || return 0; }
  require_domain "$DOMAIN"

  local site_dir="${WWW_ROOT}/${DOMAIN}"
  if [[ ! -d "$site_dir" && ! -f "$(site_caddy_file "$DOMAIN")" ]]; then
    menu_fail "站点 ${DOMAIN} 不存在" || return 0
  fi

  local site_type
  site_type="$(_site_type_for_domain "$DOMAIN")"

  if [[ "${YES:-0}" -ne 1 ]]; then
    _collect_ssl_dns_interactive full
  fi
  SSL_DNS="${SSL_DNS:-${ACME_SSL_DNS_DEFAULT:-webroot}}"
  case "$SSL_DNS" in
    webroot|dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent) ;;
    *) menu_fail "无效 SSL 模式: ${SSL_DNS}" || return 0 ;;
  esac
  if _is_dns_mode "$SSL_DNS"; then
    container_ok "lnmp-acme" || { menu_fail "lnmp-acme 未运行（DNS-01 需要 acme.sh）" || return 0; }
    [[ "${YES:-0}" -eq 1 ]] || _collect_ssl_dns_creds_interactive
    _acme_ssl_validate_dns_creds "$SSL_DNS"
  fi

  echo ""
  hr; info "SSL 续期/签发: ${DOMAIN}"; echo ""
  local _fe_ssl=""
  [[ "$site_type" = "frontend" ]] && _fe_ssl=$(effective_frontend_subdir "$DOMAIN")
  issue_ssl "$DOMAIN" "$site_type" "${SSL_DNS}" "${FORCE_SSL:-}" "$_fe_ssl" || return 0
  declare -F site_conf_sync >/dev/null 2>&1 && site_conf_sync "$DOMAIN"
}

# ═══════════════════════════════════════════════
#  用法说明
# ═══════════════════════════════════════════════
usage() {
  cat <<EOF
用法: $0 <命令> [选项]

命令:
  add          部署新站点（无参数进入交互模式；支持 --from-file= 导入声明式配置、--auto-init 按需安装组件）
  update       更新已有站点（有 .git 则 pull；支持 --config-only 仅刷配置与 Caddy、--all 批量更新全部站点）
               已有站点可 --webhook=release|tag 恢复/更新 Webhook 配置；--webhook-only 仅写配置
  config       查看或轻量级修改站点配置与环境变量（不拉代码/不重装构建；支持 --json、--export、--from-file=）
  edit         使用编辑器 (\$EDITOR) 交互修改站点声明式配置文件并校验生效
  rollback     回退到历史部署版本（webhook/自动部署或手动 backup 快照）
  backup       手动创建站点代码 + 数据库完整快照并记入 history.tsv（可用 rollback 一键恢复）
  logs         聚合查看站点日志（--source=all|deploy|caddy|app|webhook --lines=N [-f|--follow]）
  restart      按站点类型优雅重启/重载运行时与 Caddy（laravel | pm2 | spring | frontend | proxy）
  maintenance  站点网关级维护模式开关（maintenance [--domain=...] <on|off|status>）
  doctor       站点深度健康巡检与自愈（doctor [--domain=...] [--fix] [--json]）
  webhook      Webhook 自动部署（enable | disable | setup | serve | list）
  remove       移除站点（Caddy、SSL、crontab、Horizon、代码）
  list         列出已部署站点（支持 --json）
  status       站点运行状态（本机 curl、容器、证书、日志；支持 --all 与 --json）
  ssl          SSL 证书签发/续期

选项:
  --domain=域名         站点域名
  --sse-prefixes=列表   Laravel SSE：写入 ${NGINX_CONF}/<域名>.sse-prefixes，生成 Caddy 时对匹配路径关闭压缩并立即 flush（update 只展示当前规则，改用本参数）。路径可含 {id} 自动生成正则；或 wave、~^/… 等。留空=删站点文件用全局
  环境变量 LARAVEL_SSE_PREFIXES  无 per-site 文件时的默认（空格/逗号分隔，规则同上）[默认: wave]
  --mercure=y|n         Laravel 原生 Mercure Hub：启用/关闭 /.well-known/mercure 路由（元数据落盘 ${NGINX_CONF}/<域名>.mercure，不含密钥）
  --mercure-cors=列表   Mercure 允许的跨域 Origin（http(s)://host[:port]，逗号或空格分隔；- 或留空清空）
  --mercure-compat=N    Mercure protocol_version_compatibility 版本号（1..99 正整数）[默认: 8]
  --git=地址            Git 仓库地址（留空或省略=跳过 clone/pull）
  --git-branch=名称     clone/pull 使用的分支或标签（留空=默认分支；无 --git 时忽略）
  --git-ref=名称        update 时 checkout 指定 tag/commit（不 pull）
  --webhook=release|tag  add/update 启用或恢复 webhook（静态=release，Laravel=tag）
  --webhook-only        与 update --webhook 联用：仅写 webhook 配置，不 pull/composer
  --webhook-bind=地址   setup：bind 模式监听地址 [127.0.0.1]
  --webhook-port=端口     setup：监听端口 [9080]
  --webhook-path=路径     setup：路径 [/hooks]
  --webhook-proxy-domain= setup：Caddy 反代域名（mode=nginx，本机仍走网关地址）
  --webhook-public-mode=  setup：nginx | bind | local（nginx 表示 Caddy 反代）
  --webhook-notify-url=   setup：通知 URL（企业微信/钉钉机器人，成功与失败均推送，- 清除）
  --webhook-release-name=  release 模式：匹配 CI 的 release / app / tag
  --webhook-secret=     webhook 密钥（留空则交互输入，更新时保留原值）
  --webhook-github-token=  release 模式：站点 GitHub Token（私有仓下载）
  --webhook-gitee-token=   release 模式：站点 Gitee Token（私有仓下载）
  --webhook-asset-name=    release 模式：附件名关键字（如 slimppt-standalone.tar.gz）
  --webhook-incremental=y|n  release：增量覆盖（n=下载后清空站点再全量写入，默认 n）
  --webhook-no-incremental  同 --webhook-incremental=n
  --rollback-to=版本|序号  rollback 目标（版本号或 history 序号）
  --rollback-index=N    rollback 序号（同 --rollback-to 数字形式）
  --type=laravel|frontend|pm2|spring|proxy  站点类型 [默认: laravel]
  --pm2-port=端口       PM2 监听端口（留空或 - = 自动分配）[默认: 3000 起]
  --pm2-cmd=命令        PM2 启动命令（留空=自动检测 ecosystem / npm start）
  --pm2-build=y|n       PM2 部署时是否执行 build [y]
  --spring-port=端口    Spring 容器内 SERVER_PORT（留空或 - = 8080；不映射到宿主机，不写入防火墙）
  --spring-jar=路径     可执行 jar，相对站点目录（留空=自动；多个候选时必须指定）
  --spring-build=y|n    部署时是否构建。省略时：有 pom.xml 或 build.gradle(.kts) 则 y，否则 n
  --spring-profiles=名  SPRING_PROFILES_ACTIVE [默认 prod]；留空或 - = 不设置该变量
  --spring-java-opts=   追加到 java 命令的 JVM 参数（默认空，不设堆）
  --proxy-pass=URL      proxy 类型：反代上游（如 http://127.0.0.1:8080；localhost 自动改 Docker 网关）
  --php-version=主版本   站点 PHP 版本（如 8.2 / 8.3），需在 init.sh 的 EXTRA_PHP_VERSIONS 中已声明；留空或 - = 走默认 lnmp-php
                       写入 ${NGINX_CONF}/<域名>.php-version；Caddy / composer / artisan / cron / horizon 自动路由到对应容器
  --app-name=名称       APP_NAME [Laravel]
  --redis-host=         REDIS_HOST [redis]；本机 lnmp-redis 未运行时，指定非 redis 的地址即用第三方（不探测连通性）
  --redis-port=         REDIS_PORT [6379]
  --redis-password=     REDIS_PASSWORD；留空: --redis-password= 或 --redis-password 下一参数为另一选项
  --need-db=y|n         是否配置数据库 [y]
  --db-connection=      DB_CONNECTION：mysql | pgsql [自动检测 lnmp-mysql / lnmp-postgres]
  --db-host=            DB_HOST [mysql 或 postgres]
  --db-port=            DB_PORT [3306 / 5432]
  --db-user=            DB_USERNAME [默认按库名生成站点用户，不能是 root/postgres]
  --db-name=            DB_DATABASE
  --db-password=        DB_PASSWORD
  --create-db=y|n       自动建库 [y]
  --run-migrate=y|n     执行 migrate [y]；update 时指定则可不交互（建议自动化加 --run-migrate=y 或 n）
  --run-seed=y|n        执行 db:seed [y]
  --add-crontab=y|n     添加或移除 Laravel 定时任务 [y]（add/update/config 均支持动态开关）
  --need-horizon=y|n    启用或移除 Laravel Horizon [y]（add/update/config 均支持动态开关）
  --frontend-root=      前端子目录（相对站点目录；留空则：存在 dist/→dist，否则→站点根）
  --frontend-build=y|n  前端站点部署/更新时是否在服务器执行构建 [默认: n]
  --frontend-build-cmd= 自定义前端服务端构建命令（留空=按 lockfile 自动运行 npm/pnpm/yarn run build）
  --env=KEY=VALUE       自定义 ENV（可多次，写入 .env 或 .spring-env）
  --unset-env=KEY       删除指定 ENV 键（可多次，作用于 .env 或 .spring-env）
  --from-file=路径      从声明式站点配置文件加载参数（命令行显式参数优先级更高）
  --export              config：向 stdout 导出站点声明式配置文本（不含密钥）
  --config-only         update：仅更新配置元数据并重生成/重载 Caddy（跳过备份、git pull、构建与 migrate）
  --no-restart          config / update --config-only：仅写入配置文件与元数据，不重启/重载运行时
  --auto-init           add：检测到缺失组件（php/caddy/pm2/java/acme/node）时自动调用 init.sh install 按需安装
  --dns=MODE            SSL: webroot | dns_cf | dns_ali | dns_dp | dns_gd | dns_aws | dns_tencent [webroot]
  --cf-token=           dns_cf: Cloudflare API Token
  --ali-key= --ali-secret=   dns_ali: 阿里云 DNS (acme.sh Ali_Key / Ali_Secret)
  --dp-id= --dp-key=         dns_dp: DNSPod (DP_Id / DP_Key)
  --gd-key= --gd-secret=     dns_gd: GoDaddy
  --aws-access-key= --aws-secret-key=  dns_aws: Route53
  --tencent-secret-id= --tencent-secret-key=  dns_tencent: 腾讯云 DNSPod API
  --force-ssl           强制重新签发/检查证书
  --ssl-staging         使用 LE 测试 CA（规避正式限流/调试，浏览器不信任）
  --skip-dns-check      跳过 HTTP-01 签发前的本地 DNS 解析预检（VPC/CDN/反代场景适用）
  --yes                 非交互模式（使用安全默认值；remove 时默认保留数据库与代码目录）
  --drop-db             remove 时一并删除该站点的数据库与独占用户（若他站共享则自动跳过）
  --purge-code          remove 时一并删除 ${DATA_DIR:-/data/docker-lnmp}/www/<域名> 代码目录
  --all                 status / update：作用于全部已部署站点（如 update --all --config-only --yes）
  --json                list / status / doctor / config：向 stdout 输出纯净 JSON（便于 jq 与监控脚本解析）
  --fix                 doctor：自动修复目录/配置文件/证书密钥/Laravel storage 等权限漂移
  --note=备注           backup：记录到部署历史的备份说明 [默认: manual]
  --source=来源         logs：all | deploy | caddy | app | webhook [默认: all]
  --lines=N             logs：每个日志源显示的末尾行数（正整数）[默认: 100]
  -f, --follow          logs：实时追踪目标日志文件或容器日志流

示例:
  $0 add --domain=api.example.com --git=git@gitee.com:user/repo.git --git-branch=develop --need-db=y --db-name=app --db-password=secret
  $0 update --domain=api.example.com
  $0 update --domain=api.example.com --git-ref=v1.2.0
  $0 backup --domain=api.example.com --note=pre-upgrade
  $0 rollback --domain=api.example.com --rollback-to=1
  $0 logs --domain=api.example.com --source=all --lines=100
  $0 logs --domain=api.example.com --source=app -f
  $0 restart --domain=api.example.com
  $0 maintenance --domain=api.example.com on
  $0 maintenance --domain=api.example.com status
  $0 maintenance --domain=api.example.com off
  $0 doctor --fix
  $0 doctor --domain=api.example.com --json
  $0 list --json
  $0 status --all --json
  $0 update --domain=www.example.com --webhook=release --webhook-release-name=production --git=git@github.com:org/repo.git --webhook-only
  $0 webhook enable --domain=www.example.com --webhook=release --webhook-release-name=production --git=git@github.com:org/repo.git
  $0 webhook setup
  $0 webhook setup --webhook-proxy-domain=hook.example.com
  $0 webhook setup --webhook-bind=0.0.0.0 --webhook-port=9080
  $0 rollback --domain=www.example.com --rollback-to=1
  $0 remove --domain=api.example.com
  $0 list
  $0 status --domain=api.example.com
  $0 status --all
  $0 ssl --domain=api.example.com --force-ssl
  $0 add --domain=test.example.com --git=... --ssl-staging   # 测试证书
  $0 add --domain=x.com --git=... --dns=dns_ali --ali-key=AK --ali-secret=SK
  $0 add --domain=x.com --git=   # 或省略 --git，配合事先放入 ${DATA_DIR:-/data/docker-lnmp}/www/x.com
  $0 add --domain=legacy.com --git=... --php-version=8.3   # 该站使用 lnmp-php83
  $0 add --domain=api.example.com --type=pm2 --git=git@github.com:org/node-api.git --pm2-port=3000
  $0 add --domain=api.example.com --type=spring --git=git@github.com:org/demo.git --spring-port=8080
  $0 add --domain=api.example.com --type=spring --git=... --spring-build=n --spring-jar=app.jar --spring-profiles=prod
  $0 add --domain=app.example.com --type=proxy --proxy-pass=http://127.0.0.1:8080
  $0 add --domain=api.example.com --type=laravel --db-connection=pgsql --db-name=app --db-password=secret
  $0 update --domain=api.example.com --pm2-build=y
EOF
}

