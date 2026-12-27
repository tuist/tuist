---
{
  "title": "릴리스",
  "titleTemplate": ":title | 기여자 | Tuist",
  "description": "Tuist의 지속적 릴리스 프로세스 작동 방식 알아보기"
}
---
# 릴리스

Tuist는 변경 사항이 main 브랜치에 병합됨에 따라 자동으로 새 버전을 게시합니다. CLI, 서버, Kura 캐시 서버는 모두 릴리스 채널(카나리, 릴리스 후보, 안정)을 통해 배포되므로 권장 설치 버전은 안정적이고 천천히 업데이트됩니다. 릴리스 후보를 생성하고 안정 버전으로 승격하는 것은 매주 신중하게 진행됩니다. 앱은 지속적으로 릴리스됩니다(iOS 앱은 TestFlight로만 지속 배포됩니다. 자세한 내용은 [여기](#app-store-release)).

## 개요

다음 주요 구성 요소를 릴리스합니다:
- **Tuist CLI** - 카나리, 릴리스 후보, 안정 채널을 통해 배포되는 명령줄 도구 [채널](#release-channels)
- **Tuist Server** - CLI와 동일한 채널 모델을 통해 배포되는 백엔드 서비스
- **Kura** - CLI와 동일한 채널 모델을 통해 배포되는 캐시 서버
- **Tuist 앱** - macOS 및 iOS 앱으로, 지속적으로 릴리스됩니다(iOS 앱은 TestFlight로만 지속 배포됩니다. 자세한 내용은 [여기](#app-store-release))

다음으로 푸시할 때마다 `main` CLI, 서버, Kura의 카나리 사전 릴리스가 게시됩니다. 각 구성 요소의 안정 릴리스는 관리자가 충분히 검증된 릴리스 후보를 승격할 때만 생성되며, 주간 스케줄에 따라 세 가지 릴리스가 동시에 진행됩니다( [릴리스 채널](#release-channels)). 앱은 다음으로 푸시할 때마다 안정 버전을 게시합니다 `main`.

## 작동 방식

### 1. 커밋 규칙

저희는 [Conventional Commits](https://www.conventionalcommits.org/) 규칙을 사용하여 커밋 메시지를 구조화합니다. 이를 통해 도구에서 변경 사항의 특성을 이해하고, 버전 업데이트를 결정하며, 적절한 변경 로그를 생성할 수 있습니다.

형식: `type(scope): description`

#### 커밋 유형 및 영향

| 유형 | 설명 | 버전 영향 | 예시 |
|------|-------------|----------------|---------|
| `feat` | 새로운 기능 또는 역량 | 마이너 버전 업데이트(x.Y.z) | `feat(cli): add support for Swift 6` |
| `fix` | 버그 수정 | 패치 버전 업데이트(x.y.Z) | `fix(app): resolve crash when opening projects` |
| `docs` | 문서 변경 | 릴리스 없음 | `docs: update installation guide` |
| `style` | 코드 스타일 변경 | 릴리스 없음 | `style: format code with swiftformat` |
| `refactor` | 코드 리팩토링 | 릴리스 없음 | `refactor(server): simplify auth logic` |
| `perf` | 성능 개선 | 패치 버전 업 | `perf(cli): optimize dependency resolution` |
| `test` | 테스트 추가/변경 | 릴리스 없음 | `test: add unit tests for cache` |
| `chore` | 유지보수 작업 | 릴리스 없음 | `chore: update dependencies` |
| `ci` | CI/CD 변경 | 릴리스 없음 | `ci: add workflow for releases` |

CLI의 경우, 이러한 버전 업은 캐너리 버전과 변경 로그 그룹화를 결정합니다. 안정적인 CLI 버전은 마이너 라인(`X.Y.0`)을 수동으로 분기하며, 안정적인 패치(`X.Y.Z`)는 백포트에서만 제공되므로 `feat` 또는 `fix` 즉시 안정적인 릴리스로 제공되기보다 아래 채널 흐름을 통해 CLI 사용자에게 전달됩니다.

#### 호환성 중단 변경 사항

주요 변경 사항은 메이저 버전 업(X.0.0)을 유발하며, 커밋 본문에 명시해야 합니다.

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. 변경 사항 감지

각 컴포넌트는 [git cliff](https://git-cliff.org/) 를 사용해 다음을 수행합니다:
- 마지막 릴리스 이후의 커밋 분석
- 범위별 커밋 필터링(cli, app, server)
- 릴리스 가능한 변경 사항 여부 확인
- 변경 로그 자동 생성

### 3. 릴리스 파이프라인

릴리스 가능한 변경 사항이 감지되면:

1. **버전 계산**: 파이프라인이 다음 버전 번호를 결정합니다
2. **변경 로그 생성**: git cliff가 커밋 메시지에서 변경 내역을 생성합니다
3. **빌드 프로세스**: 컴포넌트가 빌드되고 테스트됩니다
4. **아티팩트 생성**: CLI 번들, 체크섬 등 릴리스별 자산이 생성되며, `tuist.spec.json` 다음에서 생성된 CLI 사양 `tuist --experimental-dump-help`
5. **릴리스 생성**: 아티팩트가 포함된 GitHub 릴리스가 생성됩니다
6. **배포**: 패키지 매니저(예: CLI용 Homebrew)에 업데이트가 푸시됩니다

앱의 경우 모든 병합 시 안정적인 릴리스가 생성됩니다. CLI, 서버 및 Kura의 경우 동일한 자동 파이프라인이 **카나리** 사전 릴리스 전용입니다. 릴리스 후보 및 안정 릴리스는 주간 릴리스 열차에서 분기됩니다(참조: [릴리스 채널](#release-channels)).

### 4. 스코프 필터링

각 컴포넌트는 관련 변경 사항이 있을 때만 릴리스됩니다.

- **CLI**: 다음 커밋: `(cli)` 스코프 또는 스코프 없음
- **App**: 다음 커밋: `(app)` 스코프
- **Server**: 다음 커밋: `(server)` 스코프

## 릴리스 채널

CLI, Server, Kura는 매 푸시 시 안정 릴리스로 승격되지 않습니다. `main`. 각 컴포넌트는 세 가지 채널을 통해 배포되므로 권장 설치본은 안정적이고 천천히 업데이트되는 반면, 얼리 어답터는 커밋별 빌드를 유지할 수 있습니다. 사용자 대상 설명서는 다음 위치에 있습니다. <.localized_link href="/cli/release/channels">CLI 릴리스 채널</.localized_link> 및 <.localized_link href="/guides/server/self-host/release/channels">Server 릴리스 채널</.localized_link>; 이 섹션은 관리자 런북입니다.

모든 컴포넌트는 동일한 세 가지 채널을 사용합니다.

| 채널 | 버전 | 분기 기준 |
|---------|---------|--------|
| 카나리 | `X.Y.0-canary.N` | 자동, 컴포넌트에 영향을 주는 푸시 시마다 `main` (`<component>-release.yml`; Kura의 경우 다음에 의해 호출됨 `server-production-deployment.yml` 다음일 때 `kura/` 호출합니다) |
| 릴리스 후보 | `X.Y.0-rc.N` | 매주 월요일, 또는 수동으로 `releases/<component>-<major>.<minor>.x` 브랜치(`<component>-rc.yml`) |
| 안정 | `X.Y.Z` | 매주 월요일, 또는 수동으로 충분히 검증된 RC를 승격하여(`<component>-promote.yml`); 패치는 다음을 통해 `<component>-backport.yml` |

카나리 및 RC 빌드는 GitHub 사전 릴리스로 게시됩니다("최신"으로 표시되지 않으며, `:latest`  GHCR에서 태그가 이동하지 않으며, CLI는 Homebrew에 푸시되지 않습니다). 따라서 패키지 관리자와 이미지 리졸버는 명시적으로 옵트인한 경우에만 이를 가져옵니다. 카나리는 항상 아직 출시되지 않은 다음 마이너 버전을 대상으로 합니다. RC 라인이 분기되면, `main`의 카나리는 다음 마이너 버전으로 이동합니다.

호스팅 Tuist는 안정 릴리스 열차를 기다리지 않습니다. 서버는 커밋마다 배포되며, 호스팅 카나리 및 프로덕션은 최신 Kura 카나리를 실행합니다. 배포 캐스케이드는 배포 전에 해당 카나리 자체를 게시하므로, `kura-release.yml` 자체 트리거가 없습니다. Kura 릴리스 툴링만 변경하는 경우(`mise/tasks/kura/**`,  `kura-*.yml` 워크플로)는 카나리를 생성하지 않습니다.

버전 번호를 직접 선택하지 않습니다. 각 채널의 다음 버전은 기존 git 태그로부터  `mise/tasks/<component>/release/channel-version.sh`, 아래 워크플로에서 이를 호출합니다.

릴리스 브랜치는 컴포넌트별로 네임스페이스가 지정됩니다(`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` CLI의 경우). 따라서 세 컴포넌트의 라인이 같은 마이너 버전에서 충돌하지 않습니다.

### 주간 스케줄

매주 월요일 06:00 UTC에 세 컴포넌트의 promote 작업이 일제히 실행됩니다. **CLI Promote to Stable**, **Server Promote to Stable**, 및 **Kura Promote to Stable**. 각 작업은 아직 안정화되지 않은 최신 RC 라인을 승격하며, 이는 보통 전 주 월요일에 생성된 라인입니다. 해당 라인이 없으면 해당 작업은 아무것도 게시하지 않습니다.

promote가 완료되면, 결과에 상관없이 일치하는  **Release Candidate** 워크플로(`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`)가  `workflow_run` 을(를) 통해 실행되어 다음 라인을  `main`.

예약된 실행 중 하나라도 실패하거나 취소되면 Slack에 메시지가 게시됩니다. 릴리스 브랜치에 최신 RC 이후의 커밋이 있으면 promote가 실패합니다. 해당 라인을 배포하려면 새로운 RC를 생성하여 수동으로 promote해야 합니다. 그렇지 않으면 다음 주 월요일에 더 최신 라인을 promote합니다.

### 릴리스 후보 생성

주간 스케줄 외에 새로운 라인을 생성하려면(아래에서 컴포넌트의 워크플로 이름으로 대체):

1. 실행 **&lt;Component&gt; Release Candidate** 워크플로(예: `server-rc.yml`)를 빈  `branch`  입력으로 실행합니다.
2. 이 작업은  `X.Y.0-rc.1` 을(를) 배포하며, 성공하면 보호된  `releases/<component>-X.Y.x`  브랜치를 빌드된 커밋에 생성합니다.

soaking 라인에 중요한 수정 사항이나 회귀를 반영하려면 PR을 통해 릴리스 브랜치로 체리픽합니다(백포트와 동일한 흐름이며, CI는 절대 체리픽하지 않습니다). 그런 다음 RC를 반복합니다.

1. 분기 `releases/<component>-X.Y.x`에서 브랜치를 분기하고, 수정 사항을 체리픽한 후, 릴리스 브랜치로 PR을 생성하여 충돌을 해결하고 병합합니다.
2. 실행 **Release Candidate**  워크플로를 다시  `branch=releases/<component>-X.Y.x`(으)로 실행합니다. 이렇게 하면  `X.Y.0-rc.(N+1)` 이 브랜치 HEAD에서 배포됩니다.

soaking 라인은 기능 동결 상태입니다. 중요한 수정 사항과 회귀만 반영됩니다.

### 안정 버전으로 승격

주간 일정 외에 릴리즈 라인을 안정 버전으로 승격하려면 RC가 문제없이 검증된 후:

1. 실행 **&lt;Component&gt; Promote to Stable** 워크플로(예: `server-promote.yml`)를 다음 값으로 `branch=releases/<component>-X.Y.x`.
2. semver 태그가 지정된 이미지를 다음 태그로 게시하고 `make_latest=true`, GHCR의 `:latest` 태그와 GitHub "Latest" 포인터를 이동합니다. CLI는 추가로 Homebrew 포뮬라를 업데이트합니다.

승격은 브랜치 HEAD가 최신 RC가 가리키는 커밋과 정확히 일치하지 않으면 실행되지 않습니다. 따라서 마지막 RC 이후 라인에 수정 사항이 병합된 경우, 안정 버전으로 배포하기 전에 새 RC를 생성하고 검증 과정을 거쳐야 합니다.

### 안정 라인으로 수정 사항 백포트

라인이 안정 상태가 되면, CLI 전용 **Backport Release** 워크플로(`cli-backport.yml`): 수정 사항을 다음 브랜치로 체리픽한 후 `releases/X.Y.x` PR을 통해 반영한 다음, 해당 브랜치로 워크플로를 실행하여 `X.Y.(Z+1)`. 백포트는 "Latest" 포인터나 Homebrew 포뮬라를 절대 이동시키지 않습니다. 동시에 두 개의 라인이 유지 관리됩니다. 현재 라인은 회귀 및 보안 수정 사항을, 이전 라인은 중요 및 보안 수정 사항만 반영합니다. 기타 버그 수정 사항은 백포트되지 않으며 다음 마이너 버전에서 배포됩니다.

서버 및 Kura의 경우 **Server Backport Release** (`server-backport.yml`) 또는 **Kura Backport Release** (`kura-backport.yml`)를 사용합니다. 승격은 RC의 `X.Y.0` 만 게시하며 이미 안정화된 라인을 패치할 수 없습니다.

1. 선택한 `X.Y` 라인에서 마지막으로 게시된 안정 컴포넌트 태그를 시작점으로 하여 기존 `releases/server-X.Y.x` 또는 `releases/kura-X.Y.x` 브랜치로 정밀한 수정 PR을 생성합니다. 최신 마이너 또는 메이저 릴리즈가 유지 관리 중인 라인의 패치를 막지는 않습니다. 관련 없는 main 변경 사항은 포함하지 마세요.
2. 소스 PR을 검토하고 병합한 후, 원격 릴리즈 브랜치를 가져와 **최종 병합 팁을**, 컴포넌트의 지원 플랫폼 및 TLS 양성/음성 컨트롤을 포함합니다. 통과된 병합 전 헤드는 다른 스쿼시 또는 병합 커밋의 자격을 부여하지 않습니다.
3. 별도의 게시 승인이 이루어지면, 일치하는 백포트 워크플로를 **main에서**, 설정 `source_sha` 정확하게 검증된 해당 병합 팁으로, `base_tag` 현재 안정 태그( `server@X.Y.Z` 또는 `kura@X.Y.Z` 등)로 설정합니다. 워크플로는 `X.Y.(Z+1)`; 운영자는 마이너 버전업을 직접 선택하거나 카나리 콘텐츠를 승격시키지 않습니다.

계획 단계에서는 정확한 원격 브랜치와 기본 태그를 새로 고치고, 선택한 소스가 브랜치 팁과 동일해야 하며, 변경되지 않은 소스나 컴포넌트 외부의 변경 사항, 신뢰 정책 입력 및 검증을 거부하고, 확인된 기본 커밋을 고정합니다. main 소스 컨트롤은 버전화된 이미지 및 GitHub 게시 직전에 해당 검사를 반복합니다. 소스 브랜치, 안정 기본 또는 사용 가능한 버전이 변경되면 새 소스로 대체하지 말고 중단하고 다시 검증해야 합니다.

백포트는 GitHub의 "Latest" 포인터나 GHCR을 이동시키지 않고 기존 멀티 플랫폼 게시자를 사용합니다. `:latest`. 게시는 호스팅 배포와 별개입니다. 이 워크플로는 호스팅 서버나 Kura 플릿을 승격하거나, 카나리 수용 단계를 우회하거나, 설치된 런타임을 검증하지 않습니다. 빌드 헬퍼와 Dockerfile은 여전히 선택한 안정 소스에서 가져옵니다. 제어는 자격 증명 없는 빌드 작업이 아닌 게시 게이트입니다. 빌드는 최종 게이트 전에 태그가 없는 이미지 다이제스트를 업로드할 수 있습니다. 이미지 및 GitHub 게시는 원자적이지 않습니다. 이미지 태그가 게시된 후 나중에 실행되는 게이트가 실패하면, 부분 릴리스를 검사하고 원래 소스와 아티팩트를 유지해야 합니다. 기존 릴리스를 교체하거나 해당 태그 아래에 다른 바이트를 사용해서는 안 됩니다.

## 좋은 커밋 메시지 작성하기

커밋 메시지는 릴리스 노트에 직접 반영되므로, 명확하고 설명적인 메시지를 작성하는 것이 중요합니다.

### 권장 사항:
- 현재 시제 사용: "added feature"가 아닌 "add feature"
- 간결하면서도 설명적으로 작성
- 변경 사항이 특정 컴포넌트에 국한되는 경우 범위 포함
- 해당되는 경우 이슈 참조: `fix(cli): resolve build cache issue (#1234)`

### 비권장 사항:
- "fix bug" 또는 "update code"와 같은 모호한 메시지 사용
- 하나의 커밋에 여러 관련 없는 변경 사항 혼합
- 호환성 중단 변경 사항 정보 포함 누락

### 호환성 중단 변경 사항

호환성 중단 변경 사항의 경우 다음을 포함하세요. `BREAKING CHANGE:` 커밋 본문에 포함:

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## 릴리스 워크플로

CLI, 서버, Kura는 각각 동일한 구조를 따르는 자체 채널 워크플로 세트를 가지고 있습니다.

- `<component>-release.yml` - 컴포넌트에 영향을 미치는 모든 푸시에서 카나리를 게시 `main` (Kura의 워크플로는 재사용 가능한 워크플로로, `server-production-deployment.yml` 변경 시 `kura/` 호출합니다)
- `<component>-rc.yml` - 매주 월요일 릴리스 후보를 생성합니다( `workflow_run` 승격 후), 또는 수동으로 생성하거나 반복
- `<component>-promote.yml` - 매주 월요일 06:00 UTC에 대기 중인 RC를 안정 버전으로 승격하거나, 충분히 검증된 RC를 수동으로 승격
- `<component>-build-publish.yml` - 위의 세 가지가 호출하는 공유 빌드 및 게시 파이프라인

CLI, 서버, Kura에는 추가로 `<component>-backport.yml` 안정 버전 라인에 대한 패치 생성 워크플로가 있습니다. 모든 컴포넌트의 워크플로는 하나의 `<component>-publish` 동시성 그룹을 통해 순차적으로 실행되므로 버전 확인 및 태깅이 경쟁하지 않습니다. Kura는 예외로, 카나리는 `kura-canary-publish` 를 사용하고, RC, 승격, 백포트는 `kura-stable-publish`를 사용하여 긴 안정 빌드가 배포 캐스케이드를 지연시키지 않습니다. 태그 네임스페이스가 분리되어 있으므로 두 그룹은 충돌할 수 없습니다.

Helm 차트 및 인프라 이미지(CAPI operator, runners controller, xcresult processor image, linux runner image 등)는 여전히 `.github/workflows/server-production-deployment.yml`를 통해 릴리스됩니다. 다음으로의 푸시에서 실행되며 `main` 호스팅 배포를 위해 카나리 → 수용 테스트 → 프로덕션 단계로 진행되며, 변경되는 대로 해당 인프라 컴포넌트를 게시합니다. 앱, 캐시, Gradle 플러그인, skills, Noora 및 독립 실행형 인프라 컨트롤러는 각각 전용 `*-release.yml` 워크플로를 가지고 있습니다. 이 모두는 변경 사항 감지를 공유합니다. `mise/tasks/release/components.json` 각 컴포넌트의 태그 접두사와 포함 경로를 선언하며, git cliff는 일치하는 커밋을 릴리스 노트로 변환합니다.

CLI 빌드(`cli-build-publish.yml`)는 또한 `tuist.spec.json` 아티팩트를 생성 및 게시합니다( `tuist --experimental-dump-help`에서 생성)하여 다운스트림 툴링이 명령 인터페이스를 사용할 수 있도록 합니다.

## 릴리스 모니터링

다음 경로를 통해 릴리스를 모니터링할 수 있습니다:
- [GitHub Releases 페이지](https://github.com/tuist/tuist/releases)
- 워크플로 실행을 위한 GitHub Actions 탭
- 각 컴포넌트 디렉터리의 변경 로그 파일

## 이점

이 지속적인 릴리스 방식은 다음과 같은 이점을 제공합니다:

- **빠른 전달**: 병합 후 즉시 사용자에게 변경 사항이 전달됩니다
- **병목 현상 감소**: 수동 릴리스를 기다릴 필요 없음
- **명확한 커뮤니케이션**: 커밋 메시지에서 자동 생성되는 변경 내역
- **일관된 프로세스**: 모든 컴포넌트에 동일한 릴리스 흐름
- **품질 보증**: 테스트된 변경 사항만 릴리스

## 문제 해결

릴리스가 실패한 경우:

1. 실패한 워크플로의 GitHub Actions 로그 확인
2. 커밋 메시지가 규칙 형식을 따르는지 확인
3. 모든 테스트가 통과하는지 확인
4. 컴포넌트가 성공적으로 빌드되는지 확인

즉시 릴리스가 필요한 긴급 수정 사항의 경우:
1. 커밋에 명확한 범위가 지정되어 있는지 확인
2. 병합 후 릴리스 워크플로 모니터링
3. 서버 또는 앱의 경우 다음 푸시 시 수정 사항이 배포됩니다. 필요시 수동 릴리스를 트리거하세요
4. CLI의 경우 수정 사항이 자동으로 카나리에 반영됩니다. 안정 버전 사용자에게 제공하려면 유지 관리 중인 안정 라인으로 백포트하세요( [안정 라인으로 수정 사항 백포트](#backporting-fixes-to-a-stable-line))

## App Store 릴리스

CLI와 서버는 위에서 설명한 지속적인 릴리스 프로세스를 따르지만, **iOS 앱** 은 Apple의 App Store 리뷰 프로세스로 인해 예외가 적용됩니다:

- **수동 릴리스**: iOS 앱 릴리스는 App Store에 수동으로 제출해야 합니다
- **리뷰 지연**: 각 릴리스는 Apple의 검토 과정을 거쳐야 하며, 이 과정은 1-7일 정도 소요될 수 있습니다
- **변경 사항 일괄 적용**: 각 iOS 릴리스에는 보통 여러 변경 사항이 함께 번들링됩니다
- **TestFlight**: 베타 버전은 App Store 릴리스 전에 TestFlight를 통해 배포될 수 있습니다
- **릴리스 노트**: App Store 가이드라인에 맞게 특별히 작성되어야 합니다

iOS 앱 역시 동일한 커밋 규칙을 따르며 changelog 생성에 git cliff를 사용하지만, 실제 사용자 배포는 비교적 낮은 빈도의 수동 일정에 따라 진행됩니다.
