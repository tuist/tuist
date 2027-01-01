---
{
  "title": "工作流程",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "測試每個 Pull Request 並部署每次推送。使用 Struo 編寫，並在 Tuist 嘅 Runner 上執行。"
}
---
# 工作流程 {#workflows}

工作流程會喺程式碼變更時測試、建構同部署。你可以用 [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) 並喺儲存庫根目錄嘅 `struo.star` 入面用 `trigger` 宣告要執行嘅內容。當有人推送或開啟 Pull Request 時，Tuist 會喺各自獨立嘅 <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> 上執行符合條件嘅 target，並將結果作為 GitHub check 回報。

> [!NOTE]
> 工作流程目前處於早期存取階段。請聯絡我哋為你嘅帳戶啟用。

## 先決條件 {#requirements}

- 已為你的組織安裝 Tuist 嘅 GitHub App，並具有儲存庫嘅存取權限。
- 配備 Linux runner profile 嘅 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>（每次執行都會喺上面排程），以及 target 需要時嘅 macOS profile。
- 一個接收 `push` 同 `pull_request` 事件並可以讀取儲存庫內容嘅 GitHub App。請參閱 <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">工作流程嘅 App 權限</.localized_link>.

## 快速入門 {#quick-start}

喺根目錄嘅 `struo.star` 入面宣告 target 同執行佢嘅 triggers:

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

將佢合併到你嘅預設分支。下一個 pull request 會執行 `checks`。唔需要額外開啟任何設定：`struo.star` 會決定執行咩，如果冇嘅話就乜都唔會執行。

工作流程屬於你嘅組織。GitHub App 可以存取嘅每個儲存庫都可以有工作流程，無論有冇 Tuist 專案。所有執行都會顯示喺組織嘅 **工作流程** 頁面。

## 事件 {#events}

| 事件 | 觸發條件 | 匹配嘅 `refs` |
| --- | --- | --- |
| `vcs.change_proposed` | 開啟、重新開啟 Pull Request，或者有新 commit、更改咗 base branch | 佢會合併到嘅分支 |
| `vcs.ref_changed` | 推送咗分支或 tag | 該分支或 tag |
| `manual` | 呼叫 API 或 MCP server | 要執行嘅 ref，除非你指定其他，否則為預設分支 |
| `schedule` | 同上，配合 `schedule` 事件 | 同上 |

Tuist 暫時未內建排程器，因此 `schedule` trigger 需要外部機制喺適當時間呼叫 API。

## 機器 {#machines}

一個事件會啟動一次執行。Tuist 會喺全新嘅獨立 runner 上執行 `invoke` 嘅每個項目，所以一次執行可以同時喺 Linux 同 macOS 上建構。各項目會同時啟動，唔會互相等待。所有項目都通過，執行先算通過。每個項目最多可以執行 60 分鐘。

帶有 `"affected": True` 同 `test` 動作嘅項目，只會執行受變更影響嘅測試。當 Tuist 無法判斷變更咗咩（例如喺新分支上），就會執行所有測試。

Runner 係 Linux `x86_64` 或 macOS `aarch64`，由項目嘅 `configuration` 指定。

## 即時追蹤執行 {#graph}

執行頁面會將事件啟動嘅所有內容繪製成一個 target 圖表，並喺佢哋開始、快取命中、通過或失敗時更新狀態。你嘅 trigger 要求嘅 target 會由一開始就顯示，即使佢哋仲等緊機器。最先執行嘅喺左邊，你要求嘅 target 喺右邊。將游標移至 target 上，可以睇到佢等緊咩同埋邊個等緊佢。

需要相同依賴嘅項目會喺圖表中共享，並顯示建構佢嘅機器。同時喺 Linux 同 macOS 上建構嘅 target 會各繪製一次，系統名稱會標示喺下方。

真實建構嘅大部分 target 都係你嘅套件管理器引入嘅依賴。超過 40 個 target 時，圖表會將你每個 target 產生嘅內容（例如 Cargo 嘅所有 crate）繪製成一個群組，顯示其進度同有冇失敗。如果你自己嘅 target 仍然太多，佢會按資料夾將距離你要求嘅 target 最遠嘅分組。

切換至 **時間軸** 了解每個 target 幾時執行、邊啲同時執行，同埋邊個拖慢咗個執行過程。

### 日誌 {#logs}

喺圖表、時間軸或表格中選擇一個 target，就可以即時睇到佢執行時輸出嘅內容。如果執行失敗，會直接打開出錯嘅 target。如果圖表只將某個 target 繪製為群組嘅一部分，佢名稱下方嘅路徑會顯示由你請求嘅 target 到佢嘅連結。超過 20 行嘅日誌會提供搜尋功能，顯示符合條件嘅行。

Tuist 會保留日誌 90 日，每個 target 最多保留 16 MiB。 **完整日誌**, 喺 target 名稱旁邊，包含機器輸出嘅所有內容，例如你 `prepare` 腳本嘅輸出。Struo 會隱藏 target 宣告嘅 secrets，Tuist 會遮蔽自己嘅 token 同賦予 job 嘅 secrets。target 輸出嘅其他內容都會被儲存，所以唔好印出憑證。

只有你組織嘅成員先可以讀取日誌。如果你嘅組織係公開嘅，任何登入 Tuist 嘅人都可以睇到每次執行開始時 GitHub 識別為公開嘅 repo 嘅執行同 target。更改 repo 可見性只會影響日後嘅執行。冇可見性記錄嘅執行會保持私密。

### 所有 target {#targets}

圖表下方嘅表格列出每個 target，顯示邊個失敗同邊個最先執行。你可以搜尋或按狀態篩選，並選擇 target 打開佢嘅日誌。大型圖表會將部分 target 繪製為群組：選擇一個群組就可以只列出佢包含嘅 target。頁面網址會保留你嘅選擇，方便你分享。

