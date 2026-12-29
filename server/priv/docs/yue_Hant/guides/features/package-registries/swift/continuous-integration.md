---
{
  "title": "持續整合",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "了解如何喺持續整合中使用 Tuist Registry。"
}
---
# 持續整合 (CI) {#continuous-integration-ci}

Registry 喺 CI 上開箱即用，無需任何額外驗證設定。預設情況下，未經驗證嘅請求會受到速率限制，上限為 **每分鐘 1,000 個請求** 每個 IP 位址。

如果你需要更高嘅速率限制，即 **每分鐘 20,000 個請求**, 你可以透過執行 `tuist registry login` 進行認證。呢個操作需要設定 `TUIST_TOKEN` 環境變數。你可以按照<.localized_link href="/guides/server/authentication#account-tokens">認證指南</.localized_link>建立帳戶 token。.

> [注意]
> 以下嘅鑰匙圈設定僅喺你使用 `tuist registry login` 以獲取更高速率限制時先需要。喺大多數情況下，預設嘅未經驗證速率限制已經足夠，你可以完全跳過此步驟。
>
> 此外，只有喺使用套件嘅 Xcode 整合時，先需要建立一個新嘅預先解鎖鑰匙圈。


由於 `tuist registry login` 會將憑證儲存喺鑰匙圈中，你需要確保喺 CI 環境中可以存取該鑰匙圈。請注意，某啲 CI 供應商或自動化工具（例如 [Fastlane](https://fastlane.tools/) 已經會建立臨時鑰匙圈或提供內建嘅建立方法。不過，你亦可以透過使用以下代碼建立自訂步驟嚟建立一個：
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

確保你嘅預設鑰匙圈已建立並解鎖 _之前_ 執行 `tuist registry login`.

## 跨環境嘅增量解析 {#incremental-resolution-across-environments}

使用我哋嘅 registry 可以令 clean/cold 解析稍微快啲，如果你喺 CI 建置之間保留已解析嘅相依性，仲可以體驗到更大嘅改善。請注意，多得 registry，你需要儲存同還原嘅目錄大小比沒有 registry 時細好多，所需時間亦顯著減少。
喺使用預設 Xcode 套件整合時快取相依性，最好嘅方法係透過 `xcodebuild` 解析相依性時指定自訂嘅 `clonedSourcePackagesDirPath`。你可以將以下內容加入你嘅 `Tuist.swift` 檔案嚟完成：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

此外，你仲需要搵到 `Package.resolved` 嘅路徑。你可以透過執行 `ls **/Package.resolved` 嚟獲取路徑。路徑應該類似 `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

對於 Swift 套件同基於 XcodeProj 嘅整合，我哋可以使用位於專案根目錄或 `Tuist` 目錄中嘅預設 `.build` 目錄。設定 pipeline 時請確保路徑正確。

以下係使用預設 Xcode 套件整合時，用於解析同快取相依性嘅 GitHub Actions 工作流程範例：
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
