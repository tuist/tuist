---
{
  "title": "构建洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 构建洞察跟踪 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo 项目的构建性能。"
}
---
# 构建洞察 {#build-insights}

使用构建洞察跟踪本地和 CI 的构建性能。目前支持 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo。如需逐步排查构建缓慢和 CI 成本上升的问题，请参阅 [构建缓慢](https://tuist.dev/solutions/slow-builds) 和 [CI 成本](https://tuist.dev/solutions/ci-costs).

使用<.localized_link href="/guides/features/automations">自动化</.localized_link>在构建失败或构建耗时增加时通知团队。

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

## 记录发布 {#record-a-release}

当分发服务将构建产物提供给用户后，请在流水线中记录此次发布。此命令仅记录已交付的内容，不会发布构建。

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

使用 Build Insights 中的构建 ID、`bazel build` 的调用 ID 或 Struo 构建的运行 ID。Tuist 会在项目配置的构建系统中查找该构建。在记录发布前，请等待构建报告出现。

如果你自托管 Tuist，请在将此命令添加到 CI 之前升级所有服务器副本。旧版客户端可以继续报告构建。只有 `tuist build release` 需要新端点。如果服务器缺少该端点，命令将失败且不会记录发布。

渠道默认为 `production`。你可以分别在 `beta` 和 `production` 渠道报告同一个构建。除非传递 `--released-at 2026-12-16T10:00:00Z`，否则 Tuist 会记录首次报告时间。重试会保留原始时间。为同一构建和渠道指定不同版本或明确时间会返回冲突。Tuist 会将 UTC 时间戳精确到微秒进行比较。

拥有 build-write 权限时，你还可以发送 `PUT /api/projects/acme/mobile/builds/{build_id}/release` 请求，并附带如下 JSON 请求体：`{"version":"3.2.0","channel":"production"}`。拥有 build-read 权限时，可使用 `GET /api/projects/acme/mobile/releases?channel=production` 读取历史记录。按 `channel` 过滤, `version` 或 `build_id`。结果从最新的发布开始。当 `has_more` 为 true 时，将 `page` 从 1 开始递增，以获取接下来的 50 条发布记录。
