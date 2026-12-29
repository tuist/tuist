---
{
  "title": "Swift",
  "titleTemplate": ":title · Package Registries · Features · Guides · Tuist",
  "description": "透過 Tuist Swift 套件註冊中心（由 Tuist 全球快取網路支援），將 Swift Package Manager 的相依性解析時間從數分鐘縮短至數秒。"
}
---
# Swift 套件註冊中心 {#swift-package-registry}

隨著相依性數量增加，解析它們所需的時間也會隨之增長。雖然像 [CocoaPods](https://cocoapods.org/) 或 [npm](https://www.npmjs.com/) 等套件管理工具採用集中式架構，Swift Package Manager 卻不是。因此，SwiftPM 需要透過深度複製每個儲存庫來解析相依性，這不僅耗時，而且比集中式方法消耗更多記憶體。為了解決這個問題，Tuist 提供了 [套件註冊中心](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md)的實作，讓你可以僅下載你 _實際需要的_. 註冊中心裡的套件是基於 [Swift Package Index](https://swiftpackageindex.com/) ——如果你能在那裡找到某個套件，該套件也會在 Tuist 註冊中心提供。此外，這些套件會透過邊緣儲存分佈在全球各地，以在解析時將延遲降至最低。

## 使用方式 {#usage}

有兩種設定註冊中心的方式：

### 選項 1：產生時自動設定（建議） {#automatic-setup}

如果你使用 Tuist 產生專案，可以透過設定 `registryEnabled` 選項來啟用註冊中心，此選項位於你的 `Tuist.swift` 設定中：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

使用此選項時， `tuist generate` 會自動在你的工作區建立註冊中心設定檔，因此無需單獨執行 `tuist registry setup` 。

> [!TIP]
> `registryEnabled` 也會為透過 Xcode 預設 Swift Package Manager 整合（而非 Tuist 基於 XcodeProj 的整合）來整合相依性的專案設定註冊中心。它不會設定 Xcode 從註冊中心解析以來源控制 URL 宣告的套件。若要執行此操作，請執行 `tuist registry setup` 在每台機器上執行一次，如 <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">解析來源控制套件</.localized_link>.


### 選項 2：手動設定 {#manual-setup}

若要手動設定註冊中心，請在專案目錄中執行以下命令：

```bash
tuist registry setup
```

此命令會產生註冊中心設定檔，為你的專案啟用註冊中心。請確保提交此檔案，以便你的團隊也能受惠於註冊中心。

### 驗證（選用） {#authentication}

驗證為 **選用**. 若未驗證，你可以使用註冊中心，速率限制為 **每分鐘 1,000 次請求** （每個 IP 位址）。若要取得更高的速率限制，即 **每分鐘 20,000 次請求**, ，你可以透過執行以下命令進行驗證：

```bash
tuist registry login
```

> [!NOTE]
> 驗證需要 <.localized_link href="/guides/server/accounts-and-projects">Tuist 帳號和專案</.localized_link>.


### 解析相依性 {#resolving-dependencies}

若要從套件登錄處而非原始碼控制系統解析相依性，請根據你的專案設定繼續閱讀：
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcode 專案</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">採用 Xcode 套件整合的生成專案</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">採用基於 XcodeProj 套件整合的生成專案</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swift 套件</.localized_link>

若要在 CI 上設定套件登錄處，請遵循以下指南： <.localized_link href="/guides/features/package-registries/swift/continuous-integration">持續整合</.localized_link>.

### 套件登錄處識別碼 {#package-registry-identifiers}

當你在 `Package.swift` 或 `Project.swift` 檔案中使用套件登錄處識別碼時，需要將套件的 URL 轉換為登錄處慣例格式。登錄處識別碼的格式一律為 `{organization}.{repository}`。例如，若要使用 `https://github.com/pointfreeco/swift-composable-architecture` 套件的登錄處，其套件登錄處識別碼將為 `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> 識別碼不能包含超過一個點。若儲存庫名稱包含點，則會以底線取代。
> 例如， `https://github.com/groue/GRDB.swift` 套件的登錄處識別碼將為 `groue.GRDB_swift`.

