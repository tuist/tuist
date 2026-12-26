---
{
  "title": "專案",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Swift 描述 Xcode 專案，並透過 Tuist 一致地生成它們。消除合併衝突，將相依性建模為圖形，並解鎖模組快取。"
}
---
# 生成的專案 {#generated-projects}

Tuist 生成的專案是一個可行的替代方案，能協助克服這些挑戰，同時將複雜度和成本控制在可接受的範圍內。它將 Xcode 專案視為基本元素，確保能抵禦未來的 Xcode 更新，並利用 Xcode 專案生成來為團隊提供以模組化為焦點的宣告式 API。Tuist 使用專案宣告來簡化模組化的複雜性，最佳化各種環境中的建置或測試等工作流程，並促進和普及 Xcode 專案的演進。

## 運作原理 {#how-does-it-work}

要開始使用生成的專案，你只需要使用 **Tuist 的領域特定語言 (DSL)**. 這需要使用 `Workspace.swift` 或 `Project.swift` 等資訊清單檔案。如果你之前使用過 Swift Package Manager，這種方式非常相似。

定義專案後，Tuist 提供多種工作流程來管理並與之互動：

- **生成：** 這是一個基礎工作流程。使用它來建立與 Xcode 相容的 Xcode 專案。
- **<.localized_link href="/cli/build">建置</.localized_link>:** 此工作流程不僅會生成 Xcode 專案，還會使用 `xcodebuild` 對其進行編譯。
- **<.localized_link href="/cli/test">測試</.localized_link>:** 運作方式與建置工作流程非常相似，此流程不僅會生成 Xcode 專案，還會利用 `xcodebuild` 對其進行測試。

## Xcode 專案面臨的挑戰 {#challenges-with-xcode-projects}

隨著 Xcode 專案規模擴大， **組織可能會面臨生產力下降的問題** 原因包括多種因素，例如不可靠的增量建置、開發人員遇到問題時頻繁清除 Xcode 的全域快取，以及脆弱的專案設定。為了維持快速的功能開發，組織通常會探索各種策略。

有些組織選擇使用基於 JavaScript 的動態執行環境來抽象化平台，從而繞過編譯器，例如 [React Native](https://reactnative.dev/)。雖然這種方法可能有效，但它 [會使存取平台的原生功能變得複雜](https://shopify.engineering/building-app-clip-react-native)。其他組織則選擇 **將程式碼庫模組化**, ，這有助於建立明確的邊界，使程式碼庫更易於使用，並提高建置時間的可靠性。然而，Xcode 專案格式並非為模組化而設計，會導致少數人理解的隱含設定和頻繁的衝突。這會導致不良的巴士因子，儘管增量建置可能會改善，但開發人員在建置失敗時仍可能頻繁清除 Xcode 的建置快取（即衍生資料）。為了解決這個問題，有些組織選擇 **放棄 Xcode 的建置系統** 並採用替代方案，如 [Buck](https://buck.build/) 或 [Bazel](https://bazel.build/)。然而，這會帶來 [高度的複雜性和維護負擔](https://bazel.build/migrate/xcode).


## 替代方案 {#alternatives}

### Swift Package Manager {#swift-package-manager}

雖然 Swift Package Manager (SPM) 主要專注於相依性，但 Tuist 提供了不同的方法。使用 Tuist 時，你不只是為 SPM 整合定義套件，而是使用專案、工作區、目標和配置方案等熟悉的概念來塑造你的專案。

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一個專屬的專案生成器，旨在減少協作 Xcode 專案中的衝突，並簡化 Xcode 內部運作的一些複雜性。然而，專案是使用可序列化格式來定義的，例如 [YAML](https://yaml.org/)。與 Swift 不同，這不允許開發人員在不引入額外工具的情況下，基於抽象化或檢查進行擴充。雖然 XcodeGen 確實提供了一種將相依性對應到內部表示以進行驗證和最佳化的方法，但它仍然使開發人員暴露在 Xcode 的細微差異中。這可能使 XcodeGen 成為適合的基礎，用於 [建置工具](https://github.com/MobileNativeFoundation/rules_xcodeproj)，如同 Bazel 社群所見，但這對於旨在維持健康且高效環境的包容性專案演進並非最佳選擇。若目前使用 XcodeGen， [XcodeGen 與 Tuist](https://tuist.dev/compare/xcodegen) 說明哪些 Tuist 功能可與現有 XcodeGen 專案搭配使用；若要遷移至 Tuist 生成的專案，請參閱 <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">遷移指南</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) 是一個先進的建置系統，以其遠端快取功能聞名，並主要因為此能力而在 Swift 社群中日益普及。然而，鑑於 Xcode 及其建置系統的擴充性有限，以 Bazel 系統取代它需要投入大量精力與維護成本。只有少數資源充裕的公司能夠承擔此額外開銷，從少數大力投資將 Bazel 與 Xcode 整合的公司名單中便可看出。有趣的是，社群開發了一項 [工具](https://github.com/MobileNativeFoundation/rules_xcodeproj) ，利用 Bazel 的 XcodeGen 來生成 Xcode 專案。這會產生一連串繁瑣的轉換：從 Bazel 檔案到 XcodeGen YAML，最後再到 Xcode 專案。這種多層間接轉換通常會使問題排查變得複雜，讓問題更難診斷與解決。
