---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CI providers · Runners · Features · Guides · Tuist",
  "description": "喺 Tuist Runners 執行你第一個 GitHub Actions job：連接 GitHub，將 runs-on 指向 Tuist profile，然後喺 dashboard 監察進度。"
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **僅限 GitHub 組織**
>
> Tuist Runners 只會執行 GitHub 組織擁有的 repository 中的 job，唔會執行個人帳戶的 job。

喺 fleet 上執行 job 需要三個改動：連接 GitHub、將 `runs-on` 指向 Tuist <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>，然後 push。

1. **連接 GitHub** 確保你的 project 已<.localized_link href="/guides/integrations/gitforge/github">連接到你的 GitHub 組織</.localized_link>。Tuist 會接收該組織的 `workflow_job` 事件，並將符合條件的 job 派發到 fleet。如果冇呢個連接，冇任何 job 會到達你的 runner。
2. **將 `runs-on` 指向 Tuist profile** 每個已啟用的帳戶一開始都有兩個即用的 <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>: `linux` 同 `macos`。使用 `tuist-` 前綴嚟引用佢哋：

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **使用 runner profile 選擇 Xcode**
   >
   > macOS runner image 只包含單一 Xcode 版本，Tuist 會喺 job 開始前根據 profile 選擇。如果你係從 GitHub-hosted runner 遷移，請移除使用 `xcode-select --switch`（或 `xcode-select -s`）或其他工具同 action 嚟切換 Xcode 版本的步驟。呢啲步驟通常會引用 GitHub-hosted image 特有的 Xcode 安裝，喺 Tuist Runners 上可能會失敗。
   >
   > 若要使用其他 Xcode 版本，請<.localized_link href="/guides/features/runners/profiles#creating-a-profile">建立或選擇包含該版本的 profile</.localized_link>，並更新 `runs-on`，例如 `runs-on: tuist-xcode-26-4`. `xcodebuild`, 之後 `xcrun` 同 `swift` 就會使用 profile 所選的 Xcode，workflow 入面唔需要任何額外設定。

3. **Push 並監察** Job 會排隊、被 runner 領取，並串流返去 **Runners** Tuist dashboard 嘅 section，你可以喺嗰度追蹤 logs、steps 同 machine metrics。

## Cache volumes {#cache-volumes}

使用 <.localized_link href="/guides/features/runners/cache-volumes">cache volumes</.localized_link> 喺 job 之間保留 Xcode、module 同 Gradle cache 及其他目錄。喺 checkout 之後、使用佢哋嘅指令之前加入佢哋。

為 job 授予 `id-token: write` 權限，等佢一開始就能掛載 cache volumes 同 cached checkout。如果冇呢個權限，runner 會等待 GitHub 報告佢執行緊邊個 job，而 GitHub 遲遲未報告嘅 job 就會以空 cache 開始。使用 OpenID Connect 登入 Tuist 嘅 workflow 已經授予咗呢個權限。

```yaml
permissions:
  contents: read
  id-token: write
```