圖表需要 repo [連接至 Tuist 專案](#cache)，因為 Struo 會喺嗰度報告進度。如果冇連接，圖表只會顯示你 triggers 要求嘅 target，佢哋嘅輸出會喺完整日誌入面。

## 準備 runner {#prepare}

Struo 已經為你安裝好。喺 repo 嘅 `tuist.toml` 入面指定一個腳本，用嚟安裝你 target 需要嘅其他工具。:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare` 係一個可執行腳本，相對於 repo 根目錄，喺 target 之前執行。`profile` 指定 runner profile。如果冇指定，Tuist 會按名稱選取帳戶首個使用 Tuist 映像嘅 profile。兩者都會從 default branch 讀取。

Struo action 嘅結果會根據其 inputs 快取，而 inputs 唔包括 `prepare` 安裝嘅工具。請將鎖定佢哋版本嘅檔案命名為 input，咁新版本就會重新執行 action。

Runner 啟動時係空白嘅，Struo 會恢復快取 target 嘅 outputs 而唔會重新執行佢。如果 target 喺其他地方（例如 home directory）安裝咗工具，嗰個工具就會唔見咗，之後需要佢嘅 target 就會失敗。請喺 `prepare` 入面安裝工具，或者將工具設為安裝佢嘅 target 嘅 output：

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

Struo action 唔會繼承 runner 嘅環境。用 `env` 設定 `genrule` 需要嘅嘢，或者喺佢嘅腳本入面搵到佢嘅工具。

## Secrets {#secrets}

發佈套件或部署嘅 workflow 需要憑證。請將佢儲存喺 <.localized_link href="/guides/features/remote-builds#secrets">vault</.localized_link>，然後將 vault 連接到 repo 嘅 workflows，位置喺 **Settings > Vaults**, 或者用 CLI：

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

只有 **推送到 default branch** 嘅機器先會以環境變數形式接收 secrets。Pull requests、其他 branches、tags，以及透過 API 或 MCP server 啟動嘅執行絕對唔會接收，佢哋嘅日誌亦會顯示這一點。重新執行此類推送都會接收 secrets，因為佢執行嘅係同一個 commit。

任何可以推送到 default branch 嘅人都可以更改佢 workflows 嘅執行內容，從而讀取 secrets。喺連接 vault 之前，請保護 branch 並要求進行 review。

Target 睇唔到 runner 嘅環境。請喺 target kind 入面宣告 secret，將佢傳遞俾需要佢嘅唯一 action。將呢個儲存為 `release/publish.star`:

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

然後喺 default branch 變更時執行佢：

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

如果冇 secret，action 會直接失敗而唔會執行，所以唔好喺 pull request 嘅 trigger 入面調用此類 target。

宣告 secret 可以防止佢意外傳遞俾其他 target。但佢哋之間並唔係完全隔離：同一個 `invoke` 項目嘅每個 target 同佢嘅 `prepare` 腳本，都會以同一個用戶身份喺同一部機器上執行。Tuist 同 Struo 會喺日誌入面遮蔽呢啲值，但唔會遮蔽 target 寫入嘅檔案。

連接到同一個 repo 嘅兩個 vault 唔可以儲存同名嘅 secrets。每次交付都會記錄喺 vault 嘅 <.localized_link href="/guides/features/remote-builds#secrets-access">日誌</.localized_link> 入面，並標明接收佢嘅 runner job。如果 GitHub 重新命名 repo，連接會跟住 repo 轉移，而使用舊名嘅新 repo 唔會接收到任何嘢。

## Pull requests 與安全性 {#security}

- Pull request 嘅 triggers 會從其 base commit 讀取，所以 pull request 唔可以更改自己嘅 workflows。對 `struo.star` triggers 嘅更改會喺合併後生效。
- 來自 forks 嘅 pull requests 唔會啟動執行。
- 只有推送到 default branch 先可以寫入連接到其 repo 嘅專案快取。所有其他執行只會讀取佢。
- 只有推送到 default branch 先會接收 <.localized_link href="/guides/features/workflows#secrets">secrets</.localized_link>.
- Pull request 嘅較新 commit 會取消佢較舊 commit 嘅執行。

要喺 workflows 通過前阻止合併，請喺該 branch 嘅保護規則入面要求 `tuist/workflows/<branch>` check，例如 `main` 嘅 `tuist/workflows/main`。每個 base branch 都有自己嘅 check，所以用同一個 commit 進入另一個 branch 嘅 pull request 唔可以通過佢。Push 都有自己嘅 check，例如 `tuist/workflows (push to main)`。如果 pull request 冇啟動任何 trigger，會報告為 skipped，GitHub 會接受呢個狀態。

## 使用快取 {#cache}

將 repo 連接到 Tuist 專案，然後喺 `struo.star` 入面命名該專案，咁機器同執行就可以重用彼此嘅結果：

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

Runner 只會登入同佢 repository 連接嘅 project，如果冇嘅話就唔會登入任何 project。

## API 同 MCP {#api}

此 [API](https://tuist.dev/api/docs) 可以啟動、列出、讀取、取消及重新執行 run。<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 為每個操作提供對應工具。Run 嘅 `jobs` 即係佢嘅 `invoke` 項目。每個項目都有 `workflow_job_id`，runners API 同 `tuist runner job logs` 會用佢嚟獲取 log。

## 限制 {#limitations}

Workflows 暫時未支援 `invoke` 項目之間嘅依賴、路徑篩選、service container、上傳嘅 artifact、merge queue 或 `schedule` 嘅時間表。
