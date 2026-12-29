---
{
  "title": "Gradle 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "使用 Tuist Previews 建置並分享來自 Gradle 專案的 Android 應用程式與原生命令列工具。"
}
---
# Gradle 預覽

直接從 Gradle 建置並分享 Android 應用程式與原生命令列工具。請先閱讀 <.localized_link href="/guides/get-started/gradle-project">Gradle 專案指南</.localized_link> 以連線專案並進行驗證。

## Android 應用程式

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist` 設定外掛會為 Android Gradle Plugin (8.8.2 或更新版本) 的每個應用程式變體註冊一個 `tuistShare<Variant>` 任務。請將 `app` 和 `Debug` 替換為你的應用程式模組與變體，例如產品風味可使用 `:app:tuistShareDemoDebug`。該任務會在發布前透過 Gradle 宣告的構件相依性來建置 APK。當建置輸出已是最新狀態或從建置快取還原時，此任務同樣適用。

僅支援單一、已簽章的通用應用程式 APK。Android 的 debug 變體通常使用 debug 簽章金鑰；release 變體則需要你自己的簽章設定。該任務會在驗證或上傳前驗證 APK 簽章。未簽章、無效、插樁以及分割 APK 將被拒絕。函式庫模組、測試 APK 和 Android App Bundle (`.aab`) 不是發布目標。

## 原生命令列工具

使用 Gradle `cpp-application` 或 `swift-application` 外掛的專案，會為每個原生二進位檔獲得一個分享任務：

```bash
./gradlew :app:tuistShareMainDebug
```

該任務會建置並封裝已安裝的發布套件，包含其啟動器與執行時函式庫。請使用 `tuistShareMainRelease` 來處理 release 二進位檔。針對多台機器的專案會為每個二進位檔提供一個任務；請執行 `./gradlew :app:tasks --all` 來查詢它們的名稱。

支援 arm64 或 x86_64 的原生 macOS 與 Linux 執行檔。請在目標平台上使用 Gradle 外掛所需的工具鏈進行建置。此整合不支援 JVM 應用程式及其產生的啟動器指令碼。

## 發布行為

分享任務會使用外掛現有的 Tuist 憑證進行發布，而不會呼叫 Tuist CLI。一般的 `assemble`, `build` 與測試任務永遠不會發布預覽。

分享後，開啟 **預覽** 頁面以複製連結。重複分享相同建置與軌道會重複使用其發布內容，包含在建置快取命中後。失敗或未經確認的上傳會導致分享任務失敗，且不會被回報為成功的預覽。

## CI 與軌道

設定 <.localized_link href="/guides/integrations/continuous-integration">CI 驗證</.localized_link> ，使用與外掛其他驗證功能相同的憑證，然後明確要求發布：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

以相同方式將 `--track nightly` 新增至原生分享任務。任務會使用已設定的 Tuist 專案、伺服器 URL 和代理伺服器設定。預覽發布始終需要驗證。這些任務不會附加 Git 修訂中繼資料、版本資訊和自動拉取請求評論。

在託管的 Tuist 上，構件發布會在 30 天後過期。自行託管的執行個體使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；若未設定，則會停用此系列的過期機制。過期的發布無法透過重複相同的意圖來恢復。

## 分享現有的 APK

對於在此工作流程外建置的 APK，或是想在舊版上傳流程中包含版本資訊，CLI 仍然可用：

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 以瞭解如何執行已發布的建置、存取權限、軌道以及 README 徽章。

<!-- @snippet: ./_tuist-share -->
