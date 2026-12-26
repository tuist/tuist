---
{
  "title": "Gradle 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Gradle 測試分析，以監控測試效能。"
}
---
# Gradle 測試洞察 {#gradle-test-insights}

> [!IMPORTANT]
> **前提條件**
>
> - 已套用 `dev.tuist` Gradle 外掛程式，如 <.localized_link href="/guides/get-started/gradle-project">Gradle 專案入門</.localized_link> 所述.

Tuist 的 Gradle 外掛程式會在每次測試工作執行後自動上傳測試結果，讓你能直接在 Tuist 儀表板中了解測試效能與不穩定測試的情況。

套用外掛程式後，測試洞察會自動收集。無需額外設定。

你可以在 Tuist 儀表板中存取測試洞察，並查看其隨時間的變化：

![包含測試洞察的儀表板](/images/guides/features/build-insights/tests-dashboard.png)

## 追蹤內容 {#what-is-tracked}

此外掛程式會收集所有 Gradle `Test` 工作的結果，包括：
- 個別測試案例的通過/失敗狀態與執行時間
- 測試套件與類別結構
- 跨執行的不穩定測試偵測

開啟<.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>，以同時上傳測試所執行的程式碼。

## 設定上傳行為 {#configure-upload-behavior}

預設情況下：
- 本機建置的測試結果會在背景上傳。
- CI 執行的測試結果會在前台上傳，以避免在短生命週期的代理程式上遺失遙測資料。

你可以使用 `settings.gradle.kts` 中 `tuist` 區塊內的 `uploadInBackground` 來覆寫此行為:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git 歷史紀錄 {#git-history}

在 CI 上，此外掛程式在回報測試執行時，也會上傳檢出的提交歷史紀錄：提交 SHA、其父提交、提交日期，以及該執行及其 pull request 基底分支所在的分支。不會上傳任何檔案內容、提交訊息或作者。這能讓 Tuist 知道哪些提交已合併至你的預設分支，例如合併佇列所測試的提交。此外掛程式會讀取檢出已具備的歷史紀錄，當檢出沒有基底分支時，會向遠端要求最新的提交 (`git ls-remote`)。在程式碼覆蓋率之外，它不會擷取歷史紀錄。啟用程式碼覆蓋率時，會深化淺層檢出（不包含檔案內容），以找出 pull request 的分支起點並連線到 Tuist 已具備的提交，確保提交永遠不會在沒有其父提交的情況下被上傳。

| 變數 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不讀取或上傳任何 Git 歷史紀錄。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 僅讀取檢出內容，不聯絡遠端。 |
| `TUIST_GIT_BRANCH=<branch>` | 命名執行的分支，優先於 CI 提供者與檢出的分支。在 Tuist 無法辨識的 CI 系統上設定此選項，這些系統會檢出提交而非分支，否則其執行將沒有分支資訊。 |
