---
{
  "title": "快取",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Cache 優化 Xcode、Gradle、Bazel、Elixir、Rust 同 Struo 嘅建置時間。"
}
---
# 快取 {#cache}

建置產物唔會跨環境共享，迫使你不斷重新建置相同嘅代碼。Tuist 嘅快取功能會遠端共享產物，令你嘅團隊同 CI 無需重新建置已經建置好嘅內容，從而加快建置速度。想了解本機同遠端建置快取喺唔同建置系統中嘅運作方式，以及 Xcode 自身嘅快取係咩，請參閱 <.localized_link href="/references/concepts/build-cache">咩係建置快取？</.localized_link>。想喺選擇快取之前搞清楚點解建置會慢，請參閱 [建置緩慢](https://tuist.dev/solutions/slow-builds).

若要喺快取命中率下降時收到通知，請設定<.localized_link href="/guides/features/automations#project-regressions">快取命中率自動化</.localized_link>。.

了解符合你項目或部署模型嘅快取工作流程：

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
> **喺 Tuist Runners 上最快**
>
> 喺 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>，快取會部署喺 runner 嘅私人網絡並與開發機器使用嘅快取共享，因此 CI 作業開箱即用即可獲得快取命中，無需額外預熱 CI 快取。


## 限制只限 CI 上傳 {#restrict-uploads-to-ci}

帳戶管理員可以將開發者設為唯讀，同時允許 CI 上傳快取產物。開啟帳戶嘅 **快取** 喺 Tuist 嘅設定，並將 **快取上傳存取權限** 設為 **僅限 CI 同帳戶權杖**. 之後，透過登入工作階段驗證嘅成員仍然可以從快取下載，但上傳需要 CI OIDC 驗證或具有快取寫入範圍嘅帳戶權杖，例如 `project:cache:write` 或 `ci`.

當 CI 係受信任嘅快取生產者，而本機應該只消費快取時，請使用此設定。呢個設定僅影響快取上傳授權。
