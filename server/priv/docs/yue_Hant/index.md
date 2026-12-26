---
{
  "title": "Tuist 是甚麼？",
  "description": "Tuist 係一個為工程團隊及其編碼代理而設嘅建置平台。支援 Xcode、Gradle、Bazel、Elixir 同 Rust 嘅建置與測試工作流程；Struo 支援目前處於 canary 階段。功能因工具鏈而異，Rust 編譯快取則屬實驗性質。"
}
---

# 為團隊及其編碼代理而設嘅建置平台

**Tuist 係一個為工程團隊及其編碼代理而設嘅建置平台。** 佢支援 Xcode、Gradle、Bazel、Elixir 同 Rust 嘅建置與測試工作流程；Struo 支援目前處於 canary 階段。佢會配合你現有嘅建置系統運作，而唔係取代佢哋。可用功能取決於你嘅工具鏈：Rust 專案可獲得 Cargo 建置與測試洞察，包括 doctests、不穩定測試偵測同實驗性質嘅編譯快取。Struo 原生連接以提供共享快取、建置與測試洞察、分片，以及支援嘅應用程式預覽。

請根據你嘅建置系統選擇其中一條 <.localized_link href="/guides/get-started">入門路徑</.localized_link>。Struo 無需 Tuist CLI 即可直接連接；其他路徑會說明需要安裝邊啲 Tuist 工具。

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

## 深受大規模交付團隊信賴

閱讀 [客戶故事](https://tuist.dev/customers) 了解團隊採用嘅工作流程同佢哋回報嘅成果。
