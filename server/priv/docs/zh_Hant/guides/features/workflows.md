---
{
  "title": "工作流程",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "測試每個拉取請求並部署每次推送。使用 Struo 編寫，並在 Tuist 的 Runner 上執行。"
}
---
# 工作流程 {#workflows}

工作流程會在程式碼變更時進行測試、建置與部署。你可以使用 [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows)  並在儲存庫根目錄的 `struo.star` 中使用 `trigger` 宣告要執行的內容。當有人推送或開啟拉取請求時，Tuist 會在各自的 <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> 上執行相符觸發條件所指定的目標，並將結果回報為 GitHub 檢查。

> [!NOTE]
> 工作流程目前為早期存取階段。請聯絡我們為你的帳號啟用此功能。

## 需求 {#requirements}

- 為你的組織安裝 Tuist 的 GitHub App，並授予儲存庫的存取權限。
- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 需具備 Linux runner profile 以供每次執行規劃使用，若目標需要也需具備 macOS profile。
- 一個接收 `push` 和 `pull_request` 事件並能讀取儲存庫內容的 GitHub App。請參閱<.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">工作流程的 App 權限</.localized_link>.

## 快速入門 {#quick-start}

在根目錄的 `struo.star` 中宣告目標及其執行觸發條件:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

將其合併至預設分支。下一個拉取請求將執行 `checks`。無需進行任何啟用設定：`struo.star` 會決定執行的內容，若沒有該檔案則提交不會執行任何項目。

工作流程屬於你的組織。GitHub App 可存取的每個儲存庫都可以擁有工作流程，無論是否包含 Tuist 專案。所有執行都會顯示在組織的 **工作流程** 頁面。

## 事件 {#events}

| 事件 | 啟動條件 | 相符的 `refs` |
| --- | --- | --- |
| `vcs.change_proposed` | 拉取請求被開啟、重新開啟、收到新提交或變更基礎分支 | 它將合併到的分支 |
| `vcs.ref_changed` | 推送分支或標籤 | 該分支或標籤 |
| `manual` | 呼叫 API 或 MCP 伺服器 | 要執行的 ref，除非指定其他分支，否則為預設分支 |
| `schedule` | 與 `schedule` 事件相同 | 相同 |

Tuist 目前尚未內建排程器，因此 `schedule` 觸發條件需要外部機制在適當的時間呼叫 API。

## 機器 {#machines}

一個事件會啟動一次執行。Tuist 會在各自全新的 Runner 上執行 `invoke` 的每個項目，因此一次執行可以同時在 Linux 和 macOS 上進行建置。這些項目會同時啟動且無法互相等待。當所有項目都通過時，該次執行才算通過。每個項目最多可執行 60 分鐘。

帶有 `"affected": True` 和動詞 `test` 的項目僅執行受變更影響的測試。當 Tuist 無法判斷變更內容時（例如在新分支上），它會執行所有測試。

Runner 為 Linux `x86_64` 或 macOS `aarch64`，由項目的 `configuration` 指定。

## 即時追蹤執行 {#graph}

執行頁面會將事件啟動的所有內容繪製成一個目標圖表，並在它們啟動、快取命中、通過或失敗時更新狀態。你的觸發條件所請求的目標從一開始就會顯示在圖表中，即使在等待機器時也是如此。最先執行的內容在左側，你請求的目標在右側。將游標移至目標上即可查看它等待的內容以及等待它的內容。

需要相同相依性的項目會在圖表中共用該相依性，並顯示建置它的機器。在 Linux 和 macOS 上都建置的目標會分別繪製一次，系統名稱會顯示在其名稱下方。

實際建置中的大多數目標都是套件管理工具引入的相依性。當目標超過 40 個時，圖表會將你的每個目標所生成的內容（例如 Cargo 的所有 crate）繪製為一個群組，顯示其進度以及其中是否有失敗的項目。如果你自己的目標仍然太多，它會按資料夾將距離你請求的目標最遠的項目進行分組。

切換至 **時間軸** 查看每個目標的執行時間、同時執行的項目，以及拖延執行的原因。

### 日誌 {#logs}

在圖表、時間軸或表格中選擇一個目標，即可在執行時即時閱讀其輸出內容。失敗的執行會直接開啟失敗的目標。當圖表僅將某個目標繪製為群組的一部分時，其名稱下方的路徑會從你要求的目標連接到該目標。超過 20 行的日誌會提供搜尋功能，以顯示相符的行。

Tuist 會保留日誌 90 天，每個目標最多保留 16 MiB。 **完整日誌**, 位於目標名稱旁，包含其機器輸出的所有內容，例如你的 `prepare` 腳本輸出。Struo 會遮蔽目標宣告的機密，Tuist 也會遮蔽其自身的權杖以及提供給作業的機密。目標列印的其他任何內容都會被儲存，因此請勿列印憑證。

只有你的組織成員可以讀取日誌。如果你的組織是公開的，任何登入 Tuist 的人都可以看到在每次執行開始時 GitHub 識別為公開的儲存庫的執行和目標。變更儲存庫可見性僅會影響未來的執行。沒有可見性記錄的執行會保持私密。

### 所有目標 {#targets}

