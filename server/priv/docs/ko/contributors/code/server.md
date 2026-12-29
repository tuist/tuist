---
{
  "title": "서버",
  "titleTemplate": ":title · 코드 · 기여자 · Tuist",
  "description": "Tuist 서버에 기여하세요."
}
---
# 서버 {#server}

소스: [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## 사용 목적 {#what-it-is-for}

서버는 인증, 계정 및 프로젝트, 캐시 스토리지, 인사이트, 프리뷰, 레지스트리, 통합(GitHub, Slack, SSO)과 같은 Tuist의 서버 측 기능을 구동합니다. Postgres와 ClickHouse를 사용하는 Phoenix/Elixir 애플리케이션입니다.

## 기여 방법 {#how-to-contribute}

서버에 기여하려면 CLA 서명이 필요합니다(`server/CLA.md`).

### 로컬 환경 설정 {#set-up-locally}

```bash
cd server
mise install

# Dependencies
brew services start postgresql@16
mise run clickhouse:start

# Install dependencies + set up the database
mise run install

# Run the server
mise run dev
```

열기 `http://localhost:8080` 브라우저에서. 개발 환경에서 로그인 페이지에는 **테스트 사용자로 로그인** 미리 만들어진 계정으로 로그인할 수 있는 버튼이 포함되어 있습니다(`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> 1차 개발자는 fnox를 통해 1Password에서 개발 시크릿을 불러옵니다 — `mise run dev` 서버를 래핑합니다 `fnox exec` (참고: `server/fnox.toml`). 외부 기여자는 1Password 접근 권한이 필요하지 않으며, 서버는 로컬에서 해당 권한 없이 실행됩니다. OAuth, Stripe 및 기타 타사 통합은 비활성화되지만 핵심 기능은 작동합니다.

### 로컬 Helm 테스트 {#local-helm-testing}

로컬 머신에서 다음을 사용해 전체 스택을 실행할 수 있습니다: [kind](https://kind.sigs.k8s.io/) 및 포함된 mise 작업입니다. 이를 통해 로컬에서 Docker 이미지를 빌드하고, kind 클러스터를 생성하고, 차트를 설치하며, 모든 서비스의 포트 포워딩을 자동으로 수행합니다:

```bash
# Deploy everything (builds images from source)
mise run helm:up --license "YOUR_LICENSE_KEY"

# Include the observability stack (Grafana, Prometheus, Loki, Tempo)
mise run helm:up --license "YOUR_LICENSE_KEY" --observability

# Check status
mise run helm:status

# Tear down
mise run helm:down
```

**필수 조건:** `docker`, `kind`, `helm`, 그리고 `kubectl`.

### 테스트 및 포맷팅 {#tests-and-formatting}

- 테스트: `mix test`
- 형식: `mise run format`
