---
{
  "title": "Tuist 설치",
  "titleTemplate": ":title · 가이드 · Tuist",
  "description": "mise나 Homebrew를 사용하여 macOS 또는 Linux에 Tuist CLI를 설치하고, 팀 및 지속적 통합을 위해 버전을 고정하세요."
}
---
# Tuist 설치 {#install-tuist}

Tuist CLI는 **macOS** 와 **Linux** Tuist의 캐시, 인사이트, 러너 인프라에 Xcode, 생성된 프로젝트, Gradle, Bazel 및 Rust 프로젝트를 연결합니다. Tuist를 [소스](https://github.com/tuist/tuist)에서 직접 빌드할 수도 있지만, 유효하고 검증 가능한 설치를 위해 아래 설치 방법 중 하나를 사용하는 것을 권장합니다. Elixir 프로젝트는 대신 `tuist_ex` Hex 패키지를 사용하므로 CLI가 필요하지 않습니다.

## Mise {#recommended-mise}

> [!NOTE]
> Mise가 설치되어 있지 않다면 [시작하기 가이드](https://mise.jdx.dev/getting-started.html) 를 먼저 따르세요. Mise는 [Homebrew](https://brew.sh) 의 권장 대안입니다. 다양한 환경에서 도구의 결정론적 버전을 보장해야 하는 팀이나 조직에 적합합니다.


도구 하나의 버전을 전역에 설치하고 활성화하는 Homebrew와 같은 도구와 달리, **Mise는 버전을** 전역 또는 프로젝트 범위로 고정합니다. `mise use`를 실행하여 Tuist를 설치하고 활성화하세요:

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

`mise.toml`에 Tuist 버전이 이미 고정된 프로젝트를 클론한 경우, `mise install`을 실행하여 설치하세요.

> [!TIP]
> `tuist@latest`는 최신 **안정** 릴리스로 해석됩니다. Tuist는 프리릴리스 카나리 및 릴리스 후보 빌드도 게시하지만, 이는 선택적 사항이며 `latest`로는 절대 해석되지 않습니다. 신뢰할 수 있는 안정 라인을 고정하고 프리릴리스를 선택하는 방법은 <.localized_link href="/cli/release/channels">릴리스 채널</.localized_link>을 참조하세요.

<details>
<summary>Linux support</summary>

Linux에서는 Tuist를 오직 Mise를 통해서만 사용할 수 있습니다. Xcode에 의존하는 명령어(`tuist generate` 등)는 Linux에서 사용할 수 없지만, `tuist inspect bundle`과 같은 플랫폼 독립 명령어는 예상대로 작동합니다.

</details>


## Homebrew(macOS 전용) {#recommended-homebrew}

Tuist를 [Homebrew](https://brew.sh) 와 [자체 포뮬라를 사용해 설치할 수 있습니다.](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **바이너리 진위 여부 확인**
>
> 다음 명령어를 실행하여 설치된 바이너리가 저희가 빌드한 것인지 확인할 수 있습니다. 이 명령어는 인증서의 팀 ID가 `U6LC622NKF`인지 확인합니다.:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP 프록시 {#http-proxy}

네트워크가 HTTP 프록시를 통해 아웃바운드 트래픽을 라우팅하는 경우, <.localized_link href="/guides/integrations/http-proxy">HTTP 프록시 가이드</.localized_link>를 참조하세요..

## 다음 단계 {#next-steps}

- <.localized_link href="/guides/get-started">시작하기 가이드</.localized_link>를 따라 프로젝트를 Tuist에 연결하세요.
- 탐색하기 [엔지니어링 팀과 코딩 에이전트를 위한 Tuist의 빌드 인프라](https://tuist.dev) 전반적인 제품 맥락에 대해
