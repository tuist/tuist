---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將模組化 Xcode 專案壓縮成宣告式 Swift，並解鎖模組快取、選擇性測試、套件註冊表，以及基於圖表的建置與測試洞察。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

如果你想用 Tuist 從 Swift manifest 描述同生成 Xcode 專案，請遵循以下步驟。生成的專案會將模組化 Xcode 專案的複雜性，壓縮成簡潔的宣告式圖表描述。呢個亦係使用模組快取同選擇性測試的必要條件。

以下每個章節都會先說明目前欠缺嘅功能，然後介紹填補呢個缺口嘅功能。

## 先決條件

- 已安裝 Xcode 嘅 macOS
- <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 建立專案

如果係 agent 驅動嘅設定，請跟隨<.localized_link href="/guides/get-started#account-and-project">MCP 帳戶同專案建立</.localized_link>，並使用 `build_system: "xcode"`; `generated-xcode` 係 CLI 骨架工具嘅選項，而唔係 MCP 建置系統嘅值。喺 Mac 上，請喺空目錄中獨立建立本機專案骨架：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

將返回嘅 `account/project` 設定為生成嘅 `Tuist.swift` 中嘅 `fullHandle`，並保留 `project: .tuist()` 同其他選項。如果要使用唔同嘅 Tuist 伺服器，請喺嗰度設定 `url`。提供已授權嘅 `TUIST_TOKEN` 或受支援嘅工作負載身份以進行原生建置驗證；MCP 驗證唔會登入 CLI。繼續使用 `tuist generate --no-open` 同儲存庫嘅建置/測試指令。仍然需要 macOS 同 Tuist CLI，但如果有建置憑證，就唔需要瀏覽器登入。

或者使用互動式設定：

最快睇到效果嘅方法係建立全新專案。喺空目錄中，執行 `tuist init` 並選擇 **建立生成的專案**, 選擇平台、確認名稱，然後進行驗證並選擇擁有該專案嘅帳戶。

```bash
mkdir MyApp && cd MyApp
tuist init
```

如果選擇 CLI 配置而唔係 MCP，請先驗證 CLI，然後使用非互動形式：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

當 init 完成後，執行 `tuist generate`。Tuist 會喺你嘅 manifest 旁邊寫入 `.xcworkspace` 並喺 Xcode 中開啟佢。建置並執行 target。你應該會睇到範例 app 喺模擬器中啟動。

呢個就係「已連接 + 生成中」嘅狀態。以下所有內容都係可選且獨立嘅。

如果你要遷移現有 app，請先使用 [Xcode 專案遷移指南](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project)進行連接，然後返回並繼續處理適合你問題嘅章節。

## 專案生成

`.xcodeproj` 將你 app 嘅結構打包成 XML：檔案參考、建置階段、target 依賴、scheme 同建置設定都存喺同一棵樹中，冇任何基本元素可以將圖表視為圖表嚟推理。隨住專案增長，呢個結構會越來越難喺腦海中掌握，而且 Xcode 冇穩定嘅 handle 俾工具計算 hash 值嚟喺冇變更時跳過工作。

生成的專案會將圖表壓縮成宣告式 Swift。`Project.swift` 直接描述 target、依賴同資源，而 Tuist 會喺背後維護一個穩定嘅圖表模型。呢個模型解鎖咗以下章節嘅功能：模組快取會計算佢嘅 hash 值以重用二進制檔案，選擇性測試會計算佢嘅 hash 值以跳過輸入冇變更嘅測試。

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

每次 `tuist generate` 都會從 manifest 生成一個確定性嘅 workspace。請將 `.xcodeproj` 同 `.xcworkspace` 加入 `.gitignore`.

## 模組快取

從零開始編譯模組化 Xcode 專案係每部機器嘅成本。每個隊友同每個 CI runner 都會產生自己嘅相同目標檔案副本。Xcode 編譯快取可以縮短內部迴圈，但唔會消除每部機器建置每個 target 嘅成本，亦唔能用預先建置嘅二進制檔案替換整個 framework。

模組快取就可以做到。佢會喺你嘅圖表中建置每個可快取嘅依賴一次（framework、library、bundle），將生成嘅二進制檔案根據 target 輸入嘅 hash 值儲存，並喺後續生成時用二進制檔案替換 target。冇變更嘅模組會停止編譯：

```bash
tuist cache
```

第一次執行會編譯所有內容並將二進制檔案上傳到你嘅帳戶。喺下一次 `tuist generate` 時，冇變更嘅依賴會被佢哋嘅快取二進制檔案替換，Xcode 會連結 `.xcframework` 而唔係從原始碼編譯。

## 選擇性測試

`xcodebuild test` 唔知變更影響咗邊啲測試，所以 CI 每次 push 都會執行成個測試套件。隨住測試套件增長，實際需要執行嘅測試同實際執行嘅測試之間嘅差距，會由幾分鐘拉長到幾十分鐘。

選擇性測試只會執行自上次成功測試執行以嚟受變更影響嘅測試，使用專案圖表同模組快取依賴嘅相同 hash 演算法：

```bash
tuist test
```

第一次 `tuist test` 會執行所有測試並持久化每個 target 嘅 hash 值。後續執行會跳過輸入冇變更嘅 target。將 `tuist test` 移入 CI 代替 `xcodebuild test`，反饋時間就會由幾分鐘縮短到幾秒。

## 套件註冊表

Swift Package Manager 通過深度複製每個套件嘅 git 歷史嚟解析依賴，因為套件係通過 URL 尋址而唔係通過註冊表。喺有幾十個傳遞依賴套件嘅專案中，全新 checkout 時嘅解析會耗時數分鐘，而且每次 CI 作業都會重複。

Tuist Package Registry 提供同 Swift Package Index 追蹤嘅相同套件，但作為真正嘅註冊表，SwiftPM 只會獲取你實際需要嘅 commit。喺你嘅 `Tuist.swift` 中設定 `registryEnabled: true` 即可啟用一次:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

重新生成。套件解析時間由幾分鐘降至幾秒。

## 建置洞察

Xcode 會喺日誌同建置報告中記錄每個 target 嘅建置時間。兩者都唔會跨執行或跨機器聚合，所以建置時間倒退通常只會表現為整體 CI 變慢。

Build insights 會自動記錄每個生成 scheme 嘅構建時間同各階段耗時，完全唔使額外設定。打開 dashboard 嘅 **構建** 分頁，喺你下一次 `tuist generate` + 構建週期後查看。

## Test insights

Xcode 每次只會匯報單次執行嘅測試結果，無法匯總你真正需要嘅跨執行數據：不穩定測試率、每週耗時變化，以及邊啲模擬器變體失敗。

Test insights 會自動記錄每個生成 scheme 嘅測試結果同耗時，並關聯跨執行嘅結果。不穩定測試、慢測試同失敗會顯示喺 dashboard 嘅 **測試** 分頁。當不穩定測試累積時，可以喺 dashboard 隔離佢哋，等佢哋唔再阻擋合併。

## 帶埋團隊一齊

當團隊成員都使用同一個共享環境時，模組快取同選擇性測試嘅效益最為顯著。你可以喺 dashboard 嘅帳戶設定邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link> (Google, Okta, Microsoft)，令新成員加入只需點擊一下，而唔使每個人各自執行 `tuist auth login`.
