---
{
  "title": "Elixir 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤你 Elixir 專案嘅測試，監控測試表現。"
}
---
# Elixir 測試洞察 {#elixir-test-insights}

Tuist 嘅 Hex package 會喺每次測試執行後上傳你 Elixir 專案嘅測試結果，令你直接喺 Tuist 儀表板了解測試表現同不穩定測試。

> [重要]
> **要求**
>
> - 完成 <.localized_link href="/guides/get-started/elixir-project">Elixir 入門</.localized_link>

## 匯報測試執行 {#report-your-test-runs}

共享設定會安裝測試整合。繼續使用 `mix test`，保持相同嘅參數、輸出同退出代碼：

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist 會喺測試完成時匯報執行結果，無需額外嘅測試 alias。

你可以喺 Tuist 儀表板查看測試洞察，了解佢哋隨時間嘅變化：

![Phoenix 應用程式嘅測試儀表板](/images/guides/features/elixir/tests-dashboard.png)

## 追蹤內容 {#what-is-tracked}

該 package 會收集 ExUnit 嘅結果，包括：
- 獨立測試嘅通過/失敗狀態同時間
- 每個測試所屬嘅 module 同 `describe` block
- 每次失敗嘅訊息同位置
- 跨執行嘅不穩定測試偵測
- 分支同提交，以及喺持續整合入面嘅供應商同執行
- 喺持續整合入面， [Git 歷史](#git-history) 簽出嘅

Doctests 會同其他測試一樣被報告。使用 `--cover` 時，執行嘅行覆蓋率亦會一齊上傳：請參閱 <.localized_link href="/guides/features/test-code-coverage/elixir">Elixir 程式碼覆蓋率</.localized_link>.

> [!NOTE]
> 呢個套件會透過一個 ExUnit formatter 嚟上報，佢會加喺你已經用緊嘅 formatter 旁邊。如果你喺 command line 傳入 `--formatter`，Mix 會替換成個 list，咁樣個 run 就唔會上報，個 task 亦都會警告你。

### Git 歷史 {#git-history}

喺持續整合環境入面，套件仲會上傳 checkout 嘅 commit 歷史：包括 commit SHA、佢哋嘅 parent、commit 日期，同埋個 run 同埋佢 pull request 嘅 base branch 所喺嘅分支。唔會上傳任何檔案內容、commit message 或者作者資料。呢個機制係用嚟話畀 Tuist 知邊啲 commit 合併咗去你嘅 default branch，例如 merge queue 測試過嗰啲。套件會讀取 checkout 已經有嘅歷史，如果 checkout 冇 base branch，就會向 remote 請求佢最新嘅 commit (`git ls-remote`)。除咗 code coverage (`--cover`) 之外，佢唔會抓取歷史。如果有 code coverage，shallow checkout 會被加深（唔包括檔案內容），搵出 pull request 係喺邊度分叉出嚟，同埋喺持續整合環境入面，對齊 Tuist 已經有嘅 commit，確保每個 commit 上傳時都會帶住佢嘅 parent。

| 變數 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 唔會讀取或上傳任何 Git 歷史。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 只讀取 checkout，唔會聯絡 remote。 |
| `TUIST_GIT_BRANCH=<branch>` | 指定 run 嘅分支，優先過 CI provider 同 checkout 嘅設定。如果 Tuist 認唔到個 CI 系統，而個系統只係 checkout 一個 commit 而唔係 branch，就要設定呢個變數，否則個 run 就會冇分支。 |

## 疑難排解 {#troubleshooting}

報告功能絕對唔會改變你嘅測試結果：如果報告發送唔到，個 run 會好似平時咁結束，唔會印出任何內容。想睇點解報告冇發送，請設定 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix test
```
