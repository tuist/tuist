---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "將 Tuist Mac 同 Linux 沙盒加入 Pi Roam，等佢嘅 session 可以用 Xcode 建置同測試 App。"
}
---
# Pi Roam {#pi-roam}

將 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 作為機器加入 Pi Roam，並喺任何 session 入面使用佢：喺配有 Xcode 嘅 Mac 上，或者喺 Linux 上。Pi 會喺入面編輯檔案同執行指令，你亦可以喺對話旁邊開啟同一部機器嘅檔案同終端機。

## 要求 {#requirements}

- Pi Roam 1.11 或更高版本，安裝喺你自己擁有嘅 Pi 上。只有擁有者先可以安裝外掛程式同加入沙盒。
- 一個 Tuist 帳戶。

## 安裝外掛程式 {#install}

1. 喺 Pi Roam 入面，開啟 **設定 → 外掛程式** 然後點擊 **新增外掛程式**.
2. 輸入 `npm:@tuist/pi-sandbox` 然後點擊 **查詢**.
3. 點擊 **安裝**.

## 新增沙盒 {#add}

1. 喺 **設定**, 點擊 **新嚟到**, 然後 **機器**, 並選擇 **Tuist 沙盒**.
2. 點擊 **使用 Tuist 登入**. Tuist 會喺新分頁開啟。檢查佢顯示嘅代碼同 Pi Roam 一樣，然後批准。
3. 返回 Pi Roam，選擇 macOS 或 Linux 同要使用嘅 Tuist 帳戶。喺 macOS 上，你仲可以輸入 Xcode 版本。
4. 點擊 **建立**. Linux 沙盒需要幾秒鐘，Mac 沙盒最多需要一分鐘。

你只需要登入一次。下次新增沙盒時會直接從第 3 步開始。

## 喺沙盒入面工作 {#work}

開啟一個 session 並發送第一則訊息。然後點擊訊息框下方出現嘅電腦圖示，並選擇 **Tuist 沙盒** 同一個資料夾。要求 Pi 執行 `xcodebuild -version`，或者喺 Linux 上執行 `uname -a`。

沙盒啟動時唔會帶有你的代碼，所以請先要求 Pi 複製你的 repository。如果你想自己執行指令，請點擊 **+** 喺 session 頂部並選擇 **終端機**.

## 暫停同刪除 {#pausing}

沙盒喺你最後一次使用後大約兩小時就會暫停。檔案會保留，但運行中嘅指令會停止。暫停期間免費，下次你或者 Pi 使用時就會恢復。留開嘅分頁或終端機唔會令佢繼續運行，但開啟其中一個工作階段就可以令佢恢復。

要刪除沙盒及其檔案，請喺 **設定** 然後點擊 **刪除**.
