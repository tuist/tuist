---
{
  "title": "自訂映像",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "喺你自訂嘅映像上執行 Linux 執行器作業、沙盒同 agent 環境：註冊公開嘅 OCI 映像或 Dockerfile，進行構建，然後喺配置檔同 agent 環境中選取。"
}
---
# 自訂映像 {#custom-images}

自訂映像會以你自己嘅映像取代 <.localized_link href="/guides/features/runners/images">Tuist Linux 映像</.localized_link>，令作業同 agent 環境啟動時已經安裝好你嘅工具鏈，而唔係每次執行都要重新安裝。一個映像可以應用喺三個地方：

- **Linux 執行器配置檔** 配置檔執行嘅每個作業都會啟動呢個映像。
- **Linux 沙盒** 沙盒可以啟動呢個映像，而唔係使用預設範本。
- **Linux agent 環境** Claude、Claude Code 或 Gemini 環境嘅新工作階段會啟動呢個映像。

> [!NOTE]
> 自訂映像目前處於早期存取階段。 [聯絡我哋](mailto:contact@tuist.dev) 為你的帳戶啟用此功能。管理呢啲映像需要帳戶管理員權限。

## 註冊映像 {#register}

映像可以來自以下兩個來源之一：

- **公開嘅 OCI 映像** 喺 `docker.io` 或 `ghcr.io` 上，可以透過 tag 或 SHA-256 digest 指定，例如 `ghcr.io/acme/ci:2026-12`。映像必須無需憑證即可 pull，並且係為 `linux/amd64` 構建。Tuist 會喺你註冊時將 tag 解析為 registry 提供嘅 digest，因此即使 tag 有所變動，映像內容都唔會改變。
- **Dockerfile** 最大 64 KiB。Tuist 會喺隔離嘅虛擬機中構建佢，並將結果儲存喺自己嘅註冊表中。構建過程冇上下文，因此 `COPY` 同 `ADD` 無法讀取本地檔案；請改用 `RUN` 嚟獲取你需要嘅內容。

### 要求 {#requirements}

無論如何，最終嘅映像都需要包含 Tuist 用嚟執行 jobs 和 sessions 嘅工具：

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` 和 `resize2fs`
- ID 為 1000 嘅 user 和 group
- 包含 `/etc/sudoers.d` 嘅 `/etc/sudoers`，同各發行版預設提供嘅一樣

精簡版基礎映像可能會缺少部分組件。預設嘅 `ubuntu:24.04` 映像有 user 但無呢啲工具，因此呢個 Dockerfile 係一個好嘅起點：

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

如果基礎映像無 user 1000，可以使用 `RUN useradd --create-home --uid 1000 user` 新增一個。如果缺少任何組件，build 會失敗並指出缺少嘅部分。

從以下位置註冊 **映像** 喺你帳戶嘅儀表板，或從 CLI：

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

註冊唔會拉取或構建任何內容。一個帳戶最多可以擁有 20 個映像。

## 構建映像 {#build}

構建會將映像轉換為執行器同沙盒啟動嘅磁碟。對於 Dockerfile，Tuist 會先構建 Dockerfile，並重用你帳戶之前構建嘅快取。然後 Tuist 會轉換映像，而唔會執行入面嘅任何程式碼。

```bash
tuist runner image build <image-id>
```

構建通常需要幾分鐘。映像嘅 **構建** 分頁會列出最新嘅構建及其狀態同持續時間，而每個構建嘅 **日誌** 分頁會喺執行期間串流 Dockerfile 構建嘅輸出，並喺結束後保留佢。從 CLI：

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

如果 Dockerfile 執行失敗、無法匿名 pull 來源、映像缺少 <.localized_link href="/guides/features/runners/custom-images#requirements">要求</.localized_link> 中嘅組件，或者大小超過 8 GiB，build 就會失敗。build 嘅概覽頁面會顯示具體原因。

## 使用映像 {#use}

喺以下位置選擇已轉換嘅映像：

- **喺 Linux 執行器配置檔上**, 喺配置檔嘅 **映像** 欄位中，或使用 `tuist runner profile update <profile> --image <image-id>`。以該配置檔為目標嘅作業會啟動呢個映像。`--clear-image` 會將配置檔恢復為 Tuist 映像。
- **喺 Linux agent 環境上**, 喺 Claude 或 Gemini 整合頁面的該列中，或使用 `tuist sandbox environment update <environment-id> --image <image-id>`。新工作階段會啟動呢個映像，而已經有沙盒嘅工作階段則會保留佢哋嘅沙盒。`--clear-image` 會將環境恢復為預設範本。`tuist sandbox environment list` 會顯示每個環境啟動嘅映像。

映像嘅 **概覽** 分頁顯示隨時間推移由該映像啟動嘅 runner 作業和沙箱數量，以及使用該映像嘅設定檔和環境數量。

## 更新它 {#update}

要更改映像，請直接更新，而唔好註冊新嘅。設定檔同環境會繼續透過名稱同 ID 指向該映像：

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

映像喺更新構建期間會繼續運行目前版本。更新轉換後，新作業同工作階段就會使用該映像。如果更新失敗，則不會有任何改變。 **版本** 分頁，或 `tuist runner image versions <image-id>`，會列出該映像運行過嘅版本，並標記目前版本。

從未轉換過嘅映像（例如因為首次構建失敗），會直接採用新嘅來源。喺儀表板，請使用 **編輯** 以更改該映像嘅 Dockerfile 並重新構建。

## 刪除它 {#delete}

Tuist 會拒絕刪除正在構建或被 runner profile 或 agent environment 使用嘅映像，並會指出邊個使用咗該映像。請先從呢啲配置中移除該映像，然後先至可以喺 dashboard 或使用 `tuist runner image delete <image-id>` 將其刪除。Tuist 會喺幾個小時內從 registry 清除其透過 Dockerfile 構建嘅內容。

## API 與 MCP {#api-and-mcp}

以上所有功能亦可透過 [Tuist API](https://tuist.dev/api/docs) 嘅 `/api/accounts/{account_handle}/images` 端點，以及 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> 嘅帳戶映像工具取得。映像嘅 `used_by` 欄位會列出選擇該映像嘅設定檔同環境。要透過 API 清除設定檔或 agent 環境中嘅映像，請傳送空嘅 `account_image_id`.
