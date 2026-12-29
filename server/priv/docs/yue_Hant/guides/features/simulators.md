---
{
  "title": "雲端模擬器",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 嘅機器上啟動 iOS 模擬器同 Android 模擬器，透過 Dashboard、CLI、API 或者經 MCP 嘅 Agent 嚟控制，並喺上面安裝你嘅 Previews。"
}
---
# 雲端模擬器 {#cloud-simulators}

雲端模擬器係喺 Tuist 機器上運行嘅 iOS 模擬器或 Android 模擬器，而唔係你本機。你要求一部裝置，Tuist 就會啟動佢，然後你或者 coding agent 可以喺任何地方控制佢：點擊、輸入同滑動、讀取無障礙樹、截圖、錄製螢幕、讀取 App 嘅日誌，或者喺瀏覽器入面實時觀看。

你唔需要建立或管理運行佢嘅機器。Tuist 會將你帳戶最多四個 iOS 模擬器放喺一部 Mac 上，每個 Android 模擬器都有自己獨立嘅 Linux 機器，用完就會刪除。每個模擬器按分鐘計費。

雲端模擬器會將你嘅 App 作為 <.localized_link href="/guides/features/previews">Preview</.localized_link> 或者你自己建構嘅 App 嚟運行。你可以用佢嚟喺冇 Mac 嘅情況下測試 pull request 嘅 build，讓 agent 檢查自己嘅改動，或者向隊友展示 bug。

## 建立模擬器 {#create}

帳戶嘅任何成員都可以建立模擬器。Viewer 可以睇到佢哋，但唔可以建立或使用。

| | iOS 模擬器 | Android 模擬器 |
| --- | --- | --- |
| 運行於 | Mac，每部 Mac 最多 4 個 | 獨立嘅 Linux 機器 |
| 裝置 | iPhone 同 iPad | `pixel_7` |
| 預設裝置 | `iPhone 18 Pro` | `pixel_7` |
| OS | iOS 27.3 (預設), 27.2, 27.0 | Android 14 (API 34) |
| 準備時間 | 大約一分鐘以內 | 大約 25 秒 |

Tuist 會預先啟動幾部預設裝置（`iPhone 18 Pro` 同 `pixel_7`），所以建立時通常會直接分配其中一部，大約一秒內就有回應。喺你帳戶已經運行嘅 Mac 上新增 iOS 模擬器只需要幾秒。當主機繁忙時，建立可能需要幾分鐘。

### 透過 Dashboard {#create-dashboard}

開啟 **模擬器** 喺你帳戶嘅側邊欄，然後點擊 **建立模擬器**. 選擇平台、裝置，如果係 iOS 仲要選擇 runtime，然後點擊 **建立**. 模擬器頁面會開啟，並喺裝置啟動後立即顯示。

要運行 Preview，開啟佢並點擊 **運行**, 然後 **喺瀏覽器中**. Tuist 會使用你建立嘅該平台最新且仲喺運行嘅模擬器，或者新建一個，然後喺上面安裝並啟動 Preview。

### 透過 CLI {#create-cli}

`tuist simulator` 指令需要 Tuist 4.221 或更高版本。登入後，建立模擬器：

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

指令喺準備好後會印出模擬器嘅 ID。傳入 `--platform android` 嚟使用 Android 模擬器，`--device` 嚟指定其他裝置，例如 `--device "iPad Air 11-inch (M4)"`，以及 `--runtime "iOS 27.2"` 嚟指定其他 iOS runtime。`--preview <id-or-link>` 會喺模擬器啟動後安裝並啟動 Preview，而 `--open` 會喺你 Mac 嘅視窗中顯示佢。

所有其他指令都將模擬器嘅 ID 作為第一個參數。設定 `TUIST_SIMULATOR_ID` 就可以省略佢：

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### 透過 API {#create-api}

