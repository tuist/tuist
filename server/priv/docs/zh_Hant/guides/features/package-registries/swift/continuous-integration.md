---
{
  "title": "持續整合",
  "titleTemplate": ":title · Swift · 套件註冊中心 · 功能 · 指南 · Tuist",
  "description": "瞭解如何在持續整合中使用 Tuist Registry。"
}
---
# 持續整合 (CI) {#continuous-integration-ci}

註冊中心在 CI 上開箱即用，無需任何額外的驗證設定。預設情況下，未經驗證的請求會受到速率限制，限制為 **每分鐘 1,000 個請求** 每個 IP 位址。

如果你需要更高的速率限制，即 **每分鐘 20,000 個請求**, 你可以透過執行 `tuist registry login` 進行驗證。這需要設定 `TUIST_TOKEN` 環境變數。你可以按照<.localized_link href="/guides/server/authentication#account-tokens">驗證指南</.localized_link>建立帳戶權杖。.

> [!NOTE]
> 僅當你使用 `tuist registry login` 以取得更高的速率限制時，才需要以下鑰匙圈設定。在大多數情況下，預設的未驗證速率限制已足夠，你可以完全略過此步驟。
>
> 此外，僅在使用套件的 Xcode 整合時，才需要建立新的預先解鎖鑰匙圈。


由於 `tuist registry login` 會將憑證儲存在鑰匙圈中，因此你需要確保在 CI 環境中可以存取該鑰匙圈。請注意，某些 CI 提供者或自動化工具（如 [Fastlane](https://fastlane.tools/) ）已經會建立暫存鑰匙圈，或提供內建的方法來建立鑰匙圈。不過，你也可以透過使用以下程式碼建立自訂步驟來建立鑰匙圈：
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

確保你的預設鑰匙圈已建立並解鎖 _在_ 執行 `tuist registry login` 之前.

## 跨環境的增量解析 {#incremental-resolution-across-environments}

使用我們的註冊中心進行全新或冷啟動解析會稍微快一些，如果你能在 CI 建置之間保留已解析的相依性，還能體驗到更大的效能提升。請注意，得益於註冊中心，你需要儲存和還原的目錄大小比不使用註冊中心時小得多，從而大幅減少所需時間。
在使用預設 Xcode 套件整合時快取相依性的最佳方法，是在透過 `xcodebuild` 解析相依性時指定自訂的 `clonedSourcePackagesDirPath`。你可以將以下內容新增至 `Tuist.swift` 檔案來完成此操作：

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

此外，你還需要找到 `Package.resolved` 的路徑。你可以透過執行 `ls **/Package.resolved` 來取得該路徑。路徑應該類似於 `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

對於 Swift 套件和基於 XcodeProj 的整合，我們可以使用位於專案根目錄或 `Tuist` 目錄中的預設 `.build` 目錄。在設定管線時，請確保路徑正確。

以下是使用預設 Xcode 套件整合時，用於解析和快取相依性的 GitHub Actions 工作流程範例：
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
