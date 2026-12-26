---
{
  "title": "플러그인",
  "titleTemplate": ":title · 에이전트 코딩 · 기능 · 가이드 · Tuist",
  "description": "Cursor용 Tuist 플러그인 또는 벤더 중립적 Agent Plugins 패키지를 설치하세요."
}
---

# 플러그인

Tuist는 에이전트 스킬과 호스팅 MCP 서버를 플러그인으로 패키징하여 함께 설치할 수 있도록 합니다. 사용 중인 코딩 에이전트에 맞는 패키지를 선택하세요.

## Claude Code

해당 [Tuist Claude Code 마켓플레이스](https://github.com/tuist/claude-plugin) Tuist 플러그인을 다음 환경에서 설치할 수 있도록 패키징합니다:

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

이 플러그인은 Tuist 스킬을 제공하며 Claude Code를 호스팅 MCP 서버에 연결합니다.

## Cursor

다음을 설치 [Cursor용 Tuist 플러그인](https://github.com/tuist/cursor-plugin) 다음에서 [Cursor Marketplace](https://cursor.com/marketplace):

1. 열기 **사용자 정의** 를 Cursor 사이드바에서 엽니다.
2. 검색 **Tuist**.
3. 선택 **설치**, 한 후, 현재 프로젝트에 설치할지 사용자 계정에 설치할지 선택합니다.

다음을 입력하여 `/add-plugin` 를 Cursor에서 입력하면 동일한 설치 흐름이 열립니다. 이 플러그인은 Tuist 스킬을 제공하며 Cursor를 호스팅 MCP 서버에 연결합니다.

조직에서 Cursor 마켓플레이스를 관리하는 경우, 다음을 가져옵니다: `https://github.com/tuist/cursor-plugin` 경로: **Settings → Plugins → Team Marketplaces → Import Marketplace** 먼저 진행하세요.

## 기타 코딩 에이전트

해당 [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) 은 개방형 벤더 중립 [Agent Plugins](https://agent-plugins.org/) 표준을 따릅니다. 호환되는 클라이언트를 저장소로 지정하고, 해당 클라이언트의 플러그인 디렉터리 설치 또는 참조 지침을 따르세요.

```bash
git clone https://github.com/tuist/agent-plugin.git
```

이 플러그인은 Tuist 스킬을 설치하고 다음을 원격 MCP 서버로 등록합니다. `https://tuist.dev/mcp` . Agent Plugins를 아직 지원하지 않는 클라이언트의 경우, 다음을 설치하거나 <.localized_link href="/guides/features/agentic-coding/skills">스킬</.localized_link> 을 설치하거나 다음을 구성합니다. <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link> 를 별도로 구성합니다.

## 인증

대부분의 스킬은 Tuist CLI를 사용하므로, 에이전트가 프로젝트 데이터에 접근하도록 요청하기 전에 한 번 인증해 두세요:

```bash
tuist auth login
```

호스팅 MCP 서버는 필요에 따라 자체 로그인을 요청합니다. 자세한 내용은 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 가이드</.localized_link> 에서 클라이언트별 설정 및 인증 세부 정보를 확인하세요.
