---
{
  "title": "Bazel 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "從 Bazel 發佈 Android 應用程式、Apple 應用程式同命令行工具作為預覽。"
}
---
# Bazel 預覽

從你現有嘅 Bazel target 發佈 Android APK、Apple 模擬器同 macOS 應用程式，以及命令行工具。為每個想分享嘅輸出新增一個 preview target；日常 build 保持不變。

## 設定

新增 [Tuist repository 嘅 `rules_tuist`](https://github.com/tuist/tuist/tree/main/bazel) 到 `MODULE.bazel`，並固定你想用嘅 commit：

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

保留你現有嘅應用程式 target、原生 SDK 同簽名設定。Bazel 會提供發佈工具。

直接從 Bazel 登入：

```bash
bazel run @rules_tuist//:login
```

呢個會同 Tuist CLI 同 Gradle plugin 共享憑證；如果你已經登入，直接用現有嘅登入狀態都得。喺 CI 環境，請使用 `TUIST_TOKEN`，或者透過 Tuist 嘅 <.localized_link href="/guides/integrations/continuous-integration">OIDC 認證</.localized_link> 嚟執行 login target。千祈唔好將憑證寫入 BUILD 檔案或 rule 屬性入面。傳入 `-- --url https://tuist.example.com` 嚟登入 self-hosted 實例。

喺你嘅 `BUILD.bazel` 入面只載入你需要嘅 adapter:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

對於 Apple 應用程式：

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

對於 `cc_binary` 等可執行 target:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

可執行預覽包含 target 宣告嘅執行時檔案。喺你工具嘅 Bazel target 入面宣告佢需要嘅 library 同資源，並使用喺 build 目錄外都有效嘅路徑。

## Build 同發佈

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

將應用程式同模擬器平台 label 替換成你自己嘅。傳遞 `--url` 指定 self-hosted Tuist origin，並傳遞 `--revision` 關聯 Git commit。

傳遞 `--publish --project account/project` 嚟分享成功嘅 build。如果冇 `--publish`，或者用 `--no-publish`，就唔會上傳任何嘢，亦唔需要登入。一般嘅 `bazel build` 永遠唔會發佈，包括快取命中時。`tuist bazel setup` 會啟用快取同 insights，而唔係發佈。

## 支援嘅輸出

- **Android：** 已簽名嘅應用程式 APK，包括 debug build。安裝 Android SDK build-tools 同命令行工具，並設定 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT`。唔支援 Test APK 同 Android App Bundle。
- **Apple：** ad-hoc 簽名嘅模擬器同 macOS 應用程式，喺 macOS 上建構同驗證。唔支援實體裝置 build、framework、extension 同測試。請使用 archive 輸出，而唔係實驗性嘅 tree archive。
- **命令行工具：** 適用於 arm64 或 x86_64 嘅 macOS 或 Linux 可執行檔，包括 universal macOS binary。腳本需要 shebang 同接收者系統上嘅 interpreter。喺你嘅 target 宣告執行時依賴；Tuist 唔會安裝缺失嘅 library 或語言執行環境。

## 快取重放、失敗同保留

重複同樣嘅發佈會重用現有預覽而唔會再次上傳，即使 Bazel 從快取恢復 build 都係咁。更改輸出、track 或 revision 會建立新發佈。上傳失敗會導致指令失敗；你可以重新執行嚟檢查發佈係咪已經完成，然後再試。

指令會連結到你專案嘅預覽，處理可能需要少少時間。預覽使用專案嘅預設可見性。

喺 hosted Tuist 上，artefact 發佈會喺 30 日後過期。Self-hosted 實例使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；留空唔設會停用呢個系列嘅過期機制。過期嘅發佈記錄唔可以透過重放同樣嘅意圖嚟恢復。

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 了解如何執行已發佈嘅 build、存取權限、track 同 README badge。

## Apple 預覽

關於 Apple 模擬器同 macOS 預覽，請參閱 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS companion app 說明</.localized_link>。呢啲唔會改變 Bazel 嘅應用程式資格或簽名要求。

## 相關工作流 {#publish-from-once}

現有嘅 Struo 整合有獨立嘅 <.localized_link href="/guides/features/previews/struo">artefact 發佈指南</.localized_link>. 兩種工作流程都將發佈與快取圖執行分開。
