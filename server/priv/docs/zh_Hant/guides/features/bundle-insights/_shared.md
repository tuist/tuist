## 標籤 {#tags}

上傳 Bundle 時可附加標籤，以區分建置變體、環境或發布通道。Bundle 標籤遵循與 Build Insights 標籤相同的慣例：

```bash
tuist inspect bundle App.ipa --tags paid production
```

在 CI 中，你也可以使用以下方式設定以逗號分隔的標籤： `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

明確 `--tags` 會取代環境變數中的標籤。標籤可包含字母、數字、連字號和底線，每個 Bundle 最多 10 個標籤，每個標籤最多 50 個字元。Android Bundle 也適用相同的選項。 `--json` 僅保留在本機，不會上傳標籤或 Bundle。

標籤會顯示在 Bundle 名稱旁及 Bundle 詳細資訊中。使用儀表板的 **標籤** 篩選器並輸入標籤，以在 Bundle 清單中納入或排除該標籤。比對為完全相符且區分大小寫，即使篩選運算子標示為 **包含** 與 **不包含**: `paid` 不相符 `paid-extra`。若要從 CLI 進行篩選：

```bash
tuist bundle list --tags paid production
```

CLI、API (`?tags=paid,production`) 和 MCP `list_bundles` 工具 (`tags: ["paid", "production"]`) 會回傳包含 **所有** 指定標籤的 Bundle。API 上傳接受 `bundle.custom_metadata.tags`；清單和詳細資訊回應會回傳 `custom_metadata.tags`。現有沒有標籤的 Bundle 仍可照常使用。標籤用於篩選 Bundle 清單；它們不會變更大小圖表或自動比較與閾值基準。

現有客戶端可以繼續上傳和讀取沒有標籤的 Bundle。更新後的客戶端也可以讀取省略 `custom_metadata`的舊版伺服器回應。儲存和篩選標籤需要支援 Bundle 標籤的伺服器版本：舊版伺服器會忽略上傳中繼資料並拒絕標籤篩選。當未提供標籤時，更新後的客戶端會省略上傳中繼資料和標籤查詢參數。

## 瞭解 Bundle 大小 {#understanding-sizes}

對於每個分析過的 Bundle，Tuist 會回報兩個數值：

- **安裝大小**: 應用程式安裝到裝置後所佔用的空間。
- **下載大小**: 使用者下載的壓縮大小。對於 Apple Bundle，這僅會回報 `.ipa` (封存檔的大小)；對於 `.xcarchive` 或 `.app` 輸入，則無法提供此資訊。

大小以位元組為單位儲存，並使用十進位慣例顯示，其中 1 MB 為 1,000,000 位元組，1 GB 為 1,000,000,000 位元組 - 這與 Apple 用來回報儲存空間和應用程式大小的慣例相同 (請參閱 [Apple 裝置如何測量儲存容量](https://support.apple.com/en-us/102119))。733,446,863 位元組的安裝大小會顯示為 733.4 MB。

## 持續整合 {#continuous-integration}

若要長期追蹤 Bundle 大小，請在 CI 上分析 Bundle。首先，請確保你的 CI 已 <.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>.

Tuist 還需要知道要將 Bundle 回報給哪個專案。如果你尚未連線專案，請執行 `tuist init`，或自行宣告 handle：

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

設定完成後，你可以查看 bundle 大小隨時間的變化：

![Bundle 大小圖表](/images/guides/features/bundle-size/bundle-size-graph.png)

## Pull/merge request 評論 {#pullmerge-request-comments}

> [!WARNING]
> **需要整合 Git forge**
>
> 若要取得自動的 pull/merge request 評論，請將你的 <.localized_link href="/guides/server/accounts-and-projects">Tuist 專案</.localized_link> 與 Git forge 整合： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">整個</.localized_link>.

當你的 Tuist 專案與 Git 平台（例如 [GitHub](https://github.com)）連線後，每當你執行 `tuist inspect bundle`:

![包含已檢查 bundle 的 GitHub app 評論](/images/guides/features/bundle-size/github-app-with-bundles.png)

## 大小閾值 {#size-thresholds}

> [!WARNING]
> **需要整合 Git forge**
>
> 若要使用大小閾值，請將 [Tuist GitHub App](https://github.com/apps/tuist) 連線至你的專案。你可以從專案的整合頁面進行此操作。

大小閾值可讓你在 bundle 大小相對於基準分支增加超過設定的百分比或絕對大小時，封鎖 pull request。當違反閾值時，Tuist 會在 PR commit 上建立 GitHub Check Run，封鎖合併直到大小增加問題解決為止：

![顯示超過 bundle 大小閾值的 PR 狀態檢查](/images/guides/features/bundle-size/github-pr-check-status.png)

Check run 會顯示基準大小、目前大小以及以設定單位表示的變化。如果增加是預期的，你可以直接在 GitHub UI 中點選 **接受** 按鈕：

![顯示違反閾值的 GitHub check run](/images/guides/features/bundle-size/github-check-run-threshold.png)

### 設定 {#size-thresholds-configuration}

若要設定閾值，請前往專案的 **設定 > Bundles** 分頁：

![Bundle 大小閾值設定](/images/guides/features/bundle-size/bundle-size-thresholds.png)

選擇 **安裝大小** 或 **下載大小**, 然後選擇 **閾值類型**:

- **百分比 (%)**: 相對於基準大小限制成長。支援小數百分比，例如 `0.47` 均支援。現有的百分比閾值會保留其設定的值與行為。
- **絕對大小 (MB)**: 以固定數量限制成長，與基準大小無關。輸入 `1.5` 以允許最多 1.5 MB 的成長。MB 使用十進位單位：1 MB = 1,000,000 位元組。值必須解析為正整數位元組。

![絕對 Bundle 大小成長閾值設定](/images/guides/features/bundle-size/absolute-size-threshold.png)

兩種類型都會與設定之 **基準分支** 上具有相同名稱、相同 Bundle 類型 (例如 `.app` 或 `.ipa`)，且至少有一個共同平台的最新 Bundle 進行比較。因此，模擬器 `.app` 只會與模擬器 `.app` 上傳進行比較。選擇性的 **Bundle 名稱** 會將規則限制為該 Bundle。只有當成長 **超過** 限制時，檢查才會失敗；成長相等、大小不變或減少則通過。如果沒有相符的基準或所選指標的記錄大小，則會跳過該規則。絕對限制支援零大小基準；百分比限制會繼續跳過它，因為百分比成長未定義。

### 限制誰可以接受 {#size-thresholds-approvals}

預設情況下，任何對儲存庫具有寫入權限的人都可以接受大小增加，因為 GitHub 會向他們顯示該按鈕。若要縮小範圍，請設定 **誰可以接受** 於 **設定 > Bundles**:

- **任何人**:  (預設值)。任何對儲存庫具有寫入權限的人。
- **選取的 GitHub 使用者**: 僅限你新增的 GitHub 使用者名稱。

不在清單上的人會導致檢查失敗並附上說明，而按鈕會保留給任何可以使用它的人。
