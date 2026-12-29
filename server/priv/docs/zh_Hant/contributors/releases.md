---
{
  "title": "版本發布",
  "titleTemplate": ":title | 貢獻者 | Tuist",
  "description": "了解 Tuist 的持續發布流程如何運作"
}
---
# 版本發布

Tuist 會在變更合併至主分支時自動發布新版本。CLI、伺服器以及 Kura 快取伺服器皆透過發布管道（canary、release candidate、stable）進行發布，以確保建議的安裝版本保持穩定且更新頻率較低；發布 release candidate 並將其升級為 stable 是每週定期執行的謹慎步驟。應用程式則持續發布（iOS 應用程式僅持續部署至 TestFlight，詳情請見 [這裡](#app-store-release)).

## 概覽

我們發布以下主要元件：
- **Tuist CLI** - 命令列工具，透過 canary、release candidate 和 stable [管道](#release-channels)
- **Tuist Server** - 後端服務，採用與 CLI 相同的管道模式發布
- **Kura** - 快取伺服器，採用與 CLI 相同的管道模式發布
- **Tuist App** - macOS 與 iOS 應用程式，持續發布（iOS 應用程式僅持續部署至 TestFlight，詳情請見 [這裡](#app-store-release))

每次推送至 `main` 會為 CLI、伺服器和 Kura 發布 canary 預發布版本。只有當維護者將經過充分測試的 release candidate 升級時，才會為這些元件發布 stable 版本，且每週排程會同步觸發這三條發布線（請參閱 [發布管道](#release-channels))。應用程式在每次推送至 `main`.

## 運作方式

### 1. 提交規範

我們使用 [Conventional Commits](https://www.conventionalcommits.org/) 來組織我們的提交訊息。這使我們的工具能夠了解變更的性質、決定版本升級幅度，並產生相應的變更日誌。

格式： `type(scope): description`

#### 提交類型及其影響

| 類型 | 說明 | 版本影響 | 範例 |
|------|-------------|----------------|---------|
| `feat` | 新功能或能力 | 次要版本升級 (x.Y.z) | `feat(cli): add support for Swift 6` |
| `fix` | 錯誤修復 | 修補版本升級 (x.y.Z) | `fix(app): resolve crash when opening projects` |
| `docs` | 文件變更 | 無發布 | `docs: update installation guide` |
| `style` | 程式碼風格變更 | 無發布 | `style: format code with swiftformat` |
| `refactor` | 程式碼重構 | 無發布 | `refactor(server): simplify auth logic` |
| `perf` | 效能改善 | 修補版本升級 | `perf(cli): optimize dependency resolution` |
| `test` | 測試新增/變更 | 無發布 | `test: add unit tests for cache` |
| `chore` | 維護任務 | 無發布 | `chore: update dependencies` |
| `ci` | CI/CD 變更 | 無發布 | `ci: add workflow for releases` |

對於 CLI，這些升級決定了金絲雀版本與變更日誌分組。穩定的 CLI 版本為次要版本系列 (`X.Y.0`) 手動切分，而穩定的修補版本 (`X.Y.Z`) 僅來自回溯移植，所以 `feat` 或 `fix` 透過下方的頻道流程交付給 CLI 使用者，而非作為立即的穩定版本發布。

#### 重大變更

重大變更會觸發主要版本升級 (X.0.0)，並應在 commit 主體中指明：

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. 變更偵測

每個元件使用 [git cliff](https://git-cliff.org/) 以：
- 分析自上次發布以來的 commit
- 依範圍篩選 commit (cli、app、server)
- 判斷是否有可發布的變更
- 自動產生變更日誌

### 3. 發布管線

當偵測到可發布的變更時：

1. **版本計算**: 管線會決定下一個版本號
2. **變更日誌產生**: git cliff 會根據 commit 訊息產生變更日誌
3. **建置流程**: 元件會被建置並測試
4. **產物產生**: 會產生特定版本的資產，例如 CLI 套件、檢查碼以及 `tuist.spec.json` CLI 規格產生自 `tuist --experimental-dump-help`
5. **建立發布**: 會建立包含產物的 GitHub 版本
6. **散布**: 更新會推送到套件管理器（例如 CLI 的 Homebrew）

對於 app，這會在每次合併時產生穩定發布。對於 CLI、server 和 Kura，相同的自動管線會產生 **金絲雀** 僅限預發布；候選發布版和穩定版在每週發布列車上切出（請參閱 [發布管道](#release-channels)).

### 4. 範圍篩選

每個元件僅在有相關變更時才會發布：

- **CLI**: 包含...的 commit `(cli)` scope 或無 scope
- **App**: 包含...的 commit `(app)` scope
- **Server**: 包含...的 commit `(server)` scope

## 發布管道

CLI、Server 和 Kura 不會在每次推送至 `main` 時自動升級為穩定版。每個元件透過三個管道發布，確保建議安裝版本保持穩定且更新步調較慢，同時讓早期使用者能持續取得每次提交的建置。面向使用者的文件位於 <.localized_link href="/cli/release/channels">CLI 發布管道</.localized_link> 與 <.localized_link href="/guides/server/self-host/release/channels">Server 發布管道</.localized_link>；本節為維護者操作手冊。

每個元件使用相同的三個管道：

| 管道 | 版本 | 切出方式 |
|---------|---------|--------|
| 金絲雀 | `X.Y.0-canary.N` | 自動，每次涉及該元件的推送至 `main` (`<component>-release.yml`；針對 Kura，由 `server-production-deployment.yml` 當 `kura/` 變更時呼叫） |
| 候選發布版 | `X.Y.0-rc.N` | 每週一，或手動在 `releases/<component>-<major>.<minor>.x` 分支（`<component>-rc.yml`) |
| 穩定版 | `X.Y.Z` | 每週一，或手動透過提升經過充分驗證的候選版（`<component>-promote.yml`）；修補透過 `<component>-backport.yml` |

金絲雀和候選發布版建置會作為 GitHub 預發布版發布（永不標記為「Latest」，永不移動 `:latest`  於 GHCR，CLI 永不推送至 Homebrew），因此套件管理工具和映像檔解析器僅在明確選擇加入時才會選取它們。金絲雀版始終針對下一個未發布的次要版本：一旦切出候選版線， `main`的金絲雀版就會推進至下一個次要版本。

託管的 Tuist 不會等待穩定版列車：Server 會依每次提交進行部署，且託管的金絲雀版和正式環境會執行最新的 Kura 金絲雀版。部署級聯會在部署該金絲雀版之前先發布它本身，因此 `kura-release.yml` 本身沒有觸發條件。僅變更 Kura 發布工具 (`mise/tasks/kura/**`、 `kura-*.yml` 工作流) 並不會發布 canary 版本。

你不需要手動挑選版本號。每個通道的下一個版本都是由現有的 git 標籤透過 `mise/tasks/<component>/release/channel-version.sh` 衍生而來，下方的工作流會呼叫它。

發布分支會依元件劃分命名空間 (`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` 用於 CLI)，因此這三個元件的版本線永遠不會在同一個次版本衝突。

### 每週排程

每週一 UTC 06:00，這三個元件的發布作業會同步執行： **CLI 發布至穩定版**, **Server 發布至穩定版**, 與 **Kura 發布至穩定版**. 每個作業都會推進最新的尚未穩定 RC 版本線，通常是上週一建立的版本線。若無此類版本線，該作業將不會發布任何內容。

當發布完成時，無論結果如何，其對應的 **Release Candidate** 工作流程（`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`) 會透過 `workflow_run` 觸發，並從 `main`.

如果其中一個排程執行失敗或遭取消，系統會在 Slack 發布訊息。當發布分支在其最新的 RC 之後有新增提交時，發布就會失敗。若要發布該版本線，請在其上建立新的 RC 並手動發布。否則，下週一將改為發布更新的版本線。

### 建立候選發布版本

若要在每週排程外建立新版本線 (請將下方的元件工作流名稱替換為實際名稱)：

1. 執行 **&lt;元件&gt; Release Candidate** 工作流程（例如 `server-rc.yml`)，並將 `branch` 輸入留空。
2. 它會發布 `X.Y.0-rc.1` ，成功後會建立受保護的 `releases/<component>-X.Y.x` 分支於建置的提交節點。

若要將關鍵修復或回退問題拉入 soaking 版本線，請透過 PR 將其 cherry-pick 到發布分支 (與 backport 流程相同；CI 永遠不會自動 cherry-pick)，然後迭代 RC：

1. 從 `releases/<component>-X.Y.x` 建立分支，cherry-pick 修復內容，開啟 PR 回到發布分支，解決其中的任何衝突並合併。
2. 執行 **Release Candidate** 工作流，並再次使用 `branch=releases/<component>-X.Y.x`。它會發布 `X.Y.0-rc.(N+1)` 自分支 HEAD。

soaking 版本線會凍結功能：只有關鍵修復和回退問題才能加入其中。

### 發布至穩定版

若要在每週排程之外將版本線發布為穩定版，且其 RC 已完成充分測試：

1. 執行 **&lt;元件&gt; 發布至穩定版** 工作流程（例如 `server-promote.yml`），並將 `branch=releases/<component>-X.Y.x`.
2. 它會發布帶有 SemVer 標籤的映像檔，並加上 `make_latest=true`，並將 GHCR `:latest` 標籤與 GitHub「Latest」指標。CLI 還會一併更新 Homebrew formula。

除非分支 HEAD 正好是最新 RC 所指向的提交，否則發布程序會拒絕執行。因此，如果在最後一個 RC 之後有任何修復合併至該版本線，您必須建立新的 RC 並讓其通過充分測試，才能發布為穩定版。

### 將修復回溯移植至穩定版本線

版本線穩定後，請使用僅限 CLI 的 **Backport Release** 工作流程（`cli-backport.yml`）：將修復 cherry-pick 至 `releases/X.Y.x` 透過 PR，然後使用該分支執行工作流程以發布 `X.Y.(Z+1)`。回溯移植絕不會移動「Latest」指標或 Homebrew formula。同時維護兩個版本線：目前版本線接收回歸與安全性修復，前一個版本線僅接收嚴重與安全性修復。其他錯誤修復不會回溯移植，而是隨下一個 minor 版本發布。

對於 server 和 Kura，請使用 **Server Backport Release** (`server-backport.yml`）或 **Kura Backport Release** (`kura-backport.yml`）。發布程序僅發布 RC 的 `X.Y.0` ；無法修補已穩定的版本線。

1. 從所選 `X.Y` 版本線上最新發布的穩定元件標籤開始，並針對其現有的 `releases/server-X.Y.x` 或 `releases/kura-X.Y.x` 分支開啟精準修復 PR。較新的 minor 或 major 版本發布不會阻礙對維護中版本線的修補。請避免引入無關的 main 分支變更。
2. 審查並合併原始 PR。擷取遠端發布分支並驗證其 **最終合併節點**, 包含元件支援的平台與 TLS 正負控制組。通過的合併前標頭並不代表其他 squash 或 merge commit 已具備資格。
3. 在獲得獨立的發布核准後，派發對應的回溯移植工作流程 **（從 main**, 設定 `source_sha` 設定為該確經驗證的合併節點，並將 `base_tag` 設定為目前的穩定標籤，例如 `server@X.Y.Z` 或 `kura@X.Y.Z`。工作流程會推導出 `X.Y.(Z+1)`；操作人員不選擇 minor 版本升級或發布 canary 內容。

Planning 會重新整理確切的遠端分支與基礎標籤，要求所選來源等於分支節點，拒絕未變更的來源或元件外的變更、其信任原則輸入與驗證，並固定已解析的基礎提交。源自 main 的控制項會在版本化映像檔與 GitHub 發布前立即重複這些檢查。如果來源分支、穩定基礎或可用版本發生變更，請停止並重新驗證，而非替換為新來源。

回溯移植使用現有的多平台發布工具，而不會移動 GitHub 的「Latest」指標或 GHCR `:latest`。發布與託管部署是分開的：這些工作流程不會升級託管伺服器或 Kura 叢集、略過金絲雀驗證，或驗證已安裝的執行環境。建置輔助工具和 Dockerfile 仍來自選定的穩定來源。控制項是發布關卡，而非免憑證的建置作業；建置可以在最終關卡前上傳未標記的映像檔摘要。映像檔和 GitHub 發布並非原子操作：如果在發布映像檔標籤後較晚的關卡失敗，請檢查部分發布並保留其原始來源和產物。切勿替換現有的發布，或在其標籤下使用不同的位元組。

## 撰寫優質的提交訊息

由於提交訊息會直接影響發布說明，因此撰寫清晰、具描述性的訊息非常重要：

### 建議做法：
- 使用現在式：「add feature」而非「added feature」
- 簡潔但具描述性
- 當變更僅針對特定元件時，請包含範圍
- 適用時引用 Issue： `fix(cli): resolve build cache issue (#1234)`

### 不建議做法：
- 使用模糊的訊息，如「fix bug」或「update code」
- 在單次提交中混入多個不相關的變更
- 忘記包含重大變更資訊

### 重大變更

對於重大變更，請在 `BREAKING CHANGE:` 提交主體中包含：

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## 發布工作流程

CLI、伺服器和 Kura 各自擁有一組頻道工作流程，並遵循相同的架構：

- `<component>-release.yml` - 在每次涉及元件的推送時發布金絲雀版本至 `main` （Kura 的是可重複使用的工作流程， `server-production-deployment.yml` 會在 `kura/` 變更時呼叫）
- `<component>-rc.yml` - 每週一發布候選版本（透過 `workflow_run` 在升級後），或手動發布或迭代候選版本
- `<component>-promote.yml` - 每週一 UTC 06:00 將待處理的候選版本升級為穩定版，或手動升級經過充分測試的候選版本
- `<component>-build-publish.yml` - 上述三者呼叫的共用建置與發布管線

CLI、伺服器和 Kura 另外還有 `<component>-backport.yml` 用於在穩定分支上發布修補程式。元件的所有工作流程會透過單一 `<component>-publish` 併行群組序列化，因此版本解析和標籤永遠不會競爭。Kura 是例外：其金絲雀版本使用 `kura-canary-publish` ，而其候選版本、升級和回溯移植使用 `kura-stable-publish`，因此長時間的穩定建置永遠不會阻擋部署串聯。標籤命名空間是不相交的，因此這兩個群組不會衝突。

Helm chart 和基礎架構映像檔（CAPI operator、runners controller、xcresult processor 映像檔、linux runner 映像檔等）仍透過 `.github/workflows/server-production-deployment.yml`發布。它在推送至 `main` 時執行，並針對託管部署串聯金絲雀 → 驗證測試 → 正式環境，同時在這些基礎架構元件變更時發布它們。App、快取、Gradle 外掛程式、skills、Noora 和獨立基礎架構控制器各自擁有專屬的 `*-release.yml` 工作流程。它們都共用變更偵測： `mise/tasks/release/components.json` 宣告每個元件的標籤前綴和包含路徑，而 git cliff 會將相符的提交轉換為發布說明。

CLI 建置（`cli-build-publish.yml`）也會產生並發布 `tuist.spec.json` 產物（產生自 `tuist --experimental-dump-help`），以便下游工具可以使用命令介面。

## 監控版本發布

你可以透過以下方式監控版本發布：
- [GitHub Releases 頁面](https://github.com/tuist/tuist/releases)
- GitHub Actions 分頁中的工作流程執行
- 每個元件目錄中的變更日誌檔案

## 優勢

此持續發布方式提供以下優勢：

- **快速交付**: 變更在合併後立即交付給使用者
- **減少瓶頸**: 無需等待手動發布
- **清晰的溝通**: 根據 commit 訊息自動產生變更日誌
- **一致的流程**: 所有元件採用相同的發布流程
- **品質保證**: 僅發布經過測試的變更

## 疑難排解

如果發布失敗：

1. 檢查失敗工作流程的 GitHub Actions 日誌
2. 確保你的提交訊息遵循慣例格式
3. 確認所有測試皆通過
4. 確認元件建置成功

對於需要立即發布的緊急修復：
1. 確保你的提交具有明確的範圍
2. 合併後，監控發布工作流程
3. 對於伺服器或 App，修復會在下次推送時交付；如有需要，可觸發手動發布
4. 對於 CLI，修復會自動進入 canary 頻道。若要讓穩定版使用者取得該修復，請將其回溯移植到受維護的穩定版本線（請參閱 [將修復回溯移植至穩定版本線](#backporting-fixes-to-a-stable-line))

## App Store 發布

雖然 CLI 和 Server 遵循上述的持續發布流程，但 **iOS App** 因 Apple 的 App Store 審查流程而成為例外：

- **手動發布**: iOS 應用程式發布需要手動提交至 App Store
- **審查延遲**: 每次發布都必須經過 Apple 的審核流程，可能需要 1 到 7 天
- **批次變更**: 每次 iOS 發布通常會將多項變更打包在一起
- **TestFlight**: Beta 版本可在 App Store 上架前透過 TestFlight 分發
- **發布說明**:  is not there. Just standard JSON. I'll make sure the translation of 

iOS 應用程式仍遵循相同的提交規範，並使用 git cliff 產生變更日誌，但實際發布給使用者的頻率較低，且採用手動排程。
