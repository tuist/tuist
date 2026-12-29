---
{
  "title": "Tuist란 무엇인가요?",
  "description": "Tuist는 엔지니어링 팀과 코딩 에이전트를 위한 빌드 플랫폼입니다. Xcode, Gradle, Bazel, Elixir, Rust의 빌드 및 테스트 워크플로를 지원하며, Struo 지원은 카나리 단계입니다. 제공되는 기능은 툴체인에 따라 다르며, Rust 컴파일 캐싱은 실험적으로 제공됩니다."
}
---

# 팀과 코딩 에이전트를 위한 빌드 플랫폼

**Tuist는 엔지니어링 팀과 코딩 에이전트를 위한 빌드 플랫폼입니다.** Xcode, Gradle, Bazel, Elixir, Rust의 빌드 및 테스트 워크플로를 지원하며, Struo 지원은 카나리 단계입니다. 기존에 사용 중인 빌드 시스템을 대체하지 않고 연동됩니다. 제공되는 기능은 툴체인에 따라 다릅니다. Rust 프로젝트는 doctest, 불안정한 테스트 감지, 실험적 컴파일 캐싱을 포함한 Cargo 빌드 및 테스트 인사이트를 제공합니다. Struo는 공유 캐싱, 빌드 및 테스트 인사이트, 샤딩, 지원되는 앱 프리뷰를 위해 네이티브로 연결됩니다.

사용 중인 빌드 시스템에 맞는 <.localized_link href="/guides/get-started">시작하기 경로</.localized_link>를 따르세요. Struo는 Tuist CLI 없이 직접 연결되며, 다른 경로에서는 설치해야 할 Tuist 도구에 대해 설명합니다.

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

## 대규모로 배포하는 팀들의 신뢰를 받았습니다

읽어보기 [고객 사례](https://tuist.dev/customers) 팀이 도입한 워크플로와 그들이 보고한 결과를 확인해 보세요.
