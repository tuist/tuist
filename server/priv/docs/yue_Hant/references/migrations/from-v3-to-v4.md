---
{
  "title": "由 v3 升級至 v4",
  "titleTemplate": ":title · 遷移 · 參考 · Tuist",
  "description": "本頁說明如何將 Tuist CLI 由第 3 版遷移至第 4 版。"
}
---
# 由 Tuist v3 升級至 v4 {#from-tuist-v3-to-v4}

隨着 [Tuist 4](https://github.com/tuist/tuist/releases/tag/4.0.0)，我哋趁機為專案引入咗一啲破壞性變更，相信長遠嚟講會令專案更易用同易於維護。本文件列出你由 Tuist 3 升級至 Tuist 4 時需要對專案作出嘅變更。

## 取消透過 `tuistenv` 進行版本管理 {#dropped-version-management-through-tuistenv}

喺 Tuist 4 之前，安裝腳本會安裝一個名為 `tuistenv` 嘅工具，並喺安裝時重新命名為 `tuist`。呢個工具會負責安裝同啟用 Tuist 版本，確保跨環境嘅確定性。為咗縮減 Tuist 嘅功能範圍，我哋決定放棄 `tuistenv`，改用 [Mise](https://mise.jdx.dev/)，呢個工具做同樣嘅工作，但更靈活且可跨唔同工具使用。如果你之前使用 `tuistenv`，需要執行 `curl -Ls https://uninstall.tuist.io | bash` 解除安裝目前嘅 Tuist 版本，然後用你選擇嘅安裝方式重新安裝。我哋強烈建議使用 Mise，因為佢能夠跨環境確定性地安裝同啟用版本。

::: code-group

```bash [Uninstall tuistenv]
curl -Ls https://uninstall.tuist.io | bash
```
<!-- -->
:::

> [!WARNING]
> **CI 環境同 Xcode 專案中嘅 Mise**
>
> 如果你決定全面採用 Mise 帶來嘅確定性，建議你查閱有關如何喺 [CI 環境](https://mise.jdx.dev/continuous-integration.html) 同 [Xcode 專案](https://mise.jdx.dev/ide-integration.html#xcode).


> [!NOTE]
> **支援 Homebrew**
>
> 請注意，你仍然可以使用 Homebrew（macOS 上受歡迎嘅套件管理員）安裝 Tuist。你可以喺<.localized_link href="/guides/install-tuist#recommended-homebrew">安裝指南</.localized_link>入面搵到使用 Homebrew 安裝 Tuist 嘅說明。.


## 取消 `ProjectDescription` 模型中嘅 `init` 建構子 {#dropped-init-constructors-from-projectdescription-models}

為咗提升 API 嘅可讀性同表達力，我哋決定從所有 `ProjectDescription` 模型中移除 `init` 建構子。每個模型而家都提供一個靜態建構子，你可以用佢嚟建立模型實例。如果你之前使用 `init` 建構子，就需要更新專案改用靜態建構子。

> [!TIP]
> **命名慣例**
>
> 我哋遵循嘅命名慣例係使用模型名稱作為靜態建構子嘅名稱。例如，`Target` 模型嘅靜態建構子係 `Target.target`.


## 將 `--no-cache` 重新命名為 `--no-binary-cache` {#renamed-nocache-to-nobinarycache}

由於 `--no-cache` 旗標有歧義，我哋決定將其重新命名為 `--no-binary-cache`，以明確佢係指二進制快取。如果你之前使用 `--no-cache` 旗標，就需要更新專案改用 `--no-binary-cache` 旗標。

## 將 `tuist fetch` 重新命名為 `tuist install` {#renamed-tuist-fetch-to-tuist-install}

我哋將 `tuist fetch` 指令重新命名為 `tuist install`，以符合業界慣例。如果你之前使用 `tuist fetch` 指令，就需要更新專案改用 `tuist install` 指令。

## [採用 `Package.swift` 作為相依性嘅 DSL](https://github.com/tuist/tuist/pull/5862) {#adopt-packageswift-as-the-dsl-for-dependencieshttpsgithubcomtuisttuistpull5862}

喺 Tuist 4 之前，你可以喺 `Dependencies.swift` 檔案中定義相依性。呢種專有格式破壞咗 [Dependabot](https://github.com/dependabot) 或 [Renovatebot](https://github.com/renovatebot/renovate) 等工具自動更新相依性嘅支援。此外，佢亦為使用者引入咗不必要嘅間接層。因此，我哋決定採用 `Package.swift` 作為 Tuist 中定義相依性嘅唯一方法。如果你之前使用 `Dependencies.swift` 檔案，就需要將 `Tuist/Dependencies.swift` 嘅內容移至根目錄嘅 `Package.swift`，並使用 `#if TUIST` 指示詞來設定整合。你可以喺<.localized_link href="/guides/features/projects/dependencies#swift-packages">呢度</.localized_link>閱讀更多關於如何整合 Swift Package 相依性嘅資訊。

## 將 `tuist cache warm` 重新命名為 `tuist cache` {#renamed-tuist-cache-warm-to-tuist-cache}

為咗簡潔起見，我哋決定將 `tuist cache warm` 指令重新命名為 `tuist cache`。如果你之前使用 `tuist cache warm` 指令，就需要更新專案改用 `tuist cache` 指令。


## 將 `tuist cache print-hashes` 重新命名為 `tuist cache --print-hashes` {#renamed-tuist-cache-printhashes-to-tuist-cache-printhashes}

我哋決定將 `tuist cache print-hashes` 指令重新命名為 `tuist cache --print-hashes`，以明確佢係 `tuist cache` 指令嘅旗標。如果你之前使用 `tuist cache print-hashes` 指令，就需要更新專案改用 `tuist cache --print-hashes` 旗標。

## 移除快取設定檔 {#removed-caching-profiles}

喺 Tuist 4 之前，你可以喺 `Tuist/Config.swift` 中定義包含快取設定嘅快取設定檔。我哋決定移除此功能，因為喺生成過程中使用與生成專案時唔同嘅設定檔可能會導致混淆。此外，佢可能會導致使用者使用除錯設定檔嚟建置應用程式嘅發佈版本，從而產生意想不到嘅結果。取而代之，我哋引入咗 `--configuration` 選項，你可以用佢嚟指定生成專案時想使用嘅設定。如果你之前使用快取設定檔，就需要更新專案改用 `--configuration` 選項。

## 移除 `--skip-cache` 並改用引數 {#removed-skipcache-in-favor-of-arguments}

我哋喺 `generate` 指令入面移除咗 `--skip-cache` 旗標，改為透過引數嚟控制邊啲 targets 需要略過 binary cache。如果你之前有用 `--skip-cache` 旗標，你需要更新你嘅 project 改用引數。

::: code-group

```bash [Before]
tuist generate --skip-cache Foo
```

```bash [After]
tuist generate Foo
```
<!-- -->
:::

## [移除簽名功能](https://github.com/tuist/tuist/pull/5716) {#dropped-signing-capabilitieshttpsgithubcomtuisttuistpull5716}

簽名已經可以由社區工具解決，例如 [Fastlane](https://fastlane.tools/) 同 Xcode 本身，佢哋喺呢方面做得好得多。我哋覺得簽名對 Tuist 嚟講係個延伸目標，不如集中做好 project 嘅核心功能。如果你之前用緊 Tuist 嘅簽名功能（即係將 certificates 同 profiles 加密存放喺 repository，然後喺 generate 嘅時候安裝到正確嘅位置），你可能想喺自己嘅 script 入面重現呢個邏輯，喺 project generate 之前執行。具體嚟講：
  - 一個 script，用存放喺 file-system 或者 environment variable 嘅 key 嚟解密 certificates 同 profiles，然後將 certificates 安裝到 keychain，並將 provisioning profiles 放喺 `~/Library/MobileDevice/Provisioning\ Profiles` 目錄.
  - 一個可以將現有 profiles 同 certificates 加密嘅 script。

> [!TIP]
> **簽名要求**
>
> 簽名需要 keychain 入面有正確嘅 certificates，並且 `~/Library/MobileDevice/Provisioning\ Profiles` 目錄入面有 provisioning profiles。你可以用 `security` 指令工具將 certificates 安裝到 keychain，並用 `cp` 指令將 provisioning profiles 複製到正確嘅目錄。


## 移除透過 `Dependencies.swift` 整合 Carthage {#dropped-carthage-integration-via-dependenciesswift}

喺 Tuist 4 之前，Carthage dependencies 可以喺 `Dependencies.swift` 檔案入面定義，然後用家可以執行 `tuist fetch` 嚟 fetch 佢哋。我哋同樣覺得呢個係 Tuist 嘅延伸目標，特別係考慮到未來 Swift Package Manager 會係管理 dependencies 嘅首選方法。如果你之前有用 Carthage dependencies，你需要直接使用 `Carthage` 將預先編譯嘅 frameworks 同 XCFrameworks 拉入 Carthage 嘅標準目錄，然後用 `TargetDependency.xcframework` 同 `TargetDependency.framework` cases 喺你嘅 targets 入面引用呢啲 binaries。

> [!NOTE]
> **仲係支援 Carthage**
>
> 有啲用家以為我哋移除咗對 Carthage 嘅支援。其實並唔係。Tuist 同 Carthage 輸出之間嘅契約係指向系統儲存嘅 frameworks 同 XCFrameworks。唯一改變嘅係邊個負責 fetch dependencies。以前係 Tuist 透過 Carthage 嚟 fetch，而家就係 Carthage 自己。


## 移除 `TargetDependency.packagePlugin` API {#dropped-the-targetdependencypackageplugin-api}

喺 Tuist 4 之前，你可以用 `TargetDependency.packagePlugin` case 嚟定義 package plugin dependency。見到 Swift Package Manager 引入新嘅 package types 之後，我哋決定迭代呢個 API，令佢更靈活同更具前瞻性。如果你之前用緊 `TargetDependency.packagePlugin`，你需要改用 `TargetDependency.package`，並將你想用嘅 package type 作為引數傳入。

## [移除已棄用嘅 APIs](https://github.com/tuist/tuist/pull/5560) {#dropped-deprecated-apishttpsgithubcomtuisttuistpull5560}

我哋移除咗喺 Tuist 3 標記為已棄用嘅 APIs。如果你之前有用任何已棄用嘅 APIs，你需要更新你嘅 project 改用新嘅 APIs。
