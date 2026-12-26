---
{
  "title": "發佈",
  "titleTemplate": ":title | 貢獻者 | Tuist",
  "description": "了解 Tuist 持續發佈流程嘅運作方式"
}
---
# 發佈

當變更合併到 main branch 時，Tuist 會自動發佈新版本。CLI、Server 同 Kura cache server 都透過發佈渠道（canary、release candidate、stable）發佈，確保推薦安裝版本保持穩定同更新節奏平穩；製作 release candidate 同將其升級為 stable 係每週有計劃嘅步驟。App 會持續發佈（iOS app 只會持續部署到 TestFlight，詳情見 [- macOS 同 iOS apps，持續發佈（iOS app 只會持續部署到 TestFlight，詳情見](#app-store-release)).

## ）

概覽
- **我哋會發佈以下主要組件：** Tuist CLI [- 命令列工具，透過 canary、release candidate 同 stable 渠道發佈](#release-channels)
- **渠道** Tuist Server
- **- 後端服務，使用同 CLI 一樣嘅渠道模式發佈** Kura
- **- Cache server，使用同 CLI 一樣嘅渠道模式發佈** Tuist App [- macOS 同 iOS apps，持續發佈（iOS app 只會持續部署到 TestFlight，詳情見](#app-store-release))

呢度 `main` ） [發佈頻道](#release-channels)會為 CLI、Server 同 Kura 發佈 canary prerelease。只有當 maintainer 將經過充分驗證嘅 release candidate 升級時，先會為呢啲組件推出 stable release，而且每週排程會同步啟動呢三個發佈流程（見 `main`.

## 發佈渠道

### ）。App 會喺每次 push 到

運作方式 [1. Commit 規範](https://www.conventionalcommits.org/) 我哋使用

Conventional Commits `type(scope): description`

#### 嚟規範我哋嘅 commit messages。呢個做法讓我哋嘅工具能夠理解變更嘅性質、決定版本升級幅度，並產生相應嘅 changelogs。

| 格式： | Commit 類型同佢哋嘅影響 | 類型 | 描述 |
|------|-------------|----------------|---------|
| `feat` | 版本影響 | 例子 | `feat(cli): add support for Swift 6` |
| `fix` | 新功能或能力 | Minor 版本升級 (x.Y.z) | `fix(app): resolve crash when opening projects` |
| `docs` | Bug 修復 | 無發佈 | `docs: update installation guide` |
| `style` | 文件變更 | 無發佈 | `style: format code with swiftformat` |
| `refactor` | 代碼風格變更 | 無發佈 | `refactor(server): simplify auth logic` |
| `perf` | 效能提升 | 修補版本升級 | `perf(cli): optimize dependency resolution` |
| `test` | 測試新增/變更 | 無發佈 | `test: add unit tests for cache` |
| `chore` | 維護工作 | 無發佈 | `chore: update dependencies` |
| `ci` | CI/CD 變更 | 無發佈 | `ci: add workflow for releases` |

對於 CLI，呢啲版本升級會決定 canary 版本同 changelog 分組。穩定嘅 CLI 版本係 minor lines (`X.Y.0`) 手動切出，而穩定嘅 patches (`X.Y.Z`) 只來自 backports，所以一個 `feat` 或 `fix` 會透過以下嘅 channel flow 推送俾 CLI 用戶，而唔係作為即時穩定版發佈。

#### 破壞性變更

破壞性變更會觸發 major version 升級 (X.0.0)，並應喺 commit body 中標示：

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. 變更偵測

每個元件使用 [git cliff](https://git-cliff.org/) 以：
- 分析自上次發佈以嚟嘅 commits
- 按 scope (cli, app, server) 過濾 commits
- 判斷有冇可發佈嘅變更
- 自動產生 changelogs

### 3. 發佈流水線

當偵測到可發佈嘅變更時：

1. **版本計算**: 流水線會決定下一個版本號
2. **Changelog 產生**: git cliff 根據 commit 訊息產生變更日誌
3. **建置流程**: 元件會進行建置同測試
4. **產物產生**: 會產生專屬發布資產，例如 CLI 套件、校驗碼同埋 `tuist.spec.json` CLI 規格由 `tuist --experimental-dump-help`
5. **建立發佈**: 會建立包含構件嘅 GitHub 發布
6. **散佈**: 更新會推送到套件管理器（例如 CLI 嘅 Homebrew）

對於 app，呢個流程會喺每次 merge 時產生穩定版。對於 CLI、server 同 Kura，同樣嘅自動流水線會產生一個 **Canary** 僅限預先發佈；候選版本同穩定版本會喺每週發佈列車中切出（見 [發佈頻道](#release-channels)).

### 4. 範圍篩選

每個組件只喺有相關變更時先會發佈：

- **CLI**: 帶有 `(cli)` 範圍或無範圍
- **App**: 帶有 `(app)` 範圍
- **Server**: 帶有 `(server)` 範圍

## 發佈頻道

CLI、Server 同 Kura 唔會喺每次推送至 `main`。每個組件都會透過三個頻道發佈，確保推薦安裝版本保持穩定同更新較慢，而早期採用者就可以繼續使用逐提交建構版本。面向用戶嘅文檔位於 <.localized_link href="/cli/release/channels">CLI 發佈頻道</.localized_link> 同 <.localized_link href="/guides/server/self-host/release/channels">Server 發佈頻道</.localized_link>；而呢個部分係維護者嘅操作手冊。

每個組件都使用相同嘅三個頻道：

| 頻道 | 版本 | 切出方式 |
|---------|---------|--------|
| Canary | `X.Y.0-canary.N` | 自動，喺每次涉及組件嘅推送至 `main` (`<component>-release.yml`；對於 Kura，由 `server-production-deployment.yml` 當 `kura/` 變更） |
| 候選版本 | `X.Y.0-rc.N` | 每週一，或手動，喺一個 `releases/<component>-<major>.<minor>.x` 分支（`<component>-rc.yml`) |
| 穩定版本 | `X.Y.Z` | 每週一，或手動，透過提升已充分測試嘅 RC（`<component>-promote.yml`）；修補透過 `<component>-backport.yml` |

Canary 同 RC 建構會以 GitHub 預先發佈形式發佈（永遠唔會標記為 "Latest"，永遠唔會移動 `:latest` 喺 GHCR 上，永遠唔會推送至 CLI 嘅 Homebrew），所以套件管理員同映像解析器只喺明確選擇加入時先會選取佢哋。Canary 永遠針對下一個未發佈嘅次要版本：一旦切出 RC 線， `main`嘅 Canary 就會推進到下一個次要版本。

Hosted Tuist 唔會等待穩定列車：Server 會按提交部署，而 hosted canary 同 production 會運行最新嘅 Kura canary。部署級聯會喺部署之前先發佈該 Canary 本身，所以 `kura-release.yml` 本身冇獨立觸發條件。單純修改 Kura 發佈工具 (`mise/tasks/kura/**`， `kura-*.yml` workflows) 唔會發佈 canary 版本。

你唔需要手動揀選版本號。每個 channel 嘅下一個版本都係由現有 git tags 推算出嚟，透過 `mise/tasks/<component>/release/channel-version.sh`，以下嘅工作流程會調用佢。

Release branch 會按元件劃分 namespace (`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` ，例如 CLI)，確保三個元件嘅發佈線唔會喺同一個 minor 版本衝突。

### 每週排程

逢星期一 UTC 06:00，三個元件嘅 promote 工作會同步執行： **CLI 升級至 Stable**, **Server 升級至 Stable**, 同 **Kura 升級至 Stable**. 每個都會推進最新且尚未穩定嘅 RC 線，通常係上個星期一切出嘅線。如果冇呢條線，該任務就唔會發布任何內容。

當 promote 完成後，無論結果如何，對應嘅 **Release Candidate** 工作流程（`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`) 會透過 `workflow_run` 觸發，並從 `main`.

如果任何排程執行失敗或被取消，系統會喺 Slack 發送訊息。當 release branch 喺最新 RC 之後仲有 commits 時，promote 就會失敗。要發佈呢條線，請喺上面切出一個新 RC 並手動 promote。否則，下星期一就會改為升級更新嘅線。

### 切出 Release Candidate

要喺每週排程外切出新線 (請替換下方嘅元件工作流程名稱)：

1. 執行 **&lt;元件&gt; Release Candidate** 工作流程（例如 `server-rc.yml`) 並留空 `branch` 輸入欄位。
2. 佢會發佈 `X.Y.0-rc.1` ，成功後會建立受保護嘅 `releases/<component>-X.Y.x` branch 喺構建完成嘅 commit 上。

要將關鍵修復或 regression 加入 soaking line，請透過 PR cherry-pick 到 release branch (同 backport 流程一樣；CI 唔會自動 cherry-pick)，然後迭代 RC：

1. 從 `releases/<component>-X.Y.x`，cherry-pick 修復，開 PR 返回 release branch，解決衝突後 merge。
2. 執行 **Release Candidate** 工作流程，並使用 `branch=releases/<component>-X.Y.x`。佢會發佈 `X.Y.0-rc.(N+1)` 從 branch HEAD。

Soaking line 會凍結新功能：只有關鍵修復同 regression 可以加入。

### 提升至穩定版

要喺每週排程之外提升版本線，並確保其 RC 已經穩定通過測試後：

1. 執行 **&lt;元件&gt; 提升至穩定版** 工作流程（例如 `server-promote.yml`）並使用 `branch=releases/<component>-X.Y.x`.
2. 佢會發佈帶有 semver 標籤嘅映像，並使用 `make_latest=true`，移動 GHCR `:latest` 標籤同 GitHub 嘅「Latest」指標。CLI 亦會更新 Homebrew formula。

除非分支 HEAD 正好係最新 RC 指向嘅 commit，否則提升程序會拒絕執行。所以如果喺最後一個 RC 之後有任何修復合併到版本線，你必須切一個新 RC 並等佢穩定通過測試，先可以作為穩定版發佈。

### 將修復 backport 到 stable 分支

一旦版本線穩定，就使用僅限 CLI 嘅 **Backport Release** 工作流程（`cli-backport.yml`）：cherry-pick 修復到 `releases/X.Y.x` 透過 PR，然後用該分支執行工作流程以切出 `X.Y.(Z+1)`。回溯永遠唔會移動「Latest」指標或 Homebrew formula。同時維護兩條版本線：當前版本線處理回歸同安全修復，前一個版本線只處理嚴重同安全修復。其他 bug 修復唔會回溯，會隨下一個 minor 版本發佈。

對於 server 同 Kura，使用 **Server Backport Release** (`server-backport.yml`）或 **Kura Backport Release** (`kura-backport.yml`）。提升只會發佈 RC 嘅 `X.Y.0` ；佢無法修補已經穩定嘅版本線。

1. 從所選 `X.Y` 版本線嘅最新已發佈穩定元件標籤開始，並喺其現有嘅 `releases/server-X.Y.x` 或 `releases/kura-X.Y.x` 分支中開啟一個精準修復嘅 PR。較新嘅 minor 或 major 發佈唔會阻止修補受維護嘅版本線。將無關嘅 main 變更排除在外。
2. 審查並合併源頭 PR。抓取遠端發佈分支並驗證其 **最終合併頂端**, 包括元件支援嘅平台同 TLS 正負控制項。通過嘅 pre-merge head 並唔代表另一個 squash 或 merge commit 已符合資格。
3. 喺獲得獨立發佈批准後，觸發對應嘅回溯工作流程 **從 main**, 設定 `source_sha` 設定為該準確驗證後嘅合併頂端，並將 `base_tag` 設定為當前穩定標籤，例如 `server@X.Y.Z` 或 `kura@X.Y.Z`。工作流程會推導出 `X.Y.(Z+1)`；操作員唔會選擇 minor bump 或提升 canary 內容。

Planning 會刷新準確嘅遠端分支同基礎標籤，要求所選源頭等於分支頂端，拒絕未變更嘅源頭或元件外嘅變更、其信任策略輸入同驗證，並固定解析後嘅基礎 commit。Main 源頭嘅控制會喺版本化映像同 GitHub 發佈前立即重複呢些檢查。如果源頭分支、穩定基礎或可用版本發生變更，請停止並重新驗證，而唔係替換新源頭。

回溯移植會使用現有嘅多平台發佈器，而唔會移動 GitHub 嘅「Latest」指標或 GHCR `:latest`。發佈同託管部署係分開嘅：呢啲工作流唔會推廣託管伺服器或 Kura 機群、繞過金絲雀驗證，或驗證已安裝嘅執行環境。建置輔助工具同 Dockerfile 仍然來自所選嘅穩定來源。控制機制係發佈閘門，而唔係免憑證嘅建置作業；建置可以喺最終閘門之前上傳未標記嘅映像檔摘要。映像檔同 GitHub 發佈並非原子操作：如果喺發佈映像檔標籤後，後續閘門失敗，請檢查部分發佈並保留其原始來源同產物。切勿取代現有發佈或喺其標籤下使用唔同嘅位元組。

## 撰寫優質嘅 commit message

由於 commit message 會直接影響發佈說明，因此撰寫清晰、具描述性嘅訊息非常重要：

### 建議做法：
- 使用現在式：「add feature」而非「added feature」
- 簡潔但具描述性
- 當變更係針對特定元件時，請包含範圍
- 適用時引用 issue： `fix(cli): resolve build cache issue (#1234)`

### 避免做法：
- 使用含糊嘅訊息，例如「fix bug」或「update code」
- 喺一個 commit 中混合多個不相關嘅變更
- 忘記包含破壞性變更資訊

### 破壞性變更

對於破壞性變更，請包含 `BREAKING CHANGE:` 喺 commit body 中：

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## 發佈工作流

CLI、伺服器同 Kura 各自有自己嘅一組頻道工作流，遵循相同嘅結構：

- `<component>-release.yml` - 每當推送涉及元件變更時，喺 `main` （Kura 嘅係一個可重複使用嘅工作流，當 `server-production-deployment.yml` 會呼叫 `kura/` 變更）
- `<component>-rc.yml` - 每週一發佈候選版本（透過 `workflow_run` 推廣後），或手動發佈或迭代一個
- `<component>-promote.yml` - 每週一 UTC 06:00 將待定嘅 RC 推廣至穩定版，或手動推廣已充分測試嘅 RC
- `<component>-build-publish.yml` - 上述三者呼叫嘅共用建置同發佈管線

CLI、伺服器同 Kura 另外有 `<component>-backport.yml` 用於喺穩定線上剪裁修補程式。元件嘅所有工作流都會透過單一 `<component>-publish` 併發群組序列化，因此版本解析同標記永遠唔會競爭。Kura 係例外：其金絲雀使用 `kura-canary-publish` ，而其 RC、推廣同回溯移植使用 `kura-stable-publish`，因此長時間嘅穩定建置永遠唔會阻礙部署級聯。標籤命名空間係不相交嘅，因此兩個群組唔會衝突。

Helm chart 同基礎設施映像檔（CAPI operator、runners controller、xcresult processor image、linux runner image 等）仍然透過 `.github/workflows/server-production-deployment.yml`發佈。佢喺推送至 `main` 時執行，並為託管部署級聯金絲雀 → 驗收測試 → 生產環境，同時喺基礎設施元件變更時發佈佢哋。應用程式、快取、Gradle 插件、skills、Noora 同獨立基礎設施控制器各自有專用嘅 `*-release.yml` 工作流。佢哋全部共用變更偵測： `mise/tasks/release/components.json` 宣告每個元件嘅標籤前綴同包含路徑，而 git cliff 會將相符嘅 commit 轉換為發佈說明。

CLI 建置（`cli-build-publish.yml`）亦會產生並發佈 `tuist.spec.json` 產物（從 `tuist --experimental-dump-help`產生），以便下游工具可以使用指令介面。

## 監察版本發佈

你可以透過以下方式監察版本發佈：
- [GitHub Releases 頁面](https://github.com/tuist/tuist/releases)
- GitHub Actions 分頁查看工作流執行
- 每個組件目錄中的 Changelog 檔案

## 優勢

呢個持續發佈方式提供以下優勢：

- **快速交付**: 合併後用戶即可即時取得更新
- **減少瓶頸**: 無需等待手動發布
- **清晰溝通**: 根據 commit 訊息自動產生變更日誌
- **一致流程**: 所有元件使用相同嘅發布流程
- **品質保證**: 只有經過測試嘅變更先會發布

## 疑難排解

如果發佈失敗：

1. 檢查 GitHub Actions 日誌以查看失敗嘅工作流
2. 確保你嘅 commit 訊息遵循慣例格式
3. 驗證所有測試均已通過
4. 檢查組件是否成功構建

對於需要立即發佈嘅緊急修復：
1. 確保你嘅 commit 有明確嘅範圍
2. 合併後，監察發佈工作流
3. 對於 server 或 app，修復會喺下次 push 時發佈；如有需要，可觸發手動發佈
4. 對於 CLI，修復會自動推送到 canary 版本。要俾 stable 用戶使用，請將其 backport 到維護中嘅 stable 分支（請參閱 [將修復 backport 到 stable 分支](#backporting-fixes-to-a-stable-line))

## App Store 發佈

雖然 CLI 同 Server 遵循上述嘅持續發佈流程，但 **iOS app** 係例外情況，因為要經過 Apple 嘅 App Store 審核流程：

- **手動發佈**: iOS app 發布需要手動提交到 App Store
- **審核延遲**: 每次發布都必須經過 Apple 嘅審核流程，可能需要 1 至 7 日
- **批量更改**: 每次 iOS 發布通常會將多個變更打包埋一齊
- **TestFlight**: Beta 版本可以喺 App Store 發布前透過 TestFlight 分發
- **發佈說明**: 必須專門針對 App Store 指引嚟撰寫

iOS app 依然沿用相同嘅 commit 慣例，並使用 git cliff 生成更新日誌，但實際發佈俾用戶嘅頻率較低，而且採用手動排程。
