---
{
  "title": "Gradle",
  "titleTemplate": ":title · 快照 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist Gradle 外掛程式，為每個 Compose 預覽建立快照，或上傳 Paparazzi 和 Roborazzi 錄製的內容。"
}
---
# Gradle 快照 {#gradle-snapshots}

> [!IMPORTANT]
> **必要條件**
>
> - 為你的帳號啟用快照。目前僅限邀請使用： [聯絡我們](mailto:contact@tuist.dev) 或在 [Discord 社群](https://discord.gg/VDX5Tq8x99) 中請求存取權限。
> - <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 外掛程式</.localized_link>、.
> - [Paparazzi](https://github.com/cashapp/paparazzi) 或 [Roborazzi](https://github.com/takahirom/roborazzi) ，安裝於你建立快照的模組中。

Tuist Gradle 外掛程式會上傳 Paparazzi 和 Roborazzi 錄製的圖片，Tuist 會將其與<.localized_link href="/guides/features/snapshots#how-it-works">基準</.localized_link>進行比較。在套用 Paparazzi 的模組中，外掛程式也會產生測試來算繪每個 Compose `@Preview`，因此你無需手動編寫快照測試。

## 設定 {#set-up}

在你的 `settings.gradle.kts` 中啟用快照:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## 執行 {#run}

在 CI 中，`./gradlew test` 會算繪預覽並上傳，若預覽發生變更且無人核准，建置將會失敗。本機執行不會上傳任何內容，因為這會上傳未提交的變更。在 CI 中傳入 `-Ptuist.snapshots=false` 即可關閉上傳功能。

Paparazzi 和 Roborazzi 的錄製任務（例如 `recordPaparazziDebug`）在啟用快照時一律會進行上傳。

## 選項 {#options}

`snapshots` 區塊接受以下選項：

- `enabled`：是否上傳快照。預設為 `false`.
- `set`：用於比較建置的集合。預設為 Gradle 專案的路徑。
- `directory`：包含要上傳圖片的目錄，相對於 Gradle 專案。預設為產生的預覽測試或快照庫寫入的位置。
- `failOnChanges`：若發生無人核准的變更，建置是否失敗。預設為 `true`.
- `diffThreshold`：圖片被視為變更前，允許相異的像素比例，範圍從 0 到 1。預設為 `0`.
- `previews { generateTests }`：是否產生 Compose 預覽測試。預設為 `true`.
- `previews { packageTrees }`：掃描預覽的套件。預設為 Android 命名空間。
- `previews { includePrivatePreviews }`：是否也算繪私人的 `@Preview` 函式。預設為 `false`.
- `previews { theme }`：算繪 Android 主題預覽所用的佈景主題。預設為 Paparazzi 的佈景主題。
