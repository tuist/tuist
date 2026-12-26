---
{
  "title": "專案",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "用 Swift 描述 Xcode 專案，並用 Tuist 穩定生成。消除合併衝突，將依賴關係建模為圖譜，並解鎖模組快取。"
}
---
# 生成的專案 {#generated-projects}

Tuist 生成的專案是一個可行的替代方案，有助克服這些挑戰，同時將複雜度和成本控制在可接受的水平。它將 Xcode 專案視為基本元素，確保能抵禦未來 Xcode 更新的影響，並利用 Xcode 專案生成，為團隊提供以模組化為重點的宣告式 API。Tuist 利用專案宣告來簡化模組化的複雜性，優化跨各種環境的建置或測試等工作流程，並促進和普及 Xcode 專案的演進。

## 如何運作？ {#how-does-it-work}

要開始使用生成的專案，你只需要使用 **Tuist 的領域特定語言 (DSL)**. 這需要使用 `Workspace.swift` 或 `Project.swift` 等 manifest 檔案。如果你之前用過 Swift Package Manager，做法會非常相似。

定義好專案後，Tuist 提供多種工作流程來管理和操作它：

- **Generate：** 這是一個基礎工作流程。使用它來建立與 Xcode 相容的 Xcode 專案。
- **<.localized_link href="/cli/build">Build</.localized_link>:** 此工作流程不僅會生成 Xcode 專案，還會使用 `xcodebuild` 進行編譯。
- **<.localized_link href="/cli/test">Test</.localized_link>:** 運作方式與 Build 工作流程非常相似，此流程不僅會生成 Xcode 專案，還會利用 `xcodebuild` 進行測試。

## Xcode 專案面臨的挑戰 {#challenges-with-xcode-projects}

隨著 Xcode 專案規模擴大， **企業可能會面臨生產力下降** 原因有多個，包括不可靠的增量建置、遇到問題的開發人員頻繁清除 Xcode 的全域快取，以及脆弱的專案設定。為了保持快速的功能開發，企業通常會探索各種策略。

有些企業選擇使用基於 JavaScript 的動態運行環境來抽象化平台，從而繞過編譯器，例如 [React Native](https://reactnative.dev/)。雖然這種方法可能有效，但它 [會令存取平台的原生功能變得複雜](https://shopify.engineering/building-app-clip-react-native)。其他企業則選擇 **將程式碼庫模組化**, ，這有助建立清晰的邊界，使程式碼庫更易於使用，並提高建置時間的可靠性。然而，Xcode 專案格式並非為模組化而設計，導致產生極少人理解的隱式設定和頻繁的衝突。這會導致不良的巴士係數（bus factor），雖然增量建置可能會改善，但當建置失敗時，開發人員可能仍會頻繁清除 Xcode 的建置快取（即衍生資料）。為了解決這個問題，有些企業選擇 **放棄 Xcode 的建置系統** 並採用如 [Buck](https://buck.build/) 或 [Bazel](https://bazel.build/)。然而，這會帶來 [高度的複雜性和維護負擔](https://bazel.build/migrate/xcode).


## 替代方案 {#alternatives}

### Swift Package Manager {#swift-package-manager}

雖然 Swift Package Manager (SPM) 主要專注於依賴項，但 Tuist 提供了不同的方法。使用 Tuist 時，你不只是為 SPM 整合定義套件；你還可以使用專案、工作區、target 和 scheme 等熟悉的概念來塑造你的專案。

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一個專門的專案生成器，旨在減少協作 Xcode 專案中的衝突，並簡化 Xcode 內部運作的一些複雜性。然而，專案是使用可序列化的格式來定義的，例如 [YAML](https://yaml.org/)。與 Swift 不同，這不允許開發人員在不引入額外工具的情況下建立在抽象或檢查之上。雖然 XcodeGen 確實提供了一種將依賴項映射到內部表示以進行驗證和優化的方法，但它仍然使開發人員暴露於 Xcode 的細微差別中。這可能使 XcodeGen 成為合適的基礎，用於 [建置工具](https://github.com/MobileNativeFoundation/rules_xcodeproj)，正如 Bazel 社群所見，但對於旨在維持健康同高效環境嘅全面專案演進嚟講，並唔係最理想嘅做法。如果你而家仲用緊 XcodeGen， [XcodeGen 與 Tuist](https://tuist.dev/compare/xcodegen) 解釋咗邊啲 Tuist 功能可以配合你現有嘅 XcodeGen 專案使用；若要遷移至 Tuist 生成嘅專案，請參閱 <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">遷移指南</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) 係一個進階建置系統，以遠端快取功能聞名，亦因為呢個功能而喺 Swift 社群中日益普及。不過，考慮到 Xcode 及其建置系統嘅擴展性有限，改用 Bazel 系統需要投入大量精力同維護成本。只有少數資源充裕嘅公司先可以負擔得起呢種額外開銷，從少數大力投資將 Bazel 整合至 Xcode 嘅公司名單就足以證明。有趣的是，社群開發咗一款 [工具](https://github.com/MobileNativeFoundation/rules_xcodeproj) ，利用 Bazel 嘅 XcodeGen 嚟生成 Xcode 專案。這導致咗一連串複雜嘅轉換：由 Bazel 檔案到 XcodeGen YAML，最後先至變成 Xcode 專案。呢種多層間接往往會令排錯變得複雜，使問題更難以診斷同解決。
