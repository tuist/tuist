---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Paseo 中開啟 Linux 與 macOS 工作區，執行 Codex 並在 Tuist 沙盒中與 iOS 模擬器互動。"
}
---
# Paseo {#paseo}

Tuist 外掛程式將遠端工作區新增至 [Paseo](https://paseo.sh). 選擇 Linux 以使用 shell、Git 和 Codex，或選擇 macOS 以使用 Xcode 建置和測試 Apple App。每個<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>在 Paseo 中會顯示為已連線的主機。

## 連線你的 Tuist 帳號 {#connect}

在執行 Paseo 背景程式的機器上使用 Paseo 0.23 或更新版本、Node.js 24 和 npm。使用 Tuist CLI 登入，並將 `TUIST_ACCOUNT_HANDLE` 設定為負責支付運算費用的帳號。例如，要啟動獨立背景程式：

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

如果你的背景程式已作為服務執行，請在其環境中設定 `TUIST_ACCOUNT_HANDLE` 並重新啟動。除了使用 CLI 工作階段，你也可以為背景程式提供具有 `account:sandboxes:write` 權限的 `TUIST_TOKEN`。請僅使用受信任的背景程式。能夠管理它的人也能操作你的沙盒。

## 安裝外掛程式 {#install}

在以下位置啟用外掛程式 **設定 → 外掛程式**. 在背景程式機器的第二個終端機中，執行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

在 Paseo 中允許該外掛程式。開啟 **Tuist 沙盒** 在側邊欄中，並選擇 **建立** Linux 或 macOS 旁的按鈕。外掛程式會在沙盒中從 npm 安裝 Paseo 和 Codex，並透過 Paseo 的加密中繼連接。兩台機器都需要能夠向外存取該中繼。

## 啟動工作階段 {#session}

當沙盒顯示 **上線**, 時，選擇 **開啟工作區**. 工作區初始為空白。在其終端機中，複製你的儲存庫並登入 Codex：

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

在 Paseo 中啟動對話並要求 Codex 執行你的測試。檔案、代理程式歷史記錄和提供者憑證都存放在沙盒中。外掛程式不會複製你的本機檢出內容，也不會轉發你的本機模型憑證。

## 使用 iOS 模擬器 {#simulator}

選擇 **模擬器** 在 macOS 列。外掛程式會重複使用正在執行的 iPhone 或啟動一個新的，然後從 npm 啟動 `serve-sim`。從工作區在該裝置上執行你的 App。你可以在 Paseo 的桌面瀏覽器面板或外部瀏覽器中點擊和輸入預覽內容。請保持預覽 URL 私密，因為它包含存取憑證。

## 停止運算計費 {#pause}

每個 Paseo 背景程式的每個帳號可以保留一個 Linux 和一個 macOS 沙盒。工作階段最多可執行六小時，即使你關閉 Paseo 也是如此。關閉任何模擬器預覽並選擇 **暫停** 以停止運算計費。 **恢復** 會保留你的檔案，但在封存後你可能需要重新啟動處理程序。

選擇 **刪除** 以永久移除沙盒、其檔案和代理程式歷史記錄。解除安裝外掛程式會將你的沙盒保留在 Tuist 中。
