# 文档索引

- [../README.md](../README.md) — 快速开始、平滑升级、`init.sh` 与 `deploy-site.sh` 完整操作手册
- [../GLOSSARY.md](../GLOSSARY.md) — 项目核心术语表

## 专题说明

- [notifications-and-watchdog.md](notifications-and-watchdog.md) — 服务器异常/崩溃巡检守护（Watchdog）与 Webhook 分级通知
- [pm2-process-name.md](pm2-process-name.md) — PM2 进程名以 `ecosystem.config` 为准的规则说明
- [npm-registry-config.md](npm-registry-config.md) — npm registry 可配置化设计与覆盖顺序

## 架构决策记录（ADR）

- [adr/0001-spring-site-on-host-jvm.md](adr/0001-spring-site-on-host-jvm.md) — 历史方案：宿主机 JVM 运行 Spring 站点（已由 0003 替代）
- [adr/0002-spring-jdk-build-and-database.md](adr/0002-spring-jdk-build-and-database.md) — Spring 构建与数据库连接约束（见 0003）
- [adr/0003-spring-site-in-container.md](adr/0003-spring-site-in-container.md) — 现行方案：Spring 站点容器化并加入 Web 容器同网
