---
title: Elixir 快取
titleTemplate: ":title · 快取 · 指南 · Tuist"
description: 為你的 Elixir 專案啟用相依性快取，並繼續使用 Mix。
---

# Elixir 快取

Tuist 會在本地端與 CI 建置間重複使用已編譯的相依性。只需啟用一次，
然後繼續使用 `mix compile` 和 `mix test`.

## 設定

按照 <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">開始使用 Elixir</.localized_link> 。共用設定可讓相依性快取與建置及測試洞察並行運作；無需額外的快取設定。

`cache: true` 會自動選取支援的 Hex 與 Git 相依性；你不需要
列出它們。原生/自訂編譯與本機相依性會繼續
透過 Mix 正常執行。你應用程式的原始碼檔案不會被快取。

## 照常建置

```sh
mix compile
mix test
```

當相依性需要編譯時，Tuist 會先檢查本機快取，再檢查共用的
遠端快取。若未命中，則會正常編譯並將結果儲存以供未來建置使用。
Mix 認為是最新的已選取且支援的相依性，會視為本機
快取命中，前提是其編譯輸出存在且有效；無需進行快取查詢
。如果驗證或快取無法使用，Mix 仍會正常編譯。

## 查看快取命中

開啟 **Mix 快取** 在你的專案儀表板中，查看命中率、傳輸量與最近的
建置。選取建置的 **Mix 快取** 分頁，查看哪些工作命中或未命中。
**CAS 輸出** 會顯示實際的遠端下載與上傳；本機命中不會產生
遠端傳輸記錄。重複使用已為最新的輸出有助於提高命中率
，但不會產生傳輸位元組、還原延遲或預估節省的時間。

若要嘗試還原，請清除支援的相依性之編譯輸出並再次建置：

```sh
mix deps.clean nimble_options --build
mix compile
```

將 `nimble_options` 替換為你專案中已
填入快取的相依性。保持相同的 Mix 環境與編譯器設定。

## 僅在必要時自訂

大多數專案可以繼續使用 `cache: true`。請使用關鍵字清單來處理例外情況：

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **額外編譯時輸入：** 使用 `inputs: ["schemas"]`
  以及環境變數使用 `env: ["COMPILER_OPTION"]`.
- **僅限本機：** 設定 `remote: false`.
- **無遠端上傳：** 設定 `upload: false`. 伺服器權限仍會控制存取權。
- **停用快取：** 設定 `cache: false`.

> [!IMPORTANT]
> 編譯過程可執行任意 Elixir 程式碼。宣告額外的輸入項並
> 排除那些包含依賴時間或網路的程式碼，或必須在
> 每次建置時執行的副作用的相依性。快取產物可能包含機密，且快取寫入者為
> 受信任的程式碼產生者：請勿將快取寫入憑證授予不受信任的工作。

如需瞭解相依性選取、跨不同檢出路徑的重用、疑難排解
及實作細節，請參閱
<.localized_link href="/guides/features/cache/elixir-advanced">進階 Elixir 快取設定</.localized_link>.
