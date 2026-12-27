---
{
  "title": "캐시",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Xcode, Gradle, Bazel, Elixir, Rust, Struo용 Tuist 캐시로 빌드 시간을 최적화하세요."
}
---
# 캐시 {#cache}

빌드 아티팩트는 환경 간에 공유되지 않아 동일한 코드를 반복해서 다시 빌드해야 합니다. Tuist의 캐시 기능은 아티팩트를 원격으로 공유하여 이미 빌드된 것을 다시 빌드하지 않고도 팀과 CI에서 더 빠른 빌드를 수행할 수 있게 해줍니다. 로컬 및 원격 빌드 캐시가 빌드 시스템 간에 작동하는 방식과 Xcode 자체 캐시에 대한 자세한 내용은 다음을 참조하세요. <.localized_link href="/references/concepts/build-cache">빌드 캐시란 무엇인가요?</.localized_link>. 캐시를 선택하기 전에 빌드가 느린 이유를 파악하려면 다음을 참조하세요. [느린 빌드](https://tuist.dev/solutions/slow-builds).

캐시 히트율이 감소할 때 알림을 받으려면 <.localized_link href="/guides/features/automations#project-regressions">캐시 히트율 자동화</.localized_link>를 설정하세요..

프로젝트 또는 배포 모델에 맞는 캐시 워크플로우를 알아보세요.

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
> **Tuist Runners에서 가장 빠름**
>
> 켜짐 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, 캐시는 러너의 프라이빗 네트워크에 함께 위치하며 개발자 머신이 사용하는 동일한 캐시와 공유됩니다. 따라서 CI 작업은 별도의 CI 캐시를 워밍업할 필요 없이 기본적으로 웜 히트를 얻을 수 있습니다.


## CI로 업로드 제한 {#restrict-uploads-to-ci}

계정 관리자는 개발자의 권한을 읽기 전용으로 설정하는 동시에 CI가 캐시 아티팩트를 업로드할 수 있도록 허용할 수 있습니다. 계정의 **캐시** 설정을 Tuist에서 열고 **캐시 업로드 접근 권한** 으로 **CI 및 계정 토큰만**. 그 후, 로그인 세션으로 인증된 멤버는 여전히 캐시에서 다운로드할 수 있지만, 업로드에는 CI OIDC 인증이나 다음과 같은 캐시 쓰기 범위가 포함된 계정 토큰이 필요합니다. `project:cache:write` 또는 `ci`.

CI가 신뢰할 수 있는 캐시 생성자이고 로컬 머신은 캐시를 소비만 해야 하는 경우에 이 설정을 사용하세요. 이 설정은 캐시 업로드 인증에만 영향을 미칩니다.
