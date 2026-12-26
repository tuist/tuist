---
{
  "title": "發布管道",
  "titleTemplate": ":title | 自行託管 | Server | 指南 | Tuist",
  "description": "Tuist 如何透過 canary、release candidate 和 stable 管道發布 server 和 Kura Docker 映像檔，以及如何將部署固定在你信賴的版本線。"
}
---

# 發布管道 {#release-channels}

Tuist server 和 Kura 快取伺服器透過三個具有不同穩定性保證的 GHCR 映像檔管道發布。建議的安裝方式是 **stable** 每週更新一次：它不會在每次功能合併到 `main` 時都推進，因此升級不再意味著需要吸收一批不相關的變更。早期採用者仍然可以在 **canary**, 和 **release candidate** 管道上執行每次提交的建置，而該管道讓你在即將發布的版本線成為穩定版之前進行預先測試。

Server 和 Kura 都遵循相同的每週發布週期，並與 <.localized_link href="/cli/release/channels">Tuist CLI 的發布時程</.localized_link>同步發布.

## 目前版本 {#live-release-status}

以下顯示每個元件的目前版本。請參閱<.localized_link href="/guides/server/self-host/release/calendar">發布日曆</.localized_link>以了解即將到來的發布時間和最近的發布，包括修補程式和回溯移植。

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## 發布管道 {#the-channels}

| 管道 | 版本格式 | 更新頻率 | 推進 `:latest`? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (例如 `1.351.0-canary.5`) | 每次提交至 `main` | 否，需明確選擇加入 |
| Release candidate | `X.Y.0-rc.N` (例如 `1.351.0-rc.1`) | 每週一從 `main` 分支切出，進行預先測試 ~1 週 | 否，需明確選擇加入 |
| Stable | `X.Y.Z` (例如 `1.350.2`, `1.351.0`) | 在預先測試順利完成後，每週一晉升為穩定版 | **是** |

Canary 和 release-candidate 建置會以 GitHub 預發布版本發布。任何在解析 `:latest` 時排除預發布版本的工具都會跳過它們，因此你只有在明確要求時才會使用到這些版本。

### Canary {#canary}

每次提交至 `main` 都會發布一個 canary 映像檔。Canary 永遠代表 **下一個未發布的次要版本**: 一旦版本線被切出發布，`main` 就會推進到下一個次要版本 (例如，從 `1.350.0-canary.42` 到 `1.351.0-canary.1`)。Canary 是適合用於鏡像生產環境的預備環境的管道，能讓你盡早獲得回歸問題的訊號，或在你回報的修正到達穩定版之前，驗證其行為是否符合預期。

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Release candidate {#release-candidate}

當次要版本準備發布時，其版本線會被凍結並推送到受保護的 `releases/server-<major>.<minor>.x` (或 `releases/kura-<major>.<minor>.x`) 分支，並發布為 `X.Y.0-rc.1`。該版本線的功能已凍結；只有關鍵修正和回歸問題會被挑選合併，每個被接受的修正都會迭代發布候選版本 (`-rc.2`, `-rc.3` 等)。在預先測試階段順利結束後，該版本線會在隔週一晉升為穩定版。

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Stable {#stable}

Stable 是建議使用的管道，也是所有文件所指向的版本。只有在發布候選版本順利完成預先測試後，才會發布穩定次要版本 (`X.Y.0`)，且它會 **不** 不會在新功能合併至 `main` 時推進。修補版本 (`X.Y.1`, `X.Y.2` 等) 在穩定版本線上僅包含回溯修復，絕不包含新功能。`:latest` 僅在穩定版本推進時移動。

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## 週一發布列車 {#the-monday-train}

每週一 UTC 06:00，三個元件的發布列車會同步啟動：

1. **06:00 UTC** — 推進作業開始執行。每次會推進最新且尚未穩定的候選發布版本線（通常是上週一建立的版本線），若無則不執行任何操作。
2. **每次推進完成後** — 候選發布作業會從 `main` 建立下一個版本線，因此剛建立的版本線絕不會在同一次執行中被推進。

推進失敗會暫停建立作業：系統只會挑選最新穩定版本之上最高的候選發布版本線，因此在失敗時繼續建立下一個版本線會導致未發布的版本線被擱置。下週一會自動重試被擱置的版本線。

## 鎖定頻道 {#pinning-a-channel}

在部署資訊清單、Helm values 或 Docker Compose 檔案中鎖定所需的特定標籤。例如，使用 Helm chart：

```yaml
server:
  image:
    repository: ghcr.io/tuist/tuist
    tag: "1.350.2"          # Pinned to a stable patch
    # tag: "1.351.0-rc.1"   # Or opt into a release candidate to soak it
    # tag: "1.351.0-canary.5" # Or opt into a specific canary build

kuraRuntime:
  image:
    repository: ghcr.io/tuist/kura
    tag: "0.54.0"           # Same three channels apply to Kura
```

同時使用 `ghcr.io/tuist/tuist` 和 `ghcr.io/tuist/kura` 的 `:latest` 會追蹤最新穩定版本，且僅在週一推進時移動。鎖定 `:latest` 可讓你無需更新標籤即可享有每週穩定發布的節奏；鎖定特定版本則可讓你完全掌控升級時機。

## 建議策略 {#recommended-strategy}

這些頻道的存在是為了讓你可以將「取得最新修復」與「取得最新功能」解耦。安全且低成本的預設做法是：

1. **將生產環境鎖定在穩定的次版本線**, 例如 `ghcr.io/tuist/tuist:1.351`。該版本線僅接收回溯修復，絕不包含新功能，因此日常升級的風險極低。當你準備採用下一個次版本時，再更新鎖定的版本。
2. **在 canary 或特定的候選發布標籤上執行預發布環境。** 預發布環境能攔截原本會影響使用者的回歸問題，且預發布環境追蹤的版本越接近 `main`，就能越早發現這些問題。在目前的候選發布版本線上建立預發布環境是個很好的折衷方案：它能充分測試下週一將成為穩定版本的確切位元組。
3. **追蹤 [伺服器更新日誌](/changelog) 以了解實際發布的內容。** 每次穩定版本推進都會在此公告，並附上納入的拉取請求清單。

如果你希望新功能在穩定後自動推送到生產環境，請讓生產環境保持使用 `:latest`。但請注意，該標籤每週一早上會推進，因此請相應地安排部署時間。

## 回溯修復 {#backports}

任何時候都有兩條穩定的伺服器（和 Kura）版本線受到積極維護：目前的版本線會以回溯修復拉取請求的形式接收回歸和安全修復，而前一個版本線僅接收關鍵和安全修復。較舊的版本線不會進行回溯修復；請升級至受維護的版本線以接收修復。當新版本線推進為穩定版本時，原本的「目前」版本線會變成「前一個」，而原本的「前一個」版本線則停止接收回溯修復。

回溯修復會視需求以 `X.Y.(Z+1)` 修補版本的形式建立。它們永遠不會移動 `:latest`.