使用具有 sandbox 寫入權限嘅帳戶 token，透過 `POST /api/accounts/{account_handle}/sandboxes/simulators` 建立模擬器。請求主體需要 `platform` (`ios` 或 `android`), `device`, `runtime`（僅限 iOS）同 `wait_seconds`。其他模擬器端點位於 `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}`； [API 參考](https://tuist.dev/api/docs) 將佢哋列於 **Sandbox 模擬器**.

如果冇 `wait_seconds`，請求會等待模擬器準備好，當主機繁忙時可能需要幾分鐘。如果有呢個參數，未準備好嘅模擬器會以 `creating` 狀態回應並繼續啟動。使用 `GET .../sandboxes/simulators` 列出模擬器，直到狀態變為 `ready`，或者帶有 `error_code` 同 `error_message` 嘅 `failed`.

### 透過 MCP 從 agent {#create-mcp}

連接至 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> 嘅 agent 會使用 `create_simulator` 建立模擬器，並取得佢嘅 `sandbox_id`, `session` 同 `device_id`。佢哋會使用 sandbox 裝置工具嚟驅動佢，例如 `send_sandbox_device_input`, `get_sandbox_device_ui` 同 `get_sandbox_screenshot`，並傳入呢三個值。`list_simulators` 同 `delete_simulator` 分別用嚟列出同刪除佢哋。

## 安裝你嘅 app {#install}

模擬器會從以下兩個來源之一執行 app：

- **Preview** 你可以讀取嘅帳戶專案之一。iOS 模擬器會安裝使用 `-sdk iphonesimulator` 建構嘅模擬器 build，而 Android 模擬器則安裝其 APK。請參閱 <.localized_link href="/guides/features/previews">Previews</.localized_link> 嚟分享。
- **你電腦上嘅 app**: 模擬器 `.app`（或包含佢嘅 `.zip`）或 `.apk`。CLI 會上傳佢，所以 Tuist 永遠唔會讀取你電腦上嘅路徑。

安裝方法：

- **Dashboard**: 點擊 **Launch preview** 喺模擬器頁面，然後選擇專案同 Preview。
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`，或 `tuist simulator install MyApp.app --launch`.
- **API**: `POST .../simulators/{simulator_id}/install` 配合 `preview_id`，或者配合你上傳 zip app 到 `POST .../simulators/{simulator_id}/uploads` 所取得嘅 `upload_id`。`launch: true` 會啟動佢。
- **MCP**: `install_simulator_app` 配合 `preview_id` 同 `launch: true`.

安裝會返回 app 嘅 bundle identifier，`tuist simulator launch --app-id` 同 `launch_sandbox_app` 工具會使用佢嚟再次啟動。

## 驅動模擬器 {#drive}

CLI、API 同 MCP 提供相同嘅操作。輸入可以透過無障礙識別碼或標籤嚟尋找元素，所以 agent 唔需要從截圖計算座標，而且可以等待畫面停止變化並回答上面嘅內容。

| 任務 | CLI（`tuist simulator …`) |
| --- | --- |
| 將畫面讀取為無障礙樹狀結構 | `describe-ui`，或 `describe-ui --short` 僅顯示可操作嘅內容 |
| 點擊元素或座標 | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| 取代文字欄位嘅文字 | `fill "jane@example.com" --label Email` |
| 輸入至聚焦欄位 | `type "hello"` |
| 滑動、捏合或旋轉 | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| 按下按鍵或硬件按鈕 | `key 40` (Return)、`button home` |
| 開啟網頁或深度連結 | `open-url myapp://settings` |
| 擷取螢幕截圖 | `screenshot -o screen.png` |
| 錄製螢幕 | `record start`，然後 `record stop -o demo.mp4`；錄製會喺 5 分鐘後停止 |
| 讀取應用程式嘅日誌和崩潰記錄 | `logs --app-id com.example.app`, `crashes` |
| 設定位置、傳送推播通知 | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| 更改外觀、狀態列、剪貼簿和權限 | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| 列出已安裝嘅應用程式 | `apps` |

喺任何輸入中加入 `--then-describe-ui`，以等待螢幕穩定並列印，而唔係休眠並呼叫 `describe-ui`。執行 `tuist simulator --help` 查看所有指令和選項。<.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP 工具清單</.localized_link> 包含對應嘅工具。

## 即時觀看模擬器 {#view}

每個模擬器喺儀表板上都有一個頁面，位於 **模擬器** 你帳戶嘅側邊欄中。佢會喺瀏覽器中串流裝置畫面，你可以用滑鼠同鍵盤嚟操作。喺裝置旁邊， **活動** 時間軸會顯示 Agent 和人員對它嘅操作、由誰執行以及執行時間。頁面還提供 **Launch preview**, 應用程式嘅即時 **日誌**, 全螢幕，以及 **刪除模擬器**.

- **CLI**: `tuist simulator open` 會喺你 Mac 嘅視窗中顯示模擬器。點擊即為觸控，按住 Option 鍵可加入第二根手指，而 Cmd+V 則會貼上你 Mac 嘅剪貼簿內容。
- **API 和 MCP**: `POST .../simulators/{simulator_id}/view` 和 `open_simulator_view` 會傳回 WebSocket URL，為你嘅程式串流螢幕畫面，同時傳回 `dashboard_url`（模擬器嘅頁面）。Agent 可以將該連結交給已登入 Tuist 嘅使用者。

觀看模擬器等同於使用它，因此有人觀看時唔會被刪除。觀看會喺最後一位觀看者離開 5 分鐘後停止。

## 模擬器嘅存留時間 {#lifetime}

- **模擬器喺閒置 10 分鐘後會被刪除。** 對佢進行任何操作、安裝，或者有人查看，都計算為使用量。用完之後請自行刪除，以免繼續產生費用。
- **iOS 模擬器嘅 Mac 最多只會保留一天。** 當呢一日結束時，Mac 及其上嘅所有模擬器都會被刪除，即使正在使用中亦然。當 Mac 上嘅最後一個模擬器被刪除時，該 Mac 也會被刪除，而你嘅下一個 iOS 模擬器會獲得一台新嘅 Mac。
- **Android 模擬器喺啟動 6 小時後會停止。** 預熱嘅模擬器可能喺你取得前就已啟動長達一小時，因此請預計至少仲有 5 小時可用。超過此時間後請建立新嘅模擬器。
- **建立失敗嘅模擬器會保留 5 分鐘** ，並附帶其 `error_code` 和 `error_message`，然後被刪除。啟動超過 5 分鐘嘅模擬器會被視為失敗。

模擬器上嘅應用程式及其資料僅存在於該模擬器中。一旦刪除，所有資料都不會保留。

## 限制 {#limits}

- **免費帳戶最多可同時運行 4 個 iOS 模擬器，而 Pro 或 Enterprise 帳戶則最多可同時運行 8 個。** 模擬器由建立開始計算，直到被刪除為止，期間包括開機時間。超出限制嘅建立請求會即時失敗，返回 HTTP 狀態 429 同錯誤代碼 `simulator_limit`。重試並唔會有用：請刪除你唔再需要嘅模擬器，或者等閒置嘅模擬器被刪除後，再重新建立。如需提高限制，請升級帳戶或電郵至 contact@tuist.dev。
- **iOS 模擬器有自己嘅限制。** 佢哋嘅 Mac 唔會計入你帳戶嘅 macOS sandbox 限制。每個 Android 模擬器都喺獨立嘅 Linux 機器上運行，會計入你帳戶嘅 Linux sandbox 限制，所以達到上限時，建立 Android 模擬器會收到 `account_limit` 或 `member_limit` 錯誤。請參閱 <.localized_link href="/guides/features/sandboxes#member-limit">sandbox 限制</.localized_link>.
- **Tuist 嘅 simulator 主機由所有帳戶共用。** 當冇足夠資源分配建立所需嘅新 Mac 或 Linux 機器時，請求會失敗，返回 HTTP 狀態 503 同代碼 `fleet_busy`。唔好不斷重試：請等幾分鐘後再試。如果 iOS 模擬器可以運行喺你帳戶現有嘅 Mac 上（即使仲喺度開機），就唔需要新嘅 Mac，所以唔會因為呢個原因被拒絕。
- **<.localized_link href="/guides/features/sandboxes#creator-only">將 sandbox 存取權限僅限於建立者</.localized_link>同樣適用於 simulator。** 開啟此功能後，只有建立 simulator 嘅人先可以使用、安裝或監控它。

## Android 模擬器暫時無法做到嘅功能 {#android}

Android 模擬器使用與 iOS simulator 相同嘅指令、端點同工具，但有以下限制：

- **只支援一部裝置同一個 Android 版本**: Android 14 (API 34) 上嘅 `pixel_7`。`--runtime` 會被拒絕，亦唔支援其他硬件配置。
- **唔支援旋轉、搖晃或捏合縮放。** 即時視圖有「返回」、「主畫面」同「應用程式切換器」，而唔係「旋轉」同「搖晃」。
- **唔支援 `fill`.** 點擊文字欄位，然後輸入。
- **無崩潰列表。** 應用程式嘅崩潰會顯示喺其日誌 (`tuist simulator logs`) 中，即係該應用程式嘅模擬器 logcat。
- **唔支援位置、推送通知、外觀、狀態列、剪貼簿或私隱設定。**
- **軟件渲染。** 模擬器喺無 GPU 嘅情況下繪製，因此動畫同遊戲嘅運行速度會比喺手機或本機模擬器上慢。
- **座標以像素為單位**, 而唔係 iOS 上嘅點。

## 計費 {#pricing}

每個 iOS simulator 或 Android 模擬器嘅費用為 **每分鐘 $0.02**, 由啟動直至刪除為止。運行佢嘅 Mac 或 Linux 機器唔會計費。iOS simulator 每分鐘會消耗你帳戶免費 macOS 分鐘數嘅 0.4 倍，因此 100 分鐘免費 macOS 分鐘數可涵蓋 250 分鐘 simulator 分鐘數，而模擬器每分鐘會按其實際價值消耗免費 Linux 分鐘數。你帳戶嘅「使用量」頁面會喺獨立卡片顯示 simulator。請參閱 <.localized_link href="/guides/features/sandboxes#pricing">sandbox 計費</.localized_link> 了解免費分鐘數同計劃。

免費計劃嘅帳戶一旦用完免費分鐘數，喺下個月之前都無法建立 simulator；會收到 `allowance_exhausted` 錯誤。
