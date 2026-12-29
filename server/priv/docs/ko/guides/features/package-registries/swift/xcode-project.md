---
{
  "title": "Xcode 프로젝트",
  "titleTemplate": ":title · Swift · 패키지 레지스트리 · 기능 · 가이드 · Tuist",
  "description": "Xcode 프로젝트에서 Tuist Registry를 사용하는 방법을 알아보세요."
}
---
# Xcode 프로젝트 {#xcode-project}

Xcode 프로젝트에서 레지스트리를 사용해 패키지를 추가하려면 기본 Xcode UI를 사용하세요. Xcode의 `Package Dependencies` 탭에서 `+` 버튼을 클릭하면 레지스트리에서 패키지를 검색할 수 있습니다. 패키지가 레지스트리에 있는 경우, 오른쪽 상단에서 `tuist.dev` 레지스트리가 표시됩니다.

![패키지 의존성 추가](/images/guides/features/build/registry/registry-add-package.png)

## 소스 제어 패키지 해결 {#resolving-source-control-packages}

추가하는 패키지의 전달 의존성과 같이 소스 제어 URL로 선언된 패키지는 기본적으로 소스 제어에서 해결됩니다. `tuist registry setup`은 다음 사용자 기본값을 기록하여 Xcode가 대신 레지스트리에서 패키지를 해결하도록 설정합니다.

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

이후 Xcode는 레지스트리에 동일한 패키지가 있을 경우 레지스트리에서 소스 제어 패키지를 해결하고, 없을 경우 소스 제어에서 해결합니다.

> [!NOTE]
> 이것은 프로젝트 설정이 아닌 컴퓨터별 Xcode 환경 설정이므로, 레지스트리 구성 파일을 커밋해도 다른 팀원과 공유되지 않습니다. 모든 개발자는 자신의 컴퓨터에서 `tuist registry setup`을 한 번 실행해야 합니다. 이 설정은 해당 컴퓨터의 모든 Xcode 프로젝트에 적용됩니다.
