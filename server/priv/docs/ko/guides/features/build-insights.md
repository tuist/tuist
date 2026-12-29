---
{
  "title": "빌드 인사이트",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist 빌드 인사이트로 Xcode, Gradle, Bazel, Elixir, Rust 및 Struo 프로젝트의 빌드 성능을 추적하세요."
}
---
# 빌드 인사이트 {#build-insights}

빌드 인사이트를 활용해 로컬 및 CI 빌드 성능을 추적하세요. 현재 Xcode, Gradle, Bazel, Elixir, Rust 및 Struo를 지원합니다. 느린 빌드와 증가하는 CI 비용을 단계별로 분석하려면 다음을 참조하세요. [느린 빌드](https://tuist.dev/solutions/slow-builds) 및 [CI 비용](https://tuist.dev/solutions/ci-costs).

빌드 실패 또는 빌드 시간 증가 시 팀에 알림을 보내려면 <.localized_link href="/guides/features/automations">자동화</.localized_link>를 사용하세요.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode scheme post-action timings, build settings, and build metadata in the Tuist dashboard."
    link="/guides/features/build-insights/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Track build insights in Tuist generated projects with custom schemes."
    link="/guides/features/build-insights/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle task timing and cache effectiveness with the Tuist Gradle plugin."
    link="/guides/features/build-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel command duration, cache totals, and critical-path diagnostics through the Build Event Protocol."
    link="/guides/features/build-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track how long your Elixir project takes to compile, its warnings, and the files that hold a build back."
    link="/guides/features/build-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo command duration, observed rustc invocations, and compiler diagnostics with the Tuist CLI."
    link="/guides/features/build-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Follow runs live and inspect graph actions, durations, failures, and cache decisions."
    link="/guides/features/build-insights/struo"
/>
</.home_cards>

## 릴리스 기록 {#record-a-release}

배포 서비스에서 빌드를 사용자에게 제공한 후 파이프라인에 릴리스를 기록하세요. 이 명령어는 배포된 내용만 기록하며, 빌드를 게시하지는 않습니다.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Build Insights의 빌드 ID, `bazel build`의 호출 ID, 또는 Struo 빌드의 실행 ID를 사용하세요. Tuist는 프로젝트에 설정된 빌드 시스템에서 빌드를 조회합니다. 릴리스를 기록하기 전에 빌드 보고서가 표시될 때까지 기다리세요.

Tuist를 자체 호스팅하는 경우, CI에 해당 명령어를 추가하기 전에 모든 서버 레플리카를 업그레이드하세요. 이전 버전 클라이언트도 계속 빌드를 보고할 수 있습니다. 새 엔드포인트는 `tuist build release`에만 필요합니다. 서버에 해당 엔드포인트가 없으면 릴리스를 기록하지 못한 채 명령어가 실패합니다.

채널의 기본값은 `production`입니다. 동일한 빌드를 `beta`와 `production`에 별도로 보고할 수 있습니다. `--released-at 2026-12-16T10:00:00Z`를 전달하지 않으면 Tuist는 처음 보고된 시간을 기록합니다. 재시도 시에도 원래 시간이 유지됩니다. 동일한 빌드와 채널에 대해 다른 버전이나 명시적 시간을 지정하면 충돌이 발생합니다. Tuist는 마이크로초 단위의 UTC 타임스탬프를 기준으로 비교합니다.

build-write 권한이 있으면 `{"version":"3.2.0","channel":"production"}`과 같은 JSON 본문을 포함한 `PUT /api/projects/acme/mobile/builds/{build_id}/release` 요청을 보낼 수도 있습니다. build-read 권한으로 이력을 조회하려면 `GET /api/projects/acme/mobile/releases?channel=production`을 사용하세요. `channel`로 필터링, `version` 또는 `build_id`. 결과는 가장 최신 릴리스부터 시작됩니다. 다음 50개의 릴리스를 가져오려면 `has_more`가 true인 동안 `page`를 1부터 증가시키세요.
