---
{
  "title": "Previews",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "透過 Tuist Previews 分享行動應用程式、桌面應用程式和命令列工具，讓團隊成員無需在本機重新建置即可試用建置版本。"
}
---
# Previews {#previews}

Tuist Previews 讓團隊成員無需在本機重新建置，即可試用行動應用程式、桌面應用程式和命令列工具。將建置版本發布至你的 Tuist 專案，然後分享其預覽連結。

## 可預覽的內容 {#what-you-can-preview}

- **行動應用程式：** Android APK 與 Apple 應用程式套件或 IPA。支援的裝置、模擬器和簽名要求取決於發布工作流程。
- **桌面應用程式：** macOS 應用程式套件。
- **命令列工具：** macOS 或 Linux 執行檔，可獨立存在或與其相依性打包在一起。

請參閱 <.localized_link href="/guides/features/previews/types">支援的類型</.localized_link> 以了解封裝與相容性要求。產物類型決定預覽可在何處執行，但不決定由哪個建置系統產生。

## 發布預覽 {#publish-a-preview}

選擇你的建置系統以進行設定與發布命令：

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

如果你已有支援的建置版本，請使用 <.localized_link href="/cli/share">`tuist share`</.localized_link> 來發布，無需整合建置系統。封裝與簽名要求仍然適用。

## 執行預覽 {#run-a-preview}

接收者不需要產生該預覽的建置系統。選擇如何存取相容的建置版本：

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## 可見性 {#visibility}

預覽使用專案的預設可見性。私人預覽需要驗證與專案存取權限。由 <.localized_link href="/guides/features/remote-builds">遠端建置</.localized_link> 產生的預覽一律為私人，即使在公開專案中也是如此。僅在建置可與任何人分享時，才在專案設定中將預覽設為公開。公開可見性不會略過平台簽署或裝置安裝要求。

## 軌道 {#tracks}

軌道將預覽組織成具名群組，例如供內部測試人員使用的 `beta` 或供自動化建置使用的 `nightly`。請使用工作流程的發布命令指定軌道；軌道會在首次使用時延遲建立。使用它們可依據用途將預覽分組，並在 Tuist 儀表板中篩選預覽。

## README 徽章 {#readme-badge}

將指向最新預覽的徽章新增至你的儲存庫 `README` 中：

[![Tuist 預覽](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

將帳號和專案代號替換為你自己的：

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

如果專案包含多個具有不同 bundle identifier 的應用程式，請新增 `bundle-id` 查詢參數來選擇應用程式：

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
