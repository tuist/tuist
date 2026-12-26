---
{
  "title": "Xcodeのコードカバレッジ",
  "titleTemplate": ":title · コードカバレッジ · 機能 · ガイド · Tuist",
  "description": "XcodeプロジェクトのコードカバレッジをTuistにアップロードし、ファイルごとおよびコミットごとに追跡します。"
}
---
# Xcodeのコードカバレッジ {#xcode-code-coverage}

コードカバレッジは、テストがコードのどの行を実行したかを示します。Tuistは各テスト実行の行カバレッジをアップロードし、プロジェクト、各ターゲット、および各ファイルごとに、コミットの実行結果を1つの数値に集約します。ダッシュボードの **コードカバレッジ** ページには、コミットごとの結果と各ブランチのトレンドが表示されます。

<!-- @snippet: ./_xcode-requirements -->

> [ヒント]
> Tuistでプロジェクトを生成する場合は、代わりに<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">生成プロジェクトガイド</.localized_link>に従ってください。このガイドでは、バイナリキャッシュから提供されるコードを計測し、選択的テストでスキップされるテストターゲットのカバレッジを引き継ぎます。

## セットアップ {#setup}

### カバレッジの収集 {#collect-coverage}

`Tuist.swift`でカバレッジのアップロードを有効にします。デフォルトでは無効になっています。

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

`TUIST_COVERAGE_UPLOAD`環境変数（`1`または`0`）はオプションよりも優先されます。たとえば、フォークからのプルリクエストを実行するジョブでアップロードを無効にする場合などに使用します。

次に、 **コードカバレッジ** をスキームのテストアクションで有効にします。 (**Edit Scheme › Test › Options**), または、実行時に`-enableCodeCoverage YES`を渡し、`tuist xcodebuild test`を介してテストを実行します。:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuistは、実行で収集されたカバレッジをテスト結果と一緒にアップロードします。

### CIで各コミットを完了させる {#complete-each-commit}

コミットのカバレッジは、スキームごと、シャードごと、またはプラットフォームごとの複数のジョブから収集されることがよくあります。Tuistは最後のジョブが報告されたことを自動的に検知できないため、明示的に通知する必要があります。コミット用のすべてのテストジョブが完了したら、それらすべてに依存するジョブで次のコマンドを実行します。

```sh
tuist coverage complete
```

たとえば、GitHub Actionsの場合:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

デフォルトでは、依存するジョブのいずれかが失敗またはスキップされた場合、ジョブはスキップされます。`!cancelled()` を指定すれば、いずれにせよ実行され、失敗したテストもカバレッジを報告します。すべてのテストの実行前にキャンセルされたワークフローのコミットを完了させてしまう `always()` よりも、こちらを使用することをお勧めします。他のCIプロバイダーでは、テストジョブの結果に関わらずジョブが実行されるように設定してください。

このコマンドは、チェックアウトの`HEAD`、つまりテストが実行されたコミットを読み取ります。別のコミットを指定する場合は`--commit <sha>`を渡します。コミットが完了するまで、そのカバレッジは **進行中** と表示され、ブランチのトレンドには含まれません。<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">生成プロジェクトガイド</.localized_link>で各ステータスの詳細が説明されています。

テストを実行したコミットを完了させます。GitHubの `pull_request` イベントでは、対象となるのは `actions/checkout` がチェックアウトするマージコミットであり、プルリクエストのヘッドコミットではありません。そのため、テストジョブでもヘッドコミットをチェックアウトするのでない限り、`--commit` に `github.event.pull_request.head.sha` を渡さないでください。

コミットの完了処理が何も行われない場合、Tuistは最後のアップロードから2時間経過した時点でコミットを完了させます。それ以降に到着したカバレッジも有効です。その時点で、直近のコミットに共通して存在していたスキームが見つからない場合、コミットは **不完全**.

### カバレッジパス {#coverage-paths}

デフォルトでは、Tuistはリポジトリ内のテストが実行するすべてのファイルを計測します。モノレポのようにリポジトリに他のプロジェクトも含まれている場合は、`paths`を使用して、カバレッジと<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">カバレッジに基づくテスト選択</.localized_link>を自分のプロジェクトに属するファイルに限定します。:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **パターン** `Tuist.swift`のディレクトリからの相対グロブです。`**`はプロジェクト全体を、`../Shared/**`は兄弟ディレクトリを指します。`*`と`?`はディレクトリ内に留まり、`**`は任意の数のディレクトリにマッチします。
- **除外** `!`で始まるパターンはマッチするファイルを除外し、他のパターンよりも優先されます。除外のみのリストは、それ以外のすべてを保持します。
- **ローカルSwiftパッケージ** Tuistが生成するプロジェクトで、`paths`に除外以外のパターンが少なくとも1つ含まれている場合、プロジェクトがリポジトリ内部からビルドするローカルSwiftパッケージのディレクトリが自動的に追加されます。これには、`Tuist/Package.swift`の`.package(path:)`依存関係と、プロジェクトの`.local(path:)`パッケージが含まれます。

`paths`外のファイルは決して保存されないため、どの数値にも、ファイルリストにも、選択機能が読み取るテストごとのレコードにも表示されません。選択機能は追跡ファイルをチェックする前に`paths`外の変更ファイルを破棄するため、Tuistのデフォルトの追跡ファイルはパス内でのみマッチします（<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">モノレポ</.localized_link>を参照）。`paths`を省略した場合、何もフィルタリングされません。

`paths`を変更しても、コミットが不完全になることも、フル実行が強制されることもありません。追加したファイルは、それらを計測する次の実行からカウントされ始めます。

## スキップされたテスト {#skipped-tests}

実行で`-skip-testing`を使用してテストをスキップすると、コミットのテストがカバーする範囲よりも少なく計測され、Tuistはそれらのテストを以前の実行から引き継ぐことができません。コミットのカバレッジは、 **不完全**, と表示されます。ただし、同じコミットでの別の実行でそれらが実行された場合は除きます。コミットを完全な状態に保つには、コミットごとに少なくとも1回の実行ですべてのテストを実行してください。

検疫機能によってスキップされたテストはカバレッジに全く含まれないため、それらによってコミットが **不完全**.

## パフォーマンスへの影響 {#performance-impact}

カバレッジの収集はオーバーヘッドを追加します。これは主にテストが終了した後、Xcodeがカバレッジレポートを書き込み、Tuistがカバレッジをエクスポートしている間に発生します。テストのビルドと実行にかかる時間は、カバレッジ収集なしの場合とほぼ同じです。

## カバレッジの取得 {#querying}

`tuist coverage`コマンドはダッシュボードに表示される内容を読み取ります。`--commit`を指定しない場合、`--branch`またはデフォルトブランチの最新の完了済みコミットを読み取ります。

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

テスト実行自体のカバレッジは`tuist test show <test-run-id>`で確認できます。.

いずれのコマンドもスクリプト用に`--json`を受け付けます。
