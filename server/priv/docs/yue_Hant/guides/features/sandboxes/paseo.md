---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Paseo 開啟 Linux 同 macOS 工作區，執行編碼代理，並喺即時模擬器入面測試你嘅 App。"
}
---
# Paseo {#paseo}

Tuist 插件將遠端工作區加入到 [Paseo](https://paseo.sh)。選擇 Linux 以使用 shell、Git 同 Codex，或者選擇 macOS 以使用 Xcode 建構同測試 Apple 應用程式。每個<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>喺 Paseo 中會顯示為已連接嘅主機。

## 連接你嘅 Tuist 帳戶 {#connect}

請使用 Paseo 0.23 或以上版本、Node.js 24 同 npm。喺運行 Paseo 守護程式嘅機器上，使用 `tuist auth login` 登入。請只使用受信任嘅守護程式。能夠管理佢嘅人亦都可以操作你嘅沙盒。

## 安裝插件 {#install}

喺以下位置啟用插件： **設定 → 插件**. 喺守護程式機器上，執行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

喺 Paseo 允許外掛程式並開啟 **Tuist 沙盒** 喺側邊欄。喺 **計費組織**, 選擇你嘅個人帳戶或組織。如果你只有一個選項，Paseo 會自動選取。Paseo 會喺呢部裝置記住你嘅選擇。

選取 **建立** 喺 Linux 或 macOS 旁邊。插件會喺沙盒中從 npm 安裝 Paseo 同 Codex，並透過 Paseo 嘅加密中繼連接。兩部機器都需要對外存取該中繼。

![Paseo 顯示 Linux 同 macOS 已上線，側邊欄有每個主機嘅工作區](/marketing/images/changelog/2026.12.29-paseo.webp)

## 開始工作階段 {#session}

當沙盒顯示 **在線**, 選取資料夾圖示 (**開啟工作區**). 終端機同代理喺沙盒入面運行。每個新工作區都係空白開始，唔會有你本機嘅簽出或憑證。你嘅檔案同代理記錄會喺工作階段之間保留喺嗰度。

## Simulator {#simulator}

選取手機圖示 (**Simulator**) 喺 macOS 旁邊。Paseo 會開啟運行中模擬器嘅即時預覽，或者為你啟動一個。要求你嘅代理喺該裝置上建置並運行你嘅 App。

![即時 iPhone 預覽，裝置清單中已選取串流裝置](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

你可以喺 Paseo 嘅桌面瀏覽器面板或外部瀏覽器入面，喺預覽畫面點擊同輸入。請保持預覽 URL 私密，因為入面包含存取憑證。

## 停止運算計費 {#pause}

每個 Paseo daemon 上，每個帳戶可以保留一個 Linux 同一個 macOS 沙盒。工作階段最多運行六小時，即使你關閉 Paseo 都一樣。關閉任何 simulator 預覽並選擇 **暫停** 以停止運算計費。 **恢復** 會保留你嘅檔案，不過喺封存後你可能需要重新啟動程序。

選擇 **刪除** 以永久移除沙盒、其檔案同 agent 歷史。解除安裝插件會將你嘅沙盒留喺 Tuist 中。
