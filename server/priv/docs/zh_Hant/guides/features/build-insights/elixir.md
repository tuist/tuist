---
{
  "title": "Elixir 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "追蹤你的 Elixir 專案使用 Mix 編譯所需的時間、警告訊息，以及拖慢建置速度的檔案。"
}
---
# Elixir 建置洞察 {#elixir-build-insights}

Tuist 的 Hex 套件可以將建置分析資料傳送至 Tuist。建置時間、檔案間的相依性圖譜，以及兩者隨時間的變化，能為你提供最佳化建置圖譜所需的資訊，並充分利用編譯環境中所有可用的核心。

> [!重要]
> **必要條件**
>
> - 完成 <.localized_link href="/guides/get-started/elixir-project">開始使用 Elixir</.localized_link>

## 回報你的建置 {#report-your-builds}

共用設定會安裝編譯整合。請繼續使用你平常的指令：

```bash
mix compile
```

此整合涵蓋 `mix compile` 以及其他工作觸發的每次編譯，例如 `mix test` 或 `mix phx.server`。如果編譯時沒有發現需要執行的工作，則不會進行回報，因此儀表板只會列出實際執行工作的建置。

## 回報行為者宣告 {#report-actor-claim}

Mix 建置與測試回報請求包含選擇性的 `x-tuist-actor-id` 標頭，僅在你明確設定標籤時才會包含。將 `TUIST_ACTOR_ID` 設為組織範圍的標籤，或將 `actor_id: "developer-label"` 新增至專案的 `tuist` 設定。解析順序優先使用環境變數，接著是執行時期 `:actor_id` 選項，最後是專案設定。預設情況下不會傳送標籤，且套件不會偵測作業系統使用者名稱。固定的專案標籤會套用至所有使用該設定的使用者。空白或無效的覆寫會省略宣告而不是回退；這不會移除基於憑證的驗證身分。如果自訂 Proxy 拒絕不熟悉的標頭，請使用以下方式退出： `TUIST_ACTOR_ID=""`.

識別碼必須是 1 到 128 位元組的非空格可列印 ASCII。無效的覆寫會被省略而不會回退。驗證過的個人憑證具有優先權；其他用戶端回報的識別碼會顯示為 **未驗證**, ，永遠不會授權存取，也永遠不會自動連結至使用者。任何可以檢視專案報告的人都能看到這些識別碼，包括專案公開時的公開檢視者，且它們會包含在資料匯出中，因此請勿包含機密。舊版伺服器會忽略此選擇性標頭，而新版伺服器會接受沒有此標頭的舊版用戶端。沒有識別碼的新共用權杖報告會顯示 **未知**, ，而不是發布組織；歷史報告會保留其先前的歸因。建置和測試回報預設需要驗證。自行託管的安裝可以明確啟用免憑證回報，如下所述。

## 私人網路上的免憑證回報 {#network-trusted-publishing}

在營運人員設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 於執行個體上並依照以下說明重新啟動後 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自行託管指南</.localized_link>，請設定你的目的地。當缺少憑證時，SDK 會自動探索執行個體是否允許免憑證回報。執行個體設定涵蓋所有支援的專案，且儀表板中沒有切換開關：

```elixir
tuist: [
  url: "https://tuist.internal.example",
  project: "account/project"
]
```

`mix tuist.compile` 」和「 `mix tuist.test` 在確實沒有憑證且探索確認伺服器允許的情況下，無需登入即可發布結構化報告。不需要用戶端標記或專案選擇加入。提供的憑證（包括提供的 CI OIDC 身分）會被使用或拒絕，永遠不會被忽略而降級為未簽名報告。僅包含空白的 `TUIST_TOKEN` 會產生錯誤。空白的 `TUIST_TOKEN` 可以回退至有效的已儲存憑證或提供的 OIDC，過期的已儲存憑證也可以回退至提供的 OIDC；這兩種路徑都保持驗證狀態，永遠不會啟用未簽名報告。無法使用的憑證會被保留，並在沒有驗證回退成功時失敗。在升級免憑證用戶端之前，請將每個伺服器複本升級至支援探索的版本；不支援探索的舊版伺服器、停用的執行個體以及探索失敗的情況仍然需要驗證。

