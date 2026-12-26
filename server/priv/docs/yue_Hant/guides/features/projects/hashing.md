---
{
  "title": "雜湊",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuist 嘅雜湊功能點樣驅動 Binary Caching 同選擇性測試。"
}
---
# 雜湊 {#hashing}

例如 <.localized_link href="/guides/features/cache">快取</.localized_link> 或選擇性測試執行等功能，都需要一種方法嚟判斷 target 有冇改變。Tuist 會為依賴圖中嘅每個 target 計算雜湊值，以判斷 target 有冇改變。雜湊值係根據以下屬性計算嘅：

- Target 嘅屬性（例如名稱、平台、產品等）
- Target 嘅檔案
- Target 依賴項嘅雜湊值

## 快取屬性 {#cache-attributes}

另外，喺計算 <.localized_link href="/guides/features/cache">快取</.localized_link>嘅雜湊值時，我哋仲會雜湊以下屬性。

### Swift 版本 {#swift-version}

我哋會雜湊透過執行指令 `/usr/bin/xcrun swift --version` 取得嘅 Swift 版本，以防止 target 同 binary 之間因為 Swift 版本唔一致而導致編譯錯誤。

> [!NOTE]
> **模組穩定性**
>
> 舊版 Binary Caching 依賴 `BUILD_LIBRARY_FOR_DISTRIBUTION` 建置設定嚟啟用 [模組穩定性](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) 並允許使用任何編譯器版本嘅 binary。不過，呢個設定會喺唔支援模組穩定性嘅 target 專案中引起編譯問題。產生嘅 binary 會綁定用嚟編譯佢哋嘅 Swift 版本，而且 Swift 版本必須同用嚟編譯專案嘅版本一致。


### 組態 {#configuration}

計算快取雜湊值時，Tuist 會將每個專案同 target 嘅設定範圍限定喺已解析嘅建置組態。即係用 `--configuration` 指定嘅組態，否則係專案嘅 `defaultConfiguration`，再唔係就係第一個 debug 組態。Tuist 會將該組態嘅名稱、變體、建置設定同組態檔案內容，連同套用嘅共用基礎設定一齊雜湊。新增、移除或更改其他組態唔會影響已解析組態嘅快取雜湊值。因為只有已解析嘅組態先至重要，所以用明確 `--configuration` 填入嘅快取，可以被解析到相同組態嘅指令讀取，而唔需要傳遞該旗標。

## 除錯 {#debugging}

如果你喺跨環境或多次執行快取時發現非確定性行為，可能係因為環境差異或者雜湊邏輯有 bug。我哋建議你跟住以下步驟嚟除錯：

1. 執行 `tuist hash cache` 或 `tuist hash selective-testing`（即 <.localized_link href="/guides/features/cache">Binary Caching</.localized_link> 或 <.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link> 的雜湊值），複製雜湊值，重新命名專案目錄，然後再次執行指令。雜湊值應保持一致。
2. 如果雜湊值唔同，好大機會係產生嘅專案受環境影響。喺兩種情況下分別執行 `tuist graph --format json`，然後比較兩個依賴圖。或者，產生專案，再用 diff 工具（例如 比較佢哋嘅 `project.pbxproj` 檔案。 [Diffchecker](https://www.diffchecker.com).
3. 如果雜湊值相同但喺唔同環境（例如 CI 同本機）有差異，確保相同嘅 [組態](#configuration) 同 [Swift 版本](#swift-version) 。Swift 版本同 Xcode 版本掛鉤，所以請確認 Xcode 版本一致。

如果雜湊值仍然係非確定性，請話我哋知，我哋可以協助除錯。


> [!NOTE]
> **計劃提供更佳嘅除錯體驗**
>
> 改善除錯體驗已經列入我哋嘅路線圖。缺乏上下文嚟理解差異嘅 print-hashes 指令，將會被一個更人性化嘅指令取代，該指令會使用樹狀結構嚟顯示雜湊值之間嘅差異。
