---
{
  "title": "Elixir 構建洞察",
  "titleTemplate": ":title · 構建洞察 · 功能 · 指南 · Tuist",
  "description": "追蹤你嘅 Elixir 專案用 Mix 編譯需要幾耐、佢嘅警告，以及拖慢構建速度嘅檔案。"
}
---
# Elixir 構建洞察 {#elixir-build-insights}

Tuist 嘅 Hex 套件可以將構建分析數據傳送至 Tuist。構建時間、檔案之間嘅依賴關係圖，以及兩者隨時間嘅變化，為你提供優化構建圖所需嘅資訊，並充分利用編譯環境中所有可用嘅核心。

> [!IMPORTANT]
> **要求**
>
> - 完備 <.localized_link href="/guides/get-started/elixir-project">Elixir 入門</.localized_link>

## 回報你嘅構建 {#report-your-builds}

共享設定會安裝編譯整合。請繼續使用你平時嘅指令：

```bash
mix compile
```

整合涵蓋 `mix compile` 以及由其他任務觸發嘅每次編譯，例如 `mix test` 或 `mix phx.server`。如果編譯時發現冇工作需要做，則不會上報，因此儀表板只會列出實際執行咗工作嘅構建。

## 回報執行者聲明 {#report-actor-claim}

Mix 構建同測試回報請求包含可選嘅 `x-tuist-actor-id` 標頭，僅當你明確設定標籤時先會包含。將 `TUIST_ACTOR_ID` 設為組織範圍嘅標籤，或者將 `actor_id: "developer-label"` 加入專案嘅 `tuist` 設定。解析時優先使用環境變數，其次係執行時 `:actor_id` 選項，最後係專案設定。預設情況下不會傳送標籤，套件亦唔會偵測作業系統使用者名稱。固定嘅專案標籤會套用至所有使用該設定嘅人。空白或無效嘅覆寫會省略聲明而唔會回退；這唔會移除基於憑證嘅已驗證身份。如果自訂代理伺服器拒絕不熟悉嘅標頭，可以使用 `TUIST_ACTOR_ID=""`.

識別碼必須係 1 至 128 位元組嘅非空格可列印 ASCII。無效嘅覆寫會被省略而唔會回退。已驗證嘅個人憑證具有優先權；其他客戶端回報嘅識別碼會顯示為 **未驗證**, ，永遠唔會授權存取，亦永遠唔會自動連結至使用者。任何可以檢視專案回報嘅人都可以睇到呢啲識別碼，包括專案公開時嘅公開檢視者，而且佢哋會包含喺數據匯出中，所以唔好包含機密。舊版伺服器會忽略可選標頭，而新版伺服器會接受冇呢個標頭嘅舊版客戶端。冇識別碼嘅新共享代幣回報會顯示 **未知**, ，而唔係發佈組織；歷史回報會保留佢哋之前嘅歸因。構建同測試回報預設需要驗證。自託管安裝可以明確啟用免憑證回報，如下所述。

## 私有網絡上嘅免憑證回報 {#network-trusted-publishing}

管理員設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 喺實例上並按照 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自託管指南</.localized_link>中所述重新啟動後，設定你嘅目標。SDK 會喺冇憑證嘅情況下，自動偵測實例是否允許免憑證回報。實例設定涵蓋所有支援嘅專案，並且儀表板冇切換開關：

```elixir
tuist: [
  url: "https://tuist.internal.example",
  project: "account/project"
]
```

`mix tuist.compile` 同 `mix tuist.test` 喺確實冇憑證且偵測確認伺服器允許嘅情況下，無需登入即可發佈結構化回報。唔需要客戶端標誌或專案選擇加入。現有嘅憑證，包括提供嘅 CI OIDC 身份，會被使用或拒絕，永遠唔會被忽略而降級為未簽名回報。僅包含空白嘅 `TUIST_TOKEN` 係錯誤。空白嘅 `TUIST_TOKEN` 可以回退到有效嘅已儲存憑證或提供嘅 OIDC，而過期嘅已儲存憑證亦可以回退到提供嘅 OIDC；兩條路徑都保持驗證狀態，永遠唔會啟用未簽名回報。無法使用嘅憑證會被保留，並喺冇驗證回退成功時失敗。喺升級免憑證客戶端之前，請將每個伺服器副本升級至支援偵測嘅版本；冇偵測功能嘅舊版伺服器、停用嘅實例同偵測失敗仍然需要驗證。

