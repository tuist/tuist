---
{
  "title": "快速入門",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "選擇符合你目前應用程式建置方式的 Tuist 路徑：Xcode、生成的 Xcode 專案、Gradle、Elixir、Rust、Bazel 或 Struo。"
}
---
# 快速入門 {#get-started}

選擇符合你目前應用程式建置方式的路徑。每條路徑都會逐步說明需要安裝的內容、如何啟用快取、洞察與測試功能，以及如何進行端到端的設定驗證。你可以獨立採用這些路徑，或者在多個平台上交付軟體時將它們結合使用。

大多數路徑使用 <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>。Elixir 使用 Hex 套件，而 Struo 透過其原生 Tuist 提供者進行連線；這兩者都不需要 Tuist CLI 即可完成整合。

## 使用 MCP 建立帳號與專案 {#account-and-project}

代理程式可以透過位於 `https://tuist.dev/mcp` 的 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP 端點</.localized_link> 來配置 Tuist，無需安裝 Tuist CLI 或瀏覽儀表板：

1. 以使用者身分驗證 MCP 連線。已連線工作區的唯讀身分、匿名註冊或建置/CI 憑證無法建立帳號或專案。MCP 驗證指南涵蓋瀏覽器授權和支援的無頭 `auth.md` 宣告；使用者同意和組織 SSO 仍然適用。
2. 呼叫 `list_accounts` 並選擇具有 `can_create_projects: true` 權限的預期個人或組織帳號。當需要新的團隊帳號時，使用約定的 `handle` 呼叫 `create_organization` 會為已登入的使用者建立該帳號；這不能取代使用者註冊。請重複使用現有帳號，而不是建立重複的帳號。
3. 呼叫 `list_projects` 以檢查預期的專案。如果不存在，請使用 `account_handle` 呼叫 `create_project`, `project_handle` 和明確的 `build_system`，然後使用 `get_project` 讀取。值為 `xcode`, `gradle`, `bazel`, `mix`, `cargo` 和 `once` (Struo)。明確選擇建置系統可避免預設建立 Xcode 專案。
4. 透過編輯儲存庫並執行其建置工具來配置下方對應的原生整合。MCP 管理託管資源；它不會編輯簽出或執行本機建置。Gradle 和 Bazel 也透過 MCP 公開 `get_gradle_integration_guide` 和 `get_bazel_integration_guide`。
5. 提供獨立的<.localized_link href="/guides/server/authentication#continuous-integration">建置驗證</.localized_link>，並透過 MCP 確認實際的建置/測試報告。MCP 憑證不會登入本機建置工具。支援的工作負載身分或範圍限定的 `TUIST_TOKEN` 可避免瀏覽器登入；原生整合會決定是否需要 CLI。

帳號管理員可以使用 `connect_amp_workspace` 來授權 Amp 工作區（可選擇限制為單一 Amp 專案）以進行建置驗證。這會授予 CI 存取權限，包括快取上傳，至 **帳號中所有目前和未來的 Tuist 專案**, ，因此管理員必須核准該信任連線。它不會授予 orb 帳號/專案管理權限。請參閱<.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 驗證</.localized_link>以了解支援的環境和更新方式。

## Xcode 專案 {#existing-xcode-project}

保留現有的 Xcode 專案或工作區，並逐一新增 Tuist 功能。無需生成專案。

<.localized_link href="/guides/get-started/existing-xcode-project">從 Xcode 專案開始 →</.localized_link>

## 生成的 Xcode 專案 {#generated-xcode-project}

讓 Tuist 從 Swift 資訊清單定義並生成你的 Xcode 專案。生成的專案將模組化 Xcode 專案的複雜性壓縮為對圖的簡潔、宣告式描述，並且是<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>和<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link>的嚴格要求.

<.localized_link href="/guides/get-started/generated-xcode-project">從生成的專案開始 →</.localized_link>

## Gradle 專案 {#gradle-project}

透過 `dev.tuist` Gradle 外掛程式，將 Gradle 專案連線到 Tuist 的遠端快取、建置洞察與測試洞察。

<.localized_link href="/guides/get-started/gradle-project">從 Gradle 專案開始 →</.localized_link>

## Elixir 專案 {#elixir-project}

透過 `tuist_ex` Hex 套件，將 Elixir 專案連線到 Tuist 的建置洞察、測試洞察、不穩定測試偵測與測試分片。

<.localized_link href="/guides/get-started/elixir-project">從 Elixir 專案開始 →</.localized_link>

## Rust 專案 {#rust-project}

透過 Tuist CLI 執行 Cargo 以回報建置和個別測試結果（包括 doctests），並調查不穩定測試。

<.localized_link href="/guides/get-started/rust-project">從 Rust 專案開始 →</.localized_link>

## Bazel 專案 {#bazel-project}

將 Bazel 工作區指向 Tuist 的 Remote Execution API 快取和 Build Event Service，以在團隊和 CI 之間共用快取命中與洞察。

<.localized_link href="/guides/get-started/bazel-project">從 Bazel 專案開始 →</.localized_link>

## Struo 專案 {#struo-project}

<a id="once-project"></a>

將 Struo 的可快取腳本和建置圖連線到 Tuist，以實現共用快取、即時建置與測試洞察、託管測試分片以及應用程式預覽。

<.localized_link href="/guides/get-started/struo-project">從 Struo 專案開始 →</.localized_link>
