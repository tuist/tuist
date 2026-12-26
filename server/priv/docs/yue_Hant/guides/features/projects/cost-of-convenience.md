---
{
  "title": "方便嘅代價",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Xcode 嘅隱式行為點樣引發問題，以及 Tuist 點樣防止呢啲問題。"
}
---
# 方便嘅代價 {#the-cost-of-convenience}

設計一個適用於 **各種規模（由細型到大型）嘅專案**, 係一項艱鉅嘅任務。
好多工具都透過分層解決方案同提供擴展性嚟處理呢個問題。最底層非常底層，貼近底層構建系統；而最頂層則係高層次抽象，使用方便但靈活性較低。
咁樣做，佢哋令簡單嘅嘢變得容易，並令其他所有嘢成為可能。

不過，
**[Apple](https://www.apple.com) 決定為 Xcode 採取唔同嘅做法**.
原因未明，但好可能優化大型專案嘅挑戰從來都唔係佢哋嘅目標。
佢哋過度投資於細型專案嘅便利性，
提供嘅靈活性好少，
並將工具同底層構建系統緊密耦合。
為咗實現呢種便利性，佢哋提供咗合理嘅預設值，你可以輕鬆替換，
並加入咗好多隱式嘅構建時解析行為，呢啲正正係規模化時引發好多問題嘅元兇。

## 明確性同規模 {#explicitness-and-scale}

喺大規模開發時， **明確性係關鍵**.
佢令構建系統可以事先分析同理解專案結構同依賴關係，
並執行否則無法做到嘅優化。
同樣嘅明確性亦係確保編輯器功能（例如 [SwiftUI 預覽](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 或者 [Swift Macros](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) 可以可靠同可預測咁運作嘅關鍵。
因為 Xcode 同 Xcode 專案將隱式設計視為實現便利性嘅有效設計選擇，
而 Swift Package Manager 亦繼承咗呢個原則，
所以使用 Xcode 嘅困難同樣存在於 Swift Package Manager 入面。

> [!NOTE]
> **Tuist 嘅角色**
>
> 我哋可以將 Tuist 嘅角色總結為一個防止隱式定義專案嘅工具，並利用明確性嚟提供更好嘅開發者體驗（例如驗證、優化）。好似 [Bazel](https://bazel.build) 呢類工具更進一步，將呢個概念帶到構建系統層面。


呢個問題喺社群入面好少被討論，但其實相當重要。
喺開發 Tuist 嘅過程中，
我哋注意到好多機構同開發者以為佢哋面對嘅當前挑戰可以透過 [Swift Package Manager](https://www.swift.org/documentation/package-manager/),
嚟解決，但佢哋冇意識到，因為佢建基於同樣嘅原則，
即使佢緩解咗眾所周知嘅 Git 衝突，
佢哋會降低其他方面嘅開發者體驗，並繼續令項目無法優化。

喺以下章節，我哋會討論一啲實際例子，說明隱性依賴如何影響開發者體驗同項目健康狀況。呢個列表並非詳盡無遺，但應該可以讓你了解喺處理 Xcode 項目或 Swift Packages 時可能遇到嘅挑戰。

## 便利性反而成為阻礙 {#convenience-getting-in-your-way}

### 共用已建置產品目錄 {#shared-built-products-directory}

Xcode 會喺 derived data 目錄內為每個產品使用一個目錄。
入面會儲存建置產物，例如編譯後嘅二進制檔案、dSYM 檔案同日誌。
因為項目嘅所有產品都會放入同一個目錄，
而其他 target 預設就可以睇到並連結佢，
**你可能會發現啲 target 之間存在隱性依賴。**
雖然只有幾個 target 時呢個可能唔係問題，
但當項目擴大時，可能會表現為難以除錯嘅建置失敗。

呢個設計決定嘅後果係，許多項目會意外地以定義唔清晰嘅依賴圖進行編譯。

> [!TIP]
> **Tuist 偵測隱性依賴**
>
> Tuist 提供咗一個 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">指令</.localized_link> 嚟偵測隱性依賴。你可以使用呢個指令喺 CI 中驗證所有依賴都係明確嘅。


### 喺 schemes 中尋找隱性依賴 {#find-implicit-dependencies-in-schemes}

隨着項目擴大，喺 Xcode 中定義同維護依賴圖會變得越來越困難。
困難在於佢哋被編碼喺 `.pbxproj` 檔案中作為建置階段同建置設定，
而且冇工具可以視覺化同處理呢個圖，
加上圖中嘅變更（例如加入新嘅動態預編譯 framework），
可能需要上游嘅設定變更（例如加入新嘅建置階段將 framework 複製到 bundle 中）。

Apple 喺某個時候決定，與其將依賴圖模型演進到更易管理，
不如加入一個選項喺建置時解析隱性依賴更合理。
呢個再次係一個值得商榷嘅設計選擇，因為你可能會遇到建置時間變慢或建置結果難以預測嘅問題。
例如，建置可能會因為 derived data 中嘅某啲狀態而喺本機通過，
呢個狀態充當咗一個 [單例](https://en.wikipedia.org/wiki/Singleton_pattern),
但隨後喺 CI 上編譯失敗，因為狀態唔同。

> [!TIP]
> 我哋建議喺項目嘅 schemes 中停用呢個功能，並使用 Tuist 等工具嚟簡化依賴圖嘅管理。


### SwiftUI Previews 同靜態 library/framework {#swiftui-previews-and-static-librariesframeworks}

一啲編輯器功能（例如 SwiftUI Previews 或 Swift Macros）需要編譯正在編輯檔案嘅依賴圖。編輯器同建置系統之間嘅整合要求建置系統解析任何隱性依賴，並輸出呢啲功能運作所需嘅正確產物。可想而知， **依賴圖越隱性，建置系統嘅任務就越具挑戰性，**, 因此好多呢類功能無法可靠運作亦唔出奇。我哋成日聽到開發者話好耐之前就停用咗 SwiftUI Previews，因為太唔可靠。相反，佢哋改用範例 App，或者避免使用某啲功能，例如靜態 library 或 script 建置階段，因為呢啲會導致功能失效。

### 可合併 library {#mergeable-libraries}

動態 framework 雖然更靈活易用，但會對 App 嘅啟動時間產生負面影響。另一方面，靜態 library 啟動速度更快，但會影響編譯時間，而且較難使用，特別係喺複雜嘅依賴圖場景中。 *如果你可以根據設定喺兩者之間切換，唔係好好咩？* 呢個應該係 Apple 決定開發可合併 library 時嘅諗法。但佢哋再次將更多嘅推斷工作放喺建置時處理。如果話理解依賴圖已經好複雜，試想像下當 target 嘅靜態或動態性質要根據某啲 target 嘅建置設定喺建置時先解析時，仲要咁做會幾辛苦。祝你順利令呢個設定可靠運作，同時確保 SwiftUI Previews 等功能唔會失效。

**好多用戶接觸 Tuist 時都想使用可合併程式庫，而我哋嘅答覆永遠都係一樣：你其實唔需要。** 你可以喺生成時控制 target 嘅靜態或動態性質，令 project graph 喺編譯前就已確定。唔需要喺 build-time 解析任何變數。

```bash
# The value of TUIST_DYNAMIC can be read from the project {#the-value-of-tuist_dynamic-can-be-read-from-the-project}
# to set the product as static or dynamic based on the value.
TUIST_DYNAMIC=1 tuist generate
```

## 明確、明確、再明確 {#explicit-explicit-and-explicit}

如果我哋要建議所有希望擴展 Xcode 開發規模嘅開發者或組織遵循一個重要嘅不成文原則，咁就係擁抱明確性。如果喺原生 Xcode project 中難以管理明確性，佢哋就應該考慮其他方案，例如 [Tuist](https://tuist.dev) 或者 [Bazel](https://bazel.build). **只有咁先可以實現可靠性、可預測性同各種優化。**

## 未來 {#future}

Apple 會唔會採取措施防止上述所有問題，目前尚屬未知。
佢哋融入 Xcode 同 Swift Package Manager 嘅一貫決策，亦冇顯示佢哋會咁做。
一旦允許隱式配置成為有效狀態，
**就好難喺唔引入破壞性變更嘅情況下改變現狀。**
回歸第一性原理並重新思考工具設計，可能會導致許多僥倖編譯多年嘅 Xcode project 無法運作。想像一下若然發生，社區會有幾嘩然。

Apple 發現自己陷入咗少少雞與蛋嘅難題。
便利性有助開發者快速入門，並為佢哋嘅生態系統構建更多 app。
但佢哋為咗喺該規模下保持體驗便利而作出嘅決策，
反而令佢哋難以確保部分 Xcode 功能可以可靠運作。

由於未來發展未明，
我哋盡量 **貼近行業標準同 Xcode project**.
我哋避免上述問題，
並運用我哋嘅專業知識提供更佳嘅開發者體驗。
理想情況下，我哋無需依賴 project generation 來實現這一點，
但 Xcode 同 Swift Package Manager 缺乏可擴展性，令其成為唯一可行嘅方案。
而且呢個亦係安全嘅方案，因為 Apple 必須破壞 Xcode project 先會影響 Tuist project。

理想情況下， **構建系統會更具可擴展性**,
但若果插件或擴展需要與充滿隱式設定嘅環境互動，豈不是個壞主意？
呢個似乎唔係好主意。
所以似乎我哋需要 Tuist 或 [Bazel](https://bazel.build) 等外部工具來提供更佳嘅開發者體驗。
又或者 Apple 會出乎大家意料，令 Xcode 變得更具可擴展性同明確性……

喺此之前，你必須作出選擇：係擁抱 Xcode 嘅便利性並承擔隨之而來的技術債，定係信任我哋，一齊踏上提供更佳開發者體驗嘅旅程。
我哋絕不會令你失望。
