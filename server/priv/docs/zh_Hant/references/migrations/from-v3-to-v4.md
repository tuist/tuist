---
{
  "title": "從 v3 升級到 v4",
  "titleTemplate": ":title · 遷移 · 參考資料 · Tuist",
  "description": "本頁面記錄如何將 Tuist CLI 從版本 3 遷移至版本 4。"
}
---
# 從 Tuist v3 升級到 v4 {#from-tuist-v3-to-v4}

隨著 [Tuist 4](https://github.com/tuist/tuist/releases/tag/4.0.0)，我們趁此機會為專案引入了一些破壞性變更，相信這能讓專案在長期使用與維護上更加容易。本文件說明了將專案從 Tuist 3 升級至 Tuist 4 所需進行的變更。

## 移除透過 `tuistenv` 進行的版本管理 {#dropped-version-management-through-tuistenv}

在 Tuist 4 之前，安裝腳本會安裝一個名為 `tuistenv` 的工具，該工具在安裝時會被重新命名為 `tuist`。此工具負責安裝並啟用 Tuist 版本，以確保跨環境的一致性。為了縮減 Tuist 的功能範圍，我們決定捨棄 `tuistenv`，改用 [Mise](https://mise.jdx.dev/)，這是一個執行相同工作但更具彈性且可跨不同工具使用的工具。如果你之前使用的是 `tuistenv`，必須先執行 `curl -Ls https://uninstall.tuist.io | bash` 來解除安裝目前版本的 Tuist，然後再使用你選擇的安裝方式進行安裝。我們強烈建議使用 Mise，因為它能夠在跨環境中確定性地安裝並啟用版本。

::: code-group

```bash [Uninstall tuistenv]
curl -Ls https://uninstall.tuist.io | bash
```
<!-- -->
:::

> [!WARNING]
> **在 CI 環境與 Xcode 專案中使用 Mise**
>
> 如果你決定全面採用 Mise 帶來的確定性，建議你查閱如何在 [CI 環境](https://mise.jdx.dev/continuous-integration.html) 和 [Xcode 專案](https://mise.jdx.dev/ide-integration.html#xcode).


> [!NOTE]
> **支援 Homebrew**
>
> 請注意，你仍然可以使用 Homebrew 安裝 Tuist，這是 macOS 上受歡迎的套件管理工具。你可以在<.localized_link href="/guides/install-tuist#recommended-homebrew">安裝指南</.localized_link>中找到使用 Homebrew 安裝 Tuist 的說明.


## 移除 `ProjectDescription` 模型中的 `init` 建構子 {#dropped-init-constructors-from-projectdescription-models}

為了提升 API 的可讀性與表達力，我們決定從所有 `ProjectDescription` 模型中移除 `init` 建構子。每個模型現在都提供了一個靜態建構子，你可以用它來建立模型實體。如果你之前使用的是 `init` 建構子，必須更新專案以改用靜態建構子。

> [!TIP]
> **命名慣例**
>
> 我們遵循的命名慣例是使用模型名稱作為靜態建構子的名稱。例如，`Target` 模型的靜態建構子是 `Target.target`.


## 將 `--no-cache` 重新命名為 `--no-binary-cache` {#renamed-nocache-to-nobinarycache}

由於 `--no-cache` 旗標具有歧義，我們決定將其重新命名為 `--no-binary-cache`，以明確表示它指的是二進位快取。如果你之前使用的是 `--no-cache` 旗標，必須更新專案以改用 `--no-binary-cache` 旗標。

## 將 `tuist fetch` 重新命名為 `tuist install` {#renamed-tuist-fetch-to-tuist-install}

我們將 `tuist fetch` 指令重新命名為 `tuist install`，以符合業界慣例。如果你之前使用的是 `tuist fetch` 指令，必須更新專案以改用 `tuist install` 指令。

## [採用 `Package.swift` 作為相依性的 DSL](https://github.com/tuist/tuist/pull/5862) {#adopt-packageswift-as-the-dsl-for-dependencieshttpsgithubcomtuisttuistpull5862}

在 Tuist 4 之前，你可以在 `Dependencies.swift` 檔案中定義相依性。這種專有格式破壞了如 [Dependabot](https://github.com/dependabot) 或 [Renovatebot](https://github.com/renovatebot/renovate) 等工具自動更新相依性的支援。此外，它也為使用者引入了不必要的間接層。因此，我們決定採用 `Package.swift` 作為在 Tuist 中定義相依性的唯一方式。如果你之前使用的是 `Dependencies.swift` 檔案，必須將 `Tuist/Dependencies.swift` 的內容移至根目錄的 `Package.swift`，並使用 `#if TUIST` 指令來設定整合。你可以<.localized_link href="/guides/features/projects/dependencies#swift-packages">在此</.localized_link>閱讀更多關於如何整合 Swift Package 相依性的資訊

## 將 `tuist cache warm` 重新命名為 `tuist cache` {#renamed-tuist-cache-warm-to-tuist-cache}

為了簡潔起見，我們決定將 `tuist cache warm` 指令重新命名為 `tuist cache`。如果你之前使用的是 `tuist cache warm` 指令，必須更新專案以改用 `tuist cache` 指令。


## 將 `tuist cache print-hashes` 重新命名為 `tuist cache --print-hashes` {#renamed-tuist-cache-printhashes-to-tuist-cache-printhashes}

我們決定將 `tuist cache print-hashes` 指令重新命名為 `tuist cache --print-hashes`，以明確表示它是 `tuist cache` 指令的旗標。如果你之前使用的是 `tuist cache print-hashes` 指令，必須更新專案以改用 `tuist cache --print-hashes` 旗標。

## 移除快取設定檔 {#removed-caching-profiles}

在 Tuist 4 之前，你可以在 `Tuist/Config.swift` 中定義包含快取設定的快取設定檔。我們決定移除此功能，因為在生成專案時，如果使用與生成專案時不同的設定檔，可能會導致混淆。此外，這可能導致使用者使用 debug 設定檔來建置 app 的 release 版本，進而產生非預期的結果。取而代之的是，我們引入了 `--configuration` 選項，你可以用它來指定生成專案時要使用的設定。如果你之前使用的是快取設定檔，必須更新專案以改用 `--configuration` 選項。

## 移除 `--skip-cache`，改用引數 {#removed-skipcache-in-favor-of-arguments}

我們從 `generate` 指令中移除了 `--skip-cache` 旗標，改為使用引數來控制要略過哪些 target 的二進位快取。如果你之前使用的是 `--skip-cache` 旗標，則需要更新專案以改用引數。

::: code-group

```bash [Before]
tuist generate --skip-cache Foo
```

```bash [After]
tuist generate Foo
```
<!-- -->
:::

## [移除簽章功能](https://github.com/tuist/tuist/pull/5716) {#dropped-signing-capabilitieshttpsgithubcomtuisttuistpull5716}

簽章問題已可透過社群工具解決，例如 [Fastlane](https://fastlane.tools/) 以及 Xcode 本身，它們在這方面做得好得多。我們認為簽章對 Tuist 來說是一個延伸目標，最好將精力集中在專案的核心功能上。如果你之前使用的是 Tuist 的簽章功能（即在儲存庫中加密憑證和描述檔，並在建置時將它們安裝到正確的位置），你可能需要在專案建置前執行的自有腳本中複製該邏輯。具體來說：
  - 一個腳本，使用儲存在檔案系統或環境變數中的金鑰來解密憑證和描述檔，並將憑證安裝到鑰匙圈中，將描述檔安裝到 `~/Library/MobileDevice/Provisioning\ Profiles` 目錄中.
  - 一個可以接收現有描述檔和憑證並對其進行加密的腳本。

> [!TIP]
> **簽章需求**
>
> 簽章需要將正確的憑證存在鑰匙圈中，並將描述檔存在 `~/Library/MobileDevice/Provisioning\ Profiles` 目錄中。你可以使用 `security` 命令列工具將憑證安裝到鑰匙圈中，並使用 `cp` 指令將描述檔複製到正確的目錄。


## 移除透過 `Dependencies.swift` 的 Carthage 整合 {#dropped-carthage-integration-via-dependenciesswift}

在 Tuist 4 之前，Carthage 相依性可以定義在 `Dependencies.swift` 檔案中，使用者然後可以透過執行 `tuist fetch` 來獲取它們。我們也認為這對 Tuist 來說是一個延伸目標，特別是考慮到未來 Swift Package Manager 將成為管理相依性的首選方式。如果你之前使用的是 Carthage 相依性，則需要直接使用 `Carthage` 將預編譯的 framework 和 XCFramework 拉取到 Carthage 的標準目錄中，然後使用 `TargetDependency.xcframework` 和 `TargetDependency.framework` 列舉案例從你的 target 中引用這些二進位檔。

> [!NOTE]
> **Carthage 仍受支援**
>
> 有些使用者以為我們移除了對 Carthage 的支援。其實沒有。Tuist 與 Carthage 輸出之間的契約是系統儲存的 framework 和 XCFramework。唯一改變的是誰負責獲取相依性。以前是 Tuist 透過 Carthage 獲取，現在則是 Carthage 自行獲取。


## 移除 `TargetDependency.packagePlugin` API {#dropped-the-targetdependencypackageplugin-api}

在 Tuist 4 之前，你可以使用 `TargetDependency.packagePlugin` 列舉案例來定義套件外掛相依性。在看到 Swift Package Manager 引入新的套件類型後，我們決定將 API 迭代為更靈活且具備未來擴展性的設計。如果你之前使用的是 `TargetDependency.packagePlugin`，則需要改用 `TargetDependency.package`，並將要使用的套件類型作為引數傳入。

## [移除已棄用的 API](https://github.com/tuist/tuist/pull/5560) {#dropped-deprecated-apishttpsgithubcomtuisttuistpull5560}

我們移除了在 Tuist 3 中標記為已棄用的 API。如果你之前使用的是任何已棄用的 API，則需要更新專案以使用新的 API。
