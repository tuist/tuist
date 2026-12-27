---
{
  "title": "Struo 미리보기",
  "titleTemplate": ":title · 미리보기 · Tuist",
  "description": "Struo의 기본 Tuist 프로바이더를 통해 Android, Apple 시뮬레이터 및 macOS 앱 미리보기를 게시합니다."
}
---
# Struo 미리보기 {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) 앱 아티팩트를 Tuist에 게시하여 팀원이 로컬에서 다시 빌드하지 않고도 빌드를 사용해 볼 수 있습니다. 다음을 사용하세요: [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 이상 버전 및 아티팩트 수신기가 포함된 Tuist 서버를 사용하세요.

## 대상 구성

<.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link>를 완료한 후, 워크스페이스의 `struo.star`에 아티팩트 바인딩을 추가합니다. 이미 캐싱을 위해 구성된 경우 프로바이더를 재사용하고, Struo는 단일 호출만 허용하므로 기존 `use_infrastructure` 호출에 `artifacts`를 추가합니다:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

수신기는 알 수 없는 인터페이스를 포함하여 전체 세트, 멤버 매니페스트, 페이로드를 모두 보관합니다. 지원되는 네이티브 인터페이스는 프로젝트의 기본 가시성, 액세스, 배포 설정에 따라 비동기식으로 미리보기에 프로젝션됩니다. 일반 아티팩트 콘텐츠는 공개 프로젝트에서도 비공개로 유지됩니다. 영수증은 아티팩트 저장 확인용이며 미리보기 처리 완료를 의미하지 않습니다. 해당 URL을 열면 프로젝트의 미리보기 목록으로 이동합니다.

## 적격 앱

Apple 프로젝션은 macOS에서 내보낸 애드혹 서명된 macOS 및 시뮬레이터 앱에 대해 `dev.struo.apple-install.v2` 메타데이터를 허용합니다. 실제 기기 앱은 적격이 아닙니다. Android 프로젝션은 서명이 확인된 `dev.struo.android-install.v1` 메타데이터를 허용합니다. Struo는 디버그 서명된 비계측 APK에 대해서만 자동 게시를 승인합니다. 알 수 없는 인터페이스는 미리보기를 생성하지 않고도 아티팩트로 다운로드할 수 있습니다. Android 설치 링크는 페이로드가 콘텐츠 다이제스트로 저장되더라도 `.apk` 파일 이름을 유지합니다.

## 빌드 후 게시 선택

동일한 `use_infrastructure` 호출에 애플리케이션을 나열합니다:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

요청한 모든 빌드는 성공해야 합니다. 자동 게시에는 전체 클로저에 대한 프로듀서 승인 및 해당 머신, 워크스페이스, 정확한 엔드포인트, 타겟, 안정적 Tuist 프로젝트 대상에 대한 로컬 권한 부여도 필요합니다. 정책이나 권한 부여가 없으면 아티팩트 게시를 위한 네트워크 요청이 발생하지 않습니다. 일반 Struo 빌드는 암시적 게시 부작용 없이 진행됩니다.

동일하게 보존된 게시를 다시 재생하면 원격 영수증이 확인되어 추가 업로드를 방지할 수 있습니다. 이는 `tuist share`의 중복 빌드 동작과 다릅니다..

## 보존

호스팅 Tuist의 아티팩트 게시물은 30일 후 만료됩니다. 자체 호스팅 인스턴스는 `TUIST_APP_PREVIEW_RETENTION_DAYS`를 사용하며, 설정하지 않으면 해당 계열에 대한 만료가 비활성화됩니다. 만료된 레코드는 톰스톤으로 남아 동일한 인텐트를 다시 재생해도 재활성화할 수 없습니다. 기존 `tuist share` 서명, 가시성 및 배포 워크플로는 변경되지 않습니다.

참조 <.localized_link href="/guides/features/previews#run-a-preview">미리보기 실행</.localized_link> 에서 게시된 빌드 실행, 액세스, 트랙 및 README 배지에 대해 확인할 수 있습니다.

## Apple 미리보기

적격 Apple 시뮬레이터 및 macOS 미리보기의 경우 다음을 참조하세요: <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 동반 앱 안내</.localized_link>. 실제 기기 앱은 여전히 Struo 게시 대상이 아닙니다.
