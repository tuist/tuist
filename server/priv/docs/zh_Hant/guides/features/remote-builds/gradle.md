---
{
  "title": "Gradle",
  "titleTemplate": ":title · 遠端建置 · 功能 · 指南 · Tuist",
  "description": "使用 tuist gradle --remote 在 Tuist 的 Linux 執行器上執行 Android 專案的 Gradle 任務，並將 APK 作為 Preview 返回。"
}
---
# Gradle 遠端建置 {#gradle-remote-builds}

`tuist gradle <tasks> --remote` 會在你的其中一個 Tuist Linux 執行器上，使用你傳入的任務來執行專案的 Gradle wrapper，這些執行器已內建 Android SDK。它會原封不動地傳送你的 checkout，包含未提交的變更，因此無需事先推送任何內容。該命令會將 Gradle 的輸出串流至你的終端機。當建置產生 APK 時，它會將 APK 分享為私人 Preview，讓你可以安裝在 Android 手機上。

## 必要條件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>，且帳號中至少有一個 Linux 執行器設定檔。
- 連線至其 GitHub 儲存庫的 Tuist 專案。其完整 handle 會從 `tuist.toml` 中的 `project` 讀取.
- 在 Linux 或 macOS 上，包含 Gradle wrapper (`gradlew`) 的儲存庫 Git checkout。
- 帳號管理員，或具有可存取專案之 `account:remote_builds:write` 或 `account:runners:write` 範圍的帳號權杖。已連線 Amp 工作區和 Claude Code 環境中的 <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> 會具備此權杖。

## 快速入門 {#quick-start}

從包含 Gradle wrapper 的目錄或其下方的任何目錄，傳入要執行的任務：

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

每個引數都會依照你輸入的方式傳遞給 wrapper，因此測試和其他任務的執行方式相同：

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` 為必要選項：請執行 `./gradlew` 以在本機建置。當作業失敗時，命令會以非零狀態結束，且 Gradle 輸出中的路徑會指向你的本機 checkout。

## 執行器上執行的內容 {#what-runs}

1. **Checkout。** 作業會 checkout 你的 checkout 所在的 commit，並套用你的未提交變更，包含未追蹤的檔案。執行器永遠不會複製儲存庫。
2. **快取。** 作業會掛接你的 CI 保留在 `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link> 中的 Gradle 快取和 wrapper 散發套件，以及 [你列出的項目](#configuration)。它會讀取這些項目且從不儲存它們。當專案套用 <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 外掛程式</.localized_link> 時，Gradle 也會讀取其遠端建置快取。
3. **JDK。** 它會安裝 Temurin JDK 17 或你鎖定的版本，除非 runner 映像檔已內建 JDK 且你未鎖定任何版本。Tuist 會固定每個版本的确切發布版，並在解壓縮前驗證其檢查碼。
4. **設定。** 它會執行你的準備指令碼（如果有的話）。
5. **建置。** 它會在你執行命令的位置最接近的 wrapper 目錄中，使用你的引數執行 `./gradlew`。使用 Tuist Gradle 外掛程式時，建置及其測試會顯示在 <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> 和 <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link> 中.
6. **Preview。** 當建置恰好寫入一個已簽章的 APK（例如 `app-debug.apk`）時，它會將 APK 分享為不會傳送通知的私人 Preview。測試和未簽章的 APK 不計算在內。當它寫入多個 APK（例如每個 flavor 一個）時，請建置一個 variant 以取得 Preview。

作業最多可執行 60 分鐘。Android App Bundles (`.aab`) 不會被分享，且目前尚無雲端 Android 裝置執行 Preview。

## 設定 {#configuration}

遠端 Gradle 建置無需設定即可運作。儲存庫根目錄的 `tuist.toml` 可以選擇執行器設定檔和 JDK、準備執行器並掛接更多 CI 快取：

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| 鍵 | 說明 |
| --- | --- |
| `[remote.linux] profile` | 要用於建置的 Linux 執行器設定檔 |
| `[remote.linux] java` | Temurin JDK 主要版本：`"8"`, `"11"` 或 `"16"` 至 `"27"`。當 runner 映像檔沒有 JDK 時，預設為 `"17"` |
| `[remote.linux] prepare` | 相對於儲存庫根目錄的指令碼，在 Gradle 之前執行 |
| `[[remote.linux.caches]]` | 要掛接的 CI 快取，如 <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode 遠端建置</.localized_link> 中所述 |

若未指定 `profile`，建置作業會依名稱選擇帳戶中第一個使用 Tuist 映像檔（內含 Android SDK）的 Linux 設定檔來執行。`prepare` 預設為 `[sandbox.linux] boot`。專案的遠端建置可能用到的<.localized_link href="/guides/features/remote-builds#secrets">帳戶機密</.localized_link>會以環境變數的形式傳入，例如用於讀取私有 Maven 儲存庫。

## 命令參考 {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| 選項 | 說明 |
| --- | --- |
| `--remote` | 在 Tuist 的 runner 上建置。必填。 |
| `--detach` | 將任務排入佇列並返回，不追蹤其執行進度。 |
| `--no-preview` | 請勿將 APK 分享為 Preview。 |
| `--path` | 包含 `tuist.toml` 與 wrapper 的目錄。預設為目前目錄。 |
