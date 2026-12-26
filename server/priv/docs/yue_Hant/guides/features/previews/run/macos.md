---
{
  "title": "使用 macOS 應用程式執行 Previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "使用 Tuist macOS 選單列應用程式，喺裝置同模擬器上執行相容嘅 Apple Previews。"
}
---
# 使用 macOS 應用程式執行 Previews

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

針對 Apple Previews，Tuist macOS 選單列應用程式係 CLI 嘅替代方案，無論 build 係來自 Xcode、Bazel 定係 Struo。發佈流程嘅簽署與資格要求依然適用。

## 安裝 {#install}

[下載應用程式](https://tuist.dev/download) 或用 `brew install --cask tuist/tuist/tuist` 安裝.

## 執行 build {#run-a-build}

喺選單列應用程式中選擇相容嘅裝置或模擬器，然後點擊 **執行** 喺預覽頁面。

macOS 應用程式會先為每個 app 請求最新相容嘅 preview。喺舊版伺服器上，若喺套用平台篩選條件前需先選擇特定 app，系統會改為載入分頁歷史記錄，而唔會設定可能會隱藏可用 build 嘅截止限制。

如需存取同組織方式，請參閱 <.localized_link href="/guides/features/previews#visibility">可見度同 tracks</.localized_link>.
