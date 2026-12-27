---
{
  "title": "Gradle 建置快取：為 CI 和團隊設定遠端快取",
  "titleTemplate": ":title · Tuist",
  "description": "使用 Tuist 外掛程式和 org.gradle.caching=true 設定 Gradle 遠端建置快取，讓 CI 和開發人員重複使用任務輸出，而非重新執行任務。"
}
---
# Gradle 建置快取 {#gradle-cache}

Tuist 是 Gradle 遠端建置快取：其 Gradle 外掛程式可連線 [Gradle 內建的建置快取](https://docs.gradle.org/current/userguide/build_cache.html) 至共享伺服器，讓 CI 和每台開發人員電腦重複使用任務輸出，而非重新執行任務。當任務輸出已快取時，Gradle 會略過執行並從 Tuist 提取結果，為團隊和 CI 環境節省建置時間。如需了解 Tuist 為 Gradle 建置新增的其他功能（例如建置洞察和測試洞察），請參閱 [搭配 Tuist 使用 Gradle](https://tuist.dev/build-systems/gradle)；若要將其與 Develocity 進行比較，請參閱 [Develocity 與 Tuist 比較](https://tuist.dev/compare/develocity)。如需了解 Gradle 的本地和遠端建置快取與最新狀態檢查及設定快取有何不同，請參閱 <.localized_link href="/references/concepts/build-cache#gradle">什麼是建置快取？</.localized_link>。若要了解快取消除了慢速建置的哪個部分，以及專案中應優先修正的內容，請參閱 [慢速建置](https://tuist.dev/solutions/slow-builds).

安裝 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 外掛程式</.localized_link> 後，您還需要在您的 `gradle.properties` 檔案：

```properties
org.gradle.caching=true
```

若未啟用，Gradle 不會啟動其建置快取子系統（即使已設定遠端快取），且所有任務都會在沒有命中或填充快取的情況下執行。啟用後，Gradle 將使用 Tuist 作為遠端建置快取，在快取命中時下載快取的任務輸出，並在任務執行後上傳它們。

## 快取上傳政策 {#cache-upload-policy}

預設情況下，外掛程式會同時下載和上傳構件至遠端快取。您可以使用 `push` 選項來控制上傳，該選項位於 `buildCache` 區塊中：

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

常見的模式是僅從建置可重現的 CI 推送構件，同時保持本地環境為唯讀：

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

透過此設定，本地建置可受益於快取的構件而無需上傳，同時 CI 建置會為團隊的其他成員填充快取。

## 持續整合 {#continuous-integration}

對於 CI 環境，請使用<.localized_link href="/guides/server/authentication#continuous-integration">認證指南</.localized_link>中的其中一種方法進行認證。在 GitHub Actions 和 CircleCI 上，以及在配置了<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>的 Bitrise 上，外掛程式會自行交換 CI 提供者的 OIDC token，因此在 GitHub Actions 上只需設定 `permissions: id-token: write` 即可，無需 `TUIST_TOKEN` 密鑰或 Tuist CLI。請參閱<.localized_link href="/guides/install-gradle-plugin#authenticate">為你的團隊與持續整合進行認證</.localized_link>以了解範例工作流程。
中的其中一種方法進行驗證。請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以了解特定供應商的 CI 範例。

### 停用本地建置快取 {#disabling-the-local-build-cache}

Gradle 同時維護本地和遠端建置快取。本地建置快取會將任務輸出儲存在磁碟上的 `~/.gradle/caches/build-cache-1`.

當 Tuist 設定為遠端建置快取時，建議在 CI 上停用本地建置快取。這可避免在 CI 執行器上儲存冗餘構件，並確保建置始終為團隊的其他成員以全新項目填充遠端快取。

在您的 `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

中停用 Gradle 的本地建置快取。這可讓本地建置快取繼續用於本地開發，同時在 CI 上停用，由 Tuist 的遠端快取處理構件共享。

## 設定參考 {#configuration-reference}

該 `buildCache` 區塊支援：

| 選項 | 類型 | 預設值 | 描述 |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | 是否啟用遠端建置快取。 |
| `push` | `Boolean` | `true` | 是否將任務輸出上傳至遠端快取。 |
| `allowInsecureProtocol` | `Boolean` | `false` | 是否允許不安全的 HTTP 連線。 |
