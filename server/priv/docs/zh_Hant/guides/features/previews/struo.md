---
{
  "title": "Struo 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "透過 Struo 的原生 Tuist 提供者發布 Android、Apple 模擬器及 macOS 應用程式預覽。"
}
---
# Struo 預覽 {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) 可以將應用程式構件發布至 Tuist，讓團隊成員無需在本機重新建置即可嘗試建置。請使用 [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更新版本，以及具備構件接收器的 Tuist 伺服器。

## 設定目的地

完成<.localized_link href="/guides/get-started/struo-project">Struo 入門</.localized_link>後，請在工作區的 `struo.star` 中加入 artifact 綁定。若已設定快取，請重複使用該 provider，並將 `artifacts` 加入現有的 `use_infrastructure` 呼叫中，因為 Struo 僅接受一個：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

接收器會保留完整集合、成員資訊清單與負載，包括未知的介面。支援的原生介面會使用專案的預設可見性、存取權和發布設定，非同步投影至預覽中。一般構件內容保持私密，即使在公開專案中也是如此。收據確認構件已儲存，而非預覽處理已完成；其 URL 會開啟專案的預覽清單。

## 符合資格的應用程式

Apple 投影接受在 macOS 上匯出的 ad-hoc 簽章 macOS 及模擬器應用程式之 `dev.struo.apple-install.v2` 中繼資料。實體裝置應用程式不符合資格。Android 投影接受具有已驗證簽章的 `dev.struo.android-install.v1` 中繼資料。Struo 僅核准針對偵錯簽章且非檢測 APK 的自動發布。未知的介面仍可作為構件下載，而不會建立預覽。即使負載是儲存在內容摘要下，Android 安裝連結仍會保留 `.apk` 檔名。

## 在建置後選擇加入發布

在同一個 `use_infrastructure` 呼叫中列出應用程式：

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

所有要求的建置都必須成功。自動發布還需要生產者對整個閉包的核准，以及針對此機器、工作區、精確端點、目標和穩定 Tuist 專案目的地的本機授權。如果沒有政策或授權，就不會有構件發布的網路要求。一般的 Struo 建置不會有隱含的發布副作用。

重播相同的保留發布可驗證遠端收據並避免再次上傳。這與 `tuist share` 的重複建置行為不同。.

## 保留期限

在託管的 Tuist 上，構件發布會在 30 天後過期。自行託管的執行個體使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；若未設定，則會停用此系列的過期機制。過期的記錄會保留為墓碑，且無法透過重播相同意圖來重新啟用。現有的 `tuist share` 簽章、可見性和發布工作流程保持不變。

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> ，以了解執行已發布建置、存取權、軌道和 README 徽章。

## Apple 預覽

如需符合資格的 Apple 模擬器和 macOS 預覽，請參閱 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 配套應用程式說明</.localized_link>。實體裝置應用程式仍不符合 Struo 發布的資格。
