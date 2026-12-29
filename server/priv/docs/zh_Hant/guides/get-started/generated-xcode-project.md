---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 快速入門 · 指南 · Tuist",
  "description": "將模組化的 Xcode 專案壓縮為宣告式 Swift，並解鎖模組快取、選擇性測試、套件登錄檔，以及基於圖表的建置與測試洞察。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

當你希望 Tuist 從 Swift 資訊清單描述並生成 Xcode 專案時，請遵循此路徑。生成的專案會將模組化 Xcode 專案的複雜性壓縮為簡潔的圖表宣告式描述。這也是模組快取和選擇性測試的嚴格先決條件。

以下每個章節都會先說明目前的不足之處，然後逐步介紹填補這些缺口的功能。

## 先決條件

- 已安裝 Xcode 的 macOS。
- <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 建立專案

若採用代理驅動設定，請遵循<.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案建立</.localized_link>，並使用 `build_system: "xcode"`; `generated-xcode` 是 CLI 骨架選擇，而非 MCP 建置系統值。在 Mac 上，請在空目錄中分別建立本機專案骨架：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

將回傳的 `account/project` 設為生成的 `Tuist.swift` 中的 `fullHandle`，並保留 `project: .tuist()` 及其他選項。若要使用不同的 Tuist 伺服器，請在此處設定 `url`。提供授權的 `TUIST_TOKEN` 或受支援的工作負載身分以進行原生建置驗證；MCP 驗證不會登入 CLI。接著執行 `tuist generate --no-open` 及儲存庫的建置/測試指令。仍需 macOS 和 Tuist CLI，但在有建置憑證的情況下，不需要透過瀏覽器登入。

若改用互動式設定：

最快了解其運作方式的方法是建立全新專案。在空目錄中，執行 `tuist init` 並選擇 **建立生成的專案**, 選擇平台、確認名稱，然後進行驗證並選擇應擁有該專案的帳號。

```bash
mkdir MyApp && cd MyApp
tuist init
```

若選擇 CLI 佈建而非 MCP，請先驗證 CLI，然後使用非互動形式：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

init 完成後，執行 `tuist generate`。Tuist 會在你的資訊清單旁寫入 `.xcworkspace` 並在 Xcode 中開啟它。建置並執行目標。你應該會看到範例 App 在模擬器中啟動。

這就是「已連線 + 生成中」的狀態。以下所有内容皆為選用且獨立。

如果你要移轉現有的 App，請先透過 [Xcode 專案移轉指南](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project)進行連線，然後返回並繼續進行符合你問題的章節。

## 專案生成

`.xcodeproj` 將 App 的結構打包為 XML：檔案參考、建置階段、目標相依性、Scheme 和建置設定都存在於同一棵樹中，沒有任何基本元素可以將圖表作為圖表來推理。隨著專案增長，這種結構會越來越難在腦中掌握，而且 Xcode 沒有穩定的控制代碼讓工具對其進行雜湊運算並在沒有變更時略過工作。

生成的專案會將圖表壓縮為宣告式 Swift。`Project.swift` 直接描述目標、相依性和資源，Tuist 在背後維護圖表的穩定模型。正是這個模型解鎖了以下章節：模組快取對其進行雜湊運算以重複使用二進位檔，選擇性測試對其進行雜湊運算以略過輸入未變更的測試。

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            sources: ["MyApp/Sources/**"],
            dependencies: []
        )
    ]
)
```

每次 `tuist generate` 都會從資訊清單生成確定性的工作區。將 `.xcodeproj` 和 `.xcworkspace` 加入 `.gitignore`.

## 模組快取

從零開始編譯模組化 Xcode 專案是每台機器的成本。每位團隊成員和每個 CI 執行器都會產生自己的相同目標檔案副本。Xcode 編譯快取縮短了內部迴圈，但並未消除每台機器對每個目標的建置，也無法用預先建置的二進位檔取代整個框架。

模組快取可以做到。它會在圖表中建置每個可快取的相依性一次（框架、程式庫、套件），將產生的二進位檔根據目標輸入的雜湊值儲存，並在後續生成時將目標替換為其二進位檔。未變更的模組將停止編譯：

```bash
tuist cache
```

首次執行會編譯所有內容並將二進位檔上傳至你的帳號。在下一次 `tuist generate` 時，未變更的相依性會被其快取的二進位檔取代，Xcode 會連結 `.xcframework` 而不是從原始碼編譯。

## 選擇性測試

`xcodebuild test` 不知道變更影響了哪些測試，因此 CI 會在每次推送時執行整個測試套件。隨著測試套件增長，實際需要執行的測試與實際執行的測試之間的差距會從幾分鐘拉長到幾十分鐘。

選擇性測試僅執行自上次成功測試執行以來受變更影響的測試，它使用專案圖表以及模組快取所依賴的相同雜湊演算法：

```bash
tuist test
```

首次 `tuist test` 會執行所有測試並持久化每個目標的雜湊值。後續執行會略過輸入未變更的目標。將 `tuist test` 移入 CI 以取代 `xcodebuild test`，回饋時間將從幾分鐘縮短至幾秒。

## 套件登錄檔

Swift Package Manager 透過深度複製每個套件的 Git 歷史記錄來解析相依性，因為套件是透過 URL 而非登錄檔來定址。在擁有數十個傳遞相依套件的專案中，全新檢出時的解析會耗時數分鐘，並且在每個 CI 作業中重複執行。

Tuist 套件登錄檔提供與 Swift Package Index 追蹤的相同套件，但作為真正的登錄檔，SwiftPM 只會擷取你實際需要的提交。只需在 `Tuist.swift` 中設定 `registryEnabled: true` 即可啟用一次:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

重新生成。套件解析時間從數分鐘降至數秒。

## 建置洞察

Xcode 在日誌和建置報告中記錄每個目標的建置時間。兩者都不會跨執行或跨機器進行匯總，因此建置時間的回退通常只會表現為整體 CI 變慢。

「建置洞察」會自動記錄每個生成方案的建置總時長與各階段耗時。無需額外設定。開啟儀表板的 **建置** 分頁，於下次 `tuist generate` 與建置週期後查看。

## 測試洞察

Xcode 每次執行僅回報單一測試案例的結果，無法彙整你真正需要的跨執行數據：不穩定測試發生率、每週耗時變化，以及哪些模擬器變體執行失敗。

「測試洞察」會自動記錄生成方案中每個測試的結果與耗時，並關聯跨執行的數據。不穩定測試、執行緩慢的測試與失敗項目都會顯示在儀表板的 **測試** 分頁。當不穩定測試累積時，可直接從儀表板將其隔離，避免阻擋合併流程。

## 讓團隊共同參與

模組快取與選擇性測試在團隊成員共享相同環境時能發揮最大效益。請從儀表板的帳戶設定邀請團隊成員加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link> (Google、Okta、Microsoft)，讓新成員只需點擊一下即可完成入職，無需逐一執行 `tuist auth login`.
