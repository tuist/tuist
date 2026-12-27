---
{
  "title": "雲端模擬器",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的機器上啟動 iOS 模擬器與 Android 模擬器，透過儀表板、CLI、API 或透過 MCP 的代理程式進行操控，並在其中安裝你的 Previews。"
}
---
# 雲端模擬器 {#cloud-simulators}

雲端模擬器是在 Tuist 的機器上而非本機運行的 iOS 模擬器或 Android 模擬器。你只需請求一個裝置，Tuist 就會啟動它，讓你或程式碼代理程式能從任何地方進行操控：點擊、輸入與滑動、讀取無障礙樹狀結構、擷取螢幕截圖、錄製螢幕畫面、讀取應用程式日誌，或直接在瀏覽器中即時觀看。

你無需建立或管理其運行的機器。Tuist 會將你帳號中最多四個 iOS 模擬器放在同一台 Mac 上，為每個 Android 模擬器分配一台專屬的 Linux 機器，並在使用結束後將其刪除。每個模擬器按分鐘計費。

雲端模擬器可以將你的應用程式作為 <.localized_link href="/guides/features/previews">Preview</.localized_link> 或自行建置的應用程式來運行。你可以利用它們在沒有 Mac 的情況下測試 pull request 的建置結果、讓代理程式檢查自身的變更，或是向隊友展示 bug。

## 建立模擬器 {#create}

帳號的任何成員都可以建立模擬器。檢視者可以查看模擬器，但無法建立或使用它們。

| | iOS 模擬器 | Android 模擬器 |
| --- | --- | --- |
| 運行於 | Mac，每台 Mac 最多 4 個 | 專屬的 Linux 機器 |
| 裝置 | iPhone 與 iPad | `pixel_7` |
| 預設裝置 | `iPhone 18 Pro` | `pixel_7` |
| 作業系統 | iOS 27.3 (預設)、27.2、27.0 | Android 14 (API 34) |
| 準備時間 | 約一分鐘內 | 約 25 秒 |

Tuist 會預先啟動少數預設裝置（`iPhone 18 Pro` 和 `pixel_7`），因此建立模擬器時通常會直接分配其中一個，並在約一秒內回應。在你帳號已運行的 Mac 上建立新的 iOS 模擬器只需幾秒鐘。當主機忙碌時，建立過程可能需要幾分鐘。

### 透過儀表板 {#create-dashboard}

開啟 **模擬器** 在你的帳號側邊欄中，然後點擊 **建立模擬器**. 選擇平台、裝置，若是 iOS 還需選擇執行環境，然後點擊 **建立**. 模擬器頁面將會開啟，並在裝置啟動後立即顯示。

若要運行 Preview，請開啟它並點擊 **執行**, 然後 **在瀏覽器中**. Tuist 會使用你建立的該平台中仍在運行的最新模擬器，或建立一個新的，然後在其上安裝並啟動 Preview。

### 透過 CLI {#create-cli}

`tuist simulator` 指令需要 Tuist 4.221 或更新版本。登入後，建立一個模擬器：

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

指令在模擬器準備就緒後會印出模擬器的 ID。若要使用 Android 模擬器，請傳入 `--platform android`；若要使用其他裝置，請傳入 `--device`，例如 `--device "iPad Air 11-inch (M4)"`；若要使用其他 iOS 執行環境，請傳入 `--runtime "iOS 27.2"`。`--preview <id-or-link>` 會在模擬器啟動後安裝並啟動 Preview，而 `--open` 則會在你的 Mac 上的視窗中顯示它。

所有其他指令都將模擬器的 ID 作為第一個參數。設定 `TUIST_SIMULATOR_ID` 即可省略該參數：

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### 透過 API {#create-api}

