---
{
  "title": "Struo Previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "透過 Struo 嘅原生 Tuist provider 發佈 Android、Apple 模擬器同 macOS 應用程式預覽。"
}
---
# Struo Previews {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) 可以將應用程式 artifact 發佈到 Tuist，等團隊成員唔使喺本機重新 build 都可以試用。使用 [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更新版本，以及配備 artifact receiver 嘅 Tuist server。

## 設定 destination

完成<.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>，然後喺 workspace 嘅 `struo.star` 加入 artifact binding。如果 provider 已設定快取，請重用該 provider，並喺現有嘅 `use_infrastructure` 呼叫中加入 `artifacts`，因為 Struo 只接受一個：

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

Receiver 會保留完整嘅集合、成員 manifest 同 payload，包括未知嘅 interface。支援嘅原生 interface 會根據專案預設嘅 visibility、access 同 distribution，非同步投影到 previews。一般 artifact 內容會保持私密，即使喺公開專案都係咁。收據確認嘅係 artifact 已儲存，而唔係 preview 處理完成；佢嘅 URL 會開啟專案嘅 previews 清單。

## 符合資格嘅應用程式

Apple 投影接受喺 macOS 匯出嘅 ad-hoc 簽名 macOS 同模擬器應用程式嘅 `dev.struo.apple-install.v2` metadata。實體裝置應用程式唔符合資格。Android 投影接受帶有已驗證簽名嘅 `dev.struo.android-install.v1` metadata。Struo 只會批准 debug 簽名、非 instrumentation APK 嘅自動發佈。未知 interface 仍然可以作為 artifact 下載，而唔會建立 previews。Android 安裝連結會保留 `.apk` 檔名，即使 payload 係儲存喺內容 digest 之下。

## Build 後選擇發佈

喺同一個 `use_infrastructure` 呼叫中列出應用程式：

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

所有要求嘅 build 都必須成功。自動發佈亦需要 producer 批准整個 closure，以及對呢部機器、workspace、確切 endpoint、target 同穩定 Tuist 專案 destination 嘅本機授權。如果冇政策或授權，就唔會有 artifact 發佈嘅網絡請求。一般 Struo build 唔會有任何隱式發佈嘅副作用。

重放相同嘅保留發佈會驗證遠端收據並避免再次上傳。呢個同 `tuist share` 嘅重複 build 行為唔同.

## 保留期限

喺 hosted Tuist 上，artifact 發佈會喺 30 日後過期。Self-hosted 實例使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；留空唔設就會停用呢個系列嘅過期機制。過期記錄會保留為 tombstone，唔可以透過重放相同意圖嚟重新啟用。現有嘅 `tuist share` 簽名、visibility 同 distribution 工作流程保持不變。

請睇 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 了解如何執行已發佈嘅 build、存取權限、tracks 同 README badges。

## Apple 預覽

如需符合資格嘅 Apple 模擬器同 macOS 預覽，請參閱 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 配套應用程式說明</.localized_link>。實體裝置應用程式仍然唔符合 Struo 發佈資格。
