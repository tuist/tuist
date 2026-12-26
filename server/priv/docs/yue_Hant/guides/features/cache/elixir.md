---
title: Elixir 快取
titleTemplate: ":title · 快取 · 指南 · Tuist"
description: 為你嘅 Elixir 專案啟用依賴快取，並繼續使用 Mix。
---

# Elixir 快取

Tuist 會喺本機同 CI 建置之間重用已編譯嘅依賴。只需啟用一次，
然後繼續使用 `mix compile` 同 `mix test`.

## 設定

按照 <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">開始使用 Elixir</.localized_link> 。共用設定可一併啟用依賴快取以及建置同測試洞察，無需額外設定快取。

`cache: true` 會自動選取受支援嘅 Hex 同 Git 依賴；你無需
逐個列出。原生/自訂編譯同本機依賴會繼續
透過 Mix 正常進行。你應用程式嘅原始碼檔案唔會被快取。

## 如常建置

```sh
mix compile
mix test
```

當依賴需要編譯時，Tuist 會先檢查本機快取，再檢查共用
遠端快取。若快取未命中，則會正常編譯並將結果儲存供日後建置使用。
Mix 認為係最新嘅已選取且受支援嘅依賴，會算作本機
快取命中，前提係其編譯輸出存在且有效；無需進行快取查詢
。如果驗證或快取無法使用，Mix 仍會正常編譯。

## 查看快取命中

開啟 **Mix 快取** 喺你專案嘅儀表板中查看命中率、傳輸量同近期
建置。選取某個建置嘅 **Mix 快取** 分頁，查看邊啲工作命中或未命中。
**CAS 輸出** 顯示實際嘅遠端下載同上傳；本機命中唔會產生
遠端傳輸記錄。重用已係最新嘅輸出會計入命中率
，但唔會有傳輸位元組、還原延遲或預計節省時間。

如要嘗試還原，請清除受支援依賴嘅編譯輸出並重新建置：

```sh
mix deps.clean nimble_options --build
mix compile
```

將 `nimble_options` 替換為你專案中使用且已經
填入快取嘅依賴。保持相同嘅 Mix 環境同編譯器設定。

## 僅於需要時自訂

大部分專案可以保留 `cache: true`。使用關鍵字清單處理例外情況：

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **額外編譯時輸入：** 使用 `inputs: ["schemas"]`
  及使用 `env: ["COMPILER_OPTION"]`.
- **僅限本機：** set `remote: false`.
- **無遠端上傳：** set `upload: false`。伺服器權限仍控制存取。
- **停用快取：** set `cache: false`.

> [!IMPORTANT]
> 編譯可以執行任意 Elixir 程式碼。宣告額外輸入並
> 排除其依賴時間或網路的程式碼，或副作用必須
> 在每次建置時執行的依賴。快取產物可能包含機密，且快取寫入者為
> 受信任的程式碼產出者：請勿將快取寫入憑證授予不受信任的作業。

關於依賴選擇、跨不同檢出路徑的重用、疑難排解
及實作細節，請參閱
<.localized_link href="/guides/features/cache/elixir-advanced">進階 Elixir 快取設定</.localized_link>.
