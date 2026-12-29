---
{
  "title": "キャッシュ",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Xcode、Gradle、Bazel、Elixir、Rust、Struo向けのTuist Cacheでビルド時間を最適化します。"
}
---
# キャッシュ {#cache}

ビルド成果物は環境間で共有されないため、同じコードを何度もビルドし直すことになります。Tuistのキャッシュ機能は成果物をリモートで共有するため、チームやCIはすでにビルド済みのものを再ビルドすることなく、より高速なビルドを実現できます。ローカルおよびリモートのビルドキャッシュがビルドシステム間でどのように機能するか、またXcode自体のキャッシュについては <.localized_link href="/references/concepts/build-cache">ビルドキャッシュとは？</.localized_link>。キャッシュを選択する前にビルドが遅い理由を特定するには、 [遅いビルド](https://tuist.dev/solutions/slow-builds).

キャッシュヒット率が低下した際に通知を受け取るには、<.localized_link href="/guides/features/automations#project-regressions">キャッシュヒット率のオートメーション</.localized_link>を設定してください。.

プロジェクトやデプロイモデルに合ったキャッシュのワークフローを学びましょう。

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **Tuist Runnersで最速**
>
> 使用時は <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>、キャッシュはランナーのプライベートネットワーク上に配置され、開発者マシンが使用するのと同じキャッシュと共有されるため、CIジョブは別途CIキャッシュをウォームアップすることなく、すぐにウォームヒットを得られます。


## アップロードをCIに制限 {#restrict-uploads-to-ci}

アカウント管理者は、CIにキャッシュ成果物のアップロードを許可しつつ、開発者を読み取り専用にできます。アカウントの **キャッシュ** 設定をTuistで開き、 **キャッシュアップロードアクセス** を **CIとアカウントトークンのみ**. その後、ログインセッションで認証されたメンバーは引き続きキャッシュからダウンロードできますが、アップロードにはCI OIDC認証または、次のようなキャッシュ書き込みスコープを持つアカウントトークンが必要です。 `project:cache:write` または `ci`.

この設定は、CIが信頼できるキャッシュプロデューサーであり、ローカルマシンはキャッシュを消費するのみの場合に使用します。この設定はキャッシュのアップロード認可にのみ影響します。
