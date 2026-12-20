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
默认 PHP Web 运行时。容器名 `lnmp-php`，镜像 `dunglas/frankenphp:1.14.2-php<版本>`，PHP 仅 8.2–8.5。Caddy 跑在这个容器里。
_Avoid_: php-fpm, Nginx + PHP

**Caddy 站点配置**:
写在数据目录 `caddy/sites` 的站点文件。`nginx/conf.d` 只存放端口、PHP 版本、TLS 模式等元数据。
_Avoid_: Nginx 配置, conf.d 站点配置

**Java 运行时**:
用来构建和运行 Spring 站点的容器镜像。
_Avoid_: JRE, Java 环境, 基础环境

**Spring 站点**:
一种站点类型：应用跑在当前 Web 容器（`lnmp-caddy` 或 `lnmp-php`）所在 Docker 网络里的一个容器中，Caddy 通过反代访问它。
_Avoid_: Java 站点