圖表下方的表格列出每個目標，包含失敗的項目以及優先執行的項目。你可以搜尋它或按狀態篩選，並選擇一個目標以開啟其日誌。大型圖表會將部分目標繪製為群組：選擇其中一個即可僅列出其包含的目標。頁面網址會保留你的選擇，因此你可以分享它。

圖表需要儲存庫 [連線到 Tuist 專案](#cache)，因為 Struo 會在此回報其進度。如果沒有，圖表只會包含你的觸發器所要求的目標，且其輸出會在完整日誌中。

## 準備執行器 {#prepare}

Struo 會為你安裝。在儲存庫的 `tuist.toml` 中命名一個腳本，以安裝你的目標所需的其他工具:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare` 是一個可執行腳本，相對於儲存庫根目錄，在目標之前執行。`profile` 命名執行器設定檔。如果沒有，Tuist 會採用帳戶中第一個使用 Tuist 映像檔的設定檔名稱。兩者皆從預設分支讀取。

Struo 動作的結果會快取其輸入，其中不包含 `prepare` 安裝的工具。將固定其版本的檔案命名為輸入，以便新版本再次執行該動作。

執行器啟動時為空，Struo 會還原快取目標的輸出而不執行它。如果目標在其他位置（例如主目錄）安裝了工具，該工具就會遺失，導致後續需要該工具的目標失敗。請在 `prepare` 中安裝工具，或將該工具設為安裝它之目標的輸出：

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Struo 動作不會繼承執行器的環境。使用 `env` 設定 `genrule` 所需的內容，或讓其腳本自行尋找工具。

## 機密 {#secrets}

發布套件或部署的工作流程需要憑證。請將其保存在<.localized_link href="/guides/features/remote-builds#secrets">保管庫</.localized_link>中，並將保管庫連線到儲存庫的工作流程，位於 **設定 > 保管庫**, 或使用 CLI：

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

只有 **推送到預設分支** 啟動的機器才會以環境變數的形式接收機密。拉取請求、其他分支、標籤，以及透過 API 或 MCP 伺服器啟動的執行永遠不會接收，其日誌中也會說明。重新執行此類推送也會接收機密，因為它執行的是相同的提交。

任何可以推送到預設分支的人都可以變更其工作流程的執行內容，因此也能讀取機密。在連線保管庫之前，請保護該分支並要求進行審查。

目標看不到執行器的環境。在目標種類中宣告機密，將其傳遞給需要它的那一個動作。將其儲存為 `release/publish.star`:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

然後在預設分支變更時執行它：

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

如果沒有機密，動作會失敗而不是執行，因此請勿從拉取請求的觸發器叫用此類目標。

宣告機密可防止其意外傳遞給其他目標。這並非它們之間的防火牆：相同 `invoke` 項目的每個目標及其 `prepare` 腳本，都會以相同使用者的身分在同一台機器上執行。Tuist 和 Struo 會在日誌中遮蔽這些值，但不會遮蔽目標寫入的檔案中的值。

連線到同一儲存庫的兩個保管庫不能包含同名機密。每次傳遞都會記錄在保管庫的<.localized_link href="/guides/features/remote-builds#secrets-access">日誌</.localized_link>中，並包含接收它的執行器作業。當 GitHub 重新命名儲存庫時，連線會跟隨儲存庫，而採用舊名稱的另一個儲存庫不會接收任何內容。

## 拉取請求與安全性 {#security}

- 拉取請求的觸發器是從其基礎提交讀取的，因此拉取請求無法變更自己的工作流程。對 `struo.star` 觸發器的變更在合併後才會生效。
- 來自分叉的拉取請求不會啟動執行。
- 只有推送到預設分支才能寫入連線到其儲存庫之專案的快取。所有其他執行只能讀取它。
- 只有推送到預設分支才會接收<.localized_link href="/guides/features/workflows#secrets">機密</.localized_link>.
- 拉取請求的較新提交會取消其較舊提交的執行。

若要封鎖合併直到你的工作流程通過，請在該分支的保護規則中要求 `tuist/workflows/<branch>` 檢查，例如 `main` 的 `tuist/workflows/main`。每個基礎分支都有自己的檢查，因此使用相同提交進入另一個分支的拉取請求無法通過該檢查。推送也有自己的檢查，例如 `tuist/workflows (push to main)`。未啟動任何觸發器的拉取請求會將其報告為已跳過，GitHub 會接受此狀態。

## 使用快取 {#cache}

將儲存庫連線到 Tuist 專案，然後在 `struo.star` 中命名該專案，以便機器和執行可以重複使用彼此的結果：

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

Runner 僅登入與其儲存庫相連的專案，若無儲存庫則不登入任何專案。

## API 與 MCP {#api}

此 [API](https://tuist.dev/api/docs) 啟動、列出、讀取、取消及重新執行任務。<.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link> 為每項操作提供對應工具。任務的 `jobs` 即其 `invoke` 項目，每個項目皆具有 `workflow_job_id`，runner API 與 `tuist runner job logs` 會透過此 ID 傳回對應的日誌。

## 限制 {#limitations}

Workflows 目前尚未支援 `invoke` 項目間的相依性、路徑篩選條件、服務容器、已上傳的產物、合併佇列，或是 `schedule` 的排程功能。
