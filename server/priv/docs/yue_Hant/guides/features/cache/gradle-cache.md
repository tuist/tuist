---
{
  "title": "Gradle 構建快取：為 CI 同團隊設置遠端快取",
  "titleTemplate": ":title · Tuist",
  "description": "使用 Tuist 插件同 org.gradle.caching=true 設置 Gradle 遠端構建快取，等 CI 同開發者可以重用任務輸出，而唔係重新執行任務。"
}
---
# Gradle 構建快取 {#gradle-cache}

Tuist 係一個 Gradle 遠端構建快取：佢嘅 Gradle 插件連接 [Gradle 內置嘅構建快取](https://docs.gradle.org/current/userguide/build_cache.html) 到共享伺服器，等 CI 同每部開發者機器都可以重用任務輸出，而唔係重新執行任務。當任務嘅輸出已經快取咗，Gradle 會跳過執行並從 Tuist 提取結果，為團隊同 CI 環境節省構建時間。想了解 Tuist 為 Gradle 構建增加嘅其他功能，例如構建洞察同測試洞察，請參閱 [Gradle 配合 Tuist](https://tuist.dev/build-systems/gradle)；如果你將佢同 Develocity 比較，請參閱 [Develocity vs Tuist](https://tuist.dev/compare/develocity)。想了解 Gradle 嘅本地同遠端構建快取同 up-to-date 檢查同配置快取有咩分別，請參閱 <.localized_link href="/references/concepts/build-cache#gradle">咩係構建快取？</.localized_link>。想了解快取消除咗慢構建嘅邊部分，同埋項目中首先要修復嘅問題，請參閱 [慢構建](https://tuist.dev/solutions/slow-builds).

安裝 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 插件</.localized_link> 後，你仲需要喺你嘅 `gradle.properties` 檔案中啟用 Gradle 嘅構建快取：

```properties
org.gradle.caching=true
```

如果冇啟用，Gradle 就唔會啟動佢嘅構建快取子系統——即使配置咗遠端快取——所有任務都會執行而唔會命中或填充快取。啟用後，Gradle 會使用 Tuist 作為遠端構建快取，喺快取命中時下載快取嘅任務輸出，並喺任務執行後上傳佢哋。

## 快取上傳策略 {#cache-upload-policy}

預設情況下，插件會同時下載同上傳構建產物到遠端快取。你可以使用 `push` 選項嚟控制上傳，該選項位於 `buildCache` 區塊中：

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

一個常見嘅模式係只從 CI 推送構建產物，因為 CI 嘅構建係可重現嘅，同時保持本地環境為唯讀：

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

透過呢個設置，本地構建可以受益於快取嘅構建產物而唔使上傳，而 CI 構建則為團隊其他成員填充快取。

## 持續整合 {#continuous-integration}

對於 CI 環境，請使用<.localized_link href="/guides/server/authentication#continuous-integration">驗證指南</.localized_link>中嘅其中一種方法進行驗證。喺 GitHub Actions 同 CircleCI，以及設有<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>嘅 Bitrise 上，插件會自行交換 CI 提供者嘅 OIDC token，因此喺 GitHub Actions 上只需設定 `permissions: id-token: write` 即可，無需 `TUIST_TOKEN` 密鑰或 Tuist CLI。請參閱<.localized_link href="/guides/install-gradle-plugin#authenticate">為你的團隊和持續整合進行驗證</.localized_link>以了解工作流程範例。
入面嘅其中一種方法進行認證。請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以獲取特定供應商嘅 CI 示例。

### 停用本地構建快取 {#disabling-the-local-build-cache}

Gradle 同時維護本地同遠端構建快取。本地構建快取將任務輸出儲存喺磁碟嘅 `~/.gradle/caches/build-cache-1`.

目錄下。當 Tuist 配置為遠端構建快取時，建議喺 CI 上停用本地構建快取。呢樣可以避免喺 CI runner 上儲存冗餘嘅構建產物，並確保構建始終為團隊其他成員以新條目填充遠端快取。

喺你嘅 `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

中停用 Gradle 嘅本地構建快取。

## 咁樣可以保持本地構建快取可用於本地開發，同時喺 CI 上停用佢，由 Tuist 嘅遠端快取處理構建產物共享。 {#configuration-reference}

配置參考 `buildCache` 區塊支援：

| 區塊支援： | 選項 | 類型 | 描述 |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | 是否啟用遠端建置快取。 |
| `push` | `Boolean` | `true` | 是否將任務輸出上傳至遠端快取。 |
| `allowInsecureProtocol` | `Boolean` | `false` | 是否允許不安全的 HTTP 連線。 |
