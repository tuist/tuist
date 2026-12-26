---
{
  "title": "Struo 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "공유 캐싱, 실시간 빌드 및 테스트 인사이트, 테스트 샤딩, 애플리케이션 프리뷰를 위해 Struo를 Tuist에 연결합니다."
}
---
# Struo 프로젝트 {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 캐시 가능한 스크립트와 빌드 그래프를 실행합니다. Tuist에 연결하여 캐시된 작업을 여러 머신에서 공유하고, 실행 상태를 실시간으로 추적하며, 팀원이 테스트해 볼 수 있도록 애플리케이션을 배포하세요. 기존 프로젝트 소스와 빌드 정의를 그대로 유지하면 됩니다. 통합 설정은 저장소 루트의 `struo.star`에 위치합니다.

## 필수 조건

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 이상 설치되어 있어야 하며, 워크스페이스 또는 캐시 가능한 스크립트가 필요합니다. 다음을 참조하세요: [설치 가이드](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started), 또는 mise로 버전을 고정합니다:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Tuist 계정. Struo 통합에는 Tuist CLI가 필요하지 않습니다.

## struo.toml에서 업그레이드하기 {#upgrading-from-struo-toml}

Struo 4.4.0에서는 저장소 루트에 단일 `struo.star`를 도입하여 `struo.toml`을 대체했습니다. 경고 없이 `struo.toml` 파일을 무시하므로, 해당 파일이 남아 있는 프로젝트는 업데이트 시 Tuist 연결이 끊어집니다. 업데이트하기 전에 모든 `struo.toml`의 설정과 타겟을 루트의 `struo.star`로 이동하세요. 자세한 내용은 [전체 저장소를 위한 단일 struo.star](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 에서 하위 폴더에 타겟을 선언하는 방법을 확인하세요.

## Once에서 업그레이드 {#upgrading-from-once}

Struo는 Once의 새로운 이름입니다. `once.toml` 파일의 설정과 타겟을 저장소 루트의 단일 `struo.star`로 이동하고, mise 핀을 `github:tuist/once`에서 `github:tuist/struo`로 업데이트한 뒤, `once` 명령어를 `struo`로 변경하세요. 스크립트 헤더를 `# once`에서 `# struo`로, 시뱅을 `#!/usr/bin/env -S struo exec -- bash`로 업데이트하세요. `ONCE_*` 환경 변수는 `STRUO_CACHE_PROVIDER`와 같이 `STRUO_*`로 변경합니다. Tuist 자격 증명은 여전히 `TUIST_TOKEN`을 사용합니다..

무시 파일의 `.once/` 항목을 `.struo/`로 변경합니다. 출력물은 이제 `.struo/out/`에 저장되며, 공유 로컬 콘텐츠 캐시는 `$XDG_CACHE_HOME/struo/cas`(기본값 `~/.cache/struo/cas`)를 사용합니다. 캐시 키와 로컬 스토리지에 새 이름이 사용되므로, 이전 캐시 항목을 이동하는 대신 업그레이드 후 로컬 캐시가 초기화된 상태로 시작됩니다. `struo auth login --provider tuist`로 다시 로그인합니다..

이름 변경은 Tuist의 호환성 엔드포인트를 변경하지 않습니다. 실시간 보고는 여전히 `once.events.v1`을 사용하며, 기존 `/api/.../once` 경로는 계속 지원됩니다. 다음을 참조하세요: [업스트림 이름 변경 가이드](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## 프로젝트 연결 {#connect-the-project}

에이전트 기반 설정의 경우, `build_system: "once"`(Struo의 호환성 값)를 사용하여 <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 생성</.localized_link>을 따른 다음, 아래의 수동 프로바이더 바인딩을 사용합니다. 승인된 `TUIST_TOKEN` 또는 Struo가 지원하는 헤드리스 OIDC 인증을 제공하세요. MCP 인증은 Struo에 로그인하지 않습니다. 빌드 자격 증명이 이미 있는 경우 브라우저나 Tuist CLI가 필요하지 않습니다.

대신 대화형 설정을 사용하려면 저장소 루트에서 다음을 실행합니다:

```bash
struo connect --provider tuist --create
```

Struo는 필요할 때 로그인하고, 개인 계정 아래에 Tuist 프로젝트를 생성한 후, 프로바이더 바인딩을 `struo.star`에 기록합니다. 자세한 내용은 [프로젝트 연결](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 다른 계정이나 기존 프로젝트를 선택합니다.

기존 Tuist 프로젝트의 경우, 프로바이더와 캐시 바인딩을 직접 구성합니다:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

`acme`와 `app`을 본인의 계정 및 프로젝트 핸들로 바꿉니다. 승인된 빌드 자격 증명이 제공되면 명령어를 직접 실행하고, 그렇지 않은 경우 대화형으로 인증합니다:

```bash
struo auth login --provider tuist
```

팀원과 CI가 자격 증명이 아닌 대상을 공유할 수 있도록 `struo.star`를 커밋하세요. 각 개발자는 자신의 머신에서 로그인합니다.

## 공유 캐시

로컬 캐시는 채워진 머신에만 도움이 됩니다. Tuist가 구성되면, Struo는 동일한 작업을 다시 실행하는 대신 다른 개발자나 CI에서 생성한 일치하는 결과를 복원할 수 있습니다.

평소와 같이 캐시 가능한 스크립트나 그래프 대상을 실행합니다:

```bash
struo build MyApplication
```

열기 **Struo Cache** 대시보드에서 원격 캐시 활동을 확인합니다. 설정 및 머신 간 재사용 확인을 위해 <.localized_link href="/guides/features/cache/struo">Struo 캐시</.localized_link>를 참조하세요.

## 빌드 인사이트

실행이 시작되면 Struo가 대시보드 링크를 출력합니다. 이 링크를 열어 실행 중 그래프, 작업 상태, 캐시 결정을 추적하세요. 다음을 사용합니다: **빌드** 로컬 및 CI 성능을 비교하고 실패한 작업을 조사합니다. 전체 프로세스 출력을 위해 CI 로그를 유지합니다. 원시 작업 로그 수집은 현재 지원되지 않습니다.

기록되는 내용과 코딩 에이전트 또는 Grafana에서 접근하는 방법은 <.localized_link href="/guides/features/build-insights/struo">Struo 빌드 인사이트</.localized_link>를 참조하세요.

## 테스트 인사이트 및 샤딩

Struo 테스트 대상을 실행합니다:

```bash
struo test
```

열기 **테스트** 보고된 테스트 스위트, 케이스, 소요 시간, 실패를 확인합니다. 결과는 테스트 타겟의 보고 기능에 따라 달라지므로, 테스트 프로세스를 실행하는 작업이 자동으로 케이스별 테스트 보고서가 되는 것은 아닙니다.

테스트 스위트가 단일 머신의 한계를 넘어설 때, 호스팅된 샤드 계획을 생성하고 CI 워커에 배치를 분산하세요. <.localized_link href="/guides/features/test-insights/struo">Struo 테스트 인사이트</.localized_link> 및 <.localized_link href="/guides/features/test-sharding/struo">Struo 테스트 샤딩</.localized_link>을 참조하세요..

## 프리뷰 및 번들 크기

지원되는 Android, Apple 시뮬레이터 및 macOS 애플리케이션을 배포하려면 동일한 프로바이더에 아티팩트 바인딩을 추가하세요. Struo는 하나의 `use_infrastructure` 호출만 허용하므로, 기존 호출에 `artifacts`를 추가합니다.

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

반환된 링크로 프로젝트의 프리뷰를 열 수 있습니다. 처리에는 약간의 시간이 걸릴 수 있습니다. 서명 요구 사항 및 빌드 후 선택적 게시에 대한 자세한 내용은 <.localized_link href="/guides/features/previews/struo">Struo 프리뷰</.localized_link>를 참조하세요.

번들 크기를 추적하려면 빌드된 `.app`에 대해 Tuist CLI를 별도로 사용합니다., `.ipa`, `.xcarchive`, `.apk` 또는 `.aab`에 대해서도 동일하게 적용됩니다. <.localized_link href="/guides/features/bundle-insights">Apple 또는 Android 번들 인사이트 가이드</.localized_link>를 따르세요. Struo 아티팩트를 게시한다고 해서 번들 크기 보고서가 자동으로 업로드되는 것은 아닙니다.

## 지속적 통합

`TUIST_TOKEN`에 프로젝트 작업이 승인된 계정 토큰을 설정하거나, 지원되는 CI 프로바이더의 OpenID Connect ID를 통해 인증합니다.

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

GitHub Actions에서는 작업에 `id-token: write` 및 `contents: read` 권한을 부여하세요. 예시는 <.localized_link href="/guides/integrations/continuous-integration#struo">지속적 통합에서의 Struo</.localized_link>를 참조하세요. 개인 개발자 로그인은 CI 자격 증명이 아닙니다.

## 원격 실행

원격 실행이 활성화된 계정은 Tuist의 Linux 워커에서 적합한 그래프 명령 작업을 실행할 수도 있습니다. 이는 캐시된 결과 공유 및 전체 CI 워크플로 실행과는 별개입니다. 워커 요구 사항 및 설정에 대한 자세한 내용은 <.localized_link href="/guides/features/runners/struo">Struo 원격 실행</.localized_link>을 참조하세요.
