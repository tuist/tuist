---
{
  "title": "Gradle 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "使用 Tuist Previews 建置並分享來自 Gradle 專案嘅 Android 應用程式同原生命令列工具。"
}
---
# Gradle 預覽

直接從 Gradle 建置並分享 Android 應用程式同原生命令列工具。由 <.localized_link href="/guides/get-started/gradle-project">Gradle 專案指南</.localized_link> 連接專案並進行驗證。

## Android 應用程式

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist` 設定外掛程式會為 Android Gradle 外掛程式 (8.8.2 或之後版本) 嘅每個應用程式變體註冊 `tuistShare<Variant>` 任務。請將 `app` 同 `Debug` 替換為你嘅應用程式模組同變體，例如產品風味可使用 `:app:tuistShareDemoDebug`。呢個任務會透過 Gradle 宣告嘅 artifact 依賴關係嚟建置 APK，然後先進行發佈。即使建置輸出已經係最新狀態或從建置快取還原，佢都一樣運作。

只支援單一、已簽署、通用嘅應用程式 APK。Android 嘅 debug 變體通常使用 debug 簽署金鑰；release 變體則需要你自己嘅簽署設定。任務會喺驗證或上傳前驗證 APK 簽署。未簽署、無效、instrumentation 同 split APK 都會被拒絕。函式庫模組、測試 APK 同 Android App Bundles (`.aab`) 唔係發佈目標。

## 原生命令列工具

使用 Gradle `cpp-application` 或 `swift-application` 外掛程式嘅專案，會為每個原生二進制檔案獲得一個分享任務：

```bash
./gradlew :app:tuistShareMainDebug
```

呢個任務會建置並封裝已安裝嘅發行版，包括佢嘅啟動器同執行時函式庫。Release 二進制檔案請使用 `tuistShareMainRelease`。針對多部機器嘅專案會為每個二進制檔案設定一個任務；執行 `./gradlew :app:tasks --all` 就可以搵到佢哋嘅名稱。

支援 arm64 或 x86_64 嘅原生 macOS 同 Linux 可執行檔。請喺目標平台上使用你嘅 Gradle 外掛程式所需嘅工具鏈進行建置。呢個整合唔支援 JVM 應用程式同佢哋生成嘅啟動器腳本。

## 發佈行為

分享任務會使用外掛程式現有嘅 Tuist 憑證進行發佈，而唔會呼叫 Tuist CLI。一般嘅 `assemble`, `build` 同測試任務永遠唔會發佈預覽。

分享後，開啟 **預覽** 你嘅專案嚟複製連結。重複分享同一個建置同 track 會重用其發佈，包括喺建置快取命中之後。上傳失敗或未確認會導致分享任務失敗；佢哋唔會被視為成功嘅預覽。

## CI 同 tracks

設定 <.localized_link href="/guides/integrations/continuous-integration">CI 驗證</.localized_link> 使用同外掛程式其他驗證功能相同嘅憑證，然後明確要求發佈：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

以同樣方式將 `--track nightly` 加入原生分享任務。任務會使用已設定嘅 Tuist 專案、伺服器 URL 同 proxy 設定。預覽發佈永遠需要驗證。呢啲任務唔會附加 Git 修訂中繼資料、發佈說明同自動 pull-request 留言。

喺託管嘅 Tuist 上，artifact 發佈會喺 30 天後過期。自行託管嘅實例使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；保持未設定狀態會停用呢個系列嘅過期機制。已過期嘅發佈唔可以透過重複相同操作嚟恢復。

## 分享現有 APK

對於喺呢个工作流程之外建置嘅 APK，或者想喺傳統上傳流程中包含發佈說明，CLI 仍然可用：

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 了解如何執行已發佈嘅建置、存取權限、tracks 同 README badges。

<!-- @snippet: ./_tuist-share -->
