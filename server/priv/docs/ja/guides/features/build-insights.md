---
{
  "title": "Build Insights",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuist Build Insightsで、Xcode、Gradle、Bazel、Elixir、Rust、Struoプロジェクトのビルドパフォーマンスを追跡できます。"
}
---
# Build Insights {#build-insights}

Build Insightsで、ローカルおよびCIのビルドパフォーマンスを追跡できます。現在はXcode、Gradle、Bazel、Elixir、Rust、Struoに対応しています。ビルドの遅延やCIコストの増加を段階的に調査するには、 [遅いビルド](https://tuist.dev/solutions/slow-builds) と [CIコスト](https://tuist.dev/solutions/ci-costs).

ビルドの失敗やビルド時間の増加をチームに通知するには、<.localized_link href="/guides/features/automations">Automations</.localized_link>を使用します。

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

## リリースを記録する {#record-a-release}

配信サービスでビルドがユーザーに利用可能になったら、パイプラインでリリースを記録します。このコマンドはリリースされたものだけを記録し、ビルドの公開は行いません。

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Build InsightsのビルドID、`bazel build`の呼び出しID、またはStruoビルドの実行IDを使用します。Tuistはプロジェクトに設定されたビルドシステムでビルドを検索します。リリースを記録する前に、ビルドレポートが表示されるのを待ってください。

Tuistをセルフホストしている場合は、このコマンドをCIに追加する前に、すべてのサーバーレプリカをアップグレードしてください。古いクライアントは引き続きビルドをレポートできます。新しいエンドポイントが必要なのは`tuist build release`だけです。サーバーにエンドポイントがない場合、コマンドはリリースを記録せずに失敗します。

チャネルのデフォルトは`production`です。同じビルドを`beta`と`production`に個別にレポートできます。`--released-at 2026-12-16T10:00:00Z`を渡さない限り、Tuistは最初のレポート時間を記録します。再試行しても元の時間は保持されます。同じビルドとチャネルに対して異なるバージョンや明示的な時間を指定すると、競合が返されます。TuistはタイムスタンプをUTCでマイクロ秒単位で比較します。

build-write権限があれば、`{"version":"3.2.0","channel":"production"}`などのJSONボディを含む`PUT /api/projects/acme/mobile/builds/{build_id}/release`を送信することもできます。build-read権限で履歴を読み取るには、`GET /api/projects/acme/mobile/releases?channel=production`を使用します。`channel`でフィルタ, `version`または`build_id`。結果は最新のリリースから始まります。`has_more`がtrueである間、`page`を1からインクリメントして、次の50件のリリースを取得します。
