---
{
  "title": "Bazel 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "從 Bazel 發布 Android 應用程式、Apple 應用程式和命令列工具作為預覽。"
}
---
# Bazel 預覽

從現有的 Bazel 目標發布 Android APK、Apple 模擬器和 macOS 應用程式以及命令列工具。為每個要分享的輸出新增預覽目標；您的一般建置保持不變。

## 設定

新增 [Tuist 儲存庫中的 `rules_tuist`](https://github.com/tuist/tuist/tree/main/bazel) 至 `MODULE.bazel`，並鎖定您要使用的 commit：

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

保留現有的應用程式目標、原生 SDK 和簽署設定。Bazel 會提供發布工具。

直接從 Bazel 登入：

```bash
bazel run @rules_tuist//:login
```

這與 Tuist CLI 和 Gradle 外掛程式共用憑證；現有的登入狀態同樣有效。在 CI 環境中，請使用 `TUIST_TOKEN` 或透過 Tuist 的 <.localized_link href="/guides/integrations/continuous-integration">OIDC 驗證</.localized_link> 執行登入目標。切勿將憑證放入 BUILD 檔案或規則屬性中。傳入 `-- --url https://tuist.example.com` 以登入自行託管的執行個體。

在 `BUILD.bazel` 中僅載入您需要的配接器:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

針對 Apple 應用程式：

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

針對 `cc_binary` 等可執行目標:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

可執行預覽包含目標宣告的執行階段檔案。在 Bazel 目標中宣告您的工具所需的程式庫和資源，並使用在建置目錄外也可運作的路徑。

## 建置與發布

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

將應用程式和模擬器平台標籤替換為您自己的。傳遞 `--url` 以指定自行託管的 Tuist 來源，並傳遞 `--revision` 以關聯 Git commit。

傳遞 `--publish --project account/project` 以分享成功的建置。若沒有 `--publish`，或使用 `--no-publish`，則不會上傳任何內容，也不需要登入。一般的 `bazel build` 永遠不會發布，包括快取命中時。`tuist bazel setup` 會啟用快取和見解，而非發布。

## 支援的輸出

- **Android：** 已簽署的應用程式 APK，包括偵錯建置。請安裝 Android SDK build-tools 和命令列工具，並設定 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT`。不支援測試 APK 和 Android App Bundle。
- **Apple：** 臨時簽署的模擬器和 macOS 應用程式，在 macOS 上建置並驗證。不支援實體裝置建置、框架、擴充功能和測試。請使用封存輸出，而非實驗性的樹狀封存。
- **命令列工具：** 適用於 arm64 或 x86_64 的 macOS 或 Linux 可執行檔，包括通用 macOS 二進位檔。指令碼需要 shebang 和接收者系統上的直譯器。在目標中宣告執行階段相依性；Tuist 不會安裝缺少的程式庫或語言執行階段。

## 快取重播、失敗與保留

重複相同的發布會重複使用現有的預覽，而不會再次上傳，即使 Bazel 從快取還原建置亦然。變更輸出、軌道或修訂版會建立新的發布。上傳失敗會導致命令失敗；您可以重新執行它以檢查發布是否在再次嘗試前完成。

該命令會連結到您專案的預覽，處理可能需要一些時間。預覽使用專案的預設可見性。

在託管的 Tuist 上，成品發布會在 30 天後過期。自行託管的執行個體使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；若未設定，則會停用此系列的過期機制。過期的發布記錄無法透過重播相同的意圖來恢復。

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 以瞭解如何執行已發布的建置、存取權、軌道和 README 徽章。

## Apple 預覽

如需 Apple 模擬器和 macOS 預覽，請參閱 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 輔助應用程式說明</.localized_link>。這些不會變更 Bazel 的應用程式資格或簽署要求。

## 相關工作流程 {#publish-from-once}

現有的 Struo 整合具有獨立的 <.localized_link href="/guides/features/previews/struo">成品發布指南</.localized_link>. 這兩種工作流程都將發布與快取圖執行分開。
