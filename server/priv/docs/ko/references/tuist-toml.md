---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · 참조 · Tuist",
  "description": "tuist.toml 구성 파일 형식에 대한 참조입니다."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml`는 빌드 시스템에 독립적인 구성 파일이며 `Tuist.swift`의 진화된 형태입니다. `Tuist.swift`와 달리 Swift를 필요로 하지 않아 모든 플랫폼과 빌드 시스템에서 사용할 수 있습니다. Linux 기반 CI 러너와 같이 Swift를 사용할 수 없는 환경이나, 전체 `Tuist.swift` 매니페스트 없이 서버 관련 설정만 구성하면 되는 경우에 이상적입니다.

Tuist는 현재 작업 디렉터리에서 상위 디렉터리 계층을 탐색하여 `tuist.toml`을 찾으며, 첫 번째로 일치하는 파일에서 탐색을 멈춥니다. 즉, 프로젝트 루트에 이 파일을 배치하고 하위 디렉터리 어디에서든 Tuist 명령을 실행할 수 있습니다.

## 지원되는 키 {#supported-keys}

| 키 | 유형 | 필수 | 기본값 | 설명 |
| --- | --- | --- | --- | --- |
| `project` | `String` | 예 | — | 프로젝트의 전체 핸들(예: `"tuist/tuist"`). |
| `url` | `String` | 아니요 | `https://tuist.dev` | Tuist 서버의 URL입니다. |

### 네트워크 {#network}

`[network]` 테이블은 Tuist가 아웃바운드 HTTP 연결을 수행하는 방식을 구성합니다.

| 키 | 유형 | 필수 | 기본값 | 설명 |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | 아니요 | `true` | `true`일 때, Tuist는 `HTTPS_PROXY`로 정의된 프록시를 사용합니다./존재하는 경우 `HTTP_PROXY`입니다. <.localized_link href="/guides/integrations/http-proxy">HTTP 프록시 가이드</.localized_link>를 참조하세요.. |
| `ca_certificate` | `String` | 아니요 | — | 시스템 루트 저장소 외에 신뢰할 PEM 또는 DER CA 인증서 번들의 경로입니다. 예를 들어 개인 CA를 사용하는 자체 호스팅 서버의 경우에 사용됩니다. `TUIST_CA_CERTIFICATE` 환경 변수가 우선합니다. <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">사용자 지정 CA 인증서 신뢰</.localized_link>를 참조하세요.. |

### 샌드박스 {#sandbox}

`[sandbox.macos]` 테이블은 에이전트가 저장소에 대해 생성하는 <.localized_link href="/guides/features/sandboxes#ready-macs">준비된 Mac</.localized_link>을 준비합니다. Tuist는 GitHub 또는 GitLab의 저장소 기본 브랜치 루트에 있는 `tuist.toml`에서 이를 읽으므로, 병합되면 적용됩니다.

| 키 | 유형 | 필수 | 기본값 | 설명 |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | 아니요 | — | 저장소 루트를 기준으로 하는 실행 파일로, 빌더 Mac이 저장소의 Mac이 부팅하는 스냅샷을 저장하기 전에 기본 브랜치의 복제본에서 실행합니다. |
| `boot` | `String` | 아니요 | — | 저장소 루트를 기준으로 하는 실행 파일로, 저장소의 각 Mac이 콜드 부팅 후 첫 번째 명령 전에 해당 사용자로 실행합니다. |
| `xcode` | `String` | 아니요 | — | 저장소의 Mac과 사전 빌드가 버전을 지정하지 않을 때 사용하는 정확한 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 버전(예: `"27.2"`)입니다. 지정하지 않으면 기본 Xcode가 사용됩니다. |
| `os` | `String` | 아니요 | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS 릴리스</.localized_link>는 `"macos-26"`과 같이 저장소의 Mac 및 프리빌드에서 버전을 지정하지 않았을 때 실행되는 버전입니다. 이 값이 없으면 Xcode 이미지에 포함된 macOS 버전으로 실행됩니다. |

저장소의 Mac이나 프리빌드를 생성할 때 Tuist에서 지원하지 않는 `xcode`와 `os` 조합은 <.localized_link href="/guides/features/sandboxes#repository-toolchain">거부됩니다</.localized_link>. 새 프리빌드 실행 빈도는 여기서 설정하지 않습니다. 모든 프리빌드는 과금 대상이므로, <.localized_link href="/guides/features/sandboxes#prebuild-schedule">프로젝트 설정에서 일정</.localized_link>을 선택해야 합니다..

## 예시 {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## 설정 우선순위 {#configuration-precedence}

동일한 설정이 여러 곳에 정의된 경우, Tuist는 다음 우선순위(높은 순)에 따라 설정을 해석합니다.

1. **CLI 플래그**
2. **환경 변수**
3. **Tuist.swift**
4. **tuist.toml**
5. **기본값**