使用具有沙箱寫入權限的帳戶權杖，透過 `POST /api/accounts/{account_handle}/sandboxes/simulators` 建立模擬器。請求主體接收 `platform` (`ios` 或 `android`), `device`, `runtime` (僅限 iOS) 和 `wait_seconds`。其他模擬器端點位於 `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}` 下； [API 參考](https://tuist.dev/api/docs) 將其列於 **沙箱模擬器**.

若未指定 `wait_seconds`，請求會等待模擬器就緒，當主機忙碌時可能需要數分鐘。若指定該參數，模擬器若在此時限內未就緒，將回傳 `creating` 狀態並繼續啟動。請透過 `GET .../sandboxes/simulators` 輪詢模擬器，直到狀態變為 `ready`，或變為 `failed` 並附帶 `error_code` 與 `error_message`.

### 透過 MCP 從代理執行 {#create-mcp}

連線至 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 伺服器</.localized_link> 的代理會使用 `create_simulator` 建立模擬器，並取得其 `sandbox_id`, `session` 和 `device_id`。它們使用沙箱裝置工具來驅動模擬器，例如 `send_sandbox_device_input`, `get_sandbox_device_ui` 和 `get_sandbox_screenshot`，並傳入這三個值。`list_simulators` 和 `delete_simulator` 則分別用於列出和刪除模擬器。

## 安裝你的 App {#install}

模擬器會從以下兩種來源之一執行 App：

- **Preview** 帳戶中你可讀取的專案之一。iOS 模擬器會安裝使用 `-sdk iphonesimulator` 建置的模擬器建置版本，而 Android 模擬器則安裝其 APK。請參閱 <.localized_link href="/guides/features/previews">Previews</.localized_link> 以分享 Preview。
- **本機上的 App**: 模擬器的 `.app` (或包含它的 `.zip`) 或 `.apk`。CLI 會將其上傳，因此 Tuist 永遠不會讀取你本機上的路徑。

安裝方式：

- **儀表板**: 點選 **啟動 Preview** 於模擬器頁面上，然後選擇專案與 Preview。
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`，或 `tuist simulator install MyApp.app --launch`.
- **API**: 使用 `preview_id` 呼叫 `POST .../simulators/{simulator_id}/install`，或使用你上傳壓縮 App 的 `POST .../simulators/{simulator_id}/uploads` 所回傳的 `upload_id`。設定 `launch: true` 以啟動它。
- **MCP**: 使用 `preview_id` 和 `launch: true` 呼叫 `install_simulator_app`.

安裝會回傳 App 的 bundle identifier，`tuist simulator launch --app-id` 和 `launch_sandbox_app` 工具會使用它來再次啟動 App。

## 操控模擬器 {#drive}

CLI、API 和 MCP 提供相同的操作。輸入可以透過無障礙識別碼或標籤來尋找元素，因此代理無需從截圖中計算座標，並且可以等待畫面停止變化後回答畫面內容。

| 任務 | CLI (`tuist simulator …`) |
| --- | --- |
| 將畫面讀取為無障礙樹狀結構 | `describe-ui`，或使用 `describe-ui --short` 僅顯示可操作的項目 |
| 點擊元素或座標點 | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| 替換文字欄位的文字 | `fill "jane@example.com" --label Email` |
| 輸入至聚焦的欄位 | `type "hello"` |
| 滑動、捏合或旋轉 | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| 按下按鍵或硬體按鈕 | `key 40` (Return), `button home` |
| 開啟網頁或深層連結 | `open-url myapp://settings` |
| 擷取螢幕截圖 | `screenshot -o screen.png` |
| 錄製螢幕畫面 | `record start`，接著 `record stop -o demo.mp4`；錄製會在 5 分鐘後停止 |
| 讀取 App 的日誌與當機記錄 | `logs --app-id com.example.app`, `crashes` |
| 設定位置、傳送推播通知 | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| 變更外觀、狀態列、剪貼簿與權限 | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| 列出已安裝的 App | `apps` |

在任何輸入中加入 `--then-describe-ui`，以等待螢幕穩定並輸出結果，而不是使用 sleep 並呼叫 `describe-ui`。執行 `tuist simulator --help` 以查看所有指令與選項。<.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP 工具清單</.localized_link>中包含對應的工具。

## 即時觀看模擬器 {#view}

每個模擬器在儀表板上都有一個頁面，位於 **模擬器** 你的帳戶側邊欄中。它會在瀏覽器中串流裝置畫面，你可以使用滑鼠和鍵盤進行操作。在裝置旁邊， **活動** 時間軸會顯示 AI 代理和人員對其執行了哪些操作、由誰執行以及執行時間。該頁面還提供 **啟動 Preview**, App 的即時 **日誌**, 全螢幕檢視，以及 **刪除模擬器**.

- **CLI**: `tuist simulator open` 會在 Mac 上的視窗中顯示模擬器。點擊等同於觸控，按住 Option 鍵可新增第二根手指，Cmd+V 則會貼上 Mac 的剪貼簿內容。
- **API 與 MCP**: `POST .../simulators/{simulator_id}/view` 和 `open_simulator_view` 會傳回一個 WebSocket URL，為你的程式串流螢幕畫面，同時也會傳回 `dashboard_url`，即模擬器的頁面。代理可以將該連結交給已登入 Tuist 的人員。

觀看模擬器視為使用，因此在有人觀看時不會被刪除。在最後一位觀看者離開 5 分鐘後，串流檢視會停止。

## 模擬器的生命週期 {#lifetime}

- **模擬器在閒置 10 分鐘後會被刪除。** 任何對其進行的操作、安裝，或有人檢視皆計入使用量。使用完畢後請自行刪除，以免持續產生費用。
- **iOS 模擬器的 Mac 最多存活一天。** 當這一天結束時，該 Mac 及其上的所有模擬器都會被刪除，即使正在使用中亦然。當 Mac 上的最後一個模擬器被刪除時，該 Mac 也會被刪除，而你的下一個 iOS 模擬器會獲得一台新的 Mac。
- **Android 模擬器在啟動 6 小時後會停止。** 預熱的模擬器可能在你取得前就已經啟動了最多一小時，因此請預計至少有 5 小時的使用時間。超過此時間後，請建立新的模擬器。
- **建立失敗的模擬器會保留 5 分鐘** 並附帶其 `error_code` 和 `error_message`，然後被刪除。啟動超過 5 分鐘的模擬器會被視為失敗。

模擬器上的 App 及其資料僅存在於該模擬器中。一旦模擬器被刪除，所有內容都不會保留。

## 限制 {#limits}

- **免費帳號最多可同時執行 4 個 iOS 模擬器，Pro 或 Enterprise 帳號則最多可同時執行 8 個。** 模擬器自建立至刪除期間皆會計入數量，包含開機時間。超過限制的建立請求會立即失敗，並回傳 HTTP 狀態碼 429 與 `simulator_limit` 錯誤碼。重試無濟於事：請刪除不再需要的模擬器，或等待閒置模擬器遭刪除後再重新建立。若需提高上限，請升級方案或來信至 contact@tuist.dev。
- **iOS 模擬器有其獨立的上限。** 這些 Mac 不計入你帳號的 macOS 沙盒限制。每個 Android 模擬器皆在專屬的 Linux 機器上執行，並計入你帳號的 Linux 沙盒限制；因此達到上限時，建立 Android 模擬器會收到 `account_limit` 或 `member_limit` 錯誤。請參閱 <.localized_link href="/guides/features/sandboxes#member-limit">沙盒限制</.localized_link>.
- **Tuist 的模擬器主機由所有帳戶共享。** 若無足夠空間配置建立所需的 Mac 或 Linux 機器，請求將失敗並回傳 HTTP 狀態碼 503 與 `fleet_busy` 錯誤碼。請勿不斷重試：請稍待幾分鐘後再試。只要帳號中現有的 Mac 能容納該 iOS 模擬器，即使該 Mac 仍在開機中，也無需配置新 Mac，因此不會以此方式拒絕。
- **<.localized_link href="/guides/features/sandboxes#creator-only">將沙箱存取權限限制為僅建立者</.localized_link>同樣適用於模擬器。** 啟用後，僅模擬器的建立者可以使用、安裝或監看該模擬器。

## Android 模擬器目前不支援的功能 {#android}

Android 模擬器使用與 iOS 模擬器相同的指令、端點和工具，但有以下限制：

- **一種裝置與一個 Android 版本**: Android 14 (API 34) 上的 `pixel_7`。`--runtime` 會被拒絕，且不支援其他硬體設定檔。
- **不支援旋轉、搖晃或捏合。** 即時檢視包含返回、主畫面和應用程式切換器，而非旋轉和搖晃。
- **不支援 `fill`.** 點擊文字欄位，然後輸入。
- **無崩潰清單。** 應用程式的崩潰會顯示在其日誌 (`tuist simulator logs`) 中，即該應用程式的模擬器 logcat。
- **不支援位置、推播通知、外觀、狀態列、剪貼簿或隱私權設定。**
- **軟體渲染。** 模擬器在沒有 GPU 的情況下進行繪製，因此動畫和遊戲的運行速度會比在手機或本機模擬器上慢。
- **座標以像素為單位**, 而非 iOS 上的點。

## 定價 {#pricing}

每個 iOS 模擬器或 Android 模擬器的費用為 **每分鐘 $0.02**, 從啟動到刪除為止。其運行的 Mac 或 Linux 機器不計費。iOS 模擬器每分鐘會消耗帳戶免費 macOS 分鐘數的 0.4 倍，因此 100 分鐘的免費 macOS 額度可涵蓋 250 分鐘的模擬器使用時間，而模擬器每分鐘則按其價值消耗免費 Linux 分鐘數。帳戶的「使用量」頁面會在專屬卡片中顯示模擬器資訊。請參閱<.localized_link href="/guides/features/sandboxes#pricing">沙箱定價</.localized_link>以了解免費分鐘數和方案。

免費方案帳戶在免費分鐘數用完後，直到下個月之前都無法建立模擬器；此時會收到 `allowance_exhausted` 錯誤。
