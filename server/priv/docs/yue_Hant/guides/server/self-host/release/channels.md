---
{
  "title": "發佈渠道",
  "titleTemplate": ":title | 自行託管 | Server | 指南 | Tuist",
  "description": "Tuist 點樣透過 canary、release candidate 同 stable 渠道發佈 server 同 Kura Docker images，以及點樣將你嘅部署鎖定喺你可以信任嘅版本線。"
}
---

# 發佈渠道 {#release-channels}

Tuist server 同 Kura cache server 透過三個具有唔同穩定性保證嘅 GHCR image 渠道發佈。建議安裝嘅渠道係 **stable** 每週更新一次：佢唔會每次有功能合併到 `main` 時都推進，所以升級唔再意味著要吸收一批無關嘅改動。早期採用者仍然可以喺 **canary**, 同 **release candidate** 渠道讓你喺即將推出嘅版本線變為 stable 之前進行測試同驗證。

Server 同 Kura 都跟住同一個每週班次，並且同 <.localized_link href="/cli/release/channels">Tuist CLI 嘅發佈時間表</.localized_link>同步推進.

## 目前版本 {#live-release-status}

下方顯示咗每個元件嘅目前版本。請參閱<.localized_link href="/guides/server/self-host/release/calendar">發佈日曆</.localized_link>以了解即將到來嘅發佈窗口同近期版本，包括修補程式同回溯移植。

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## 各渠道 {#the-channels}

| 渠道 | 版本格式 | 更新頻率 | 更新 `:latest`? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N`（例如 `1.351.0-canary.5`) | 每次提交到 `main` | 否，需明確選擇加入 |
| Release candidate | `X.Y.0-rc.N`（例如 `1.351.0-rc.1`) | 每週一從 `main` 切出，進行驗證 ~1 週 | 否，需明確選擇加入 |
| Stable | `X.Y.Z`（例如 `1.350.2`, `1.351.0`) | 驗證順利後每週一升級 | **是** |

Canary 同 release candidate 版本會作為 GitHub prereleases 發佈。任何喺解析 `:latest` 時排除 prereleases 嘅工具都會跳過佢哋，所以你只有明確指定先會使用到其中一個。

### Canary {#canary}

每次提交到 `main` 都會發佈一個 canary image。Canary 永遠代表 **下一個未發佈嘅 minor 版本**: ，一旦切出版本線準備發佈，`main` 就會推進到下一個 minor 版本（例如從 `1.350.0-canary.42` 到 `1.351.0-canary.1`）。Canary 係最適合用喺模擬生產環境嘅 staging 環境嘅渠道，可以讓你最早收到退化嘅信號，或者喺修復到達 stable 之前驗證你回報嘅修復是否符合預期。

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Release candidate {#release-candidate}

當 minor 版本準備發佈時，佢嘅版本線會被凍結喺受保護嘅 `releases/server-<major>.<minor>.x`（或 `releases/kura-<major>.<minor>.x`）分支上，並作為 `X.Y.0-rc.1` 發佈。版本線嘅功能會被凍結；只有關鍵修復同退化會被 cherry-pick 到上面，每個被接受嘅修復都會迭代 release candidate（`-rc.2`, `-rc.3` 等）。驗證期順利結束後，版本線會喺下週一升級到 stable。

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Stable {#stable}

Stable 係建議使用嘅渠道，亦係所有文件指向嘅渠道。只有當 release candidate 順利完成驗證後，先會發佈 stable minor 版本（`X.Y.0`），而且佢 **唔會** 當新功能合併到 `main` 時推進。修補版本（`X.Y.1`, `X.Y.2` 等）喺穩定分支只包含回溯修復，絕對唔會有新功能。`:latest` 只喺穩定版推進時先會更新。

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## 星期一班次 {#the-monday-train}

逢星期一 UTC 06:00，三個組件嘅發佈班次會同步啟動：

1. **06:00 UTC** — 推進任務會執行。每次都會推進最新仲未穩定嘅候選發佈分支（通常係上個星期一切出嘅分支），如果冇就咩都唔做。
2. **每次推進完成後** — 候選發佈任務會從 `main` 切出下一個分支，所以剛切出嘅分支唔會喺同一次執行中被推進。

推進失敗會暫停切出：系統只會揀選最新穩定版之上最高嘅候選發佈分支，所以如果喺失敗後繼續切出新分支，會令未發佈嘅分支孤立。下一個星期一會自動重試被暫停嘅分支。

## 鎖定頻道 {#pinning-a-channel}

喺你嘅部署清單、Helm values 或者 Docker Compose 檔案入面鎖定你想要嘅特定標籤。例如使用 Helm chart：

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

`ghcr.io/tuist/tuist` 同 `ghcr.io/tuist/kura` 上嘅 `:latest` 會追蹤最新穩定版，只喺星期一推進時先會更新。鎖定 `:latest` 可以讓你享受每週穩定更新嘅節奏而唔使手動更新標籤；鎖定特定版本則可以完全控制升級時機。

## 建議策略 {#recommended-strategy}

設立呢啲頻道係為咗將「取得最新修復」同「取得最新功能」解耦。一個安全又省力嘅預設做法係：

1. **將生產環境鎖定喺穩定次版本分支**, 例如 `ghcr.io/tuist/tuist:1.351`。該分支只會接收回溯修復，絕對唔會有新功能，所以日常升級風險極低。當你準備好採用下一個次版本時，再更新鎖定版本。
2. **喺 canary 或特定候選發佈標籤上運行 staging 環境。** Staging 環境可以攔截原本會影響用戶嘅退化問題，而且 staging 追蹤嘅內容越接近 `main`，你就越早發現問題。喺目前候選發佈分支上運行 staging 環境係個好好嘅折衷方案：佢會測試下個星期一就會變成穩定版嘅確切內容。
3. **追蹤 [Server 變更日誌](/changelog) 了解實際發佈咗啲咩。** 每次穩定版推進都會喺度公佈，並附上成功合併嘅 pull request 清單。

如果你寧願喺新功能變成穩定版時自動推送到生產環境，就將生產環境保持喺 `:latest`。不過要注意，該標籤每週一早上都會更新，所以請相應安排你嘅部署時間。

## 回溯修復 {#backports}

任何時候都會有兩個穩定嘅 server（同 Kura）分支受到積極維護：目前分支會接收退化同安全修復嘅回溯 pull request，而上一個分支只會接收關鍵同安全修復。較舊嘅分支唔會進行回溯修復；請升級到受維護嘅分支以獲取修復。當新分支推進為穩定版時，原本嘅目前分支會變成「上一個」，而原本嘅「上一個」分支就會停止接收回溯修復。

回溯修復會按需切出，作為 `X.Y.(Z+1)` 修補版本發佈。佢哋永遠唔會更新 `:latest`.
