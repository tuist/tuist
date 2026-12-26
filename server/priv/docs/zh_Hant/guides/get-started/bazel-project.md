---
{
  "title": "Bazel 專案",
  "titleTemplate": ":title · 快速入門 · 指南 · Tuist",
  "description": "將 Bazel 工作區連線至 Tuist，無需變更任何 BUILD 檔案，即可在 CI 中享有共享遠端快取以及建置與測試洞察。"
}
---
# Bazel 專案 {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

依照以下步驟將現有的 Bazel 工作區接入 Tuist。Tuist 提供了 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 快取，Bazel 可將其作為遠端快取連線，同時提供 Build Event Service 串流，將每次建置與測試轉化為儀表板上的可視資料。如需了解 Tuist 為 Bazel 帶來的功能概覽，請參閱 [搭配 Tuist 使用 Bazel](https://tuist.dev/build-systems/bazel)。若您正從其他 Bazel 供應商遷移， [BuildBuddy](https://tuist.dev/compare/buildbuddy) 與 [EngFlow](https://tuist.dev/compare/engflow) 的比較說明了相關變更。

以下每個章節都會先說明目前欠缺的功能，接著引導您了解如何透過相關功能來補足這些不足。

## 先決條件

- 一個 Bazel 工作區（根目錄包含 `WORKSPACE` 或 `MODULE.bazel`），且 Bazel 已加入您的 `PATH`.
- 已安裝 <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 連線工作區

若採用代理程式驅動的設定，請遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案建立</.localized_link> 流程，並設定 `build_system: "bazel"`，接著呼叫 `get_bazel_integration_guide`。這會在 `tuist.toml` 中繫結現有專案、透過 `tuist bazel setup` 設定 Bazel，並透過 MCP 驗證快取與建置證據。使用已授權的 `TUIST_TOKEN` 或支援的工作負載身分驗證可免去瀏覽器登入；但設定過程及其憑證協助工具仍需使用 Tuist CLI。

若改用互動式設定：

在 Bazel 工作區根目錄執行 `tuist init`。Tuist 會偵測 `WORKSPACE` / `MODULE.bazel` 並提供 **整合 Bazel 工作區**. 在瀏覽器中進行驗證，並選擇應擁有該專案的帳號。

```bash
tuist init
```

若選擇使用 CLI 設定而非 MCP，請先驗證 CLI，然後使用非互動形式：

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

init 完成後，Tuist 會：

1. 在工作區根目錄寫入包含專案代號的 `tuist.toml`。
2. 在 `.bazelrc` 旁寫入 `.bazelrc.tuist`，連線至最近的 Tuist 快取區域，並透過每個工作區專屬的憑證協助工具進行驗證。
3. 在 `.bazelrc` 中新增 `try-import %workspace%/.bazelrc.tuist` 行.

提交 `try-import` 行。它在每台機器上都相同。將 `.bazelrc.tuist` 加入 `.gitignore`。憑證協助工具路徑是每個使用者專屬的，且快取區域是依位置而定的，因此不應共享。

工作區連線後，以下所有功能都會自動啟用。

## 遠端快取

Bazel 本身的本機磁碟快取位於 `~/.cache/bazel`（或 `--disk_cache` 指向的位置）。某位開發者機器上的快取命中無法惠及他人，且 CI 作業容器每次執行都從空快取開始。

Bazel 的 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 是將該快取延伸至共享端點的協定。Tuist 支援此協定。一旦放置好 `.bazelrc.tuist`，Bazel 就會跳過輸出已存在於共享快取中的動作，並改為下載它們。一台機器的建置成果能讓所有建置相同修訂版本的其他機器受惠。

針對相同修訂版本執行兩次乾淨建置來驗證（本機，或一次本機加一次 CI）：

```bash
bazel clean
bazel build //...
```

第二次執行的摘要應會回報快取命中。開啟 **快取** 儀表板以查看隨時間變化的命中率。

## 建置與測試洞察

Bazel 的建置事件串流與各測試的 XML 報告會在每次執行時產生。若要比較一週內目標層級的耗時，或察覺某測試在數次 CI 執行中變得不穩定，便需要將這些事件收集並彙總至某處。

Bazel 預設輸出的 Build Event Service 通訊協定正是為此設計。`tuist init` 所寫入的 `.bazelrc.tuist` 會將 BES 串流指向 Tuist，因此在下次執行 `bazel build` 與 `bazel test` 時，建置與測試的洞察資料便會開始流入。無需額外設定。開啟 **建置** 與 **測試** 儀表板即可查看資料。

## 帶領團隊一起

快取命中與洞察資料的效益會隨著專案連線人數增加而加乘累積。請從儀表板的帳號設定邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一登入</.localized_link> (Google、Okta、Microsoft)，讓新成員只需點擊一下即可完成入職，無需每人逐一執行 `tuist auth login`.
