---
{
  "title": "發布管道",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist 如何透過 Canary、候選發布和穩定管道發布 CLI，以及如何讓團隊固定使用值得信賴的版本線。"
}
---

# 發布管道 {#release-channels}

Tuist CLI 透過三個具有不同穩定性保證的管道發布。建議的安裝方式是 **穩定** 且推進緩慢：它不會在每次功能合併時都推進，因此升級不再意味著需要吸收一批不相關的變更。早期採用者仍可在 **Canary**, 而 **候選發布** 管道可讓團隊在版本線穩定前進行充分測試。

## 目前發布版本 {#live-release-status}

穩定版升級排定於每週一 UTC 06:00 進行。成功升級後，下一個候選版本將從 `main`切出，後續的金絲雀版本將移至下一個次要版本。請參閱 <.localized_link href="/cli/release/calendar"> 切出，後續的 Canary 版本則推進到下一個次版本。請參閱 </.localized_link> 以了解即將到來的發布窗口和近期發布版本，包括修補程式與回溯移植。

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

##  以了解即將到來的發布窗口和最近的發布版本，包含修補程式和回溯移植。 {#the-channels}

| 各管道 | 管道 | 版本格式 | 發布頻率 |
| --- | --- | --- | --- |
| 、無參數安裝或版本線固定時，會排除預先發布版本，因此你只有在明確要求時才會使用它們。 | `X.Y.0-canary.N` (例如 `4.201.0-canary.42`) | 每次提交至 `main` | 1 週 |
| Release candidate | `X.Y.0-rc.N` (例如 `4.200.0-rc.1`) | 從 `main` 每週一，並進行 ~ 每週一切出，充分測試  | 1 週 |
| Stable | `X.Y.Z` (例如 `4.200.0`, `4.200.1`) |  (例如  | **每週一在充分測試無誤後升級** |

金絲雀與候選版本建置會以預發布版本發布。Mise 和 Homebrew 等工具在解析 `latest`Canary 和候選發布建置會以預先發布版本的形式發布。Mise 和 Homebrew 等工具在解析 

### 、無參數安裝或版本線固定時，會排除預先發布版本，因此你只有在明確要求時才會使用它們。 {#canary}

每次提交至 `main` 會發布一個金絲雀版本。金絲雀版本始終代表 **下一個未發布的次要版本**: 一旦為發佈切出版本線， `main` 會推進至下一個次要版本 (例如，從 `4.200.0-canary.42` 到 `4.201.0-canary.1`）。Canary 是適合早期採用者的頻道，他們希望獲得最早的信號，或者在修復問題進入穩定版之前，驗證你回報或貢獻的修復是否符合預期。

### Release candidate {#release-candidate}

當次要版本準備好發布時，其版本線會凍結在受保護的 `releases/<major>.<minor>.x` 分支並發布為 `X.Y.0-rc.1`。該版本線功能凍結；僅挑選關鍵修復和回歸問題，每個接受的修復都會增加 RC 版本號（`-rc.2`, `-rc.3`，…）。觀察期順利結束後，該版本線會晉升為穩定版。

### Stable {#stable}

Stable 是建議使用的頻道，也是所有文件所指向的頻道。穩定的次要版本（`X.Y.0`) 僅在候選版本通過充分測試後才會發布，並且它會 **不會** 在新功能合併至 `main` 時推進。補丁（`X.Y.1`, `X.Y.2`，…）在穩定版本線上僅包含回溯修復，絕不包含新功能。

## 選擇版本 {#choosing-a-version}

使用 <.localized_link href="/guides/install-tuist">Mise</.localized_link> (建議)：

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

使用 Homebrew 時， `brew install --formula tuist` 始終安裝最新的穩定版；預發布版本不會透過 formula 發布。

## 建議策略 {#recommended-strategy}

1. **固定到穩定版本線**, 例如 `tuist@4.200`。該版本線僅接收回溯修復，絕不包含新功能，因此日常升級風險極低。
2. **審慎採用新功能。** 當你準備好使用下一個次要版本時，請在候選版本管道上進行充分測試，然後將版本鎖定移至新的穩定版本線。
3. **嘗試 Canary** 在非關鍵環境中，如果你是希望盡早取得最新動態的早期採用者。

## 支援與回溯 {#support-and-backports}

任何時候都有兩個穩定版本線受到積極維護：

| 版本線 | 接收 |
| --- | --- |
| 當前 (`X.Y.x`) | ) |
| 回歸問題與安全性修復`X.(Y-1).x`) | 前一版 ( |
| ) | 僅限關鍵與安全性修復 |

修正會首先進入 `main` (金絲雀)。回歸問題與安全性修正會回溯移植至目前的穩定版本線，而前一個版本線僅接收關鍵與安全性修正。其他錯誤修正不會回溯移植；它們會隨下一個次要版本發布。當新版本線升級為穩定版時，目前的版本線會變成「前一個」，而原本的「前一個」版本線將停止接收回溯移植。

無論使用哪個管道，Tuist 伺服器都能保持 <.localized_link href="/cli/compatibility">相容</.localized_link> 與過去 3 個月內發布的任何 CLI 相容，因此只要在此期間內升級，將版本鎖定在穩定版本線就不會讓你超出支援窗口。
