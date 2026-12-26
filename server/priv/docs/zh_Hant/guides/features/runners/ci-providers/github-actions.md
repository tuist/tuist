---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CI 提供者 · Runners · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上執行你的第一個 GitHub Actions 作業：連接 GitHub、將 runs-on 指向 Tuist 設定檔，並在儀表板中檢視。"
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **僅限 GitHub 組織**
>
> Tuist Runners 僅執行由 GitHub 組織擁有的儲存庫中的作業，不支援個人帳戶。

在叢集上執行作業需要進行三項變更：連接 GitHub、將 `runs-on` 指向 Tuist <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>，然後推送。

1. **連接 GitHub。** 確保你的專案已<.localized_link href="/guides/integrations/gitforge/github">連接到你的 GitHub 組織</.localized_link>。Tuist 會接收該組織的 `workflow_job` 事件，並將相符的作業分派至叢集。若未進行此連接，將沒有任何作業會送達你的 Runners。
2. **將 `runs-on` 指向 Tuist 設定檔。** 每個啟用的帳戶一開始都有兩個可立即使用的<.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>: `linux` 和 `macos`。請使用 `tuist-` 前綴來參照它們：

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **使用 Runner 設定檔選取 Xcode**
   >
   > macOS Runner 映像檔包含單一 Xcode 版本，Tuist 會在作業開始前根據設定檔進行選取。如果你從 GitHub 託管的 Runner 遷移，請移除使用 `xcode-select --switch` (或 `xcode-select -s`) 或其他工具與動作來切換 Xcode 版本的步驟。這些步驟通常會參照 GitHub 託管映像檔專屬的 Xcode 安裝，在 Tuist Runners 上可能會失敗。
   >
   > 若要使用其他 Xcode 版本，請<.localized_link href="/guides/features/runners/profiles#creating-a-profile">建立或選擇包含該版本的設定檔</.localized_link>，並更新 `runs-on`，例如 `runs-on: tuist-xcode-26-4`. `xcodebuild`, 接著，`xcrun` 和 `swift` 將使用設定檔選取的 Xcode，無需在工作流程中進行任何額外設定。

3. **推送並監控。** 作業會排入佇列、由 Runner 接收，並串流回 **Runners** 區段，你可以在其中追蹤其日誌、步驟與機器指標。

## 快取磁碟區 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>在作業之間保留 Xcode、模組和 Gradle 快取以及其他目錄。請在 checkout 之後以及使用這些目錄的命令之前新增它們。

授予作業 `id-token: write` 權限，以便其快取磁碟區和已快取的 checkout 在作業開始時立即掛接。若未授予此權限，Runner 會等待 GitHub 回報其正在執行的作業，而 GitHub 延遲回報的作業將會以空的快取啟動。若工作流程已使用 OpenID Connect 登入 Tuist，則已自動授予此權限。

```yaml
permissions:
  contents: read
  id-token: write
```
