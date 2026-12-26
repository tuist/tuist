---
{
  "title": "便利的代價",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "Xcode 的隱式行為如何引發問題，以及 Tuist 如何避免這些問題。"
}
---
# 便利的代價 {#the-cost-of-convenience}

設計一個適用於 **各種規模的專案，從小型到大型**, 是一項艱鉅的任務。
許多工具透過分層解決方案並提供擴充性來應對此問題。最底層非常底層且緊貼底層建置系統，而最頂層則是高階抽象層，使用方便但彈性較低。
如此一來，他們讓簡單的事情變得容易，並讓其他一切成為可能。

然而，
**[Apple](https://www.apple.com) 決定為 Xcode 採取不同的做法**.
原因不詳，但很可能優化大型專案的挑戰從來不是他們的目標。
他們過度投資於小型專案的便利性，
幾乎不提供彈性，
並將工具與底層建置系統緊密耦合。
為了實現這種便利性，他們提供了合理的預設值，讓你可以輕鬆替換，
並加入了大量隱式的建置時解析行為，而這些正是規模化時引發諸多問題的元兇。

## 顯式化與規模 {#explicitness-and-scale}

在規模化開發時， **顯式化是關鍵**.
它允許建置系統提前分析和理解專案結構與相依性，
並執行否則無法實現的最佳化。
相同的顯式化也是確保編輯器功能（如 [SwiftUI 預覽](https://developer.apple.com/documentation/swiftui/previews-in-xcode) 或 [Swift 巨集](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) 能穩定且可預測地運作。
因為 Xcode 與 Xcode 專案將隱式化視為實現便利性的有效設計選擇，
而 Swift Package Manager 也繼承了這項原則，
使用 Xcode 的困難同樣存在於 Swift Package Manager 中。

> [!NOTE]
> **Tuist 的角色**
>
> 我們可以將 Tuist 的角色總結為防止隱式定義專案，並利用顯式化來提供更佳的開發者體驗（如驗證、最佳化）的工具。像 [Bazel](https://bazel.build) 更進一步將其下沉至建置系統層級。


這個問題在社群中鮮少被討論，但卻至關重要。
在開發 Tuist 的過程中，
我們注意到許多團隊與開發者認為，他們目前面臨的挑戰將由 [Swift Package Manager](https://www.swift.org/documentation/package-manager/),
但他們沒有意識到，由於其建立在相同的原則上，
儘管它緩解了眾所周知的 Git 衝突，
它們會降低其他領域的開發者體驗，並持續讓專案無法最佳化。

在接下來的章節中，我們將討論一些實際範例，說明隱含性如何影響開發者體驗與專案的健康度。這份清單並非詳盡無遺，但能讓你在處理 Xcode 專案或 Swift Package 時，充分了解可能面臨的挑戰。

## 便利性成為開發的阻礙 {#convenience-getting-in-your-way}

### 共用建置產品目錄 {#shared-built-products-directory}

Xcode 會為每個產品使用衍生資料目錄內的一個目錄。
該目錄會儲存建置產物，例如編譯後的二進位檔、dSYM 檔案與日誌。
由於專案的所有產品都會進入同一個目錄，
且預設情況下其他 target 都能看到並連結該目錄，
**你可能會發現 target 之間產生了隱含的相依性。**
雖然在只有少數幾個 target 時這可能不是問題，
但當專案規模擴大時，可能會導致建置失敗且難以除錯。

這項設計決策的後果是，許多專案在編譯時會意外使用定義不明的相依性圖。

> [!TIP]
> **Tuist 偵測隱含相依性**
>
> Tuist 提供 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">指令</.localized_link> 來偵測隱含相依性。你可以使用此指令在 CI 中驗證所有相依性都是明確的。


### 在 scheme 中尋找隱含相依性 {#find-implicit-dependencies-in-schemes}

隨著專案規模擴大，在 Xcode 中定義和維護相依性圖會變得越來越困難。
困難的原因在於它們被編碼為 `.pbxproj` 檔案中的建置階段與建置設定，
且沒有工具可以視覺化並操作該圖，
此外，圖的變更（例如新增動態預先編譯的 framework），
可能需要在上游進行設定變更（例如新增建置階段以將 framework 複製到 bundle 中）。

Apple 在某個時間點決定，與其將圖模型演進為更易於管理的形式，
不如新增一個選項，在建置時解析隱含相依性更為合理。
這再次是一個值得商榷的設計選擇，因為你可能會面臨建置時間變長或建置結果不可預測的問題。
例如，由於衍生資料中的某些狀態，建置可能會在本機通過，
這相當於一個 [單例](https://en.wikipedia.org/wiki/Singleton_pattern),
但隨後卻因為狀態不同而無法在 CI 上編譯。

> [!TIP]
> 我們建議在你的專案 scheme 中停用此功能，並使用 Tuist 等工具來簡化相依性圖的管理。


### SwiftUI 預覽與靜態函式庫/framework {#swiftui-previews-and-static-librariesframeworks}

某些編輯器功能（如 SwiftUI 預覽或 Swift Macros）需要從正在編輯的檔案編譯相依性圖。編輯器與建置系統之間的這種整合，要求建置系統解析任何隱含性，並輸出這些功能運作所需的正確產物。可想而知， **圖的隱含性越高，建置系統面臨的挑戰就越大，**, 因此許多這些功能無法穩定運作也就不足為奇。我們經常聽到開發者表示，他們很早就停止使用 SwiftUI 預覽，因為它太不穩定。相反地，他們改用範例 App，或是避免使用某些東西，例如靜態函式庫或腳本建置階段，因為這些會導致該功能失效。

### 可合併函式庫 {#mergeable-libraries}

動態 framework 雖然更具彈性且易於使用，但會對 App 的啟動時間產生負面影響。另一方面，靜態函式庫啟動速度較快，但會影響編譯時間，且使用起來稍微困難一些，特別是在複雜的圖情境中。 *如果能根據設定在兩者之間切換，那不是很好嗎？* 這應該是 Apple 決定開發可合併函式庫時的想法。但他們再次將更多的建置時推論推到了建置時。如果在思考相依性圖時，還要考慮 target 的靜態或動態性質將根據某些 target 中的建置設定在建置時解析，那會有多複雜。祝你在確保 SwiftUI 預覽等功能不會失效的情況下，還能讓它穩定運作。

**許多使用者接觸 Tuist 時都想使用可合併函式庫，但我們的答案始終如一：你不需要這麼做。** 你可以在產生時控制目標的靜態或動態特性，從而建立一個在編譯前就能確知依賴圖的專案。在建置時不需要解析任何變數。

```bash
# The value of TUIST_DYNAMIC can be read from the project {#the-value-of-tuist_dynamic-can-be-read-from-the-project}
# to set the product as static or dynamic based on the value.
TUIST_DYNAMIC=1 tuist generate
```

## 明確、明確、再明確 {#explicit-explicit-and-explicit}

如果我們要向所有希望擴展 Xcode 開發規模的開發者或組織推薦一項重要的不成文原則，那就是擁抱明確性。如果在使用原生 Xcode 專案時難以管理明確性，就應該考慮其他方案，例如 [Tuist](https://tuist.dev) 或 [Bazel](https://bazel.build). **唯有如此，才能實現可靠性、可預測性與最佳化。**

## 未來 {#future}

Apple 是否會採取措施來防止上述所有問題，目前仍是未知數。
他們在 Xcode 和 Swift Package Manager 中持續做出的決策，並沒有顯示出他們會這麼做。
一旦你允許隱式設定成為一種有效狀態，
**就很難在不引入破壞性變更的情況下脫離這種狀態。**
回歸第一性原理並重新思考工具設計，可能會導致許多僥倖編譯多年的 Xcode 專案無法運作。想像一下如果發生這種情況，社群會有多麼譁然。

Apple 發現自己陷入了一點雞生蛋、蛋生雞的難題。
便利性有助於開發者快速入門，並為其生態系統打造更多應用程式。
但他們為了讓這種規模的體驗保持便利而做出的決策，
卻使得他們難以確保某些 Xcode 功能能夠可靠運作。

因為未來是未知的，
我們盡量 **貼近產業標準與 Xcode 專案**.
我們避免了上述問題，
並運用我們所掌握的知識來提供更好的開發者體驗。
理想情況下，我們不必為此訴諸專案產生，
但 Xcode 和 Swift Package Manager 缺乏擴充性，使其成為唯一可行的選項。
這也是一個安全的選項，因為他們必須先破壞 Xcode 專案，才會破壞 Tuist 專案。

理想情況下， **建置系統會更具擴充性**,
但如果有外掛程式或擴充功能必須與隱式設定的世界互動，這難道是個好主意嗎？
這似乎不是個好主意。
因此，我們似乎需要像 Tuist 或 [Bazel](https://bazel.build) 這樣的外部工具來提供更好的開發者體驗。
又或者 Apple 可能會給我們一個驚喜，讓 Xcode 變得更具擴充性且更明確...

在那之前，你必須做出選擇：是要擁抱 Xcode 的便利性並承擔隨之而來的技術債務，還是信任我們，與我們一起踏上提供更好開發者體驗的旅程。
我們不會讓你失望。
