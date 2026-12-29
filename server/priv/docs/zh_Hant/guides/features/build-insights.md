---
{
  "title": "建置洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 建置洞察追蹤 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo 專案的建置效能。"
}
---
# 建置洞察 {#build-insights}

使用建置洞察追蹤本機與 CI 的建置效能。目前支援 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo。如需逐步調查建置緩慢與 CI 成本上升的問題，請參閱 [建置緩慢](https://tuist.dev/solutions/slow-builds) 與 [CI 成本](https://tuist.dev/solutions/ci-costs).

使用 <.localized_link href="/guides/features/automations">自動化</.localized_link> 在建置失敗或建置時間增加時通知團隊。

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

## 記錄發布 {#record-a-release}

散發服務讓使用者取得建置後，請在管線中記錄發布。此指令僅記錄已交付的內容，不會發布建置。

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

使用 Build Insights 中的建置 ID、`bazel build` 的呼叫 ID，或是 Struo 建置的執行 ID。Tuist 會在專案設定的建置系統中查詢該建置。請等待建置報告出現後，再記錄發布。

如果你自行託管 Tuist，請在將此指令新增至 CI 前，升級所有伺服器副本。舊版客戶端可以繼續回報建置。只有 `tuist build release` 需要新的端點。如果伺服器缺少此端點，指令將會失敗且不會記錄發布。

頻道預設為 `production`。你可以分別在 `beta` 和 `production` 上回報相同的建置。除非你傳入 `--released-at 2026-12-16T10:00:00Z`，否則 Tuist 會記錄第一次回報的時間。重試會保留原始時間。對相同的建置和頻道使用不同的版本或明確時間會傳回衝突。Tuist 會將 UTC 時間戳記比較至微秒級別。

擁有 build-write 權限後，你也可以傳送 `PUT /api/projects/acme/mobile/builds/{build_id}/release`，並附上 JSON 主體，例如 `{"version":"3.2.0","channel":"production"}`。若要使用 build-read 權限讀取歷史記錄，請使用 `GET /api/projects/acme/mobile/releases?channel=production`。依 `channel` 篩選, `version` 或 `build_id`。結果會從最新的發布開始列出。當 `has_more` 為 true 時，將 `page` 從 1 開始遞增，以取得接下來的 50 個發布。
