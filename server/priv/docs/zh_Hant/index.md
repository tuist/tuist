---
{
  "title": "Tuist 是什麼？",
  "description": "Tuist 是為工程團隊及其程式碼代理打造的建置平台。它支援 Xcode、Gradle、Bazel、Elixir 和 Rust 的建置與測試工作流程；Struo 支援目前處於金絲雀版本。功能會因工具鏈而異，且 Rust 編譯快取屬於實驗性功能。"
}
---

# 團隊與程式碼代理的建置平台

**Tuist 是為工程團隊及其程式碼代理打造的建置平台。** 它支援 Xcode、Gradle、Bazel、Elixir 和 Rust 的建置與測試工作流程；Struo 支援目前處於金絲雀版本。它能與你現有的建置系統協同運作，而非取代它們。可用功能取決於你的工具鏈：Rust 專案可獲得 Cargo 建置與測試洞察，包含文件測試、不穩定測試偵測以及實驗性的編譯快取。Struo 提供原生連線，支援共享快取、建置與測試洞察、分片處理以及支援的應用程式預覽。

請根據你的建置系統選擇以下其中一條<.localized_link href="/guides/get-started">入門路徑</.localized_link>。Struo 可直接連線，無需使用 Tuist CLI；其他路徑則會說明需要安裝哪些 Tuist 工具。

<br/>

<.home_cards>
  <.home_card
    title="Cache"
    details="Share build outputs across your team and CI. Works with Xcode's compilation cache, Tuist's module cache, Gradle's build cache, Bazel's remote cache, Elixir's dependency cache, Rust's experimental compilation cache, and Struo's shared action cache."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/cache"
/>
  <.home_card
    title="Build & test insights"
    details="Track build and test duration, failures, flakiness, and regressions across Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/build-insights"
/>
  <.home_card
    title="Selective testing"
    details="Skip unchanged test targets in generated Xcode projects, with an early-access coverage strategy for individual XCTest/XCUITest selection."
    link="/guides/features/selective-testing"
/>
  <.home_card
    title="Runners"
    details="Run CI on managed macOS and Linux runners, close to the same cache your developer machines use."
    link="/guides/features/runners"
/>
  <.home_card
    title="Previews"
    details="Share supported mobile apps, macOS apps, and macOS/Linux command-line tools through a URL. Build, signing, and recipient compatibility requirements apply."
    link="/guides/features/previews"
/>
  <.home_card
    title="Generated projects"
    details="Describe Xcode projects in Swift and generate them consistently. Reduce project-file conflicts and unlock the module cache."
    link="/guides/features/projects"
/>
  <.home_card
    title="Package Registry"
    details="Retrieve supported Swift packages through the registry protocol instead of cloning their Git repositories."
    link="/guides/features/package-registries/swift"
/>
  <.home_card
    title="Bundle size"
    details="Track supported Apple and Android bundle sizes over time and investigate size regressions."
    link="/guides/features/bundle-insights"
/>
</.home_cards>

## 深受大規模交付軟體的團隊信賴

閱讀 [客戶故事](https://tuist.dev/customers) 以了解團隊採用的工作流程及其回報的成果。
