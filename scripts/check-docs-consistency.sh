#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail=0

need() {
  local file="$1" pattern="$2" msg="$3"
  if ! grep -qE -e "$pattern" "$file"; then
    echo "missing in ${file}: ${msg}" >&2
    fail=1
  fi
}

forbid() {
  local file="$1" pattern="$2" msg="$3"
  if grep -qE -e "$pattern" "$file"; then
    echo "stale in ${file}: ${msg}" >&2
    grep -nE -e "$pattern" "$file" >&2 || true
    fail=1
  fi
}

need README.md 'lnmp-php' 'Web 入口 lnmp-php'
need README.md 'lnmp-caddy' '无 PHP 时的 lnmp-caddy'
need README.md 'FrankenPHP' 'FrankenPHP'
need README.md '8\.2.?8\.5|8\.2–8\.5' 'PHP 8.2-8.5'
need README.md '--caddy-image' '--caddy-image'
need README.md '--php-image' '--php-image'
need README.md 'PHP_IMAGE' 'PHP_IMAGE'
need README.md '--no-pull' 'update lnmp --no-pull'
need README.md 'CADDY_IMAGE' 'CADDY_IMAGE'
need README.md 'POSTGRES_IMAGE' 'POSTGRES_IMAGE'
need README.md 'phpMyAdmin|PHPMYADMIN' 'phpMyAdmin keys'
need README.md 'caddy/sites' 'Caddy site configs'
need README.md 'nginx/conf.d' 'nginx/conf.d metadata'
need README.md 'sliiu/alibaba-cloud-ecs-deployment' 'Gitee remote'
need README.md 'sliiu/linux-lnmp-deploy' 'GitHub remote'
need README.md 'Caddy 自动 HTTPS' 'HTTP-01 via Caddy automatic HTTPS'
need README.md 'pm2 status' 'PM2 logs via pm2 status / process name'
need README.md 'Docker \+ FrankenPHP' 'default full install Enter'
need README.md 'git clone --depth 1' 'clone-first install path'
need README.md 'BOOTSTRAP_SHA256' 'bootstrap checksum option'
need README.md 'REPO_COMMIT' 'bootstrap pinned commit'
need README.md 'merge --ff-only' 'bootstrap fast-forward update'
need README.md '_dot_' 'Spring/PM2 unique name encoding'
need README.md '按站点创建的数据库用户' 'per-site Laravel DB users'
need README.md 'ln -sfn?' 'symlink install into /usr/local/bin'
need README.md '--skip-dns-check' '--skip-dns-check option'
need README.md '--drop-db' '--drop-db option'
need README.md '--purge-code' '--purge-code option'
need README.md '--devops-pwd' '--devops-pwd option'
need README.md '--redis-password' '--redis-password option'
need README.md 'lnmp-init' 'lnmp-init global CLI symlink'
need README.md '/usr/local/bin/deploy-site([^.]|$)|`deploy-site`' 'deploy-site short CLI symlink'
need README.md 'BOOTSTRAP_NO_LINK' 'BOOTSTRAP_NO_LINK option'
need README.md 'link.*--remove' 'init.sh link [--remove]'
need README.md 'status.*--json' 'status [--json]'
need README.md 'list.*--json' 'deploy-site list [--json]'
need README.md 'doctor.*--fix' 'doctor [--fix]'
need README.md 'doctor.*--json' 'doctor [--json]'
need README.md 'backup' 'deploy-site backup command'
need README.md '--note' 'deploy-site backup --note option'
need README.md 'logs.*--source|--source=all\|deploy\|caddy\|app\|webhook' 'deploy-site logs --source option'
need README.md '--lines' 'deploy-site logs --lines option'
need README.md '--follow' 'deploy-site logs --follow option'
need README.md 'restart' 'deploy-site restart command'
need README.md 'maintenance.*on\|off\|status' 'deploy-site maintenance <on|off|status>'
need README.md '存量环境与已部署站点平滑升级' 'live environment & site upgrade guide'
need README.md 'lnmp-init update lnmp' 'lnmp-init update lnmp in upgrade guide'
need README.md 'deploy-site doctor --fix' 'deploy-site doctor --fix in upgrade guide'
need README.md 'deploy-site config' 'deploy-site config command'
need README.md 'deploy-site edit' 'deploy-site edit command'
need README.md '--unset-env' 'deploy-site --unset-env option'
need README.md '--config-only' 'deploy-site update --config-only option'
need README.md '--from-file' 'deploy-site --from-file option'
need README.md '--export' 'deploy-site config --export option'
need README.md '--frontend-build' 'deploy-site --frontend-build option'
need README.md '--auto-init' 'deploy-site --auto-init option'
need README.md 'caddy/sites/custom' 'Caddy custom snippet directory'
need README.md 'USER CUSTOM BEGIN' 'Caddy inline custom block'
need README.md 'sites/<域名>\.conf' 'declarative site config path'
need README.md 'init\.sh config' 'init.sh config command'
need README.md '--extra-php-versions' 'init.sh --extra-php-versions option'
need README.md 'preset:laravel' 'init.sh preset:laravel target'
need README.md 'lnmp-completion\.sh' 'CLI tab completion script'
need README.md '/usr/local/bin/deploy-site\.sh, /usr/local/bin/deploy-site' 'dual-symlink %lnmp-deploy sudoers'
need README.md '-u 33:33' 'Laravel runtime CLI -u 33:33'
need README.md '--mercure' 'deploy-site --mercure option'
need README.md '--mercure-cors' 'deploy-site --mercure-cors option'
need README.md '--mercure-compat' 'deploy-site --mercure-compat option'
need README.md 'install watchdog' 'init.sh install watchdog component'
need README.md 'WEBHOOK_NOTIFY_AT_ALL_CRITICAL' 'critical DingTalk @all option'

