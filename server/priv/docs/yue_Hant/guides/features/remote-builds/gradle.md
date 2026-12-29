---
{
  "title": "Gradle",
  "titleTemplate": ":title · 遠端建構 · 功能 · 指南 · Tuist",
  "description": "使用 tuist gradle --remote 喺 Tuist 嘅 Linux runner 上執行 Android 專案嘅 Gradle 任務，並取得 APK 作為 Preview。"
}
---
# Gradle 遠端建置 {#gradle-remote-builds}

`tuist gradle <tasks> --remote` 會喺你帳戶其中一個配備 Android SDK 嘅 Tuist Linux runner 上，用你傳入嘅任務執行專案嘅 Gradle wrapper。佢會原封不動咁發送你嘅 checkout，包括未 commit 嘅改動，所以唔需要先 push。指令會將 Gradle 嘅輸出串流到你嘅終端機。當建置產生 APK 時，佢會將 APK 分享為私密 Preview，你可以安裝喺 Android 手機上。

## 必要條件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 帳戶上至少有一個 Linux runner profile。
- 已連接至 GitHub 儲存庫嘅 Tuist 專案。佢嘅完整 handle 會從 `tuist.toml` 入面嘅 `project` 讀取。.
- 喺 Linux 或 macOS 上，包含 Gradle wrapper (`gradlew`) 嘅儲存庫 Git checkout。
- 帳戶管理員，或者擁有 `account:remote_builds:write` 或 `account:runners:write` 權限範圍並可以存取專案嘅帳戶 token。已連接嘅 Amp workspace 同 Claude Code 環境中嘅 <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> 會自動擁有。

## 快速入門 {#quick-start}

喺包含 Gradle wrapper 嘅目錄或其子目錄中，傳入要執行嘅任務：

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

每個引數都會按你輸入嘅方式傳畀 wrapper，所以測試同其他任務嘅執行方式一樣：

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

必須加上 `--remote`：執行 `./gradlew` 進行本機建置。當作業失敗時，指令會以非零狀態結束，而 Gradle 輸出中嘅路徑會指向你嘅本機 checkout。

## Runner 上嘅執行內容 {#what-runs}

1. **Checkout。** 作業會 checkout 你目前 checkout 所在嘅 commit，並套用你未 commit 嘅改動，包括未追蹤嘅檔案。Runner 永遠唔會 clone 儲存庫。
2. **快取。** 作業會掛載你嘅 CI 儲存喺 `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">快取磁區</.localized_link> 中嘅 Gradle 快取同 wrapper 分發版，加上 [你列出嘅快取](#configuration)。佢會讀取呢啲快取但唔會儲存。當專案套用 <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 插件</.localized_link> 時，Gradle 亦會讀取佢嘅遠端建置快取。
3. **JDK。** 佢會安裝 Temurin JDK 17 或你鎖定嘅版本，除非 runner image 已內建 JDK 且你未鎖定任何版本。Tuist 會固定每個版本嘅確切發行版，並喺解壓前核對 checksum。
4. **設定。** 佢會執行你嘅 prepare 腳本（如果有嘅話）。
5. **建置。** 佢會喺最接近你執行指令嘅 wrapper 目錄中，用你嘅引數執行 `./gradlew`。配合 Tuist Gradle 插件，建置同佢嘅測試會顯示喺 <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link> 同 <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>.
6. **Preview。** 當建置剛好產生一個已簽名嘅 APK（例如 `app-debug.apk`）時，佢會將該 APK 分享為唔會發送通知嘅私密 Preview。測試同未簽名嘅 APK 唔計算在內。如果產生咗多個（例如每個 flavor 一個），請建置單一個 variant 嚟獲取 Preview。

作業最多可以執行 60 分鐘。Android App Bundles (`.aab`) 唔會被分享，而且暫時未有雲端 Android 裝置可以執行 Preview。

## 設定 {#configuration}

遠端 Gradle 建置無需設定即可運作。儲存庫根目錄嘅 `tuist.toml` 可以選擇 runner profile 同 JDK、準備 runner 以及掛載更多 CI 快取：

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
| `[remote.linux] profile` | 用於建置嘅 Linux runner profile |
| `[remote.linux] java` | Temurin JDK 主版本：`"8"`, `"11"` 或 `"16"` 至 `"27"`。若 runner image 無 JDK，預設為 `"17"` |
| `[remote.linux] prepare` | 相對於儲存庫根目錄，喺 Gradle 之前執行嘅腳本 |
| `[[remote.linux.caches]]` | 要掛載嘅 CI 快取，如同 <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode 遠端建置</.localized_link> |

如果冇指定 `profile`，build 會喺帳戶首個按名稱排序、使用 Tuist 映像檔（內含 Android SDK）嘅 Linux 設定檔上執行。`prepare` 預設為 `[sandbox.linux] boot`。專案遠端 build 可能用到嘅<.localized_link href="/guides/features/remote-builds#secrets">帳戶機密</.localized_link>會以環境變數形式提供，例如用嚟讀取私有 Maven 儲存庫。

## 指令參考 {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| 選項 | 說明 |
| --- | --- |
| `--remote` | 喺 Tuist runner 上構建。必填。 |
| `--detach` | 將工作排入佇列並返回，不跟蹤進度。 |
| `--no-preview` | 唔好將 APK 分享為 Preview。 |
| `--path` | 包含 `tuist.toml` 同 wrapper 嘅目錄。預設為目前目錄。 |
