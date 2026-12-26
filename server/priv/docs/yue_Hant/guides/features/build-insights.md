---
{
  "title": "組建洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 組建洞察追蹤 Xcode、Gradle、Bazel、Elixir、Rust 同 Struo 專案嘅組建效能。"
}
---
# 組建洞察 {#build-insights}

使用組建洞察追蹤本地同 CI 組建效能。目前支援 Xcode、Gradle、Bazel、Elixir、Rust 同 Struo。如需逐步調查組建緩慢同 CI 成本上升嘅問題，請參閱 [組建緩慢](https://tuist.dev/solutions/slow-builds) 同 [CI 成本](https://tuist.dev/solutions/ci-costs).

用 <.localized_link href="/guides/features/automations">Automations</.localized_link> 喺 build 失敗或者 build 時間增加時通知你嘅團隊。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode scheme post-action timings, build settings, and build metadata in the Tuist dashboard."
    link="/guides/features/build-insights/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Track build insights in Tuist generated projects with custom schemes."
    link="/guides/features/build-insights/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle task timing and cache effectiveness with the Tuist Gradle plugin."
    link="/guides/features/build-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel command duration, cache totals, and critical-path diagnostics through the Build Event Protocol."
    link="/guides/features/build-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track how long your Elixir project takes to compile, its warnings, and the files that hold a build back."
    link="/guides/features/build-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo command duration, observed rustc invocations, and compiler diagnostics with the Tuist CLI."
    link="/guides/features/build-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Follow runs live and inspect graph actions, durations, failures, and cache decisions."
    link="/guides/features/build-insights/struo"
/>
</.home_cards>

## 記錄發佈 {#record-a-release}

當你嘅分發服務將 build 提供畀用戶後，請喺你嘅 pipeline 記錄呢次發佈。呢個指令只會記錄已發佈嘅內容，並唔會實際發佈 build。

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

請使用 Build Insights 中嘅 build ID、`bazel build` 嘅 invocation ID，或 Struo build 嘅 run ID。Tuist 會喺專案配置嘅 build 系統中查找該 build。請等待 build 報告出現後，先記錄發佈。

如果你自行託管 Tuist，請喺將此指令加入 CI 前，升級所有伺服器副本。舊版客戶端可以繼續回報 build。只有 `tuist build release` 需要新嘅端點。如果伺服器缺少呢個端點，指令將會失敗並且唔會記錄發佈。

channel 預設為 `production`。你可以分別喺 `beta` 同 `production` 上回報同一個 build。除非你傳入 `--released-at 2026-12-16T10:00:00Z`，否則 Tuist 會記錄首次回報嘅時間。重試會保留原始時間。若對同一個 build 同 channel 使用唔同嘅版本或明確嘅時間，將會返回衝突。Tuist 會以微秒為單位比較 UTC 時間戳。

擁有 build-write 權限後，你仲可以發送 `PUT /api/projects/acme/mobile/builds/{build_id}/release`，並附上如 `{"version":"3.2.0","channel":"production"}` 嘅 JSON body。若擁有 build-read 權限以讀取歷史記錄，請使用 `GET /api/projects/acme/mobile/releases?channel=production`。可透過 `channel` 進行篩選, `version` 或 `build_id`。結果會由最新嘅發佈開始顯示。當 `has_more` 為 true 時，將 `page` 從 1 開始遞增，以獲取接下來嘅 50 個發佈。
