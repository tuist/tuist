---
{
  "title": "發佈渠道",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist 如何透過 Canary、Release Candidate 同 Stable 渠道發佈 CLI，以及如何將你嘅團隊鎖定喺你信得過嘅版本線。"
}
---

# 發佈渠道 {#release-channels}

Tuist CLI 透過三個具備不同穩定性保證嘅渠道發佈。建議嘅安裝方式係 **stable** 並且推進速度較慢：唔會每次合併功能時都推進，因此升級唔再意味著要應付一批不相關嘅變更。早期採用者仍然可以喺 **canary**, 同埋 **release candidate** 渠道讓團隊喺版本線穩定前進行預先測試。

## 目前發佈版本 {#live-release-status}

穩定版發佈排程於每週一 UTC 06:00 進行。成功嘅排程發佈後，下一個候選版本會從 `main`，隨後嘅 canary 版本會移至下一個次版本。請參閱 <.localized_link href="/cli/release/calendar">發佈日曆</.localized_link> 了解即將到來嘅時間窗口同近期發佈，包括修補程式同回溯版本。

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

## 各渠道 {#the-channels}

| 渠道 | 版本格式 | 更新頻率 | 預設解析？ |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (例如 `4.201.0-canary.42`) | 每次提交至 `main` | 否 — 需明確啟用 |
| Release candidate | `X.Y.0-rc.N` (例如 `4.200.0-rc.1`) | 截取於 `main` 每週一，預先測試 ~1 週 | 否 — 需明確啟用 |
| Stable | `X.Y.Z` (例如 `4.200.0`, `4.200.1`) | 每週一經過完整測試後升級 | **是** |

Canary 同候選版本建置會以預發佈版本發佈。Mise 同 Homebrew 等工具喺解析時會排除預發佈版本 `latest`、全新安裝或版本線鎖定時會排除預發佈版本，所以你只有明確指定先會使用到呢啲版本。

### Canary {#canary}

每次提交至 `main` 會發佈一個 canary。Canary 永遠代表 **下一個未發佈嘅 minor**: 一旦為發佈而切出版本線， `main` 會推進至下一個次版本 (例如，從 `4.200.0-canary.42` 到 `4.201.0-canary.1`）。Canary 係適合早期採用者嘅頻道，佢哋想獲得最早期嘅信號，或者喺修復到達 stable 之前，驗證你報告或貢獻嘅修復是否如預期運作。

### Release candidate {#release-candidate}

當次版本準備好發佈時，其版本線會被凍結至受保護嘅 `releases/<major>.<minor>.x` 分支並發佈為 `X.Y.0-rc.1`。該分支會凍結功能；只會 cherry-pick 關鍵修復同 regression，每個獲接納嘅修復都會遞增 RC（`-rc.2`, `-rc.3`，…）。經過穩定測試期順利結束後，該分支會升級至 stable。

### Stable {#stable}

Stable 係推薦嘅頻道，亦係所有文件指向嘅頻道。穩定嘅 minor 版本（`X.Y.0`) 僅喺候選版本預先測試順利後才會發佈，並且會 **唔會** 喺新功能合併至 `main` 時推進。Patch（`X.Y.1`, `X.Y.2`，…）喺 stable 分支上只包含 backport 嘅修復，絕無新功能。

## 選擇版本 {#choosing-a-version}

使用 <.localized_link href="/guides/install-tuist">Mise</.localized_link> (建議)：

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

使用 Homebrew， `brew install --formula tuist` 永遠安裝最新穩定版；預發佈版本唔會透過 formula 發佈。

## 推薦策略 {#recommended-strategy}

1. **鎖定至 stable 分支**, 例如 `tuist@4.200`。該分支只接收 backport 嘅修復，絕無新功能，因此日常升級保持低風險。
2. **審慎採用新功能** 當你準備好使用下一個次版本時，請喺候選版本渠道進行預先測試，然後將你嘅版本鎖定移至新嘅穩定版本線。
3. **試用 canary** 喺非關鍵環境中，如果你係希望盡早獲取最新動態嘅早期採用者。

## 支援與 backport {#support-and-backports}

任何時候都有兩個 stable 分支受到積極維護：

| 版本線 | 接收 |
| --- | --- |
| 目前（`X.Y.x`) | Regression 同安全修復 |
| 上一個（`X.(Y-1).x`) | 僅限關鍵同安全修復 |
| 更舊版本 | 無 - 請升級至受維護嘅版本線 |

修復會首先進入 `main` (canary)。回歸問題同安全修復會回溯至目前嘅穩定版本線，而上一個版本線僅接收關鍵同安全修復。其他錯誤修復唔會回溯；佢哋會隨下一個次版本發佈。當新版本線升級至穩定版時，原本嘅目前版本線會變成「上一個」，而原本嘅「上一個」版本線會停止接收回溯版本。

無論使用邊個渠道，Tuist 伺服器都會保持 <.localized_link href="/cli/compatibility">兼容</.localized_link> 同過去 3 個月內發佈嘅任何 CLI 相容，因此只要喺該期間內升級，鎖定喺穩定版本線就唔會令你超出支援窗口。