未簽名的執行屬於遙測資料，並非受信任的不穩定測試、隔離、涵蓋率或選擇性執行證據。分片規劃、建置封存以及涵蓋率/產出端點仍然需要憑證。設定 `TUIST_ACTOR_ID=""` 以獨立省略設定的行為者宣告；驗證過的憑證身分不受影響。

## 追蹤內容 {#what-is-tracked}

對於每次建置，套件會收集：
- 其持續時間、是否成功，以及執行時所使用的 Elixir、Erlang/OTP 和 Mix 環境
- 每個警告和錯誤，包含其檔案和行號
- 每個檔案的編譯耗時，以及其定義的模組
- 每個檔案所相依的檔案，以及編譯時或僅在執行階段是否需要它們
- 建置除了編譯檔案外還執行了哪些操作，例如型別檢查、寫入磁碟以及其他 Mix 編譯器
- 建置期間機器的處理器、記憶體、網路和磁碟使用量
- 分支與提交，以及在持續整合中的提供者與執行

## 找出拖慢建置速度的原因 {#find-what-slows-a-build-down}

從以下位置開啟建置： **建置 → 建置執行** 儀表板。建置、其診斷計數以及相依性快取摘要也可透過 `tuist build mix list` 」和「 `tuist build mix show`, `GET /api/projects/{account_handle}/{project_handle}/mix/builds`，以及 `list_mix_builds` 」和「 `get_mix_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP 工具</.localized_link>.

「 **概覽** 」分頁列出建置所編譯的檔案。你可以依模組分組、搜尋，並依以下項目排序：
- **編譯耗時**, 以找出本身編譯緩慢的檔案。
- **編譯時相依項**, 在此檔案編譯完成前無法編譯的檔案數量。包含許多相依項的緩慢檔案會拖慢其餘建置，且變更它會重新編譯所有這些檔案。
- **編譯時相依性**, 此檔案所等待的檔案數量。

![Phoenix 應用程式的 Mix 建置概覽](/images/guides/features/elixir/build.png)

「 **時間軸** 」分頁顯示同一建置隨時間的變化：哪些檔案平行編譯、建置在何處進行型別檢查並寫入磁碟，以及機器在每個時刻的運作狀況。單一條狀圖的區段表示建置無法使用其擁有的核心。

![Phoenix 應用程式完整 Mix 建置的時間軸](/images/guides/features/elixir/build-timeline.png)

「 **警告** 」和「 **錯誤** 」分頁列出建置的診斷資訊。

## 自訂中繼資料 {#custom-metadata}

將標籤和鍵值資料附加到 Mix 建置，以區分來自不同團隊、硬體或工作流程的執行。兩者都會顯示在每個建置的詳細資訊頁面上。

使用環境變數設定中繼資料：

```sh
export TUIST_TAGS="nightly,release"
export TUIST_VALUES="ticket=TUIST-123,runner=linux-arm64"
```

你也可以在以下位置設定中繼資料： `mix.exs`:

```elixir
tuist: [
  project: "account/project",
  tags: ["nightly", "release"],
  values: %{"ticket" => "TUIST-123", "runner" => "linux-arm64"}
]
```

來自這兩個位置的標籤會合併。當同一個金鑰在兩個位置都有設定時，環境變數中的值會優先。

標籤只能包含字母、數字、連字號和底線。一個建置最多可有 50 個標籤，每個標籤最多可包含 50 個字元。一個建置最多可有 20 個鍵值項目，每個金鑰最多可包含 50 個字元，每個值最多可包含 500 個字元。這些與 Xcode 建置中繼資料使用的伺服器端限制相同。套件在傳送報告前會跳過無效的標籤以及過大或空白的中繼資料項目，因此無效的設定不會阻止其餘建置洞察報告被儲存。對於不符合標籤限制的數值，請使用鍵值中繼資料。

自訂中繼資料是附加到建置，而非測試執行。

自訂中繼資料在儀表板中對專案成員可見。請勿將其用於憑證、存取權杖或其他敏感性資料。Tuist 會保留 Mix 建置資料（包括此中繼資料）90 天。請參閱 <.localized_link href="/guides/server/data-retention">資料保留政策</.localized_link> 以了解詳情。

## 疑難排解 {#troubleshooting}

回報功能絕不會改變建置結果：如果無法傳送報告，建置將如常完成，且不會輸出任何內容。若要查看報告未傳送的原因，請設定 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix compile --force
```
