---
{
  "title": "使用 CLI 執行預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "用 Tuist CLI 執行流動應用程式、macOS 應用程式同命令列預覽。"
}
---
# 使用 CLI 執行預覽

安裝 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>，然後執行共用嘅預覽連結。你唔需要產生該預覽嘅構建系統：

```bash
tuist run {url}
```

Tuist 會為你嘅作業系統、CPU 架構同目標平台選擇相容嘅構建。私人預覽需要驗證同專案存取權限。

## 流動應用程式 {#mobile-applications}

選擇已連接嘅裝置或模擬器：

```bash
tuist run --device "My device" {url}
```

Android 裝置同模擬器必須透過 ADB 連接。你都可以從預覽頁面下載 APK，並安裝到允許從該來源安裝嘅 Android 裝置上。Apple 構建必須符合目標平台並滿足其簽署要求。對於 IPA，請在目標裝置上開啟預覽連結以進行安裝。

## 命令列預覽 {#command-line-previews}

在 `--` 之後傳遞引數:

```bash
tuist run {url} -- --help
tuist run {url} -- build --configuration Release
```

`--` 之後嘅所有內容都會原樣轉發，包括 `--verbose`, `--quiet` 同 `--path`。子引數唔會計入 Tuist 命令分析。

預覽會使用你嘅工作目錄、環境同終端機輸入/輸出嚟執行，並返回可執行檔嘅退出狀態。佢唔會取代已安裝嘅 CLI 或將其加入 `PATH`。CLI 分發版喺執行後會保留喺 Tuist 嘅本機 `previews` 快取中，等生成嘅專案可以繼續參考佢哋；刪除該快取同時會移除呢啲參考嘅目標。

桌面同 CLI 預覽會以目前使用者身份執行，而唔會喺沙盒中執行。請只執行你信任嘅作者同拉取請求嘅構建。

## 選擇版本 {#select-a-version}

`tuist run` 亦接受帶有 `latest` 嘅應用程式名稱、分支名稱或提交雜湊：

```bash
tuist run App@latest # Latest App preview associated with the project's default branch
tuist run App@my-feature-branch # Latest App preview associated with a branch
tuist run App@00dde7f56b1b8795a26b8085a781fb3715e834be # Preview associated with a commit
```

呢啲選擇器需要已發佈對應嘅 Git 元資料。對於省略 Git 元資料嘅工作流程，請改用特定嘅預覽 URL。

如需存取同組織資訊，請參閱 <.localized_link href="/guides/features/previews#visibility">可見度同軌道</.localized_link>.
