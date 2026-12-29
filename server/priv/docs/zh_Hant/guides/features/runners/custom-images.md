---
{
  "title": "自訂映像檔",
  "titleTemplate": ":title · Runner · 功能 · 指南 · Tuist",
  "description": "在你自己的映像檔上執行 Linux runner 作業、沙盒和 agent 工作階段：註冊公開的 OCI 映像檔或 Dockerfile、建置它，並在設定檔和 agent 環境中選取它。"
}
---
# 自訂映像檔 {#custom-images}

自訂映像檔會以你自己的映像檔取代<.localized_link href="/guides/features/runners/images">Tuist Linux 映像檔</.localized_link>，讓作業和 agent 工作階段在啟動時已安裝好你的工具鏈，而無需每次執行時重新安裝。一個映像檔可應用於以下三個地方：

- **Linux runner 設定檔** 該設定檔執行的每個作業都會啟動此映像檔。
- **Linux 沙盒** 沙盒可以啟動此映像檔，而非使用預設範本。
- **Linux agent 環境** Claude、Claude Code 或 Gemini 環境的新工作階段會啟動此映像檔。

> [!NOTE]
> 自訂映像檔目前處於早期存取階段。 [聯絡我們](mailto:contact@tuist.dev) 以在你的帳戶中啟用此功能。管理此功能需要帳戶管理員權限。

## 註冊映像檔 {#register}

映像檔來源有以下兩種：

- **公開的 OCI 映像檔** 在 `docker.io` 或 `ghcr.io` 上，透過標籤或 SHA-256 digest 指定，例如 `ghcr.io/acme/ci:2026-12`。該映像檔必須無需憑證即可拉取，且針對 `linux/amd64` 架構建置。Tuist 會在你註冊時將標籤解析為 registry 提供的 digest，因此即使標籤被重新指向，映像檔內容也不會改變。
- **Dockerfile** ，大小上限為 64 KiB。Tuist 會在隔離的虛擬機器中建置它，並將結果儲存在自己的 Registry 中。建置時沒有上下文，因此 `COPY` 和 `ADD` 無法讀取本機檔案；請改用 `RUN` 來取得所需的檔案。

### 需求 {#requirements}

無論哪種方式，最終的映像檔都需要包含 Tuist 用來執行作業與工作階段的工具：

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` 和 `resize2fs`
- ID 為 1000 的使用者和群組
- 包含 `/etc/sudoers.d` 的 `/etc/sudoers`，如同各發行版預設提供的設定

精簡型基礎映像檔可能缺少其中部分項目。預設的 `ubuntu:24.04` 映像檔包含該使用者，但缺少相關工具，因此以下 Dockerfile 是個好的起點：

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

若基礎映像檔中沒有 ID 為 1000 的使用者，請使用 `RUN useradd --create-home --uid 1000 user` 新增一個。當缺少任何必要項目時，建置將會失敗並指出缺少的項目。

從帳戶儀表板的 **映像檔** 頁面註冊，或透過 CLI 註冊：

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

註冊動作本身不會拉取或建置任何內容。每個帳戶最多可擁有 20 個映像檔。

## 建置映像檔 {#build}

建置會將映像檔轉換為 runner 和沙盒啟動的磁碟。對於 Dockerfile，Tuist 會先建置 Dockerfile，並重複使用帳戶先前建置的快取。接著，Tuist 會轉換映像檔，且不會執行其中的任何程式碼。

```bash
tuist runner image build <image-id>
```

建置通常需要幾分鐘的時間。映像檔的 **建置** 分頁會列出最新的建置及其狀態與耗時，而每個建置的 **記錄** 分頁會在執行期間串流 Dockerfile 建置的輸出，並在結束後保留記錄。透過 CLI 操作：

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

當 Dockerfile 執行失敗、無法匿名拉取來源、映像檔缺少<.localized_link href="/guides/features/runners/custom-images#requirements">需求</.localized_link>中的任何項目，或大小超過 8 GiB 時，建置將會失敗。建置的概覽頁面會說明失敗原因。

## 使用映像檔 {#use}

在以下位置選取已轉換的映像檔：

- **在 Linux runner 設定檔中**, ，於設定檔的 **映像檔** 欄位中選取，或使用 `tuist runner profile update <profile> --image <image-id>` 指令。以該設定檔為目標的作業會啟動此映像檔。`--clear-image` 會將設定檔恢復為使用 Tuist 映像檔。
- **在 Linux agent 環境中**, ，於 Claude 或 Gemini 整合頁面的該列中選取，或使用 `tuist sandbox environment update <environment-id> --image <image-id>` 指令。新工作階段會啟動此映像檔，而已有沙盒的工作階段則保留其原有沙盒。`--clear-image` 會將環境恢復為預設範本。`tuist sandbox environment list` 會顯示每個環境啟動的映像檔。

映像檔的 **概覽** 分頁會顯示隨時間推移從其啟動的 Runner 作業與沙箱數量，以及使用它的設定檔與環境數量。

## 更新 {#update}

若要變更映像檔，請直接更新它，而不是註冊新的映像檔。設定檔和環境會繼續透過名稱和 ID 指向它：

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

映像檔在更新建置期間會繼續執行其目前版本。一旦更新轉換完成，新的作業和工作階段就會使用它。如果更新失敗，則不會有任何變更。這個 **版本** 分頁或 `tuist runner image versions <image-id>` 會列出映像檔已執行的版本，並標記目前的版本。

從未轉換過的映像檔（例如因為首次建置失敗），會直接採用新的來源。在儀表板上，請使用 **編輯** 按鈕來變更映像檔的 Dockerfile 並重新建置。

## 刪除 {#delete}

如果映像檔正在建置中，或正被 runner profile 或 agent 環境使用，Tuist 會拒絕刪除，並指出是哪些項目正在使用該映像檔。請先從這些項目中移除該映像檔，然後再從儀表板或使用 `tuist runner image delete <image-id>` 將其刪除。Tuist 會在幾小時內從其 registry 中清除透過 Dockerfile 建置的內容。

## API 與 MCP {#api-and-mcp}

上述所有功能也可透過 [Tuist API](https://tuist.dev/api/docs) 的 `/api/accounts/{account_handle}/images` 端點，以及 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 伺服器</.localized_link>的帳戶映像檔工具來使用。映像檔的 `used_by` 欄位會列出選取它的設定檔和環境。若要透過 API 清除設定檔或 Agent 環境上的映像檔，請傳送空的 `account_image_id`.
