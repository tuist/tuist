---
{
  "title": "Bazel 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "BUILD 파일을 변경하지 않고도 Bazel 워크스페이스를 Tuist에 연결하여 공유 원격 캐시와 CI 전반의 빌드 및 테스트 인사이트를 활용할 수 있습니다."
}
---
# Bazel 프로젝트 {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

기존 Bazel 워크스페이스를 Tuist에 연결하려면 다음 경로를 따르세요. Tuist는  [Remote Execution API](https://github.com/bazelbuild/remote-apis) 캐시를 원격 캐시로 노출하며, 모든 빌드와 테스트를 대시보드에서 확인할 수 있는 데이터로 변환하는 Build Event Service 스트림도 제공합니다. Tuist가 Bazel에 추가하는 기능에 대한 개요는  [Tuist와 Bazel](https://tuist.dev/build-systems/bazel) 문서를 참조하세요. 다른 Bazel 제공업체에서 전환하는 경우,  [BuildBuddy](https://tuist.dev/compare/buildbuddy) 및 [EngFlow](https://tuist.dev/compare/engflow)  비교 문서에서 변경 사항을 확인할 수 있습니다.

아래 각 섹션은 현재 부족한 부분으로 시작하여, 이를 해결하는 기능을 안내합니다.

## 필수 조건

- Bazel 워크스페이스(루트에 `WORKSPACE` 또는 `MODULE.bazel` 파일 존재) 및 `PATH`에 등록된 Bazel.
- <.localized_link href="/guides/install-tuist">Tuist 명령줄 인터페이스</.localized_link>.

## 워크스페이스 연결

Agent 기반 설정의 경우, `build_system: "bazel"` 옵션을 사용하여 <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 생성</.localized_link>을 진행한 뒤 `get_bazel_integration_guide`를 호출하세요. 이 과정은 `tuist.toml`에 기존 프로젝트를 바인딩하고, `tuist bazel setup`을 통해 Bazel을 구성하며, MCP를 통해 캐시 및 빌드 증거를 검증합니다. 인증된 `TUIST_TOKEN` 또는 지원되는 워크로드 ID를 사용하면 브라우저 로그인을 건너뛸 수 있습니다. 설정 및 자격 증명 도우미에는 여전히 Tuist CLI가 필요합니다.

대화형 설정을 원할 경우:

Bazel 워크스페이스 루트에서 `tuist init`을 실행합니다. Tuist는 `WORKSPACE` /  또는 `MODULE.bazel`을 감지하고  **Bazel 워크스페이스 통합**. 브라우저에서 인증을 진행한 후 프로젝트를 소유할 계정을 선택합니다.

```bash
tuist init
```

MCP 대신 CLI 설정을 선택하는 경우, 먼저 CLI를 인증한 다음 비대화형 양식을 사용합니다.

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

init이 완료되면 Tuist는 다음 작업을 수행합니다.

1. 프로젝트 핸들이 포함된 `tuist.toml` 파일을 워크스페이스 루트에 작성합니다.
2. 가장 가까운 Tuist 캐시 지역에 연결되고 워크스페이스별 자격 증명 도우미를 통해 인증되도록 `.bazelrc` 옆에 `.bazelrc.tuist` 파일을 작성합니다.
3. `.bazelrc`에 `try-import %workspace%/.bazelrc.tuist` 줄을 추가합니다..

`try-import` 줄을 커밋하세요. 이 줄은 모든 머신에서 동일합니다. `.bazelrc.tuist`는 `.gitignore`에 추가하세요. 자격 증명 도우미 경로는 사용자별이며 캐시 지역은 위치별로 다르므로 공유해서는 안 됩니다.

워크스페이스가 연결되면 아래의 모든 기능이 자동으로 활성화됩니다.

## 원격 캐시

Bazel의 로컬 디스크 캐시는 `~/.cache/bazel`(또는 `--disk_cache`가 가리키는 위치)에 저장됩니다. 한 개발자의 머신에서 발생한 캐시 히트는 다른 사람에게 전달되지 않으며, CI 작업 컨테이너는 매번 빈 캐시에서 시작합니다.

Bazel의  [Remote Execution API](https://github.com/bazelbuild/remote-apis) 는 동일한 캐시를 공유 엔드포인트로 확장하기 위한 프로토콜입니다. Tuist는 이 프로토콜을 지원합니다. `.bazelrc.tuist`가 준비되면 Bazel은 출력이 이미 공유 캐시에 있는 작업은 건너뛰고 대신 다운로드합니다. 한 머신의 작업 결과는 동일한 리비전을 빌드하는 모든 다른 머신에 이점을 제공합니다.

동일한 리비전에 대해 두 번의 클린 빌드로 검증합니다(로컬 2회, 또는 로컬 1회 + CI 1회).

```bash
bazel clean
bazel build //...
```

두 번째 실행 요약에서 캐시 히트가 보고되어야 합니다. 대시보드에서  **캐시** 를 열어 시간에 따른 히트율을 확인하세요.

## 빌드 및 테스트 인사이트

Bazel의 빌드 이벤트 스트림과 테스트별 XML 보고서는 호출마다 생성됩니다. 일주일 동안 타겟 수준의 소요 시간을 비교하거나 여러 CI 실행에서 불안정해진 테스트를 발견하려면 이러한 이벤트를 어딘가에 수집하고 집계해야 합니다.

Bazel이 이미 내보내는 Build Event Service 프로토콜은 바로 이런 목적으로 설계되었습니다. `tuist init`이 작성한 `.bazelrc.tuist`는 Tuist로 BES 스트림을 구성하므로, 다음 `bazel build`와 `bazel test`부터 빌드 및 테스트 인사이트가 흐르기 시작합니다. 추가로 구성할 것이 없습니다. 여세요 **빌드** 및 **테스트** 대시보드에서 데이터를 확인하세요.

## 팀과 함께하기

캐시 히트와 인사이트는 프로젝트에 연결된 사람이 많을수록 그 효과가 커집니다. 대시보드의 계정 설정에서 팀원을 조직에 초대하고 <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>(Google, Okta, Microsoft)을 설정하여, 온보딩을 일일이 `tuist auth login`을 실행하는 대신 클릭 한 번으로 완료할 수 있도록 하세요..
