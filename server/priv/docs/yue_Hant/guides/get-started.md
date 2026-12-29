---
{
  "title": "開始使用",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "揀選符合你而家 App 建構方式嘅 Tuist 路徑：Xcode、生成嘅 Xcode 專案、Gradle、Elixir、Rust、Bazel 或 Struo。"
}
---
# 開始使用 {#get-started}

揀選符合你而家 App 建構方式嘅路徑。每個路徑都會帶你了解安裝內容、點樣啟用快取、洞察同測試功能，以及點樣端到端驗證設定。你可以獨立採用呢啲路徑，或者如果你喺多個平台發布，可以將佢哋結合使用。

大部分路徑使用 <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>。Elixir 使用 Hex 套件，而 Struo 透過其原生 Tuist provider 連接；兩者嘅整合都唔需要 Tuist CLI。

## 使用 MCP 建立帳戶同專案 {#account-and-project}

Agents 可以透過 `https://tuist.dev/mcp` 嘅 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP endpoint</.localized_link> 來配置 Tuist，無需安裝 Tuist CLI 或瀏覽儀表板：

1. 以用戶身份驗證 MCP 連接。已連接工作區嘅唯讀身份、匿名註冊或 build/CI token 無法建立帳戶或專案。MCP 驗證指南涵蓋瀏覽器授權同支援嘅無頭 `auth.md` 聲明；用戶同意同組織 SSO 仍然適用。
2. 呼叫 `list_accounts` 並選擇目標個人或組織帳戶，確保 `can_create_projects: true`。當需要新團隊帳戶時，使用同意嘅 `handle` 呼叫 `create_organization` 會為登入用戶建立；佢唔係用戶註冊嘅替代品。請重用現有帳戶，而唔係建立重複帳戶。
3. 呼叫 `list_projects` 檢查目標專案。如果唔存在，請使用 `account_handle` 呼叫 `create_project`, `project_handle` 同明確嘅 `build_system`，然後用 `get_project` 讀取。值為 `xcode`, `gradle`, `bazel`, `mix`, `cargo` 同 `once` (Struo)。明確選擇 build system 可以避免預設建立 Xcode 專案。
4. 透過編輯 repository 同運行其 build tools 來配置下方對應嘅原生整合。MCP 管理托管資源；佢唔會編輯 checkout 或運行本機 build。Gradle 同 Bazel 亦透過 MCP 公開 `get_gradle_integration_guide` 同 `get_bazel_integration_guide`。
5. 提供獨立嘅 <.localized_link href="/guides/server/authentication#continuous-integration">build 驗證</.localized_link> 並透過 MCP 確認實際嘅 build/test 報告。MCP 憑證唔會登入本機 build tools。支援嘅 workload identity 或範圍限定嘅 `TUIST_TOKEN` 可以避免瀏覽器登入；原生整合會決定是否需要 CLI。

帳戶管理員可以使用 `connect_amp_workspace` 授權 Amp workspace，可選擇限制為一個 Amp project，用於 build 驗證。這會授予 CI 存取權，包括快取上傳，至 **帳戶中所有現有同未來嘅 Tuist 專案**, 因此管理員必須批准該信任連接。佢唔會授予 orb 帳戶/專案管理權。請參閱 <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 驗證</.localized_link> 了解支援嘅環境同續期。

## Xcode 專案 {#existing-xcode-project}

保留你現有嘅 Xcode 專案或 workspace，並逐個加入 Tuist 功能。無需生成專案。

<.localized_link href="/guides/get-started/existing-xcode-project">從 Xcode 專案開始 →</.localized_link>

## 生成嘅 Xcode 專案 {#generated-xcode-project}

讓 Tuist 從 Swift manifests 定義同生成你嘅 Xcode 專案。生成嘅專案將模組化 Xcode 專案嘅複雜性壓縮為簡潔、聲明式嘅 graph 描述，並且係 <.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 同 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link> 嘅嚴格要求.

<.localized_link href="/guides/get-started/generated-xcode-project">從生成嘅專案開始 →</.localized_link>

## Gradle 專案 {#gradle-project}

透過 `dev.tuist` Gradle plugin 將 Gradle 專案連接到 Tuist 嘅遠端快取、build 洞察同 test 洞察。

<.localized_link href="/guides/get-started/gradle-project">從 Gradle 專案開始 →</.localized_link>

## Elixir 專案 {#elixir-project}

透過 `tuist_ex` Hex 套件將 Elixir 專案連接到 Tuist 嘅 build 洞察、test 洞察、不穩定測試偵測同測試分片。

<.localized_link href="/guides/get-started/elixir-project">從 Elixir 專案開始 →</.localized_link>

## Rust 專案 {#rust-project}

透過 Tuist CLI 運行 Cargo 以報告 build 同個別測試結果（包括 doctests），並調查不穩定測試。

<.localized_link href="/guides/get-started/rust-project">從 Rust 專案開始 →</.localized_link>

## Bazel 專案 {#bazel-project}

將 Bazel workspace 指向 Tuist 嘅 Remote Execution API 快取同 Build Event Service，以喺你嘅團隊同 CI 之間分享快取命中同洞察。

<.localized_link href="/guides/get-started/bazel-project">從 Bazel 專案開始 →</.localized_link>

## Struo 專案 {#struo-project}

<a id="once-project"></a>

將 Struo 嘅可快取 scripts 同 build graphs 連接到 Tuist，以實現共享快取、即時 build 同 test 洞察、托管測試分片同應用程式預覽。

<.localized_link href="/guides/get-started/struo-project">從 Struo 專案開始 →</.localized_link>
