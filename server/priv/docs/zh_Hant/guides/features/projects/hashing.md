---
{
  "title": "雜湊",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "Tuist 的雜湊功能如何驅動二進位快取與選擇性測試。"
}
---
# 雜湊 {#hashing}

像 <.localized_link href="/guides/features/cache">快取</.localized_link> 或選擇性測試執行等功能，需要一種方法來判斷目標是否已變更。Tuist 會為相依性圖中的每個目標計算雜湊值，以判斷目標是否已變更。該雜湊值是根據以下屬性計算的：

- 目標的屬性（例如名稱、平台、產品等）
- 目標的檔案
- 目標相依性的雜湊值

## 快取屬性 {#cache-attributes}

此外，在計算 <.localized_link href="/guides/features/cache">快取</.localized_link> 的雜湊值時，我們還會對以下屬性進行雜湊計算。

### Swift 版本 {#swift-version}

我們會對執行 `/usr/bin/xcrun swift --version` 指令所取得的 Swift 版本進行雜湊計算，以防止目標與二進位檔案之間因 Swift 版本不一致而導致編譯錯誤。

> [!NOTE]
> **模組穩定性**
>
> 先前版本的二進位快取依賴 `BUILD_LIBRARY_FOR_DISTRIBUTION` 建置設定來啟用 [模組穩定性](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) 並允許搭配任何編譯器版本使用二進位檔案。然而，這會在不支援模組穩定性的目標專案中引發編譯問題。生成的二進位檔案會綁定用於編譯它們的 Swift 版本，且該 Swift 版本必須與用於編譯專案的版本相符。


### 設定 {#configuration}

在計算快取雜湊值時，Tuist 會將每個專案和目標的設定範圍限定為已解析的建置組態。也就是透過 `--configuration` 指定的組態，否則為專案的 `defaultConfiguration`，再否則為第一個 debug 組態。Tuist 會將該組態的名稱、變體、建置設定和組態檔內容，以及套用至該組態的共用基礎設定一起進行雜湊計算。新增、移除或變更其他組態不會影響已解析組態的快取雜湊值。因為只有已解析的組態具有影響，所以使用明確的 `--configuration` 填滿的快取，可以被解析為相同組態而未傳遞該旗標的指令讀取。

## 除錯 {#debugging}

如果你在不同環境或呼叫之間使用快取時發現非確定性行為，這可能與環境之間的差異或雜湊邏輯中的錯誤有關。我們建議遵循以下步驟來除錯此問題：

1. 執行 `tuist hash cache` 或 `tuist hash selective-testing`（<.localized_link href="/guides/features/cache">二進位快取</.localized_link> 或 <.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link> 的雜湊值），複製雜湊值，重新命名專案目錄，然後再次執行該指令。雜湊值應該相符。
2. 如果雜湊值不相符，很可能是產生的專案依賴於環境。請在這兩種情況下執行 `tuist graph --format json` 並比較圖表。或者，產生專案並使用差異比對工具來比較它們的 `project.pbxproj` 檔案，例如 [Diffchecker](https://www.diffchecker.com).
3. 如果雜湊值相同但在不同環境（例如 CI 和本機）之間有所不同，請確保使用相同的 [組態](#configuration) 和 [Swift 版本](#swift-version) 。Swift 版本與 Xcode 版本綁定，因此請確認 Xcode 版本相符。

如果雜湊值仍然具有非確定性，請通知我們，我們可以協助除錯。


> [!NOTE]
> **規劃更佳的除錯體驗**
>
> 提升除錯體驗已列入我們的路線圖。print-hashes 指令由於缺乏理解差異的脈絡，將被更使用者友善的指令取代，新指令會使用樹狀結構來顯示雜湊值之間的差異。
