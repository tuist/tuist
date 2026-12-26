---
{
  "title": "Swift",
  "titleTemplate": ":title · Package Registries · 功能 · 指南 · Tuist",
  "description": "利用 Tuist Swift package registry 同 Tuist 全球快取網絡，將 Swift Package Manager 嘅解析時間由幾分鐘縮短至幾秒。"
}
---
# Swift Package Registry {#swift-package-registry}

隨着依賴套件增加，解析佢哋所需嘅時間都會增長。當其他套件管理器例如 [CocoaPods](https://cocoapods.org/) 或 [npm](https://www.npmjs.com/) 係集中式嘅，Swift Package Manager 就唔係。因此，SwiftPM 需要透過深度 clone 每個 repository 嚟解析依賴套件，呢個過程好花時間，而且比集中式方法佔用更多記憶體。為咗解決呢個問題，Tuist 提供咗 [Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md)嘅實作，等你可以只下載你 _真正需要_. Registry 入面嘅套件係基於 [Swift Package Index](https://swiftpackageindex.com/) -- 如果你喺嗰度搵到某個套件，咁呢個套件都可以喺 Tuist Registry 搵到。另外，套件會透過邊緣儲存分佈到全球，確保解析時嘅延遲降到最低。

## 用法 {#usage}

設定 registry 有兩個方法：

### 選項 1：生成時自動設定（建議） {#automatic-setup}

如果你用 Tuist 生成項目，可以透過設定 `registryEnabled` 選項嚟啟用 registry，喺你嘅 `Tuist.swift` 設定入面：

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

用呢個選項嘅話， `tuist generate` 會自動喺你嘅 workspace 建立 registry 設定檔。咁就唔使再 `tuist registry setup` 單獨執行。

> [!TIP]
> `registryEnabled` 亦會為透過 Xcode 預設 Swift Package Manager 整合嚟整合依賴嘅項目設定 registry，而唔係 Tuist 基於 XcodeProj 嘅整合。佢唔會設定 Xcode 去解析用 registry 嘅 source control URL 宣告嘅套件。要做到呢點，請執行 `tuist registry setup` 喺每部機器上執行一次，正如 <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">解析 source control 套件</.localized_link>.


### 選項 2：手動設定 {#manual-setup}

要手動設定 registry，請喺你項目嘅目錄執行以下指令：

```bash
tuist registry setup
```

呢個指令會產生一個 registry 設定檔，為你嘅項目啟用 registry。請確保呢個檔案已經 commit，等你嘅團隊都可以享受 registry 嘅好處。

### 驗證（選用） {#authentication}

驗證係 **選用**. 嘅。如果唔進行驗證，你可以使用 registry，速率限制為每個 IP 位址 **每分鐘 1,000 個請求** 。要獲取更高嘅速率限制，即 **每分鐘 20,000 個請求**, ，你可以透過執行以下指令進行驗證：

```bash
tuist registry login
```

> [!NOTE]
> 驗證需要 <.localized_link href="/guides/server/accounts-and-projects">Tuist 帳戶同項目</.localized_link>.


### 解析依賴 {#resolving-dependencies}

要從 Registry 解析依賴，而唔係從原始碼控制，請根據你嘅項目設定繼續閱讀：
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcode 項目</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">使用 Xcode 套件整合嘅生成項目</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">使用基於 XcodeProj 嘅套件整合嘅生成項目</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swift 套件</.localized_link>

要喺 CI 上設定 Registry，請跟住呢個指南： <.localized_link href="/guides/features/package-registries/swift/continuous-integration">持續整合</.localized_link>.

### 套件 Registry 識別碼 {#package-registry-identifiers}

當你喺 `Package.swift` 或 `Project.swift` 檔案中使用套件 Registry 識別碼時，你需要將套件嘅 URL 轉換為 Registry 慣例。Registry 識別碼嘅格式永遠為 `{organization}.{repository}`。例如，要使用 `https://github.com/pointfreeco/swift-composable-architecture` 套件嘅 Registry，套件 Registry 識別碼會係 `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> 識別碼唔可以包含多過一個點。如果儲存庫名稱包含點，佢會被替換為底線。
> 例如， `https://github.com/groue/GRDB.swift` 套件嘅 Registry 識別碼會係 `groue.GRDB_swift`.

