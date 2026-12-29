---
{
  "title": "시작하기",
  "titleTemplate": ":title · 가이드 · Tuist",
  "description": "현재 앱이 구축된 방식에 맞는 Tuist 경로를 선택하세요: Xcode, 생성된 Xcode 프로젝트, Gradle, Elixir, Rust, Bazel 또는 Struo."
}
---
# 시작하기 {#get-started}

현재 앱이 구축된 방식에 맞는 경로를 선택하세요. 각 경로에서는 설치 방법, 캐시, 인사이트, 테스트 기능 활성화 방법, 그리고 설정을 엔드투엔드로 검증하는 방법을 안내합니다. 각 경로는 독립적으로 도입할 수 있으며, 두 개 이상의 플랫폼으로 배포하는 경우 결합하여 사용할 수 있습니다.

대부분의 경로는 <.localized_link href="/guides/install-tuist">Tuist 명령줄 인터페이스</.localized_link>를 사용합니다. Elixir는 Hex 패키지를 사용하며, Struo는 네이티브 Tuist 프로바이더를 통해 연결됩니다. 이 두 가지는 통합에 Tuist CLI를 필요로 하지 않습니다.

## MCP로 계정 및 프로젝트 생성 {#account-and-project}

에이전트는 Tuist CLI를 설치하거나 대시보드를 탐색할 필요 없이 `https://tuist.dev/mcp`의 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP 엔드포인트</.localized_link>를 통해 Tuist를 프로비저닝할 수 있습니다.

1. 사용자로서 MCP 연결을 인증합니다. 연결된 워크스페이스의 읽기 전용 ID, 익명 등록 또는 빌드/CI 토큰으로는 계정이나 프로젝트를 생성할 수 없습니다. MCP 인증 가이드에서는 브라우저 인증 및 지원되는 헤드리스 `auth.md` 클레임을 다루며, 사용자 동의 및 조직 SSO는 여전히 적용됩니다.
2. `list_accounts`를 호출하고 `can_create_projects: true`가 설정된 의도한 개인 또는 조직 계정을 선택합니다. 새로운 팀 계정이 필요한 경우, 합의된 `handle`과 함께 `create_organization`을 호출하면 로그인된 사용자를 위해 계정이 생성됩니다. 이는 사용자 등록을 대체하는 것이 아닙니다. 중복 계정을 생성하지 말고 기존 계정을 재사용하세요.
3. `list_projects`를 호출하여 의도한 프로젝트가 있는지 확인합니다. 없다면 `account_handle`과 함께 `create_project`를 호출하세요., `project_handle` 및 명시적인 `build_system`을 지정한 후 `get_project`로 읽습니다. 값은 `xcode`입니다., `gradle`, `bazel`, `mix`, `cargo` 및 `once`(Struo)입니다. 빌드 시스템을 명시적으로 선택하면 기본적으로 Xcode 프로젝트가 생성되는 것을 방지할 수 있습니다.
4. 저장소를 편집하고 빌드 도구를 실행하여 아래에 해당하는 네이티브 통합을 구성하세요. MCP는 호스팅된 리소스를 관리하며, 체크아웃을 편집하거나 로컬 빌드를 실행하지 않습니다. Gradle과 Bazel은 MCP를 통해 `get_gradle_integration_guide` 및 `get_bazel_integration_guide`도 노출합니다.
5. 별도의 <.localized_link href="/guides/server/authentication#continuous-integration">빌드 인증</.localized_link>을 제공하고 MCP를 통해 실제 빌드/테스트 보고서를 확인하세요. MCP 자격 증명으로 로컬 빌드 도구에 로그인할 수 없습니다. 지원되는 워크로드 ID 또는 범위 지정된 `TUIST_TOKEN`을 사용하면 브라우저 로그인을 건너뛸 수 있으며, 네이티브 통합에 따라 CLI 필요 여부가 결정됩니다.

계정 관리자는 `connect_amp_workspace`를 사용하여 빌드 인증을 위해 Amp 워크스페이스를 승인할 수 있으며, 선택적으로 하나의 Amp 프로젝트로 제한할 수 있습니다. 이를 통해 다음에 대한 캐시 업로드를 포함한 CI 액세스 권한이 부여됩니다. **계정의 모든 현재 및 미래 Tuist 프로젝트**, 따라서 관리자는 해당 신뢰 연결을 승인해야 합니다. 이 기능은 orb 계정/프로젝트 관리 권한을 부여하지 않습니다. 지원되는 환경 및 갱신에 대해서는 <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 인증</.localized_link>을 참조하세요.

## Xcode 프로젝트 {#existing-xcode-project}

기존 Xcode 프로젝트 또는 워크스페이스를 유지하면서 Tuist 기능을 하나씩 추가하세요. 프로젝트 생성이 필요하지 않습니다.

<.localized_link href="/guides/get-started/existing-xcode-project">Xcode 프로젝트로 시작하기 →</.localized_link>

## 생성된 Xcode 프로젝트 {#generated-xcode-project}

Tuist가 Swift 매니페스트에서 Xcode 프로젝트를 정의하고 생성하도록 하세요. 생성된 프로젝트는 모듈식 Xcode 프로젝트의 복잡성을 그래프에 대한 간결하고 선언적인 설명으로 압축하며, <.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link> 및 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">선택적 테스팅</.localized_link>에 대한 엄격한 요구 사항입니다..

<.localized_link href="/guides/get-started/generated-xcode-project">생성된 프로젝트로 시작하기 →</.localized_link>

## Gradle 프로젝트 {#gradle-project}

`dev.tuist` Gradle 플러그인을 통해 Gradle 프로젝트를 Tuist의 원격 캐시, 빌드 인사이트 및 테스트 인사이트에 연결하세요.

<.localized_link href="/guides/get-started/gradle-project">Gradle 프로젝트로 시작하기 →</.localized_link>

## Elixir 프로젝트 {#elixir-project}

`tuist_ex` Hex 패키지를 통해 Elixir 프로젝트를 Tuist의 빌드 인사이트, 테스트 인사이트, 불안정한 테스트 감지 및 테스트 샤딩에 연결하세요.

<.localized_link href="/guides/get-started/elixir-project">Elixir 프로젝트로 시작하기 →</.localized_link>

## Rust 프로젝트 {#rust-project}

Tuist CLI를 통해 Cargo를 실행하여 doctests를 포함한 빌드 및 개별 테스트 결과를 보고하고 불안정한 테스트를 조사하세요.

<.localized_link href="/guides/get-started/rust-project">Rust 프로젝트로 시작하기 →</.localized_link>

## Bazel 프로젝트 {#bazel-project}

Bazel 워크스페이스를 Tuist의 Remote Execution API 캐시 및 Build Event Service로 지정하여 팀 및 CI 간에 캐시 히트와 인사이트를 공유하세요.

<.localized_link href="/guides/get-started/bazel-project">Bazel 프로젝트로 시작하기 →</.localized_link>

## Struo 프로젝트 {#struo-project}

<a id="once-project"></a>

Struo의 캐시 가능한 스크립트 및 빌드 그래프를 Tuist에 연결하여 공유 캐싱, 실시간 빌드 및 테스트 인사이트, 호스팅 테스트 샤딩 및 애플리케이션 프리뷰를 활용하세요.

<.localized_link href="/guides/get-started/struo-project">Struo 프로젝트로 시작하기 →</.localized_link>
