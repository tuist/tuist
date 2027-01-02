---
{
  "title": "コードカバレッジ",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "テスト実行ごとに、各ファイルおよび各コミットの行カバレッジを追跡します。"
}
---
# コードカバレッジ {#code-coverage}

コードカバレッジは、テストがコードのどの行を実行したかを示します。Tuistはすべてのテスト実行のカバレッジをアップロードし、ファイル単位およびプロジェクト全体において、コミットごとの実行結果を1つの数値に集約します。これにより、ダッシュボードでコミットごとにカバレッジの推移を追跡できます。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## ブランチ {#branches}

この **コードカバレッジ** ページはデフォルトブランチで開きます。このブランチドロップダウンには、カバレッジが取得されているもののプルリクエストが作成されたことのないブランチや、プロジェクトの長期ブランチも、プルリクエストの有無に関わらず表示されます。

プルリクエストの起点となるリリースブランチなど、リストにブランチを残しておくには、 **プロジェクト設定 → テスト選択 → 長期ブランチ**, 名前（`develop`）またはパターン（`release/**`）で追加します。パターンは<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>と同じようにブランチにマッチします。`*`と`?`はスラッシュ内に留まり、`**`はスラッシュを跨ぎます。

ドロップダウンには最大100個のブランチが表示されます。デフォルトブランチ、次に長期ブランチ、そしてその他のブランチの順で、各グループ内で最も最近測定されたものが先に表示されます。その他のすべてのブランチのカバレッジも引き続き収集され、それぞれのコミットやプルリクエストに表示されます。

## プルリクエストコメント {#pull-request-comments}

プロジェクトが<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>に接続されている場合、Tuistの実行レポートのプルリクエストコメントには「Coverage」セクションが含まれます。このセクションは、プルリクエストの最新コミットのすべてのテスト実行が報告され、各ビルドシステムのガイドに記載されているように `tuist coverage complete` や `mix tuist.coverage.complete` などでパイプラインの完了が通知されると表示されます。それまでは、セクションにカバレッジがまだ収集中であることが表示されます。

![プルリクエストコメントのCoverageセクション。全体およびパッチのカバレッジと、どのテストでもカバーされていない変更行を表示しています](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

このセクションには以下の項目が表示されます。

- **全体**: 該当コミットにおけるプロジェクトのカバレッジと、プルリクエストのベースコミットからの変化。ベースコミットに完全なカバレッジがない場合、Tuistはベースブランチ上でその直前にある完全なカバレッジを持つ最も近いコミットと比較し、どのコミットと比較したかを表示します。
- **パッチ**: プルリクエストで追加または変更された行のカバレッジ。実行可能なコードのみが対象となり、コメント、空行、削除された行は除外されます。変更された行に実行可能なコードがない場合、その旨が行に表示されます。
- **モジュール**: 複数のモジュールを持つプロジェクトにおける、各モジュールのカバレッジ、その変化、および変更行に占める割合。複数のモジュールにコンパイルされるファイルは、それぞれのモジュールの集計対象となります。
- **どのテストでもカバーされていない変更行**: カバーされていない変更行を含む各変更ファイルと、確認すべき行番号。
- **カバレッジが最も変化したファイル**: カバレッジが変動したファイル。プルリクエストで変更されていないファイルも含まれます。

パッチカバレッジには追加の設定は不要です。Tuistは、すでに把握しているコミットとGitHubによる2つのコミットの比較から、変更された行を特定します。これはプルリクエストが分岐したコミットに対して測定されるため、その後ベースブランチにマージされたコミットは変更としてカウントされません。選択的テストによりプルリクエストの以前のプッシュで実行されたテストがスキップされた場合でも、それらのテストがカバーする変更行は引き続きカバー済みとしてカウントされます。

## カバレッジゲートルール {#coverage-gate-rules}

カバレッジゲートルールは、これらの数値を各プルリクエストの`tuist/coverage`チェックに変換し、 [必須ステータスチェック](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) にできます。 **Code coverage gate** を **プロジェクト設定 → Code coverage**, 次にルールを設定します。この機能をオフにしているか、ルールが設定されていないプロジェクトではチェックは実行されません。このチェックはGitHub上のリポジトリでのみ利用できます。

各ルールは、 **プロジェクト** または **1つのモジュール**, に、Code Coverageに表示される名前で適用されます。大文字と小文字は区別されません。Xcodeモジュールの名前は拡張子の有無にかかわらず機能するため、`Core`のルールは`Core.framework`にも適用されます。プロジェクトと各モジュールには1つのルールを設定できます。ルールは以下のいずれかをチェックします。

| チェック項目 | 比較対象 |
| --- | --- |
| **最小カバレッジ** | プロジェクトまたはモジュールのカバレッジ |
| **カバレッジの低下** | ベースコミットからプロジェクトまたはモジュールが失ったパーセンテージポイント |
| **最小パッチカバレッジ** | プルリクエストが変更した行のカバレッジ |

パッチカバレッジは、プルリクエストで変更された実行可能行の数が設定した最小サイズを下回る場合はスキップされるため、小さな変更で1行カバーされていなくても失敗しません。

各チェックには、プルリクエストを失敗させる値と警告のみを出す値があり、どちらかは空にできます。警告はマージをブロックしません。たとえば、最小カバレッジが75%未満で失敗し90%未満で警告、カバレッジの低下が0ポイント超で警告するプロジェクトルールの場合、プロジェクトのカバレッジを75%未満にするプルリクエストのみをブロックします。

モジュールのルールは、プルリクエストがそのモジュールに影響を与える場合、つまりモジュールのファイルのいずれかを変更する場合に適用されます。プルリクエストがテストを変更する場合、カバレッジが変動したモジュールも影響を受けたとみなされるため、テストの削除もチェックされます。ルールがないモジュールは単独でチェックされることはありません。チェックでコミットにモジュールのカバレッジがないと言われた場合は、ルール内の名前とCode Coverage内の名前を比較してください。

カバレッジゲートを **Code coverage gate** を無効にしてもルールは保持されるため、後で再び有効にできます。GitHubでこのチェックが必須になっている場合は、まずその必須設定を解除してください。レポートされない必須チェックはマージをブロックします。

このチェックは、パイプラインが完了を通知すると（コメントと同様に）、または新しいレポートがないまま2時間経過すると報告されます。ルールを判断できない場合、たとえばコミットのカバレッジが不完全である場合や、完全なカバレッジを持つベースコミットがない場合は、チェックはその旨を表示し、マージをブロックしません。パイプラインが完了を通知しても、テスト実行からカバレッジが報告されない場合も同様です。

失敗したルールを無視してマージするには、GitHubのチェックで **Accept** をクリックします。リポジトリへの書き込みアクセス権を持つ誰でもこれを行えますが、設定で選択したGitHubユーザーのみに制限することもできます。これはそのコミットにのみ適用され、次のプッシュでは再度チェックされます。

複数のTuistプロジェクトが1つのリポジトリに接続されている場合、最初にゲートを設定したプロジェクトが`tuist/coverage`として報告され、他のプロジェクトは`tuist/coverage (project)`として報告されます。設定ページには、必須にするための名前が表示されます。

プライベートリポジトリでは、チェックとパッチカバレッジのために、Tuist GitHub Appが次の対象に対する読み取り専用アクセス権を持っている必要があります **コンテンツ**. その権限の追加前にAppがインストールされていた場合は、GitHub OrganizationのオーナーがAppのインストール設定で権限を承認する必要があります。このゲートが有効になっている間、設定ページには権限が不足しているという警告が表示されます。承認後、次のコミットからチェックが実行されるようになります。
