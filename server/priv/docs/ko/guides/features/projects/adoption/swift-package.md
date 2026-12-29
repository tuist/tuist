---
{
  "title": "Swift Package와 함께 Tuist 사용하기",
  "titleTemplate": ":title · Adoption · Projects · Features · Guides · Tuist",
  "description": "Swift Package와 함께 Tuist를 사용하는 방법을 알아보세요."
}
---
# Swift Package와 함께 Tuist 사용하기 <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist는 `Package.swift`를 프로젝트 DSL로 사용할 수 있도록 지원하며, 패키지 타겟을 네이티브 Xcode 프로젝트와 타겟으로 변환합니다.

> [!WARNING]
> 이 기능의 목적은 개발자가 Swift Package에 Tuist를 도입할 때의 영향을 쉽게 평가할 수 있도록 하는 것입니다. 따라서 Swift Package Manager의 모든 기능을 지원하거나 <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link> 와 같은 Tuist의 고유 기능을 패키지 세계로 가져올 계획도 없습니다.


> [!NOTE]
> **루트 디렉터리**
>
> Tuist 명령어는 루트가 `Tuist` 또는 `.git` 디렉터리로 식별되는 특정 <.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">디렉터리 구조</.localized_link>를 필요로 합니다.


## Swift Package와 함께 Tuist 사용하기 {#using-tuist-with-a-swift-package}

여기서는 [TootSDK Package](https://github.com/TootSDK/TootSDK) 저장소를 사용해 Tuist를 사용해 볼 것입니다. 가장 먼저 해야 할 일은 저장소를 복제하는 것입니다.

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

저장소 디렉터리로 이동한 후, Swift Package Manager 의존성을 설치해야 합니다.

```bash
tuist install
```

내부적으로 `tuist install`은 Swift Package Manager를 사용하여 패키지의 의존성을 해결하고 가져옵니다.
의존성 해결이 완료되면 프로젝트를 생성할 수 있습니다.

```bash
tuist generate
```

이제 열어서 작업을 시작할 수 있는 네이티브 Xcode 프로젝트가 준비되었습니다.
