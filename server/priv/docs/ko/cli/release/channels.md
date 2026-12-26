---
{
  "title": "릴리스 채널",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist가 캐너리, 릴리스 후보, 안정 채널을 통해 CLI를 배포하는 방식과 팀을 신뢰할 수 있는 버전에 고정하는 방법."
}
---

# 릴리스 채널 {#release-channels}

Tuist CLI는 서로 다른 안정성 보장을 제공하는 세 가지 채널을 통해 배포됩니다. 권장되는 설치 방법은 **stable** 천천히 업데이트됩니다: 기능이 병합될 때마다 버전이 올라가지 않으므로, 업그레이드할 때 더 이상 관련 없는 변경 사항을 한꺼번에 반영할 필요가 없습니다. 얼리 어답터는 여전히 커밋별 빌드를 실행할 수 있습니다. **canary**, 그리고 **release candidate** 채널을 사용하면 팀은 안정화되기 전에 향후 릴리스 라인을 미리 검증해 볼 수 있습니다.

## 현재 릴리스 {#live-release-status}

안정 버전 승격은 매주 월요일 06:00 UTC에 예정되어 있습니다. 성공적인 승격 후, 다음 릴리스 후보는 `main`에서 분기되며, 이후 캐너리 버전은 다음 마이너 버전으로 이동합니다. 자세한 내용은 <.localized_link href="/cli/release/calendar">릴리스 캘린더</.localized_link> 예정된 일정과 패치 및 백포트를 포함한 최근 릴리스를 참고하세요.

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

## 채널 {#the-channels}

| 채널 | 채널 | 버전 형식 | 빈도 |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (예:  `4.201.0-canary.42`) | 커밋이 발생할 때마다 `main` | 1주 |
| 릴리스 후보 | `X.Y.0-rc.N` (예:  `4.200.0-rc.1`) | 분기: `main` 매주 월요일, 검증: ~ 매주 월요일, 검증 기간:  | 1주 |
| Stable | `X.Y.Z` (예:  `4.200.0`, `4.200.1`) |  (예:  | **매주 월요일 검증 완료 후 승격** |

캐너리 및 릴리스 후보 빌드는 사전 릴리스로 게시됩니다. Mise 및 Homebrew와 같은 도구는 `latest`canary와 release candidate 빌드는 사전 릴리스로 게시됩니다. Mise 및 Homebrew 같은 도구는 ',', 기본 설치 또는 버전 고정을 해석할 때 사전 릴리스를 제외하므로, 명시적으로 요청하지 않는 한 이러한 채널이 선택되지 않습니다.

### Canary {#canary}

커밋이 발생할 때마다 `main` 캐너리가 게시됩니다. 캐너리는 항상 **다음 미릴리스 마이너 버전**: 릴리스를 위한 라인이 생성되면, `main` 다음 마이너 버전으로 이동합니다(예:  `4.200.0-canary.42` 에서  `4.201.0-canary.1`). Canary는 가능한 한 빨리 최신 변경 사항을 확인하고 싶은 얼리어답터나, 안정 버전으로 출시되기 전에 직접 보고하거나 기여한 수정 사항이 예상대로 작동하는지 확인하려는 사용자에게 적합한 채널입니다.

### 릴리스 후보 {#release-candidate}

마이너 버전이 출시될 준비가 되면, 해당 라인은 보호되는 `releases/<major>.<minor>.x` 브랜치에 동결되어 `X.Y.0-rc.1`로 배포됩니다. 해당 라인은 기능 동결 상태이며, 중요한 수정 사항과 회귀 문제만 체리픽되고, 승인된 각 수정 사항마다 RC 버전이 증가합니다(`-rc.2`, `-rc.3`, …). 소킹 기간이 문제없이 종료되면, 해당 라인은 안정 버전으로 승격됩니다.

### Stable {#stable}

Stable은 권장되는 채널이며 모든 문서가 가리키는 채널입니다. 안정 마이너 버전(`X.Y.0`)는 릴리스 후보가 완벽하게 검증된 경우에만 게시되며, **진행되지** 새로운 기능이 `main`에 병합될 때. 패치(`X.Y.1`, `X.Y.2`, …)는 안정 라인에 이전 버전에서 이식된 수정 사항만 포함하며, 새로운 기능은 절대 포함하지 않습니다.

## 버전 선택 {#choosing-a-version}

다음과 함께 <.localized_link href="/guides/install-tuist">Mise</.localized_link> (권장):

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

Homebrew 사용 시, `brew install --formula tuist` 항상 최신 안정 버전을 설치합니다. 사전 릴리스는 formula를 통해 배포되지 않습니다.

## 권장 전략 {#recommended-strategy}

1. **안정 라인에 고정**, 예를 들어 `tuist@4.200`. 해당 라인은 이전 버전에서 이식된 수정 사항만 수신하며 새로운 기능은 절대 수신하지 않으므로, 일상적인 업그레이드의 위험을 낮게 유지할 수 있습니다.
2. **계획적으로 새로운 기능 도입.** 다음 마이너 버전으로 업그레이드할 준비가 되면, 릴리스 후보 채널에서 미리 검증한 후 고정 버전을 새로운 안정 라인으로 이동하세요.
3. **Canary 사용해 보기** 가능한 한 가장 빠른 신호를 원하는 얼리 어답터라면 중요하지 않은 환경에서

## 지원 및 백포트 {#support-and-backports}

두 개의 안정 라인이 항상 활발하게 유지 관리됩니다.

| 라인 | 수신 |
| --- | --- |
| 현재 (`X.Y.x`) | ) |
| 회귀 및 보안 수정 사항`X.(Y-1).x`) | 이전 (', ' Critical and security fixes only' -> '중요 및 보안 수정 사항만' wait, the array elements are: 40: 'Previous (', 41: ')', 42: 'Critical and security fixes only'. Let me re-verify the split. 40 is 'Previous (', 41 is ')', 42 is 'Critical and security fixes only'. Correct.) |
| 더 이전 | 없음 - 유지 관리되는 라인으로 업그레이드하세요 |

수정 사항은 먼저 `main` (캐너리)에 적용됩니다. 회귀 및 보안 수정 사항은 현재 안정 라인으로 백포트되며, 이전 라인은 중요 및 보안 수정 사항만 수신합니다. 다른 버그 수정 사항은 백포트되지 않으며 다음 마이너 버전과 함께 배포됩니다. 새로운 라인이 안정 버전으로 승격되면, 현재 라인은 '이전' 라인이 되고, '이전' 라인은 더 이상 백포트를 받지 않습니다.

채널과 무관하게, Tuist 서버는 지난 3개월 동안 릴리스된 모든 CLI와 <.localized_link href="/cli/compatibility">호환</.localized_link> 호환되므로, 해당 기간 내에 업그레이드하는 한 안정 라인에 고정하더라도 지원 범위에서 벗어나지 않습니다.
