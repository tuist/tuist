---
{
  "title": "缓存",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Cache 优化 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo 的构建时间。"
}
---
# 缓存 {#cache}

构建产物无法在环境间共享，导致你不得不反复重新构建相同的代码。Tuist 的缓存功能可以远程共享产物，让你的团队和 CI 无需重新构建已有内容，从而加快构建速度。如需了解本地和远程构建缓存在不同构建系统中的工作原理，以及 Xcode 自身的缓存机制，请参阅 <.localized_link href="/references/concepts/build-cache">什么是构建缓存？</.localized_link>。在选择缓存前排查构建缓慢的原因，请参阅 [构建缓慢](https://tuist.dev/solutions/slow-builds).

若要在缓存命中率下降时收到通知，请配置<.localized_link href="/guides/features/automations#project-regressions">缓存命中率自动化</.localized_link>。.

了解适合你的项目或部署模型的缓存工作流：

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **在 Tuist Runners 上速度最快**
>
> 在 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>上，缓存部署在 Runner 的私有网络中，并与开发者机器使用的缓存共享，因此 CI 任务开箱即用即可获得缓存命中，无需单独预热 CI 缓存。


## 限制仅 CI 可上传 {#restrict-uploads-to-ci}

账户管理员可以将开发者设为只读，同时允许 CI 上传缓存产物。打开账户的 **缓存** 设置，并将 **缓存上传访问权限** 设为 **仅限 CI 和账户令牌**. 此后，通过登录会话认证的成员仍可从缓存下载，但上传需要 CI OIDC 认证或具有缓存写入权限的账户令牌，例如 `project:cache:write` 或 `ci`.

当 CI 是受信任的缓存生产者，且本地机器仅消费缓存时，请使用此设置。该设置仅影响缓存上传授权。
