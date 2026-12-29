---
{
  "title": "Rust 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "Rust 프로젝트를 Tuist에 연결하여 문서 테스트를 포함한 빌드와 테스트를 추적하고 불안정한 테스트를 찾아보세요."
}
---
# Rust 프로젝트 {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## 사전 준비 사항

- Cargo로 빌드된 Rust 프로젝트.
- Tuist CLI 및 Tuist 계정.

Tuist는 기존 Cargo 프로젝트와 함께 작동합니다. Rust 의존성을 추가하거나 프로젝트 빌드 방식을 변경할 필요가 없습니다.

## 프로젝트 연결

<.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>와 Rust를 설치합니다. <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 설정</.localized_link>을 통해 `build_system: "cargo"`로 프로젝트를 생성하거나 재사용합니다. 대시보드의 **Cargo (Rust)** 옵션을 대신 사용할 수도 있습니다. 반환된 프로젝트 핸들을 워크스페이스 루트의 `Cargo.toml`에 추가합니다.:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo는 `metadata` 테이블을 무시하므로 프로젝트 빌드 방식이 변경되지 않습니다. `[workspace]` 테이블이 없는 단일 크레이트의 경우 대신 `[package.metadata.tuist]`를 사용하세요. 이 테이블은 `tuist.toml` 파일과 동일한 설정을 허용하며, 저장소에 다른 빌드 시스템용 프로젝트가 있는 경우 등 대신 사용할 수 있습니다. 둘 다 존재하는 경우 `tuist.toml`이 우선합니다.

브라우저 로그인 없이 실행하려면 승인된 `TUIST_TOKEN` 또는 지원되는 워크로드 ID를 제공하세요. MCP 인증은 Cargo의 Tuist 래퍼를 인증하지 않습니다. 제공된 자격 증명 없이 대화형으로 사용하려면 `tuist auth login`을 대안으로 사용할 수 있습니다. 개인 로그인 대신 범위 지정된 CI 자격 증명을 사용하세요. <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 참조하세요. 구성 파일을 추가하는 대신 `TUIST_PROJECT`를 설정할 수 있으며, 자체 호스팅 서버를 사용하는 경우 `TUIST_URL`을 설정할 수 있습니다.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

기능, 툴체인, 테스트 필터를 포함하여 일반적으로 Cargo에 전달하는 것과 동일한 인수를 사용하세요. Tuist가 보고서를 업로드할 수 없는 경우에도 Cargo는 일반적인 출력과 종료 코드를 유지합니다.

## Cargo 명령어 계속 입력

설정 시 [mise의 명령어 래퍼를](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) 활성화한 후, 다음을 `mise.toml`에 추가합니다.:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

래퍼를 추가한 후 `mise reshim`을 실행합니다. 그러면 `cargo build`를, `cargo check`, `cargo test`를 평소처럼 사용할 수 있습니다. Mise가 Tuist를 통해 이를 실행해 줍니다.

> [!TIP] 코딩 에이전트
> 코딩 에이전트와 작업할 때 유용합니다. `tuist` 접두사를 추가하라는 알림 없이 계속 `cargo build`와 `cargo test`를 실행할 수 있습니다.

## 컴파일 캐시

`tuist cargo build`는 로컬 및 Kura의 원격 캐시를 통해 자격을 갖춘 컴파일, 의존성 및 빌드 스크립트 실행을 자동으로 캐시합니다. 추가 도구이나 캐시 구성이 필요하지 않습니다. 캐시는 실험적이며 Apple silicon Mac에서 검증되었지만 아직 모든 컴파일을 포함하지는 않습니다. 지원되는 컴파일, 인증 및 재사용 확인 방법은 <.localized_link href="/guides/features/cache/rust">Rust 캐시</.localized_link>를 참조하세요.

## 빌드 인사이트

열기 **빌드** 대시보드에서 빌드 소요 시간을 확인하고 로컬 빌드를 CI와 비교하세요. 빌드를 선택하여 컴파일하는 데 가장 오래 걸린 크레이트를 찾고 경고와 오류를 검토할 수 있습니다.

컴파일러 타이밍은 개별 소스 파일이 아닌 크레이트 단위입니다. 빌드 보고서를 읽는 방법에 대한 자세한 내용은 <.localized_link href="/guides/features/build-insights/rust">Rust 빌드 인사이트</.localized_link>를 참조하세요.

## 테스트 인사이트

평소와 같이 테스트를 실행하세요.

```sh
tuist cargo test --workspace
```

열기 **테스트** 대시보드에서 문서 테스트를 포함한 통과, 실패 및 무시된 테스트를 확인하세요. Cargo는 스위트 지속 시간을 보고하지만 안정적인 libtest는 테스트별 타이밍을 노출하지 않습니다.

문서 테스트만 실행하려면:

```sh
tuist cargo test --doc
```

<.localized_link href="/guides/features/test-insights/rust">Rust 테스트 인사이트</.localized_link> 및 <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust 불안정한 테스트</.localized_link>에서 자세한 내용을 확인하세요..

## 상표 {#trademarks}

Rust 및 Cargo는 Rust Foundation의 상표입니다. Tuist는 Rust Project 또는 Rust Foundation과 제휴하거나 보증하지 않습니다. 이 가이드의 Rust 로고는 Rust Foundation의 저작권으로, 다음 라이선스에 따라 사용됩니다. [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 그리고 페이지 테마에 맞는 단색으로 표시됩니다.
