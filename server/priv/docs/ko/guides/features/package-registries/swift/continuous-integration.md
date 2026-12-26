---
{
  "title": "지속적 통합",
  "titleTemplate": ":title · Swift · 패키지 레지스트리 · 기능 · 가이드 · Tuist",
  "description": "지속적 통합 환경에서 Tuist 레지스트리를 사용하는 방법을 알아보세요."
}
---
# 지속적 통합(CI) {#continuous-integration-ci}

레지스트리는 추가 인증 설정 없이 CI에서 바로 작동합니다. 기본적으로 인증되지 않은 요청의 속도 제한은  **분당 1,000개의 요청** 이며, 각 IP 주소에 적용됩니다.

더 높은 속도 제한인  **분당 20,000개의 요청**, `tuist registry login`을 실행해 인증할 수 있습니다. 이때 `TUIST_TOKEN` 환경 변수가 설정되어 있어야 합니다. <.localized_link href="/guides/server/authentication#account-tokens">인증 가이드</.localized_link>에 따라 계정 토큰을 생성할 수 있습니다..

> [!NOTE]
> 아래 키체인 설정은 더 높은 속도 제한을 위해 `tuist registry login`을 사용할 때만 필요합니다. 대부분의 경우 기본 인증되지 않은 속도 제한으로 충분하므로 이 단계를 완전히 건너뛸 수 있습니다.
>
> 또한, 미리 잠금이 해제된 새 키체인을 생성하는 것은 패키지의 Xcode 통합을 사용할 때만 필요합니다.


`tuist registry login`은 자격 증명을 키체인에 저장하므로, CI 환경에서 키체인에 접근할 수 있어야 합니다. 참고로 일부 CI 제공업체나  [Fastlane](https://fastlane.tools/) 과 같은 자동화 도구는 이미 임시 키체인을 생성하거나 기본 제공 방식으로 키체인을 생성하는 방법을 제공합니다. 하지만 다음 코드로 사용자 정의 단계를 생성해 직접 키체인을 만들 수도 있습니다.
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

기본 키체인이 생성되고 잠금이 해제되었는지 확인하세요. _다음 명령을_ 실행하기 전에 `tuist registry login` 실행.

## 환경 간 증분 의존성 해결 {#incremental-resolution-across-environments}

레지스트리를 사용하면 클린/콜드 해결이 약간 더 빠르며, CI 빌드 간 해결된 의존성을 유지하면 더 큰 성능 향상을 경험할 수 있습니다. 레지스트리 덕분에 저장하고 복원해야 하는 디렉터리 크기가 레지스트리를 사용하지 않을 때보다 훨씬 작아져 시간이 크게 단축된다는 점에 유의하세요.
기본 Xcode 패키지 통합을 사용할 때 의존성을 캐시하려면 `xcodebuild`로 의존성을 해결할 때 사용자 지정 `clonedSourcePackagesDirPath`를 지정하는 것이 가장 좋습니다. `Tuist.swift` 파일에 다음을 추가하세요:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

또한 `Package.resolved`의 경로를 찾아야 합니다. `ls **/Package.resolved`를 실행하여 경로를 확인할 수 있습니다. 경로는 `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`와 같은 형태여야 합니다..

Swift 패키지 및 XcodeProj 기반 통합의 경우, 프로젝트 루트나 `Tuist` 디렉토리에 있는 기본 `.build` 디렉토리를 사용할 수 있습니다. 파이프라인 설정 시 경로가 올바른지 확인하세요.

다음은 기본 Xcode 패키지 통합을 사용할 때 의존성을 해결하고 캐시하기 위한 GitHub Actions 워크플로 예시입니다.
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