未簽名嘅執行僅係遙測數據，唔係受信任嘅不穩定性、隔離、覆蓋率或選擇性執行證據。分片規劃、構建歸檔同覆蓋率/產物端點仍然需要憑證。設定 `TUIST_ACTOR_ID=""` 以獨立省略設定嘅執行者聲明；已驗證嘅憑證身份唔受影響。

## 追蹤咩內容 {#what-is-tracked}

對於每次構建，套件會收集：
- 佢嘅持續時間、是否成功，以及佢運行時使用嘅 Elixir、Erlang/OTP 同 Mix 環境
- 每個警告同錯誤，連同其檔案同行號
- 每個檔案編譯需時幾耐，同佢定義嘅模組
- 每個檔案依賴嘅其他檔案，以及編譯時需要定係只需要喺運行時需要
- 除咗編譯檔案之外，建構仲做咗啲乜，例如類型檢查、寫入磁碟，同其他 Mix 編譯器
- 建構期間機器嘅處理器、記憶體、網絡同磁碟使用量
- 分支同提交，如果係持續整合，仲有提供者同執行

## 搵出拖慢建構嘅原因 {#find-what-slows-a-build-down}

從以下位置開啟建構 **建構 → 建構執行** 喺儀表板。建構、佢哋嘅診斷計數，同依賴快取摘要都可以透過 `tuist build mix list` 同 `tuist build mix show`, `GET /api/projects/{account_handle}/{project_handle}/mix/builds`，同 `list_mix_builds` 同 `get_mix_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP 工具</.localized_link>.

「 **概覽** 」分頁列出建構編譯嘅檔案。你可以按模組分組、搜尋，同按以下方式排序：
- **編譯時間**, 嚟搵出本身編譯慢嘅檔案。
- **編譯時依賴者**, 無法編譯直到此檔案完成嘅檔案數量。一個編譯慢且有很多依賴者嘅檔案會拖慢剩餘嘅建構，而修改佢會重新編譯所有依賴佢嘅檔案。
- **編譯時相依性**, 此檔案需要等待嘅檔案數量。

![Phoenix 應用程式嘅 Mix 建構概覽](/images/guides/features/elixir/build.png)

「 **時間軸** 」分頁顯示同一個建構隨時間嘅情況：邊啲檔案並行編譯、建構喺邊度進行類型檢查同寫入磁碟，以及機器喺每個時刻嘅狀態。只有一條長條嘅區段，表示建構未能使用佢擁有嘅核心。

![Phoenix 應用程式完整 Mix 建構嘅時間軸](/images/guides/features/elixir/build-timeline.png)

「 **警告** 同 **錯誤** 」分頁列出建構嘅診斷資訊。

## 自訂元數據 {#custom-metadata}

將標籤同鍵值數據附加到 Mix 建構，以區分來自唔同團隊、硬件或工作流程嘅執行。兩者都會顯示喺每個建構嘅詳細資訊頁面。

使用環境變數設定元數據：

```sh
export TUIST_TAGS="nightly,release"
export TUIST_VALUES="ticket=TUIST-123,runner=linux-arm64"
```

你亦可以喺 `mix.exs`:

```elixir
tuist: [
  project: "account/project",
  tags: ["nightly", "release"],
  values: %{"ticket" => "TUIST-123", "runner" => "linux-arm64"}
]
```

兩個地方嘅標籤會合併。當同一個鍵喺兩個地方都有設定時，環境變數嘅值會優先。

標籤只可以包含字母、數字、連字號同底線。一個建構最多可以有 50 個標籤，每個標籤最多 50 個字元。一個建構最多可以有 20 個鍵值項目，每個鍵最多 50 個字元，每個值最多 500 個字元。呢啲同 Xcode 建構元數據使用嘅伺服器端限制一樣。套件喺發送報告前會略過無效嘅標籤以及超大或空白嘅元數據項目，所以無效嘅設定唔會阻止剩餘嘅建構洞察報告被儲存。對於唔符合標籤限制嘅值，請使用鍵值元數據。

自訂元數據係附加到建構，而唔係測試執行。

自訂元數據喺儀表板對專案成員可見。唔好將佢用於憑證、存取權杖或其他敏感數據。Tuist 會保留 Mix 建構數據（包括呢啲元數據）90 日。請參閱 <.localized_link href="/guides/server/data-retention">資料保留政策</.localized_link> 以了解詳情。

## 疑難排解 {#troubleshooting}

報告永遠唔會改變建置結果：如果報告無法傳送，建置會如常完成，而且唔會輸出任何內容。要查看報告未傳送嘅原因，請設定 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix compile --force
```
