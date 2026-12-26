---
{
  "title": "Bazel 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將 Bazel workspace 連接至 Tuist，無需更改任何 BUILD 檔案，即可獲得跨 CI 的共用遠端快取以及建置與測試洞察。"
}
---
# Bazel 專案 {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

按照以下步驟將現有的 Bazel workspace 接入 Tuist。Tuist 提供 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 快取，Bazel 可將其作為遠端快取連接，同時提供 Build Event Service 串流，將每次建置和測試轉換為儀表板上的可見數據。如需了解 Tuist 為 Bazel 帶來的功能概覽，請參閱 [Bazel 搭配 Tuist](https://tuist.dev/build-systems/bazel)。如果你正從其他 Bazel 供應商遷移， [BuildBuddy](https://tuist.dev/compare/buildbuddy) 同 [EngFlow](https://tuist.dev/compare/engflow) 的比較文章涵蓋了相關變更。

以下每個章節都會先說明目前欠缺的功能，然後逐步介紹填補該空缺的功能。

## 先決條件

- 一個 Bazel workspace（根目錄包含 `WORKSPACE` 或 `MODULE.bazel`），且 Bazel 已加入至你的 `PATH`.
- The <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 連接 workspace

若使用代理驅動設定，請按照 <.localized_link href="/guides/get-started#account-and-project">MCP 帳戶和專案建立</.localized_link> 並設定 `build_system: "bazel"`，然後呼叫 `get_bazel_integration_guide`。它會將現有專案綁定至 `tuist.toml`，透過 `tuist bazel setup` 設定 Bazel，並透過 MCP 驗證快取和建置證據。使用已授權的 `TUIST_TOKEN` 或支援的工作負載身分可避免瀏覽器登入；但仍需要 Tuist CLI 進行設定及其憑證協助工具。

若改用互動式設定：

在 Bazel workspace 的根目錄執行 `tuist init`。Tuist 會偵測到 `WORKSPACE` / `MODULE.bazel` 並提供 **整合 Bazel workspace**. 在瀏覽器中進行驗證，並選擇應擁有該專案的帳戶。

```bash
tuist init
```

若選擇 CLI 設定而非 MCP，請先驗證 CLI，然後使用非互動式表單：

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

當 init 完成後，Tuist 會：

1. 在 workspace 根目錄寫入包含專案 handle 的 `tuist.toml`。
2. 在你的 `.bazelrc` 旁邊寫入 `.bazelrc.tuist`，連接至最近的 Tuist 快取區域，並透過每個 workspace 專屬的憑證協助工具進行驗證。
3. 在你的 `.bazelrc` 中加入 `try-import %workspace%/.bazelrc.tuist` 行.

提交 `try-import` 行。它在每台機器上都相同。將 `.bazelrc.tuist` 加入至你的 `.gitignore`。憑證協助工具路徑是每位使用者專屬，快取區域則是每個位置專屬，因此不應共用。

一旦 workspace 連接完成，以下所有功能都會自動啟用。

## 遠端快取

Bazel 本身的本機磁碟快取位於 `~/.cache/bazel`（或 `--disk_cache` 指向的位置）。一台開發者機器上的快取命中無法惠及他人，而 CI 作業容器每次執行都會從空的快取開始。

Bazel 的 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 是將相同快取擴展至共用端點的通訊協定。Tuist 支援此協定。一旦 `.bazelrc.tuist` 就位，Bazel 就會跳過輸出已存在於共用快取中的動作，並改為下載它們。一台機器的建置成果能讓其他建置相同修訂版本的機器受惠。

針對相同修訂版本執行兩次乾淨建置來驗證（本機，或一次本機加一次 CI）：

```bash
bazel clean
bazel build //...
```

第二次執行的摘要應報告快取命中。開啟 **快取** 儀表板以查看隨時間變化的命中率。

## 建置與測試洞察

Bazel 嘅 build event stream 同每個測試嘅 XML 報告都會喺每次執行時產生。要比較一星期內 target 級別嘅執行時間，或者搵出喺多次 CI 執行中變得唔穩定嘅測試，就必須喺某個地方收集同聚合呢啲事件。

Bazel 內建輸出嘅 Build Event Service 協議正正係為呢個用途而設。`tuist init` 產生嘅 `.bazelrc.tuist` 會將 BES stream 對接至 Tuist，因此喺下一次執行 `bazel build` 同 `bazel test` 時，build 同測試嘅洞察數據就會開始流入。無需額外設定。開啟 **Builds** 同 **測試** 喺 dashboard 查看數據。

## 讓團隊一同加入

快取命中同洞察數據會隨住項目連接人數增加而產生複利效應。喺 dashboard 嘅帳戶設定邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link> (Google、Okta、Microsoft)，令新成員入職只需點擊一下，無需每人逐個執行 `tuist auth login`.
