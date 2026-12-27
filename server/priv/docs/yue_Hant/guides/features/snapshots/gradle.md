---
{
  "title": "Gradle",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Gradle 插件，為每個 Compose 預覽建立快照，或上傳 Paparazzi 同 Roborazzi 錄製嘅內容。"
}
---
# Gradle 快照 {#gradle-snapshots}

> [!IMPORTANT]
> **前提**
>
> - 你的帳戶已啟用快照功能。目前此功能僅限邀請使用： [聯絡我們](mailto:contact@tuist.dev) 或喺 [Discord 社群](https://discord.gg/VDX5Tq8x99) 索取存取權限。
> - 使用 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 插件</.localized_link>.
> - [Paparazzi](https://github.com/cashapp/paparazzi) 或 [Roborazzi](https://github.com/takahirom/roborazzi) 喺你要擷取快照嘅模組中。

Tuist Gradle 插件會上傳 Paparazzi 同 Roborazzi 錄製嘅圖片，然後 Tuist 會將佢哋同 <.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link> 進行比較。喺套用 Paparazzi 嘅模組中，插件亦會產生一個測試嚟渲染每個 Compose `@Preview`，等你唔使手動編寫快照測試。

## 設定 {#set-up}

喺你嘅 `settings.gradle.kts` 中啟用快照:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## 執行 {#run}

喺 CI 中，`./gradlew test` 會渲染預覽並上傳，如果預覽有變更且無人批准，建置就會失敗。本機執行唔會上傳任何內容，因為會上傳未提交嘅變更。喺 CI 中傳入 `-Ptuist.snapshots=false` 可以關閉上傳功能。

Paparazzi 同 Roborazzi 嘅錄製任務（例如 `recordPaparazziDebug`）喺啟用快照時總係會上傳。

## 選項 {#options}

`snapshots` 區塊接受以下選項：

- `enabled`：是否上傳快照。預設為 `false`.
- `set`：建置喺哪個集合中進行比較。預設為 Gradle 專案嘅路徑。
- `directory`：包含要上傳圖片嘅目錄，相對於 Gradle 專案。預設為產生嘅預覽測試或快照庫寫入嘅位置。
- `failOnChanges`：當有未經批准嘅變更時，建置是否失敗。預設為 `true`.
- `diffThreshold`：圖片被視為變更前，允許差異嘅像素比例（0 到 1 之間）。預設為 `0`.
- `previews { generateTests }`：是否產生 Compose 預覽測試。預設為 `true`.
- `previews { packageTrees }`：掃描預覽嘅套件。預設為 Android namespace。
- `previews { includePrivatePreviews }`：是否同時渲染 private `@Preview` 函數。預設為 `false`.
- `previews { theme }`：渲染 Android 主題預覽嘅主題。預設為 Paparazzi 嘅主題。
