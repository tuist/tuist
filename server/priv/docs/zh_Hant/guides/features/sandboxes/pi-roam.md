---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · 沙箱 · 功能 · 指南 · Tuist",
  "description": "將 Tuist Mac 和 Linux 沙箱新增至 Pi Roam，讓其工作階段能夠使用 Xcode 建置和測試應用程式。"
}
---
# Pi Roam {#pi-roam}

將 Tuist <.localized_link href="/guides/features/sandboxes">沙箱</.localized_link>作為機器新增至 Pi Roam，並在任何工作階段中使用它：在配備 Xcode 的 Mac 上，或在 Linux 上。Pi 會在該處編輯檔案並執行指令，而你可以在對話旁邊開啟同一台機器的檔案和終端機。

## 必要條件 {#requirements}

- Pi Roam 1.11 或更高版本，安裝在你擁有的 Pi 上。只有擁有者可以安裝外掛程式和新增沙箱。
- 一個 Tuist 帳號。

## 安裝外掛程式 {#install}

1. 在 Pi Roam 中，開啟 **設定 → 外掛程式** 並點擊 **新增外掛程式**.
2. 輸入 `npm:@tuist/pi-sandbox` 並點擊 **查詢**.
3. 點擊 **安裝**.

## 新增沙箱 {#add}

1. 在 **設定**, 點擊 **初次使用**, 然後 **機器**, 並選擇 **Tuist 沙箱**.
2. 點擊 **使用 Tuist 登入**. Tuist 會在新分頁中開啟。確認它顯示的代碼與 Pi Roam 相同，然後核准。
3. 返回 Pi Roam，選擇 macOS 或 Linux 以及要使用的 Tuist 帳號。在 macOS 上，你還可以輸入 Xcode 版本。
4. 點擊 **建立**. Linux 沙箱需要幾秒鐘，Mac 沙箱最多需要一分鐘。

你只需登入一次。下次新增沙箱時，會從步驟 3 開始。

## 在沙箱中工作 {#work}

開啟工作階段並傳送第一則訊息。然後點擊訊息框下方出現的電腦圖示，並選擇 **Tuist 沙箱** 和一個資料夾。要求 Pi 執行 `xcodebuild -version`，或在 Linux 上執行 `uname -a`。

沙箱啟動時不包含你的程式碼，因此請先要求 Pi 複製你的儲存庫。若要自行執行指令，請點擊 **+** 工作階段頂端並選擇 **終端機**.

## 暫停與刪除 {#pausing}

沙箱會在最後一次使用約兩小時後暫停。檔案會保留，但正在執行的指令會停止。暫停期間免費，下次你或 Pi 使用時即會恢復。保持開啟的分頁或終端機不會讓它持續執行，但開啟其工作階段即可恢復。

若要刪除沙盒及其檔案，請在 **設定** 並點擊 **刪除**.
