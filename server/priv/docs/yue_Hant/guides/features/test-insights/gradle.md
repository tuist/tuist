---
{
  "title": "Gradle 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Gradle 測試分析，監控測試表現。"
}
---
# Gradle 測試洞察 {#gradle-test-insights}

> [!重要]
> **前提條件**
>
> - 已套用 `dev.tuist` Gradle 插件，詳情請參閱 <.localized_link href="/guides/get-started/gradle-project">Gradle 項目入門</.localized_link>.

Tuist 嘅 Gradle 插件會喺每次測試任務執行後自動上傳測試結果，令你直接喺 Tuist 儀表板了解測試表現同不穩定測試。

套用插件後會自動收集測試洞察，無需額外設定。

你可以喺 Tuist 儀表板查看測試洞察，了解佢哋隨時間嘅變化：

![顯示測試洞察嘅儀表板](/images/guides/features/build-insights/tests-dashboard.png)

## 追蹤內容 {#what-is-tracked}

插件會收集所有 Gradle `Test` 任務嘅結果，包括：
- 個別測試案例嘅通過/失敗狀態同持續時間
- 測試套件同類別結構
- 跨執行嘅不穩定測試偵測

開啟 <.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link> 以同時上傳測試執行咗邊啲程式碼。

## 設定上傳行為 {#configure-upload-behavior}

預設情況下：
- 本機建置嘅測試結果會喺背景上傳。
- CI 執行嘅測試結果會喺前景上傳，以免喺短暫存在嘅代理上遺失遙測數據。

你可以喺 `settings.gradle.kts` 嘅 `tuist` 區塊中使用 `uploadInBackground` 嚟覆寫呢個行為:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git 歷史記錄 {#git-history}

喺 CI 上，插件喺回報測試執行時亦會上傳 checkout 嘅 commit 歷史記錄：commit SHA、佢哋嘅 parent、commit 日期，以及執行同其 pull request 基準分支所喺嘅分支。唔會上傳任何檔案內容、commit 訊息或作者。呢個機制讓 Tuist 知道邊啲 commit 登陸咗你嘅預設分支，例如 merge queue 測試過嘅嗰啲。插件會讀取 checkout 已有嘅歷史記錄，如果 checkout 冇基準分支，就會向 remote 請求最新嘅 commit (`git ls-remote`)。除咗程式碼覆蓋率之外，佢唔會抓取歷史記錄。喺有程式碼覆蓋率嘅情況下，shallow checkout 會被加深（唔包含檔案內容），以找出 pull request 嘅分支點並取得 Tuist 已有嘅 commit，確保唔會喺缺少 parent 嘅情況下上傳任何 commit。

| 變數 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 唔會讀取或上傳任何 Git 歷史記錄。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 只讀取 checkout，唔會聯絡 remote。 |
| `TUIST_GIT_BRANCH=<branch>` | 為執行嘅分支命名，優先於 CI 提供者同 checkout 嘅設定。喺 Tuist 無法識別、且係 checkout commit 而非分支嘅 CI 系統上設定佢，否則呢啲執行會冇分支資訊。 |
