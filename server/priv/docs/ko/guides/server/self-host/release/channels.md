---
{
  "title": "릴리스 채널",
  "titleTemplate": ":title | 셀프 호스팅 | 서버 | 가이드 | Tuist",
  "description": "Tuist가 카나리, 릴리스 후보, 스테이블 채널을 통해 서버 및 Kura Docker 이미지를 배포하는 방식과 신뢰할 수 있는 라인에 배포를 고정하는 방법."
}
---

# 릴리스 채널 {#release-channels}

Tuist 서버와 Kura 캐시 서버는 서로 다른 안정성 보장을 제공하는 세 가지 GHCR 이미지 채널을 통해 배포됩니다. 권장 설치 채널은 **stable** 이며 일주일에 한 번씩 업데이트됩니다. 기능이 `main`에 병합될 때마다 바로 업데이트되지 않으므로, 업그레이드 시 더 이상 관련 없는 변경 사항을 한꺼번에 반영할 필요가 없습니다. 얼리 어답터는 여전히 커밋별 빌드를 실행할 수 있으며, **canary**, 및 **release candidate** 채널을 통해 안정화되기 전에 예정된 라인을 미리 검증할 수 있습니다.

서버와 Kura는 모두 동일한 주간 주기에 맞춰 진행되며, <.localized_link href="/cli/release/channels">Tuist CLI의 릴리스 일정</.localized_link>과 정확히 일치하여 배포됩니다..

## 현재 릴리스 {#live-release-status}

각 컴포넌트의 현재 릴리스는 아래와 같습니다. 패치 및 백포트를 포함한 향후 릴리스 일정과 최근 릴리스에 대해서는 <.localized_link href="/guides/server/self-host/release/calendar">릴리스 캘린더</.localized_link>를 참조하세요.

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## 채널 {#the-channels}

| 채널 | 버전 형식 | 업데이트 주기 | `:latest` 이동? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (예: `1.351.0-canary.5`) | `main`의 모든 커밋 | 아니요, 명시적 옵트인 필요 |
| Release candidate | `X.Y.0-rc.N` (예: `1.351.0-rc.1`) | 매주 월요일 `main`에서 분기되어 검증 기간을 거침 ~1주 | 아니요, 명시적 옵트인 필요 |
| Stable | `X.Y.Z` (예: `1.350.2`, `1.351.0`) | 검증 기간이 깨끗이 종료된 후 매주 월요일 승격 | **예** |

Canary 및 release candidate 빌드는 GitHub 사전 릴리스로 게시됩니다. `:latest`를 해결할 때 사전 릴리스를 제외하는 도구는 이를 건너뛰므로, 명시적으로 요청하지 않는 한 이러한 버전이 적용되지 않습니다.

### Canary {#canary}