need GLOSSARY.md 'sites/<域名>\.conf' 'glossary 声明式站点配置'
need GLOSSARY.md 'caddy/sites/custom' 'glossary Caddy 自定义片段'
need GLOSSARY.md '-u 33:33' 'glossary Laravel runtime CLI -u 33:33'
need GLOSSARY.md 'Mercure' 'glossary Mercure'
need GLOSSARY.md 'Watchdog' 'glossary Watchdog'

need docs/adr/0003-spring-site-in-container.md 'lnmp-caddy' 'ADR 0003 lnmp-caddy'
need docs/adr/0003-spring-site-in-container.md 'lnmp-php' 'ADR 0003 lnmp-php'
need docs/adr/0002-spring-jdk-build-and-database.md '0003' 'ADR 0002 points at 0003'
need GLOSSARY.md 'lnmp-php' 'glossary Web 入口'
need GLOSSARY.md 'lnmp-init' 'glossary 全局命令软链'
need GLOSSARY.md 'doctor' 'glossary 巡检（Doctor）'
need GLOSSARY.md 'maintenance' 'glossary 维护模式'
need docs/pm2-process-name.md 'pm2 status' 'PM2 process name doc'

forbid README.md '/usr/local/bin/init([^.-]|$)' 'dangerous /usr/local/bin/init symlink'

forbid README.md 'lnmp-nginx`、`lnmp-php' 'lnmp-nginx as current web pair'
forbid README.md '依赖 `\*\*lnmp-nginx' 'deploy-site depends on lnmp-nginx'
forbid README.md 'curl .+\| sudo bash' 'curl pipe to bash'
forbid README.md '\| sudo bash -s' 'curl pipe to bash'
forbid README.md 'PHP 7\.4|php-version=7\.4|--php-version=7' 'PHP 7.4 as a supported version'
forbid README.md 'pm2 logs lnmp-api-example-com' 'PM2 logs using only domain-derived name'
forbid README.md '站点目录只读挂到 `/app`' 'Spring read-only /app mount'
forbid README.md '--single-branch' 'clone --single-branch docs'
forbid README.md "alias rm='/usr/local/bin/saferm'" 'global rm alias to saferm'
forbid README.md 'alias rm=' 'global rm alias'
forbid README.md 'lnmp-spring-api-example-com' 'Spring container name with dots turned into hyphens'
forbid README.md 'devops 的 sudoers 才生效' 'stale devops sudoers claim'
forbid README.md 'sudo cp -r lib scripts /usr/local/bin' 'stale copy-based /usr/local/bin install'
forbid README.md '`docker exec` 以 devops 身份、项目目录下' 'stale Laravel runtime artisan as devops claim'
forbid docs/adr/0002-spring-jdk-build-and-database.md '/opt/java/temurin-21' 'host JDK path in ADR 0002'
forbid docs/adr/0003-spring-site-in-container.md '和 `lnmp-caddy` 在同一个 Docker 网络上' 'ADR 0003 naming only lnmp-caddy'

if grep -qE -e 'curl .+\| sudo bash|\| sudo bash -s' README.md; then
  echo "README still recommends piping bootstrap into bash" >&2
  fail=1
fi

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

echo "docs consistency ok"
