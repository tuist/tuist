## 標籤 {#tags}

上傳 bundle 時附加標籤，以區分建置變體、環境或發佈渠道。Bundle 標籤遵循與 Build Insights 標籤相同的慣例：

```bash
tuist inspect bundle App.ipa --tags paid production
```

喺 CI 中，你亦可以使用 `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

明確 `--tags` 會取代環境變數嘅標籤。標籤可以包含字母、數字、連字號同底線，每個 bundle 最多 10 個標籤，每個標籤最多 50 個字元。Android bundle 亦適用相同選項。 `--json` 僅限本機，唔會上傳標籤或 bundle。

標籤會顯示喺 bundle 名稱旁邊及 bundle 詳細資料中。使用 dashboard 嘅 **標籤** 篩選器並輸入標籤，以喺 bundle 列表中納入或排除該標籤。配對係精確且區分大小寫嘅，即使篩選運算子標示為 **包含** 同 **唔包含**: `paid` 唔符合 `paid-extra`。要從 CLI 篩選：

```bash
tuist bundle list --tags paid production
```

CLI、API (`?tags=paid,production`) 同 MCP `list_bundles` 工具 (`tags: ["paid", "production"]`) 會回傳包含 **所有** 指定標籤。API 上傳接受 `bundle.custom_metadata.tags`；列表同詳細資料回應會回傳 `custom_metadata.tags`。現有冇標籤嘅 bundle 會如常可用。標籤用於篩選 bundle 列表；佢哋唔會改變大小圖表或自動比較同閾值基準。

現有客戶端可以繼續上傳及讀取冇標籤嘅 bundle。更新後嘅客戶端亦可以讀取省略 `custom_metadata`嘅舊版伺服器回應。儲存及篩選標籤需要支援 bundle 標籤嘅伺服器版本：舊版伺服器會忽略上傳元數據並拒絕標籤篩選。當冇提供標籤時，更新後嘅客戶端會同時省略上傳元數據及標籤查詢參數。

## 了解 bundle 大小 {#understanding-sizes}

對於每個分析過嘅 bundle，Tuist 會報告兩個數值：

- **安裝大小**: 即 app 安裝喺裝置上後所佔用嘅空間。
- **下載大小**: 即用戶下載嘅壓縮大小。對於 Apple bundle，呢個數值只會針對 `.ipa` （即歸檔大小）報告；對於 `.xcarchive` 或 `.app` 輸入則無法提供。

大小以位元組儲存，並使用十進位慣例顯示，即 1 MB 為 1,000,000 位元組，1 GB 為 1,000,000,000 位元組 - 呢個同 Apple 報告儲存空間及 app 大小嘅慣例一樣（請參閱 [Apple 裝置如何量測儲存容量](https://support.apple.com/en-us/102119)）。733,446,863 位元組嘅安裝大小會顯示為 733.4 MB。

## 持續整合 {#continuous-integration}

要隨時間追蹤 bundle 大小，請喺 CI 上分析 bundle。首先，確保你嘅 CI 已經 <.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>.

Tuist 亦需要知道將 bundle 報告畀邊個專案。如果你仲未連接該專案，請執行 `tuist init`，或自行宣告 handle：

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

使用 <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> 於沒有 Swift manifest 的專案，例如 Gradle 專案。當兩個檔案都存在時， `Tuist.swift` 會優先採用。

GitHub Actions workflow 範例：

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

設定完成後，你可以觀察 bundle 大小隨時間的變化：

![Bundle 大小圖表](/images/guides/features/bundle-size/bundle-size-graph.png)

## Pull/Merge Request 留言 {#pullmerge-request-comments}

> [!WARNING]
> **需要整合 Git forge**
>
> 要取得自動的 pull/merge request 留言，請將你的 <.localized_link href="/guides/server/accounts-and-projects">Tuist 專案</.localized_link> 與 Git forge 整合： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">整個</.localized_link>.

當你的 Tuist 專案連線到 Git 平台（例如 [GitHub](https://github.com)）後，每當你執行 `tuist inspect bundle`:

![附有已檢查 bundle 的 GitHub App 留言](/images/guides/features/bundle-size/github-app-with-bundles.png)

## 大小閾值 {#size-thresholds}

> [!WARNING]
> **需要整合 Git forge**
>
> 要使用大小閾值，請將 [Tuist GitHub App](https://github.com/apps/tuist) 連線到你的專案。你可以從專案的整合頁面進行此操作。

大小閾值讓你能在 bundle 大小相對於基準分支的增幅超過設定的百分比或絕對值時，阻擋 pull request。當違反閾值時，Tuist 會在 PR commit 上建立 GitHub Check Run，並阻擋合併，直到大小增幅問題解決：

![顯示 bundle 大小閾值超出限制的 PR 狀態檢查](/images/guides/features/bundle-size/github-pr-check-status.png)

Check Run 會顯示基準大小、目前大小，以及以設定單位表示的變化。如果增幅是預期內，你可以直接從 GitHub UI 點擊 **Accept** 按鈕：

![顯示閾值違反的 GitHub check run](/images/guides/features/bundle-size/github-check-run-threshold.png)

### 設定 {#size-thresholds-configuration}

要設定閾值，請前往專案的 **設定 > Bundles** 分頁：

![Bundle 大小閾值設定](/images/guides/features/bundle-size/bundle-size-thresholds.png)

選擇 **安裝大小** 或 **下載大小**, 然後選擇 **閾值類型**:

- **百分比 (%)**: 相對於基準大小限制增長。支援小數百分比，例如 `0.47` 。現有嘅百分比閾值會保留其設定嘅數值同行為。
- **絕對大小 (MB)**: 以固定數額限制增長，獨立於基準大小。輸入 `1.5` 以允許最多 1.5 MB 嘅增長。MB 使用十進制單位：1 MB = 1,000,000 位元組。數值必須解析為正整數位元組。

![絕對 Bundle 大小增長閾值設定](/images/guides/features/bundle-size/absolute-size-threshold.png)

兩種類型都會與設定嘅 **基準分支** 上最新嘅 Bundle 進行比較，條件係名稱相同、Bundle 類型相同（例如 `.app` 或 `.ipa`），並且至少有一個共同平台，因此模擬器 `.app` 只會與模擬器 `.app` 上傳進行比較。可選嘅 **Bundle 名稱** 會將規則限制於該 Bundle。只有當增長 **超過** 限制時，檢查才會失敗；同等增長、大小不變或減少都會通過。如果冇匹配嘅基準或所選指標嘅記錄大小，則會跳過該規則。絕對限制支援零大小基準；百分比限制會繼續跳過，因為百分比增長係未定義嘅。

### 限制可以接受嘅人員 {#size-thresholds-approvals}

預設情況下，任何對儲存庫有寫入權限嘅人都可以接受大小增加，因為 GitHub 就係向呢啲人顯示按鈕。要縮窄範圍，請將 **誰可以接受** 設於 **設定 > Bundles**:

- **任何人**: （預設）。任何對儲存庫有寫入權限嘅人。
- **選取嘅 GitHub 用戶**: 僅限你新增嘅 GitHub 用戶名。

唔喺名單上嘅人會導致檢查失敗並附帶說明，而按鈕會保留俾任何有權限使用嘅人。
