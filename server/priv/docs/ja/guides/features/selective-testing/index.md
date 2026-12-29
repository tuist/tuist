---
{
  "title": "選択的テスト",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuistの選択的テストにより、最新の変更の影響を受けるテストのみを実行し、継続的インテグレーションでのフィードバックを数秒で得ることができます。"
}
---
# 選択的テスト {#selective-testing}

プロジェクトが拡大するにつれ、プッシュごとにすべてのテストを実行することは現実的でなくなります。Tuistの選択的テストは、変更の影響を受ける可能性のあるテストのみを実行するため、CIでのフィードバックを数秒で得ることができます。シャーディングや遅いテストの修正など、テスト時間を短縮するその他の方法については、以下を参照してください。 [遅いテスト](https://tuist.dev/solutions/slow-tests).

Tuistは、変更が影響を与える可能性のある範囲を、以下の2つの方法のいずれかで判断します。

- **ハッシュによる判断** 生成されたXcodeプロジェクトでは、Tuistは各テストターゲットとその依存関係を<.localized_link href="/guides/features/projects/hashing">ハッシュアルゴリズム</.localized_link>でハッシュ化し、すでにハッシュが一致したターゲットをスキップします。
- **カバレッジによる判断** Tuistは、過去のテスト実行で各テストがどのファイルを実行したかを記録し、直近のフル実行以降に変更されたコードを含むテストのみを実行します。どのテストでも実行されなかった変更ファイル（READMEなど）の場合、テストは選択されません。

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## ブランチルール {#branch-rules}

カバレッジベースの選択には完全な実行が必要です。すべてのテストを実行してベースラインとし、後続の実行と比較します。また、各テストが実行した内容を記録します。ブランチルールにより、TuistはCIの実行ごとに、テストを選択して実行するか、すべて実行してそのエビデンスを記録するかを判断できます。プロジェクトごとに1回だけ、ダッシュボードの **プロジェクト設定 → テスト選択** で設定します。CIはすべてのブランチで同じコマンドを実行します。

> [!IMPORTANT]
> **ブランチルールには最新のクライアントが必要です**
>
> 実行は、以下のバージョン以降でプロジェクトのブランチルールに従います。
>
> | クライアント | バージョン |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1以降 |
> | Hexパッケージ (`tuist_ex`) | 1.8.0以降 |
> | Gradleプラグイン | 0.33.0以降 |
> | Struo | 4.1.0以降 |
>
> Xcodeプロジェクトでは、Swift Testingスイートは、TestCoverageAttribution 0.6.0以降の`.coverageAttribution`トレイトを用いて、各テストの実行内容を記録します。古いクライアントはルールに完全に従わず、指定されたカバレッジレベルを無視します。また、生成されたXcodeプロジェクトでは、ルールでフル実行が要求されている場合でも、ハッシュが一致してすでにパスしたターゲットをスキップし続けます。このような実行の **選択的テスト** タブには「すべてのテストを実行するよう設定されていますが、変更されていないモジュールはスキップされました」と表示されます。クライアントを更新するか、各プロジェクトタイプのガイドの手動セットアップの項に記載されている手順に従って、ご自身でフル実行を設定してください。

### ルールの決定方法 {#how-rules-decide}

各ルールはパターンでブランチに一致し、1つのモードを選択します。実行のブランチに一致する最初のルールが決定します。最後のルールである **その他のすべてのブランチ**, は、すべてのブランチに一致し、常に最後に配置され、削除できません。

| モード | 実行の動作 |
| --- | --- |
| **すべてのテストを実行** | すべてのテストが実行され、ソースファイルごとに基本的なカバレッジが計測されます。テストごとの記録は行われません。 |
| **すべてのテストを実行し、必要に応じてエビデンスを記録** | すべてのテストが実行されます。エビデンス選択の更新が必要な場合、実行は各テストが実行した内容も記録します。 |
| **テストを選択** | 変更の影響を受ける可能性のあるテストのみが実行され、ソースファイルごとに基本的なカバレッジが計測されます。 |
| **Tuistに決定させる** | エビデンスの更新が必要な場合は、すべてのテストが実行され、実行内容が記録されます。それ以外の場合は、影響を受けるテストのみが実行されます。 |

Tuistは、実行が対象とするテストについて、以下のいずれかが当てはまる場合にエビデンスを更新します（例：1つのプラットフォーム上のXcodeスキーム）。

- ベースラインがまだ存在しません。
- ベースライン以降に追跡対象のファイルが変更されました。
- ベースラインが計測したファイルの10%以上が変更されました。それ以外のファイル（モノレポ内の別のプロジェクトのファイルなど）はカウントされません。
- 過去24時間以内に、各テストの実行内容を記録した実行がありません。
- 変更された1つのファイルがベースラインのテストの25%以上で実行されたため、選択的実行のたびにそれらのテストが再実行されてしまいます。

これらのしきい値はTuistによって設定されたものです。設定は変更できず、変更される可能性があります。カバレッジ自体はプロジェクトの設定に従います。ルールは、カバレッジをオンにした実行がテストごとまたはソースファイルごとに記録するかどうかを決定するだけで、カバレッジをオフにした実行は何も記録しません。

パターンはグロブです。`**`はスラッシュを跨ぎ、`*`と`?`はブランチ名の1つのセグメント内に留まります。Tuistが認識するブランチを表す2つのトークンがあります。

- `{default_branch}`はプロジェクトのデフォルトブランチです。
- `{long_lived_branches}`はプロジェクトの長期ブランチのいずれかです。

**長期ブランチ** Git履歴、コードカバレッジ、テスト選択においてデフォルトブランチと同様に動作します。つまり、それらの実行がベースラインとなり、他のブランチはそれらに対して選択を行えます。デフォルトブランチは常に長期ブランチの1つです。

ブランチ名を **ブランチを確認** に入力すると、どのルールがその実行を決定し、どのような動作をするかを確認できます。

### デフォルトの設定 {#default-setup}

変更を加えない場合、デフォルトブランチはすべてのテストを実行し、必要に応じてエビデンスを記録します。そして、他のすべてのブランチは選択的テストを行います。これは、プルリクエストを1つのデフォルトブランチにマージするチームに適しています。

![デフォルトブランチを全テスト実行および必要に応じたエビデンス記録に設定し、他のすべてのブランチをテスト選択に設定したブランチルール](/images/guides/features/selective-testing/branch-rules-default.png)

### デフォルトブランチに直接プッシュするチーム {#push-to-default-branch-setup}

プルリクエストを使わずにデフォルトブランチに直接コミットをプッシュするチームも、 **Tuistに決定させる**. ほとんどのプッシュは選択的テストを行い、Tuistは必要に応じてすべてのテストを実行し、エビデンスの更新が必要なタイミングを記録します。モノレポの場合、リポジトリ内の他のプロジェクトへのコミットは10%の閾値にカウントされないため、全テスト実行のトリガーにはなりません。

![デフォルトブランチをTuistに決定させる設定にし、他のすべてのブランチをテスト選択に設定したブランチルール](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### リリースブランチ {#release-branches-setup}

`release/**`を長期ブランチとして追加すると、リリースブランチは独自のベースラインを保持するようになります。次に、ルールを`{long_lived_branches}`に向けます。1つのルールでデフォルトブランチとすべてのリリースブランチをカバーできます。

![release/を含むブランチルール** を長期ブランチとして設定し、1つのルールですべての長期ブランチにおいて全テストを実行してエビデンスを記録し、ブランチを確認でrelease/6.2が一致していることを示す](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### マージキュー {#merge-queue-setup}

マージキューは変更がマージされる前に各変更をテストするため、その実行ではすべてのテストを実行する必要があります。ブランチは短期間存在するだけなので、エビデンスを記録したり長期ブランチになったりする必要はありません。GitHubのマージキューの場合、`gh-readonly-queue/**`に対するルールを **すべてのテストを実行**:

![gh-readonly-queue/に対するブランチルール** 全テスト実行に設定し、ブランチを確認でマージキューのブランチが一致していることを示す](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### 実行の決定内容 {#what-a-run-decided}

実行の出力には、ルールによって決定された内容が示されます。たとえば「プロジェクトのブランチルールにより、このブランチでは全テストが実行されます」などです。ダッシュボードでは、テスト実行の **選択的テスト** タブには、実行の選択結果の数値の下に、ルールが何を決定したか、そしてその理由が表示されます。

![テスト実行の選択的テストタブ。追跡対象のファイルがベースライン以降に変更されたため全テストを実行して各実行内容を記録したことが表示されており、「ブランチルールを表示」ボタンがある](/images/guides/features/selective-testing/run-decision.png)

**ブランチルールを表示** をクリックすると、タブの **設定** セクションが開きます。このセクションには、実行時に問い合わせた時点のルールが一覧表示され、そのブランチに一致したルールがマークされます。

![テスト実行の選択的テストタブの設定セクション。ブランチルールが一覧表示されており、デフォルトブランチのルールが一致したものとしてマークされている](/images/guides/features/selective-testing/run-config.png)

### ルールのオーバーライド {#overriding-the-rules}

> [!WARNING]
> **明示的な設定はブランチルールより優先されます**
>
> 実行の選択的テストを無効にする（`--no-selective-testing`または`TUIST_TEST_SELECTIVE_TESTING=0`）と、ルールの設定に関係なくすべてのテストが実行されます。`TUIST_TEST_COVERAGE_SCOPE`またはプロジェクトの設定で`scope`を指定してカバレッジスコープを自分で設定すると、そのスコープが保持されます。ルールに決定を任せる場合は、両方とも未設定のままにします。

各プロジェクトタイプのガイドでこれらの設定について説明されており、上記のバージョンより古いクライアントで全テスト実行を設定する方法も記載されています。
