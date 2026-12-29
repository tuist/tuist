---
{
  "title": "隱式匯入",
  "titleTemplate": ":title · 檢查 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用 Tuist 找出隱式匯入。"
}
---
# 隱式匯入 {#implicit-imports}

為咗減輕用原生 Xcode 專案維護 Xcode 專案依賴圖嘅複雜度，Apple 設計咗一個允許隱式定義依賴嘅編譯系統。即係一個產品（例如 App）可以依賴一個框架，即使冇明確聲明該依賴。喺小規模下，咁樣做冇問題，但隨著專案依賴圖變得越來越複雜，隱式依賴可能會導致增量編譯變得不穩定，或者影響預覽或程式碼自動完成等編輯器功能。

問題在於你無法阻止隱式依賴嘅發生。任何開發者都可以喺佢哋嘅 Swift 程式碼中加入 `import` 語句，從而產生隱式依賴。呢個時候 Tuist 就派上用場。Tuist 提供咗一個指令，透過靜態分析你專案中嘅程式碼嚟檢查隱式依賴。以下指令會輸出你專案嘅隱式依賴：

```bash
tuist inspect dependencies --only implicit
```

如果指令偵測到任何隱式匯入，佢會以非零嘅結束代碼退出。

> [!TIP]
> **喺 CI 驗證**
>
> 我哋強烈建議每次有新程式碼推送到上游時，都將呢個指令作為你<.localized_link href="/guides/integrations/continuous-integration">持續整合</.localized_link>指令嘅一部分嚟執行。


> [!WARNING]
> **並非所有隱式情況都會被偵測到**
>
> 由於 Tuist 依賴靜態程式碼分析嚟偵測隱式依賴，所以可能無法捕捉所有情況。例如，Tuist 無法理解程式碼中透過編譯器指示進行嘅條件式匯入。

