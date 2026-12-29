---
{
  "title": "Build Insights",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Track build performance for Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects with Tuist Build Insights."
}
---
# Build Insights {#build-insights}

Use Build Insights to track local and CI build performance. It currently supports Xcode, Gradle, Bazel, Elixir, Rust, and Struo. For a step-by-step investigation of slow builds and rising CI costs, see [Slow builds](https://tuist.dev/solutions/slow-builds) and [CI costs](https://tuist.dev/solutions/ci-costs).

Use <.localized_link href="/guides/features/automations">Automations</.localized_link> to notify your team when a build fails or build times increase.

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

## Record a release {#record-a-release}

After your distribution service makes a build available to users, record the release in your pipeline. This command only records what shipped. It doesn't publish the build.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Use the build ID from Build Insights, the invocation ID for `bazel build`, or the run ID for a Struo build. Tuist looks up the build in the project's configured build system. Wait for the build report to appear before recording a release.

If you self-host Tuist, upgrade all server replicas before adding this command to CI. Older clients can continue reporting builds. Only `tuist build release` needs the new endpoint. If the server lacks it, the command fails without recording a release.

The channel defaults to `production`. You can report the same build on `beta` and `production` separately. Tuist records the first report time unless you pass `--released-at 2026-12-16T10:00:00Z`. Retrying preserves the original time. A different version or explicit time for the same build and channel returns a conflict. Tuist compares timestamps in UTC to the microsecond.

With build-write access, you can also send `PUT /api/projects/acme/mobile/builds/{build_id}/release` with a JSON body such as `{"version":"3.2.0","channel":"production"}`. To read history with build-read access, use `GET /api/projects/acme/mobile/releases?channel=production`. Filter by `channel`, `version` or `build_id`. Results start with the newest release. Increment `page` from 1 while `has_more` is true to fetch the next 50 releases.
