---
{
  "title": "什么是 Tuist？",
  "description": "Tuist 是面向工程团队及其 AI 编程代理的构建平台。它支持跨 Xcode、Gradle、Bazel、Elixir 和 Rust 的构建与测试工作流；Struo 支持处于金丝雀阶段。功能因工具链而异，且 Rust 编译缓存为实验性功能。"
}
---

# 面向团队及其 AI 编程代理的构建平台

**Tuist 是面向工程团队及其 AI 编程代理的构建平台。** 它支持跨 Xcode、Gradle、Bazel、Elixir 和 Rust 的构建与测试工作流；Struo 支持处于金丝雀阶段。它能与你现有的构建系统协同工作，而非将其替换。可用功能取决于你的工具链：Rust 项目可获得 Cargo 构建与测试洞察，包括文档测试、不稳定测试检测以及实验性编译缓存。Struo 原生接入以支持共享缓存、构建与测试洞察、分片以及受支持的应用预览。

根据你的构建系统选择相应的<.localized_link href="/guides/get-started">入门路径</.localized_link>。Struo 可直接连接，无需 Tuist CLI；其他路径会说明需要安装哪些 Tuist 工具。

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

## 深受大规模交付软件的团队信赖

阅读 [客户案例](https://tuist.dev/customers) 了解团队采用的工作流及其取得的成果。
