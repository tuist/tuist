---
{
  "title": "Runners",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "Tuist Runners 是專為 GitHub Actions、Buildkite、GitLab CI 和 Bitrise 提供的受管 macOS 與 Linux 執行環境，其快取與運算資源共置，並與你的本機共用。"
}
---
# Runners {#runners}

Tuist Runners 是專為你的 GitHub Actions、Buildkite、GitLab CI 和 Bitrise 管線提供的受管 macOS 與 Linux 執行環境。無需將作業執行在 CI 供應商的主機上，只需將作業指向 Tuist <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>，它就會在 Tuist 的叢集上執行，緊鄰團隊已使用的同一個<.localized_link href="/guides/features/cache">快取</.localized_link>，無需安裝 runner agent，也無需維護基礎設施。若要了解在更換機器前是什麼因素影響你的 CI 帳單，請參閱 [CI 成本](https://tuist.dev/solutions/ci-costs).

採用它們通常只需對作業進行單行變更：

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

## Linux 上的 Android 模擬器 {#android-emulators}

Linux 執行器在每個設定檔中都透過 `/dev/kvm` 提供硬體加速虛擬化，因此 x86_64 Android 模擬器（包含 Gradle Managed Devices）無需額外設定即可執行。若要在幾秒內安裝模擬器並從快照啟動，請參閱 <.localized_link href="/guides/features/runners/android-emulators">Android 模擬器</.localized_link>.

## 並行限制 {#concurrency-limits}

每個帳號在 macOS 和 Linux 上都有獨立的 vCPU 和記憶體並行限制。在 Tuist 接受作業前，它會根據該平台上目前執行的所有作業，檢查作業的<.localized_link href="/guides/features/runners/profiles#machine-shapes">機器規格</.localized_link>。只有當其 vCPU 和記憶體都符合剩餘容量時，作業才會啟動；否則它會保持佇列狀態，直到容量可用。一個平台上的工作絕不會消耗另一個平台的容量。

Air 帳戶具有固定的並行上限：2 個標準 macOS 作業 (16 vCPU / 48 GB) 以及 Linux 上的 16 vCPU / 64 GB。Pro 與 Enterprise 帳戶的初始並行上限為 6 個標準 macOS 作業 (48 vCPU / 144 GB) 及 Linux 上的 64 vCPU / 128 GB，且 Tuist 會根據常態使用量及無法與運作中執行器同時執行的近期排隊作業，自動增加緩衝空間。當上限較低時 (最多 12 個標準 macOS 作業，或 Linux 上的 128 vCPU / 512 GB)，上限最多每小時可調升一次，調升後的空間足以容納帳戶在過去一小時內同時執行或排隊的最高工作量，並額外增加四分之一的緩衝空間。超過此數值後，上限最多每天調升一次，且每次調升幅度最多為 50%，直至達到安全上限，因此突發需求不會帶來無限的並行能力。自動調整只會提高上限：現有的授權配額與合約保證的最低容量均會保留。較高的帳戶上限並不保證有立即可用的執行器。

「 **並行** 」區塊顯示每小時接受的 vCPU 和記憶體使用量峰值，並附有每小時開始時已知限制的階梯線。紅色長條圖表示達到了該歷史閾值；它們本身並不能證明作業曾等待。一小時內的增加可能會使其峰值高於該時段起始線。目前限制會顯示在每個圖表旁。在開始追蹤歷史記錄之前的期間沒有上限線，而非假設的歷史值。

如果工作流在安全上限處持續排隊， [請與我們聯絡](mailto:contact@tuist.dev) ，並提供你的帳號代號、平台和預期並行工作負載，以便我們檢視所需容量。

## 互動式存取 {#interactive-access}

當作業被認領或執行時，你可以在其 runner 上開啟 shell 或觀看其螢幕，例如檢查失敗的建置或卡住的模擬器。這兩者都需要可以附加到 runner 的角色； **Viewer** 角色則無法。

Tuist 自行啟動的作業權限控管更為嚴格，類似 GitLab 中的受保護分支。<.localized_link href="/guides/features/workflows">Workflows</.localized_link> 執行或遠端建置的作業僅對啟動它的人員開放，因此若由權杖或無人介入的代理程式啟動，則不對其他任何人開放。若作業是由推送至預設分支所觸發，或接收了機密，則僅限能夠變更帳戶機密的人員才能開啟。能夠變更機密的人員可以開啟其中任何一項作業。

| | 儀表板 | CLI | 平台 |
| --- | --- | --- | --- |
| Shell | **Terminal** 分頁 | `tuist runner ssh <job>` | macOS 和 Linux |
| Screen | **VNC** 分頁 | `tuist runner vnc <job>` | macOS |

這兩個指令都會接受 Tuist runner 作業 URL、GitHub Actions 作業 URL 或 GitHub Actions 工作流作業 ID：

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` 透過 Tuist 伺服器在 `127.0.0.1` 上提供作業的螢幕畫面，並持續執行直到你使用 Ctrl-C 停止它。它會為你的 VNC 檢視器列印一次性密碼，並在 macOS 上於「螢幕分享」中開啟畫面。使用 `--no-open` 可連線至其他檢視器（如 Linux 上的 TigerVNC 或 Remmina），並使用 `--port` 選擇本機連接埠，而非使用空閒的連接埠。

存取權限在工作結束時終止。若需保留機器進行偵錯，請在你想要檢查的步驟之後，新增一個等待步驟，例如 `sleep 1800`。

## 網路存取 {#network-access}

工作可以開啟連往公開網際網路的出站連線。私有位址範圍 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) 會遭到封鎖，且 Runner 不接受任何入站連線。

| 平台 | 出站連接埠 |
| --- | --- |
| Linux | TCP 22 (SSH)、80 (HTTP) 和 443 (HTTPS)，以及 DNS |
| macOS | 所有連接埠 |

SSH 涵蓋 `git@` 相依性、SSH 子模組、部署金鑰以及 `ssh` 或 `scp` 部署。若 Linux 工作流程需要其他出站連接埠， [請與我們聯絡](mailto:contact@tuist.dev).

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

## Struo 圖形動作 {#struo-graph-actions}

<a id="once-graph-actions"></a>

當帳戶啟用遠端執行且伺服器廣播相容的 Worker 功能時，Struo 可以在 Tuist 的 Linux Worker 上執行符合條件的圖形命令動作。這是動作層級的執行，與上述 CI 提供者提供的工作分開。如需設定、映像檔需求和相容性檢查，請參閱 <.localized_link href="/guides/features/runners/struo">Struo 遠端執行</.localized_link>。

## 為什麼選擇 Tuist Runners {#why-tuist-runners}

大多數 CI Runner 提供者透過提供更強大的機器和持久快取（通常是掛載回 CI 執行環境的共用磁碟區）來加速工作。這確實有幫助，但磁碟區只是個磁碟：它只攜帶先前 CI 執行所留下的任何內容。它不會被複製以將最新的建置產物保留在建置執行處附近，也永遠無法延伸到程式碼被建置的其他位置。

建置不再只發生在單一位置。相同的程式碼會在開發者的筆記型電腦、CI 環境，以及越來越多的程式碼代理和其他自動化環境中編譯。Tuist Runners 的不同之處在於，無論你使用何種建置系統，它們都與所有這些環境共用相同的 <.localized_link href="/guides/features/cache">快取</.localized_link>，這些環境都從中讀取和寫入。隊友在筆記型電腦上預熱的產物、代理產生的產物，或是先前建置留下的產物，在 Runner 上都會是快取命中，反之亦然。沒有需要額外預熱的獨立 CI 快取，且加速效果不僅限於 CI。

除此之外，快取與 Runner 共同配置在同一個私有網路上，因此快取的讀寫保持在內部並靠近運算資源，而不需要跨越公開網際網路。

總結來說：

- **跨所有環境共用。** Runner 與你的開發者機器、CI 和程式碼代理讀寫相同的快取，因此在任何位置完成的工作都能讓所有位置的快取預熱。
- **與運算資源共同配置。** 快取流量保留在 Runner 旁邊的內部網路上，而不是透過公開入口。
- **快照使用執行器的儲存空間。** <.localized_link href="/guides/features/snapshots">快照</.localized_link>映像檔會上傳至執行器本身的儲存空間，並從中下載。
- **整合為一，而非額外附加。** 快取、<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>, <.localized_link href="/guides/features/test-sharding">測試分片</.localized_link>和 <.localized_link href="/guides/features/build-insights">建置洞察</.localized_link>皆針對相同的專案和帳戶執行，因此 Runner 不是建置資料的獨立資訊孤島。
