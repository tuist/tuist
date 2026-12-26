---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · コードカバレッジ · 機能 · ガイド · Tuist",
  "description": "Tuistで生成されたXcodeプロジェクトのコードカバレッジを、ファイルごと、コミットごとに測定します。バイナリキャッシュや選択的テストでスキップされたコードも対象に含まれます。"
}
---
# 生成されたXcodeプロジェクト {#generated-xcode-project-code-coverage}

コードカバレッジは、テストによって実行されたコードの行を示します。Tuistは`tuist test`の実行ごとの行カバレッジをアップロードし、コミット単位の実行結果をプロジェクト全体、各ターゲット、各ファイルの1つの数値に集約します。ダッシュボードの **コードカバレッジ** ページには、コミットごとの数値と、各ブランチのトレンドが表示されます。

<!-- @snippet: ./_xcode-requirements -->

Tuistが処理をスキップしても、この数値は正確に保たれます。<.localized_link href="/guides/features/cache/module-cache">バイナリキャッシュ</.localized_link>から取得したターゲットはカバレッジカウンター付きでビルドされるため、ソースからビルドされたコードと同様に測定されます。また、<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選択的テスト</.localized_link>がテストターゲットをスキップした場合でも、そのターゲットは以前の実行で持っていたカバレッジを、 [ターゲットレベルのカバレッジ](#target-level-coverage) として、Tuistが実行ごとに記録する仕組みを通じて保持します。

## セットアップ {#setup}

### カバレッジを有効にする {#turn-coverage-on}

`Tuist.swift`の生成オプションでカバレッジを有効にし、デフォルトで無効になっているカバレッジのアップロードも有効にします。

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

生成オプションを有効にすると:

- Tuistが生成するすべてのスキームのテストアクションはカバレッジを収集し、`coverage`が未設定の状態で定義したスキームのテストアクションも同様にカバレッジを収集します。`.options(coverage: false)`または`.options(coverage: true)`を持つスキームは、その値を保持します。テストプランは独自にカバレッジを決定します。Tuistが生成するテストプランについては、`.testPlans(_:coverage:)`に`coverage: true`を渡します。.
- プロジェクト独自のターゲットは、Debug構成でカバレッジカウンター付きでバイナリキャッシュから読み取られ、ウォーミングされます。詳細は [仕組み](#instrumented-binaries).

環境変数`TUIST_COVERAGE_ENABLED`および`TUIST_COVERAGE_UPLOAD`（`1`または`0`）は、`enabled`および`upload`よりも優先されます。キャッシュをウォーミングするコマンドと読み取るコマンドが一致するように、単一のコマンドではなく、CIワークフローなどの環境全体に対して設定してください。

> [!IMPORTANT] すべての場所で値を同じに保つ
> 生成オプションは、プロジェクトのターゲットのキャッシュキーと、テストターゲットの選択的テストハッシュを変更します。キャッシュを共有するすべてのマシンで同じ値を使用し、環境（例: `Environment.isCI`）から派生させないでください。カバレッジを無効にした実行は、カバレッジを有効にした実行のバイナリや選択的テストの結果を再利用しません。

### スキームを除外する {#leave-schemes-out}

一部のカバレッジ測定対象外となるテストスイートがあります。たとえば、別のプロセスからアプリやCLIを操作する受け入れテストやエンドツーエンドテストは、カバレッジで計測できないコードを実行するため、収集しても実行が遅くなるだけです。これらのスキームのテストアクションでカバレッジを無効にします。

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

このスキームは、`Tuist.swift`のオプションや`TUIST_COVERAGE_ENABLED`の設定に関わらずカバレッジを無効にしたまま保ち、その実行はコミットのカバレッジにカウントされません。カバレッジはスキームごとに収集されるため、1つのテストターゲットを除外するには、そのターゲットを独自のスキームに移動します。

### テストを実行する {#run-your-tests}

通常通り、`tuist test`でテストを実行します。

```sh
tuist test
```

Tuistは、実行で収集されたカバレッジをテスト結果とともにアップロードします。これには<.localized_link href="/guides/features/test-sharding/generated-xcode-project">シャーディングされた実行</.localized_link>や、`--without-building`を使用して別のジョブでビルドされたプロダクトをテストする実行も含まれます。フォークからのプルリクエストを実行するジョブなど、Tuistに実行のカバレッジを含めたくない場合は、`TUIST_COVERAGE_UPLOAD=0`を設定します。.

### CIで各コミットを完了させる {#complete-each-commit}

コミットのカバレッジは、しばしば複数のジョブ（スキーム、シャーディング、またはプラットフォームごと）から集められます。Tuistは最後のジョブが報告を終えたかどうかを判断できないため、明示的に通知する必要があります。コミットのすべてのテストジョブが終了したら、それらすべてに依存するジョブで次のコマンドを実行します。

```sh
tuist coverage complete
```

たとえばGitHub Actionsの場合:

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

デフォルトでは、依存するジョブのいずれかが失敗またはスキップされた場合、ジョブはスキップされます。`!cancelled()` は依存関係に関わらず実行されるため、失敗したテストのカバレッジも引き続き報告されます。すべてのテストの実行前にキャンセルされたワークフローのコミットを完了させてしまう `always()` よりも、こちらを使用することをお勧めします。他のCIプロバイダーでは、テストジョブの結果に関わらずジョブが実行されるように設定してください。

このコマンドは、チェックアウトの`HEAD`、つまりテストが実行されたコミットを読み取ります。別のコミットを指定するには`--commit <sha>`を渡します。コミットが完了するまで、そのカバレッジは **進行中** と表示され、ブランチのトレンドには含まれません。

テストを実行したコミットを完了させます。GitHubの `pull_request` イベントでは、対象となるのは `actions/checkout` がチェックアウトするマージコミットであり、プルリクエストのヘッドではありません。したがって、テストジョブでもヘッドをチェックアウトする場合を除き、`--commit` に `github.event.pull_request.head.sha` を渡さないでください。

コミットを完了させる処理が何もない場合、Tuistは最後のアップロードから2時間経過した時点でコミットを完了させます。それ以降に到着したカバレッジも有効です。その時点で、最近のコミットにすべて存在していたスキームが見つからない場合、そのコミットは **不完全**.

### カバレッジパス {#coverage-paths}

他のプロジェクトも含まれるリポジトリでは、`.coverage(upload: true, paths: ["**", "../Shared/**"])`を使用して、カバレッジとカバレッジに基づくテスト選択をプロジェクトに属するファイルのみに制限します。これは`Tuist.swift`のディレクトリからの相対グロブです。少なくとも1つのパターンが除外パターンでない場合、プロジェクトがリポジトリ内からビルドするローカルSwiftパッケージが自動的に追加されます。パターンの詳細については、<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcodeガイド</.localized_link>を参照してください。

### デフォルトブランチでスイート全体を実行する {#full-runs}

> [!IMPORTANT] 完全な実行を設定する
> 選択的テストは、スキップされたターゲットを引き継ぐための以前の実行が存在する場合にのみ、コミットのカバレッジを完全な状態に保ちます。デフォルトブランチで、選択的テストを使用せずにすべてのテストを実行するスケジュールを立ててください。
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> 理想的にはマージごとに1回です。変更の少ないリポジトリでは、毎日または毎週で十分な場合があります。記録されたカバレッジは31日後に期限切れになるため、それよりも頻繁に実行してください。

引き継がれるカバレッジは完全な実行に依存します。完全な実行は、期限切れになる前に各ターゲットの記録されたカバレッジを更新し、選択的実行でビルドされないファイルの最新の状態をTuistに提供します。完全な実行の間にリポジトリが変更されるほど、選択的実行はそれ以降に変更されたファイルを見つける頻度が高くなり、そのコミットのカバレッジは **不完全**.

## ターゲットレベルのカバレッジ {#target-level-coverage}

テスト実行のカバレッジは、各テストターゲットが実行したものではなく、実行全体で何が実行されたかを示します。選択的テストでターゲットがスキップされた場合、Tuistはそのターゲットが以前の実行で何を実行したかを把握し、カバレッジを引き継ぐ必要があります。

そのため、Tuistは実行のたびに、各テストターゲットによって実行されたファイルと行を記録します。このデータは各テストプロセスに対してXcodeが書き出すカバレッジ情報から読み取られるため、追加のリンクや設定は不要です。記録はmacOSとシミュレーターで収集されますが、実機では収集されません。tvOS、watchOS、およびvisionOSのシミュレーターを使用するには、Tuist 4.221.0-rc.4以降が必要です。UIテストは、対象アプリのコードが独立したプロセスで実行されるため、そのアプリに関するカバレッジは一切記録しません。

## 仕組み {#how-it-works}

### 計装済みバイナリ {#instrumented-binaries}

バイナリキャッシュからのターゲットはビルド済みバイナリであり、テスト実行はそのバイナリがカバレッジカウンター付きでビルドされている場合にのみコードを測定できます。カバレッジを有効にすると、バイナリキャッシュはプロジェクト独自のターゲットの計装済みバリアントを保持し、すべてのコマンドがそのバリアントの読み取りとウォームアップを行います。

- **Debug構成** 計装済みバリアントを使用します。`tuist cache` がウォームアップを行い、`tuist generate` と `tuist test` がそれを読み取ります。
- **Release構成** 常にプレーンなバリアントを使用するため、リリースされるものにカバレッジカウンターが含まれることはありません。
- **外部パッケージ** 常にプレーンなバリアントを使用します。Tuistが測定するのはリポジトリのコードのみです。

`tuist test` が計装済みバイナリを見つけられるように、テストジョブと同じ環境でカバレッジを有効にしてキャッシュをウォームアップしてください。実行がカバレッジを収集する際に、ターゲットをプレーンなバイナリとしてキャッシュから取得した場合、Tuistは警告を表示し、それらのコードは測定されません。<.localized_link href="/guides/features/cache/module-cache#code-coverage">モジュールキャッシュ</.localized_link>には、バリアントについて詳しく記載されています。

### マシン間のパス {#paths-across-machines}

計装済みバイナリは、ビルドされたチェックアウトに対する相対パスでソースパスを記録するため、CIでウォームアップされたバイナリは、どの開発者のマシンでも正しいファイルを測定します。

<.localized_link href="/guides/features/cache/xcode-cache">Xcodeキャッシュ</.localized_link>もプレフィックスマッピングを通じて同様に動作しますが、Xcode自体のカバレッジレポートがマッピングされたパスを解決できないため、Tuistはデフォルトでカバレッジを収集するビルドではこれを無効にします。Xcode 27以降で `enableCaching` を有効にしている場合、`prefixMapping: true` に設定すると有効のままになり、カバレッジビルドでもチェックアウト間でコンパイル結果を共有できます。

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuistのアップロードはマッピングされたパスを解決しますが、Xcodeのカバレッジレポートと `xccov` はそれらのファイルを除外することがあります。<.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">プレフィックスマッピングを使用したカバレッジ</.localized_link>を参照してください。.

### スキップされたテスト {#skipped-tests}

選択的テストは、以前の実行で同じハッシュですでにテストに合格している場合、テストターゲットをスキップします。ハッシュはターゲットのソース、テスト、およびすべての依存関係をカバーするため、同じハッシュは同じコードに対する同じテストを意味します。Tuistは、以前の実行でそのターゲットに対して記録された [ターゲットレベルのカバレッジ](#target-level-coverage) を再利用します。もし何も記録されていなかった場合、例えば当時カバレッジが無効だったか、実行が31日以上前である場合、引き継ぐものがなく、コミットは **不完全**.

選択的実行はすべてのファイルをビルドするわけではありません。コンパイルしなかったファイルについて、Tuistはファイルが変更されていない限り、最も近い以前の完全な実行から行を取得します。そのため、デフォルトブランチでの [完全な実行](#full-runs) が重要になります。

`--skip-test-targets` または `-skip-testing` で自分でスキップしたテストは引き継がれません。それらを除外した実行のコミットは、 **不完全**, そのコミットでそれらを実行した別の実行がない限り、となります。検疫によってスキップされたテストはカバレッジの一部ではありません。Tuistはそれらを引き継ぐことも、コミットを **不完全** としてマークすることもしません。

### 完全なコミットと不完全なコミット {#commit-status}

ダッシュボード上の各コミットにはステータスがあります。

| ステータス | 意味 |
| --- | --- |
| 進行中 | テスト実行によりカバレッジは報告されていますが、そのコミットに対して `tuist coverage complete` がまだ実行されておらず、最後のアップロードから2時間経過していません。 |
| 完全 | そのコミットのスキームのすべてのテストが実行されたか、引き継がれました。 |
| 不完全 | 一部のカバレッジを特定できなかったため、数値は下限となります。 |
| 未測定 | このコミットに対してカバレッジを報告したテスト実行はありません。 |

ブランチのトレンドには完全なコミットのみが含まれます。コミットが不完全になるのは、例えば次のような場合です。

- 選択的テストが引き継げなかったターゲットをスキップしました。具体的には、以前のテスト実行でカバレッジが記録されていなかった、選択的テスト実行でビルドされなかったファイルが前回のフル実行以降に変更された、または `Package.resolved` のようにすべてのターゲットに影響するファイルがコミットで変更された場合です。, `Project.swift` または `.xcconfig`.
- テスト実行が `--skip-test-targets` または `-skip-testing` でテストをスキップし、そのコミットで他の実行がそれらを実行しなかった場合。
- テスト実行がターゲットをプレーンなバイナリとしてバイナリキャッシュから取得した場合。
- スキームのすべてのテスト実行が `-only-testing` で絞り込まれた場合。.
- スキームのカバレッジが、未コミットの変更を含むチェックアウトでのCI実行からのみ取得された場合。

## パフォーマンスへの影響 {#performance-impact}

カバレッジの収集はオーバーヘッドを追加しますが、主にテスト終了後、Xcodeがカバレッジレポートを書き込み、Tuistがカバレッジをエクスポートする間に発生します。テストのビルドと実行にかかる時間は、カバレッジ収集がない場合とほぼ同じです。計装済みビルドは、DerivedDataとデバッグバイナリキャッシュでより多くのディスクスペースを消費します。リリースビルドとアーカイブには影響しません。

## 制限事項 {#limitations}

### カバレッジを収集するスキームのリリースビルド {#release-builds}

スキームのテストアクションでカバレッジを収集する場合、Xcodeは `xcodebuild build` がそのスキーム用にソースからコンパイルするターゲットにも、Release構成を含めあらゆる構成で計装を適用します。`xcodebuild archive` はこの設定を無視するため、アーカイブに計装が適用されることはありません。アーカイブを配布するか、`.options(coverage: false)` を指定したスキームからリリースプロダクトをビルドしてください。.

### その他のカバレッジツール {#other-coverage-tools}

`-enableCodeCoverage YES` はXcodeと同様に、テスト実行でカバレッジを収集するかどうかを決定するだけです。Tuistがキャッシュから計装済みバイナリを読み込むようにするものではないため、代わりに `Tuist.swift` のオプションまたは `TUIST_COVERAGE_ENABLED` を使用してください。

別のカバレッジツールにデータを提供するには、`tuist test` で各実行のカバレッジをLCOVとして書き出します。これはTuistがアップロードするものと同じカバレッジで、リポジトリからの相対パスとバイナリキャッシュからのコードが含まれています。

```sh
tuist test --coverage-output-path coverage
```

各実行で `coverage/<result bundle name>.lcov` が書き出されます。シャーディングされた実行のファイルは `lcov -a` でマージします。このオプションを使用するにはカバレッジのアップロードを有効にする必要があります。

Xcode自体のカバレッジレポートとそれを読み取るツールには、その実行でXcodeがビルドしたターゲットのみが含まれ、バイナリキャッシュから取得したコードは決して含まれません。Tuistのアップロードは両方を計測します。Xcodeのレポートに特定ターゲットのカバレッジを含めたい場合は、そのターゲットをソースからビルドするようにプロジェクトを生成してください。`tuist generate MyTarget` は `MyTarget` をソースとして保持し、残りをキャッシュから取得します。

## カバレッジのクエリ {#querying}

`tuist coverage` コマンドはダッシュボードに表示される内容を読み取ります。`--commit` を指定しない場合、`--branch` またはデフォルトブランチの最新の完全なコミットを読み取ります。

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

テスト実行自体のカバレッジは `tuist test show <test-run-id>` で確認できます。.

いずれもスクリプト用に `--json` を受け付けます。同じデータは、<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocolサーバー</.localized_link>を通じてエージェントでも利用できます。.
