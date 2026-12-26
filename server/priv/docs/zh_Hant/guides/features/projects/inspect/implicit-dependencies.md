---
{
  "title": "隱式匯入",
  "titleTemplate": ":title · 檢視 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用 Tuist 找出隱式匯入。"
}
---
# 隱式匯入 {#implicit-imports}

為了降低使用原生 Xcode 專案維護 Xcode 專案圖的複雜度，Apple 將建置系統設計為允許隱式定義相依性。這意味著產品（例如 App）可以相依於框架，即使沒有明確宣告該相依性。在小型規模下這沒問題，但隨著專案圖的複雜度增加，這種隱式特性可能會導致增量建置不可靠，或是影響預覽或程式碼自動完成等編輯器功能。

問題在於你無法防止隱式相依性的發生。任何開發者都可以在 Swift 程式碼中加入 `import` 陳述式，從而建立隱式相依性。這就是 Tuist 發揮作用的地方。Tuist 提供了一個指令，透過靜態分析專案中的程式碼來檢查隱式相依性。以下指令將輸出專案的隱式相依性：

```bash
tuist inspect dependencies --only implicit
```

如果該指令偵測到任何隱式匯入，它將以非零的結束代碼退出。

> [!TIP]
> **在 CI 中驗證**
>
> 我們強烈建議在每次將新程式碼推送到上游時，將此指令作為<.localized_link href="/guides/integrations/continuous-integration">持續整合</.localized_link>指令的一部分來執行。


> [!WARNING]
> **並非所有隱式情況都能被偵測到**
>
> 由於 Tuist 依賴靜態程式碼分析來偵測隱式相依性，因此可能無法捕捉所有情況。例如，Tuist 無法理解程式碼中透過編譯器指示詞進行的條件式匯入。