`main`의 모든 커밋은 canary 이미지를 게시합니다. Canary는 항상 **다음 릴리스되지 않은 마이너 버전을 나타내며,**: 릴리스를 위해 라인이 분기되면 `main`은 다음 마이너 버전으로 진행됩니다(예: `1.350.0-canary.42`에서 `1.351.0-canary.1`로). Canary는 프로덕션을 미러링하는 스테이징 환경에 적합한 채널이며, 회귀에 대한 가능한 한 빠른 신호를 제공하거나 보고한 수정 사항이 stable에 도달하기 전에 예상대로 동작하는지 검증하는 데 사용할 수 있습니다.

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Release candidate {#release-candidate}

마이너 버전이 배포될 준비가 되면 해당 라인은 보호된 `releases/server-<major>.<minor>.x`(또는 `releases/kura-<major>.<minor>.x`) 브랜치에 동결되고 `X.Y.0-rc.1`로 게시됩니다. 이 라인은 기능 동결 상태이며, 중요한 수정 및 회귀 사항만 체리픽되고, 승인된 각 수정 사항은 릴리스 후보를 반복합니다(`-rc.2`, `-rc.3` 등). 검증 기간이 문제없이 종료되면 다음 주 월요일에 해당 라인이 stable로 승격됩니다.

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Stable {#stable}

Stable은 권장되는 채널이며 모든 문서에서 가리키는 채널입니다. stable 마이너 버전(`X.Y.0`)은 릴리스 후보가 문제없이 검증 기간을 거친 후에만 게시되며, **아님** `main`에 새로운 기능이 병합될 때 진행되지 않습니다. 패치(`X.Y.1`, , `X.Y.2` 등)는 안정 버전 라인에서 이전 버전으로 이식된 수정 사항만 포함하며, 새로운 기능은 절대 포함하지 않습니다. `:latest`는 안정 버전으로 승격될 때만 업데이트됩니다.

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## 월요일 릴리스 트레인 {#the-monday-train}

매주 월요일 06:00 UTC에 세 구성 요소의 릴리스 트레인이 일제히 실행됩니다.

1. **06:00 UTC**  - 승격 작업이 실행됩니다. 각 작업은 아직 안정 버전이 아닌 최신 릴리스 후보 라인을 승격시키며(보통 이전 주 월요일에 생성된 라인), 해당 라인이 없으면 아무 작업도 수행하지 않습니다.
2. **각 승격이 완료된 후**  - 릴리스 후보 작업이 `main`에서 다음 라인을 생성하므로, 새로 생성된 라인은 동일한 실행에서 승격되지 않습니다.

승격에 실패하면 다음 라인 생성이 보류됩니다. 최신 안정 버전보다 높은 릴리스 후보 라인 중 가장 높은 버전만 선택되므로, 실패 위에 다음 라인을 생성하면 배포되지 않은 라인이 고립됩니다. 다음 주 월요일에 보류된 라인이 자동으로 재시도됩니다.

## 채널 고정 {#pinning-a-channel}

배포 매니페스트, Helm 값 또는 Docker Compose 파일에 원하는 특정 태그를 고정하세요. Helm 차트를 사용한 예시:

```yaml
server:
  image:
    repository: ghcr.io/tuist/tuist
    tag: "1.350.2"          # Pinned to a stable patch
    # tag: "1.351.0-rc.1"   # Or opt into a release candidate to soak it
    # tag: "1.351.0-canary.5" # Or opt into a specific canary build

kuraRuntime:
  image:
    repository: ghcr.io/tuist/kura
    tag: "0.54.0"           # Same three channels apply to Kura
```

`ghcr.io/tuist/tuist`와 `ghcr.io/tuist/kura` 모두에서 `:latest`는 최신 안정 버전을 추적하며, 월요일 승격 시에만 업데이트됩니다. `:latest`를 고정하면 태그를 업데이트할 필요 없이 매주 안정 버전 배포 주기를 따를 수 있으며, 특정 버전을 고정하면 업그레이드 시점을 완전히 제어할 수 있습니다.

## 권장 전략 {#recommended-strategy}

채널은 '최신 수정 사항 적용'과 '최신 기능 적용'을 분리할 수 있도록 존재합니다. 안전하고 수고가 적게 드는 기본 전략은 다음과 같습니다.

1. **프로덕션을 안정 마이너 버전에 고정**, 예를 들어 `ghcr.io/tuist/tuist:1.351`로 설정합니다. 해당 라인은 이전 버전에서 이식된 수정 사항만 수신하고 새로운 기능은 수신하지 않으므로 일상적인 업그레이드 위험이 낮습니다. 다음 마이너 버전을 도입할 준비가 되면 고정을 업데이트하세요.
2. **카나리 또는 특정 릴리스 후보 태그로 스테이징 환경을 실행하세요.** 스테이징은 사용자에게 전달될 수 있는 회귀 문제를 조기에 발견하며, 스테이징이 `main`에 가까울수록 더 빨리 문제를 찾을 수 있습니다. 현재 릴리스 후보 라인에 스테이징 환경을 두는 것은 좋은 절충안입니다. 다음 주 월요일에 안정 버전이 될 정확한 바이트를 미리 검증할 수 있기 때문입니다.
3. **실제로 배포된 내용은 [서버 변경 로그](/changelog) 에서 확인하세요.** 매번 안정 버전으로 승격될 때마다 해당 변경 사항에 포함된 풀 리퀘스트 목록과 함께 공지됩니다.

새로운 기능이 안정화되면 프로덕션에 자동으로 배포되기를 원한다면 프로덕션을 `:latest`로 유지하세요. 단, 태그가 매주 월요일 아침에 업데이트되므로 이에 맞게 배포 창을 계획해야 합니다.

## 백포트 {#backports}

항상 두 개의 안정된 서버(및 Kura) 라인이 활발하게 유지 관리됩니다. 현재 라인은 회귀 및 보안 수정 사항을 백포트 풀 리퀘스트로 수신하며, 이전 라인은 중요 및 보안 수정 사항만 수신합니다. 더 이전 라인은 백포트되지 않으므로 수정 사항을 받으려면 유지 관리되는 라인으로 업그레이드해야 합니다. 새로운 라인이 안정 버전으로 승격되면 현재 라인은 '이전' 라인이 되고, '이전' 라인은 백포트 수신을 중단합니다.

백포트는 필요에 따라 `X.Y.(Z+1)` 패치 릴리스로 생성됩니다. 백포트는 `:latest` 태그를 절대 업데이트하지 않습니다..
