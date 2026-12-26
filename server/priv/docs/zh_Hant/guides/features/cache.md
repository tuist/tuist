---
{
  "title": "快取",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 快取功能最佳化 Xcode、Gradle、Bazel、Elixir、Rust 與 Struo 的建置時間。"
}
---
# 快取 {#cache}

建置產物無法在不同環境間共用，導致你必須不斷重新建置相同的程式碼。Tuist 的快取功能可遠端共用產物，讓你的團隊和 CI 無需重新建置已建置的內容，從而加快建置速度。如需了解本機與遠端建置快取如何在不同建置系統間運作，以及 Xcode 自身的快取機制，請參閱 <.localized_link href="/references/concepts/build-cache">什麼是建置快取？</.localized_link>。在選擇快取前，若要找出建置緩慢的原因，請參閱 [建置緩慢](https://tuist.dev/solutions/slow-builds).

若想在快取命中率下降時收到通知，請設定<.localized_link href="/guides/features/automations#project-regressions">快取命中率自動化</.localized_link>.

了解符合你的專案或部署模型的快取工作流程：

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
> 在 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>上，快取部署於執行器的私有網路中，並與開發者機器使用的快取共用，因此 CI 作業無需額外預熱獨立的 CI 快取，即可直接獲得快取命中。


## 限制僅限 CI 上傳 {#restrict-uploads-to-ci}

帳戶管理員可以將開發者設為唯讀，同時允許 CI 上傳快取產物。請開啟帳戶的 **快取** 設定，並將 **快取上傳存取權限** 設為 **僅限 CI 與帳戶權杖**. 設定後，透過登入工作階段驗證的成員仍可從快取下載，但上傳需要 CI OIDC 驗證，或具備快取寫入權限的帳戶權杖，例如 `project:cache:write` 或 `ci`.

當 CI 為受信任的快取來源，且本機僅需取用快取時，請使用此設定。此設定僅影響快取上傳的授權。
