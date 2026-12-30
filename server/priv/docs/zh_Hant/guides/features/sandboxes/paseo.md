---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Paseo 中開啟 Linux 和 macOS 工作區，執行程式碼代理程式，並在即時模擬器中測試你的應用程式。"
}
---
# Paseo {#paseo}

Tuist 外掛程式將遠端工作區新增至 [Paseo](https://paseo.sh). 選擇 Linux 以使用 shell、Git 和 Codex，或選擇 macOS 以使用 Xcode 建置和測試 Apple App。每個<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>在 Paseo 中會顯示為已連線的主機。

## 連線你的 Tuist 帳號 {#connect}

請使用 Paseo 0.23 或更新版本、Node.js 24 和 npm。在執行 Paseo 背景常駐程式的機器上，使用 `tuist auth login` 登入。請僅使用受信任的背景常駐程式。能夠管理它的人也能操作你的沙盒。

## 安裝外掛程式 {#install}

在以下位置啟用外掛程式 **設定 → 外掛程式**. 在背景常駐程式所在的機器上，執行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

在 Paseo 中啟用外掛程式並開啟 **Tuist 沙盒** 在側邊欄中。在 **計費組織**, 選擇你的個人帳號或組織。如果你只有一個選項，Paseo 會自動選取。Paseo 會在此裝置上記住你的選擇。

選取 **建立** Linux 或 macOS 旁的按鈕。外掛程式會在沙盒中從 npm 安裝 Paseo 和 Codex，並透過 Paseo 的加密中繼連接。兩台機器都需要能夠向外存取該中繼。

![Paseo 顯示 Linux 和 macOS 已上線，側邊欄中為每個主機顯示一個工作區](/marketing/images/changelog/2026.12.29-paseo.webp)

## 啟動工作階段 {#session}

當沙盒顯示 **上線**, 選取資料夾圖示 (**開啟工作區**). 終端機和代理程式在沙盒中執行。每個新工作區皆以空白狀態啟動，不包含你的本機程式碼檢出或憑證。你的檔案與代理程式歷史記錄會保留在沙盒中，跨工作階段持續存在。

## 模擬器 {#simulator}

選取手機圖示 (**模擬器**) 在 macOS 旁邊。Paseo 會開啟執行中模擬器的即時預覽，或為你啟動一個模擬器。要求你的代理程式在該裝置上建置並執行你的應用程式。

![顯示即時 iPhone 預覽，且裝置清單中已選取串流裝置](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

你可以在 Paseo 的桌面瀏覽器面板或外部瀏覽器中，於預覽畫面進行點擊與輸入。請保持預覽 URL 私密，因為其中包含存取憑證。

## 停止運算計費 {#pause}

每個 Paseo 背景程式的每個帳號可以保留一個 Linux 和一個 macOS 沙盒。工作階段最多可執行六小時，即使你關閉 Paseo 也是如此。關閉任何模擬器預覽並選擇 **暫停** 以停止運算計費。 **恢復** 會保留你的檔案，但在封存後你可能需要重新啟動處理程序。

選擇 **刪除** 以永久移除沙盒、其檔案和代理程式歷史記錄。解除安裝外掛程式會將你的沙盒保留在 Tuist 中。
