---
{
  "title": "Runners",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "Tuist Runners 係為 GitHub Actions、Buildkite、GitLab CI 同 Bitrise 提供嘅托管 macOS 同 Linux 執行器，快取同運算資源放置喺一齊，並同你嘅本機共享。"
}
---
# Runners {#runners}

Tuist Runners 係為你嘅 GitHub Actions、Buildkite、GitLab CI 同 Bitrise 流水線提供嘅托管 macOS 同 Linux 執行器。唔使喺 CI 供應商嘅托管機器上運行 job，你只需要將 job 指向 Tuist <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>，佢就會喺 Tuist 嘅機群上運行，緊貼你團隊已經用緊嘅同一個 <.localized_link href="/guides/features/cache">快取</.localized_link>，唔使安裝 runner agent，亦唔使維護基礎設施。想喺轉換機器前了解咩因素影響你嘅 CI 賬單，請睇 [CI 成本](https://tuist.dev/solutions/ci-costs).

採用佢哋通常只需要改動 job 嘅一行設定：

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Linux 上嘅 Android 模擬器 {#android-emulators}

Linux runner 透過 `/dev/kvm` 喺每個 profile 提供硬件加速虛擬化，因此 x86_64 Android 模擬器（包括 Gradle Managed Devices）無需額外設定即可運行。如要安裝模擬器並喺幾秒內從快照啟動，請參閱 <.localized_link href="/guides/features/runners/android-emulators">Android 模擬器</.localized_link>.

## 並行限制 {#concurrency-limits}

每個帳戶喺 macOS 同 Linux 上都有獨立嘅 vCPU 同記憶體並行限制。喺 Tuist 接受 job 之前，佢會將 job 嘅 <.localized_link href="/guides/features/runners/profiles#machine-shapes">machine shape</.localized_link> 同目前喺該平台上運行嘅所有 job 進行對比。只有當 vCPU 同記憶體都符合剩餘容量時，job 先會啟動；否則佢會保持排隊狀態，直到有可用容量。一個平台上嘅工作永遠唔會消耗另一個平台嘅容量。

Air 帳戶嘅並發限制係固定嘅：兩個標準 macOS 任務（16 vCPU / 48 GB）同 Linux 上嘅 16 vCPU / 64 GB。Pro 同 Enterprise 帳戶嘅起步限制係六個標準 macOS 任務（48 vCPU / 144 GB）同 Linux 上嘅 64 vCPU / 128 GB，Tuist 會根據經常性用量，以及最近排入佇列但無法同活躍 runner 一併執行嘅工作，自動增加預留空間。當限制較低（最多 12 個標準 macOS 任務，或 Linux 上嘅 128 vCPU / 512 GB）時，限制可以每小時調整一次，預留空間足以容納帳戶在過去一小時內同時執行或排入佇列嘅最大工作量，再額外增加四分一作為緩衝。超過呢個水平後，每日最多調整一次，每次最多增加 50%，直至達到安全上限，確保突然嘅流量激增唔會帶來無限並發。自動調整只會提高限制：現有嘅授權同合約最低容量都會保留。較高嘅帳戶限制並唔保證有即時可用嘅機器。

Runners 儀表板嘅 **「並行」** 部分顯示每小時獲准使用嘅 vCPU 同記憶體峰值，並用階梯線顯示每小時開始時已知嘅限制。紅柱達到該歷史閾值；佢哋本身並唔能證明 job 有等待。一小時內嘅增加可能會使其峰值高於該時段開始時嘅線。當前限制同每個圖表一齊顯示。歷史追蹤開始前嘅時段冇限制線，而唔係假設嘅歷史值。

如果工作流繼續喺安全上限排隊， [聯絡我哋](mailto:contact@tuist.dev) ，提供你嘅帳戶代號、平台同預期並行工作負載，等我哋可以檢視所需容量。

## 互動存取 {#interactive-access}

當 job 被認領或運行時，你可以喺佢嘅 runner 上開啟 shell 或觀看佢嘅畫面，例如檢查失敗嘅 build 或卡住嘅模擬器。兩者都需要可以附加到 runner 嘅角色； **Viewer** 角色唔得。

Tuist 自行啟動嘅 Job 權限更為嚴格，猶如 GitLab 嘅受保護分支。<.localized_link href="/guides/features/workflows">Workflows</.localized_link> 執行或遠端建構嘅 Job 只會對啟動者開放，因此由 token 或 agent（無人手動啟動）觸發嘅 Job，將不會對其他任何人開放。由 push 至 default branch 觸發嘅 run 所產生嘅 Job，或接收咗 secrets 嘅 Job，只會對有權更改帳戶 secrets 嘅人員開放。有權更改 secrets 嘅人員可以查閱任何相關 Job。

| | 儀表板 | CLI | 平台 |
| --- | --- | --- | --- |
| Shell | **終端機** 分頁喺 job 頁面 | `tuist runner ssh <job>` | macOS 同 Linux |
| Screen | **VNC** 分頁喺 job 頁面 | `tuist runner vnc <job>` | macOS |

兩個指令都接受 Tuist runner job URL、GitHub Actions job URL 或 GitHub Actions workflow job ID：

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` 透過 Tuist 伺服器喺 `127.0.0.1` 上提供 job 嘅畫面，並持續運行直到你用 Ctrl-C 停止佢。佢會印出俾你嘅 VNC 檢視器使用嘅一次性密碼，並喺 macOS 上用「畫面共享」開啟畫面。使用 `--no-open` 連接其他檢視器，例如 Linux 上嘅 TigerVNC 或 Remmina，並使用 `--port` 選擇本機端口而唔係使用空閒端口。

工作結束時存取就會終止。如果想保留機器作除錯用，可以喺你想檢查嘅步驟之後，加一個等待嘅步驟，例如 `sleep 1800`。

## 網絡存取 {#network-access}

工作可以建立連接至公共互聯網嘅出站連線。私人位址範圍 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) 會被封鎖，而且 runner 唔會接受任何入站連線。

| 平台 | 出站連接埠 |
| --- | --- |
| Linux | TCP 22 (SSH)、80 (HTTP) 同 443 (HTTPS)，加上 DNS |
| macOS | 所有連接埠 |

SSH 涵蓋 `git@` 依賴、SSH 子模組、部署金鑰，以及 `ssh` 或 `scp` 部署。如果 Linux 工作流需要其他出站連接埠， [聯絡我哋](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo 圖動作 {#struo-graph-actions}

<a id="once-graph-actions"></a>

當帳戶啟用遠端執行並伺服器廣播相容嘅 worker 功能時，Struo 可以喺 Tuist 嘅 Linux worker 上執行符合資格嘅圖表指令動作。呢個係動作層級嘅執行，同上面嘅 CI 提供者工作分開。請參閱 <.localized_link href="/guides/features/runners/struo">Struo 遠端執行</.localized_link> 了解設定、映像需求同相容性檢查。

## 點解要用 Tuist Runners {#why-tuist-runners}

大部分 CI runner 提供者會透過提供更強大嘅機器同持久快取嚟加快工作速度，通常係掛載返你 CI 執行環境嘅共享磁碟區。呢個做法有幫助，但磁碟區只係一個磁碟：佢只會攜帶之前 CI 執行碰巧留下嘅內容。佢唔會進行複製，將最新嘅建構產物保留喺靠近執行建構嘅位置，亦都無法延伸到代碼被建構嘅其他位置。

建構已經唔再只發生喺一個地方。同一份代碼會喺開發者筆電、CI 環境，以及越來越多由編碼代理同其他自動化環境中編譯。Tuist Runners 嘅唔同之處在於，無論你使用咩建構系統，佢哋都共享同一個 <.localized_link href="/guides/features/cache">快取</.localized_link>，而呢啲環境都已經喺度讀寫呢個快取。隊友喺筆電上預熱嘅產物、代理產生嘅產物，或者之前建構留低嘅產物，喺 runner 上都會命中，反之亦然。冇獨立嘅 CI 快取需要預熱，而且速度提升亦都唔限於 CI。

除此以外，快取同 runner 放置喺同一個私人網絡上，所以快取讀寫會保持喺內部並靠近運算資源，而唔係跨越公共互聯網。

總結嚟講：

- **跨所有環境共享** Runner 讀寫嘅快取同你嘅開發者機器、CI 同編碼代理一樣，所以任何地方完成嘅工作都可以為所有地方嘅快取預熱。
- **與運算資源同置** 快取流量會保留喺 runner 旁邊嘅內部網絡，而唔係經過公共入口。
- **快照會使用 runner 嘅儲存空間。** <.localized_link href="/guides/features/snapshots">快照</.localized_link>映像檔會上傳至 runner 本身嘅儲存空間，並從中下載。
- **統一系統，而非拼湊而成** 快取、<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>, <.localized_link href="/guides/features/test-sharding">測試分片</.localized_link>同 <.localized_link href="/guides/features/build-insights">建構洞察</.localized_link>都針對同一個專案同帳戶運行，所以 runner 唔係一個獨立嘅建構數據孤島。
