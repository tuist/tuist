---
{
  "title": "Gradle 构建缓存：为 CI 和团队设置远程缓存",
  "titleTemplate": ":title · Tuist",
  "description": "使用 Tuist 插件并设置 org.gradle.caching=true 来配置 Gradle 远程构建缓存，使 CI 和开发者能够复用任务输出，而不是重新运行任务。"
}
---
# Gradle 构建缓存 {#gradle-cache}

Tuist 是一个 Gradle 远程构建缓存：其 Gradle 插件将 [Gradle 的内置构建缓存](https://docs.gradle.org/current/userguide/build_cache.html) 连接到共享服务器，使 CI 和每台开发者机器都能复用任务输出，而不是重新运行任务。当任务的输出已被缓存时，Gradle 会跳过执行并从 Tuist 拉取结果，从而节省团队和 CI 环境的构建时间。如需了解 Tuist 为 Gradle 构建带来的其他功能（如构建洞察和测试洞察），请参阅 [结合 Tuist 使用 Gradle](https://tuist.dev/build-systems/gradle)；如果你要将其与 Develocity 进行比较，请参阅 [Develocity 与 Tuist 对比](https://tuist.dev/compare/develocity)。如需了解 Gradle 的本地和远程构建缓存与最新状态检查及配置缓存的区别，请参阅 <.localized_link href="/references/concepts/build-cache#gradle">什么是构建缓存？</.localized_link>。要了解缓存消除了缓慢构建的哪部分开销，以及项目中应优先修复什么，请参阅 [构建缓慢](https://tuist.dev/solutions/slow-builds).

安装 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 插件</.localized_link> 后，你还需要在你的 `gradle.properties` 文件中启用 Gradle 构建缓存：

```properties
org.gradle.caching=true
```

如果不启用，Gradle 将不会激活其构建缓存子系统——即使配置了远程缓存——所有任务都会执行，而不会命中或填充缓存。启用后，Gradle 将使用 Tuist 作为远程构建缓存，在缓存命中时下载缓存的任务输出，并在任务执行后上传它们。

## 缓存上传策略 {#cache-upload-policy}

默认情况下，该插件会同时从远程缓存下载和上传产物。你可以通过 `push` 选项来控制上传，该选项位于 `buildCache` 代码块中：

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

一种常见的模式是仅从 CI 推送产物，因为那里的构建是可重现的，同时保持本地环境为只读：

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

通过这种设置，本地构建可以从缓存的产物中受益而无需上传，同时 CI 构建会为团队的其他成员填充缓存。

## 持续集成 {#continuous-integration}

在 CI 环境中，请使用<.localized_link href="/guides/server/authentication#continuous-integration">身份验证指南</.localized_link>中介绍的任一方法进行身份验证。在 GitHub Actions 和 CircleCI 上，以及配置了<.localized_link href="/guides/server/authentication#bitrise">信任策略</.localized_link>的 Bitrise 上，插件会自动交换 CI 提供商的 OIDC 令牌，因此在 GitHub Actions 中只需设置 `permissions: id-token: write` 即可，无需配置 `TUIST_TOKEN` 密钥或使用 Tuist CLI。有关示例工作流，请参阅<.localized_link href="/guides/install-gradle-plugin#authenticate">为团队和持续集成配置身份验证</.localized_link>。
中的某种方法进行身份验证。请参阅 <.localized_link href="/guides/integrations/continuous-integration">持续集成指南</.localized_link> 获取特定提供商的 CI 示例。

### 禁用本地构建缓存 {#disabling-the-local-build-cache}

Gradle 同时维护本地和远程构建缓存。本地构建缓存将任务输出存储在磁盘的 `~/.gradle/caches/build-cache-1`.

目录下。当 Tuist 被配置为远程构建缓存时，建议在 CI 上禁用本地构建缓存。这可以避免在 CI 运行器上存储冗余产物，并确保构建始终为团队的其他成员向远程缓存填充新条目。

在 CI 上禁用 Gradle 的本地构建缓存，请在你的 `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

文件中。这使本地构建缓存可用于本地开发，同时在 CI 上禁用它，由 Tuist 的远程缓存处理产物共享。

## 配置参考 {#configuration-reference}

该 `buildCache` 代码块支持：

| 选项 | 类型 | 默认值 | 描述 |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | 是否启用远程构建缓存。 |
| `push` | `Boolean` | `true` | 是否将任务输出上传到远程缓存。 |
| `allowInsecureProtocol` | `Boolean` | `false` | 是否允许不安全的 HTTP 连接。 |
