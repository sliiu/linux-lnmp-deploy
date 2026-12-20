# Spring 站点只用 Temurin 21，构建看 wrapper，不为它建库

状态：宿主机 JDK / Maven / Gradle 已被 [0003](0003-spring-site-in-container.md) 取代。下面只保留仍然有效的决定。

Java 运行时只使用 Eclipse Temurin 21。不为每个站点选 JDK 版本。构建先用仓库里的 wrapper；没有 wrapper 时，用对应的 Maven 或 Gradle 镜像完成这一次构建。不为 Spring 站点建库，也不改它的配置文件。

## Considered Options

- 同时提供 Dragonwell 或发行版 OpenJDK，并允许 `--java-version`。一台机器一个 JDK 主版本就够。
- 像 Laravel 一样建库、改 `application.yml`。连接信息留在应用自己的配置里，或者用外部数据库。

## Consequences

`init.sh install java` 拉取 Temurin 21 的运行与构建镜像，以及按需使用的 Maven / Gradle 镜像。站点要编译时，有 `gradlew` 且有 Gradle 构建文件就走 Gradle；否则有 `mvnw` 走 Maven wrapper；只有 `pom.xml` 时用 Maven 镜像；只有 Gradle 构建文件、没有 wrapper 时用 Gradle 镜像。两边的构建文件都在时优先 Gradle。Maven Central 指到阿里云镜像。卸载 Java 运行时不删站点代码。构建和运行都在容器里，宿主机不安装 JDK、Maven 或 Gradle。
