---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Paseo 開啟 Linux 同 macOS 工作區，喺 Tuist 沙盒入面執行 Codex 同操作 iOS Simulator。"
}
---
# Paseo {#paseo}

Tuist 插件將遠端工作區加入到 [Paseo](https://paseo.sh)。選擇 Linux 以使用 shell、Git 同 Codex，或者選擇 macOS 以使用 Xcode 建構同測試 Apple 應用程式。每個<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>喺 Paseo 中會顯示為已連接嘅主機。

## 連接你嘅 Tuist 帳戶 {#connect}

喺運行 Paseo daemon 嘅機器上使用 Paseo 0.23 或更新版本、Node.js 24 同 npm。使用 Tuist CLI 登入，並將 `TUIST_ACCOUNT_HANDLE` 設定為負責支付運算費用嘅帳戶。例如，要啟動獨立 daemon：

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

如果你嘅 daemon 已經作為服務運行，請喺其環境中設定 `TUIST_ACCOUNT_HANDLE` 並重新啟動。除咗 CLI session，你可以畀 daemon 一個帶有 `account:sandboxes:write` 權限嘅 `TUIST_TOKEN`。請只使用受信任嘅 daemon。能夠管理佢嘅人亦都可以操作你嘅沙盒。

## 安裝插件 {#install}

喺以下位置啟用插件： **設定 → 插件**. 喺 daemon 機器嘅第二個終端機中，執行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

喺 Paseo 中允許該插件。開啟 **Tuist 沙盒** 喺側邊欄，然後選擇 **建立** 喺 Linux 或 macOS 旁邊。插件會喺沙盒中從 npm 安裝 Paseo 同 Codex，並透過 Paseo 嘅加密中繼連接。兩部機器都需要對外存取該中繼。

## 開始工作階段 {#session}

當沙盒顯示 **在線**, 選擇 **開啟工作區**. 工作區初始為空白。喺其終端機中，clone 你嘅 repository 並登入 Codex：

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

喺 Paseo 開始對話並要求 Codex 執行你嘅測試。檔案、agent 歷史同 provider 憑證都儲存喺沙盒中。插件唔會複製你本地嘅 checkout 或轉發你本地嘅 model 憑證。

## 使用 iOS Simulator {#simulator}

選擇 **Simulator** 喺 macOS 列。插件會重用運行中嘅 iPhone 或啟動一個，然後從 npm 啟動 `serve-sim`。從工作區喺該裝置上運行你嘅應用程式。你可以喺 Paseo 嘅桌面瀏覽器面板或外部瀏覽器嘅預覽中點擊同輸入。請保持預覽 URL 私密，因為佢包含存取憑證。

## 停止運算計費 {#pause}

每個 Paseo daemon 上，每個帳戶可以保留一個 Linux 同一個 macOS 沙盒。工作階段最多運行六小時，即使你關閉 Paseo 都一樣。關閉任何 simulator 預覽並選擇 **暫停** 以停止運算計費。 **恢復** 會保留你嘅檔案，不過喺封存後你可能需要重新啟動程序。

選擇 **刪除** 以永久移除沙盒、其檔案同 agent 歷史。解除安裝插件會將你嘅沙盒留喺 Tuist 中。
