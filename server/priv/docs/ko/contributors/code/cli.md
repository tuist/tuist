---
{
  "title": "CLI",
  "titleTemplate": ":title · 코드 · 기여자 · Tuist",
  "description": "Tuist CLI에 기여하기"
}
---
# CLI {#cli}

소스: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) 및 [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## 용도 {#what-it-is-for}

CLI는 Tuist의 핵심입니다. 프로젝트 생성, 자동화 워크플로(test, run, graph, inspect)를 처리하며, 인증, 캐시, 인사이트, 프리뷰, 레지스트리, 선택적 테스팅과 같은 기능을 위해 Tuist 서버와의 인터페이스를 제공합니다.

## 기여 방법 {#how-to-contribute}

### 요구 사항 {#requirements}

- macOS 14.0+
- Xcode 26+

### 로컬 환경 설정 {#set-up-locally}

- 저장소 복제: `git clone git@github.com:tuist/tuist.git`
- Mise를 다음을 사용하여 설치 [공식 설치 스크립트](https://mise.jdx.dev/getting-started.html) (Homebrew 제외) 및 실행 `mise install`
- Tuist 의존성 설치: `tuist install`
- 워크스페이스 생성: `tuist generate`

생성된 프로젝트가 자동으로 열립니다. 나중에 다시 열어야 하는 경우 다음을 실행하세요. `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> 다음을 사용하여 프로젝트를 열려고 하면 `xed .`, Tuist가 생성한 워크스페이스가 아닌 패키지가 열립니다. 다음을 사용하세요. `Tuist.xcworkspace`.


### , Tuist에서 생성한 워크스페이스가 아닌 패키지가 열립니다. 다음을 사용하세요.  {#run-tuist}

#### Tuist 실행 {#from-xcode}

편집 대상 `tuist` 스킴을 편집하고 다음처럼 인수를 설정하세요. `generate --no-open`. 작업 디렉터리를 프로젝트 루트로 설정하세요(또는 다음 사용 `--path`).

> [. 작업 디렉터리를 프로젝트 루트로 설정합니다(또는 ]
> **!WARNING**
>
> CLI는 다음에 의존하므로 `ProjectDescription` 빌드되어야 합니다. 실행에 실패하면 다음을 먼저 빌드하세요. `Tuist-Workspace` 스킴을 먼저 빌드하세요.


####  스킴을 먼저 빌드하세요. {#from-the-terminal}

터미널에서

```bash
tuist generate --no-open
```

그런 다음 `tuist` 실행 파일을 Xcode로 빌드하고 DerivedData에서 실행하세요:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

또는 Swift Package Manager를 통해:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
