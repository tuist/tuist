---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI 제공업체 · 러너 · 기능 · 가이드 · Tuist",
  "description": "파이프라인 태그를 통해 머신을 선택하여 Tuist 러너에서 GitLab CI 작업을 실행합니다."
}
---
# GitLab CI {#gitlab-ci}

파이프라인은 GitLab에 그대로 유지됩니다. Tuist는 각 작업에 격리된 Linux 또는 macOS 머신을 제공하고, 로그와 결과를 GitLab 및 Tuist 대시보드에 보고합니다. GitLab 19.3 이상이 필요합니다. 공개 HTTPS로 접근 가능한 GitLab.com 및 자체 관리 인스턴스가 지원됩니다.

1. **GitLab 러너를 생성합니다.** 프로젝트의 **설정 → CI/CD → 러너**, 에서 프로젝트 러너를 생성합니다. 그룹 러너를 사용할 수도 있습니다. 러너 태그로 사용할 모든 Tuist 프로필 레이블(예: `tuist-linux`, `tuist-macos`)을 추가하고, **태그 없는 작업 실행**. GitLab에 표시되는 `glrt-`로 시작하는 인증 토큰을 저장해 둡니다. 자체 머신에 러너를 설치할 필요는 없습니다.
2. **Tuist에서 한 번만 연결합니다.** 안 **설정 → 통합**, 에서 **연결** 을 선택합니다. GitLab URL과 러너 인증 토큰을 입력합니다. 이 연결은 다양한 프로필을 사용하는 작업을 처리할 수 있습니다. 토큰은 암호화되어 저장되며 다시 표시되지 않습니다. 선택적으로, 병합 요청 파이프라인이 캐시 볼륨을 저장할 수 있도록 API 액세스 토큰을 추가할 수 있습니다. 자세한 내용은 [병합 요청 파이프라인](#merge-request-pipelines).
3. **각 작업에서 머신을 선택합니다.** 작업의 `tags`에 정확히 하나의 <.localized_link href="/guides/features/runners/profiles">Tuist 프로필 레이블</.localized_link>을 설정합니다. 등록된 GitLab 러너에도 해당 태그가 있는 경우 다른 태그를 사용할 수 있습니다.

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **푸시하고 확인합니다.** Tuist는 1분 이내에 폴링을 시작합니다. 작업은 **러너**, 아래에 GitLab 작업으로 돌아가는 링크, 로그 및 머신 지표와 함께 표시됩니다. GitLab은 작업이 실행되는 동안 로그를 수신하며, Tuist는 작업이 완료되면 마스킹된 로그를 수신합니다.

Tuist는 각 할당에서 `CI_JOB_TAGS`를 읽고 연결된 Tuist 계정 내에서 프로필을 확인합니다. `CI_RUNNER_TAGS`에서 머신을 추론하거나 기본 프로필을 사용하지 않습니다. Tuist 프로필 태그가 없거나, 알 수 없거나, 여러 개일 경우 획득한 작업이 실패하며 GitLab 로그에 설명이 기록됩니다. 파이프라인 변수에서 `CI_JOB_TAGS`를 재정의하지 마세요.

## 실행 환경 {#execution-environment}

작업은 GitLab의 **셸 실행기** 를 격리된 머신 내에서 사용합니다. 체크아웃, CI 변수, `before_script`, `script`, `after_script`, 아티팩트 및 취소는 GitLab 러너가 처리합니다. 파이프라인의 `image:` 및 `services:` 설정은 이 셸 환경을 구성하지 않습니다. <.localized_link href="/guides/features/runners/profiles">러너 이미지</.localized_link>에 설치된 도구를 사용하거나 스크립트에서 직접 설치하세요.

재사용 가능한 러너 인증 토큰은 Tuist 서버에 유지됩니다. 머신은 할당된 작업에 대한 자격 증명만 수신합니다. 캐시 서명 부여는 현재 GitLab 작업에 대해 보류됩니다. 커스텀 Linux 캐시 볼륨은 GitLab API를 통해 작업 ID와 저장 권한을 확인하며, 재정의 가능한 CI 변수는 신뢰를 설정하지 않습니다.

Tuist가 작업을 획득하는 즉시 GitLab은 작업을 실행 중으로 표시하고 타임아웃을 시작합니다. Tuist가 이미 획득한 작업이 계정의 동시성 한도를 소진하는 동안, 추가 작업은 GitLab에서 대기 상태로 유지됩니다. 획득한 작업은 작업 타임아웃(최대 12시간)까지 머신을 기다립니다. 그때까지 사용 가능한 머신이 없으면 Tuist는 `runner_system_failure`로 할당을 실패 처리하며, 위의 재시도 정책에 따라 GitLab에서 재시도할 수 있습니다. 동일한 정책이 유실된 러너 머신에도 적용됩니다.

## 토큰 순환 및 연결 해제 {#rotating-tokens-and-disconnecting}

연결의 토큰을 업데이트하고 **변경 사항 저장** 을 선택하여 토큰을 순환시킵니다. 토큰을 비워두면 기존 자격 증명이 유지됩니다.

**연결 해제** 는 획득을 중지하고 대기 중인 할당을 실패 처리합니다. 실행 중인 작업은 자체 자격 증명을 사용하여 계속 실행됩니다. GitLab에 연결할 수 없는 경우, Tuist는 대기 중인 할당 취소를 재시도하는 동안 비활성화된 연결을 유지합니다. 해당 할당이 정리되면 연결이 제거됩니다.

## 캐시 볼륨 {#cache-volumes}

<.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>을 사용하여 작업 간에 Xcode, 모듈, Gradle 캐시 및 기타 디렉터리를 유지하세요. 체크아웃 이후, 이를 사용하는 명령어 이전에 추가하세요. Xcode 캐시 볼륨은 컴파일 결과를 러너에 보관합니다. 러너 간 및 개발자 머신과 공유하려면 <.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">원격 Xcode 캐시</.localized_link>도 활성화하세요..

### 병합 요청 파이프라인 {#merge-request-pipelines}

프로젝트의 푸시, 예약 및 웹 파이프라인은 변경 사항을 캐시 볼륨에 저장합니다. 병합 요청 파이프라인은 캐시를 사용하며, 연결에 API 액세스 토큰이 있는 경우에만 변경 사항을 저장합니다.

1. GitLab에서  **Reporter**  역할과 `read_api` 스코프로 토큰을 생성하세요. 그룹 토큰은 Tuist 러너를 사용하는 그룹 내 모든 프로젝트에 적용됩니다.
2. 안 **설정 → 통합**, 의  **API 액세스 토큰** 에 붙여넣고  **변경 사항 저장**.

Tuist는 각 병합 요청 파이프라인의 병합 요청을 읽습니다. 프로젝트 자체 브랜치에서 열린 병합 요청 파이프라인은 변경 사항을 해당 병합 요청의 소스 브랜치에 저장하므로, 러너 프로필의 <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">브랜치 설정</.localized_link>이 이 브랜치에 적용됩니다. 포크에서 생성된 병합 요청은 변경 사항이 저장되지 않습니다.

병합 트레인 파이프라인은 현재 병합 요청 이전에 있는 다른 병합 요청도 함께 빌드하므로, 모든 요청이 동일한 프로젝트에서 온 경우에만 변경 사항이 저장됩니다. 10개 초과의 병합 요청을 빌드하거나, fast-forward 트레인에서 이전 병합 요청이나 현재 요청이 커밋을 스쿼시하지 않고 여러 개 추가하는 경우에는 변경 사항이 저장되지 않습니다.

Tuist가 병합 요청을 읽을 수 없는 경우에도 작업은 계속 실행되어 캐시를 사용하지만, 변경 사항은 폐기됩니다.

## 샌드박스 프리빌드 {#sandbox-prebuilds}

동일한 API 액세스 토큰으로 Tuist가 GitLab 프로젝트를 위한 <.localized_link href="/guides/features/sandboxes#ready-macs">준비된 Mac</.localized_link>을 구성할 수 있습니다. 프로젝트의 기본 브랜치에 있는 `tuist.toml`을 읽어 프리빌드를 실행할 Mac에 복제합니다. 이를 위해 토큰에 `read_repository` 스코프를 추가하세요. 자세한 내용은 <.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab 저장소</.localized_link>를 참조하세요..
