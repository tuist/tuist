---
{
  "title": "Gradle",
  "titleTemplate": ":title · 選択的テスト · 機能 · ガイド · Tuist",
  "description": "これまでの実行で記録されたテストごとのコードカバレッジを使用して、Gradleプロジェクトで変更が影響を与えないテストをスキップします。"
}
---
# Gradleの選択的テスト {#selective-testing-for-gradle}

Tuist Gradleプラグインは、変更が影響を与えないテストをスキップできます。前回のフル実行以降の変更がどのテストに影響するかを、各テストが以前の実行で記録したコードカバレッジに基づいてTuistに問い合わせ、該当するテストのみを実行します。

## 要件 {#requirements}

- <.localized_link href="/guides/get-started/gradle-project">Gradleプロジェクトを始める</.localized_link>で説明されているように、`dev.tuist` Gradleプラグインが適用されていること
- <.localized_link href="/guides/features/test-code-coverage/gradle">コードカバレッジ</.localized_link>をCIビルドで有効にします。すべてのテストを実行するビルドは各テストのカバレッジも記録し、これがすべてのビルドが選択の基準とするものです。
- 各テストがどのファイルを実行するかを記録する、JUnit Platform（JUnit 5、またはVintage経由のJUnit 4）上のテスト
- プロジェクトがGitリポジトリにあること
- **十分な頻度でのフルテスト実行** すべてのテストをビルドしたものがベースラインとなり、選択的ビルドはコミット履歴内の直近のベースラインと比較します。Gradleプラグイン0.33.0以降では、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>がどのCIビルドが対象かを決定します。デフォルトでは、デフォルトブランチ上のすべてのビルドが対象です。それより前のバージョンでは、次のように自分で設定します。 [すべてのテストを自分で実行する](#running-every-test-yourself) で説明しています。

## セットアップ {#setup}

`settings.gradle.kts`の`tuist`ブロック内で、coverageの横にカバレッジ戦略を設定します。

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

コマンドラインやIDEからのローカルビルドは、Tuistを使用しない場合と同様にすべてのテストを実行します。ローカルでも選択的テストを有効にするには、`local = true`を設定します。:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` を設定すると、単一のビルドに対してローカルでの選択的テストが有効になり、`TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` を設定すると、設定ファイルの内容に関わらず無効になります。テストをスキップしたビルドでは、出力にスキップしたテスト数が表示されます。

### CIでのブランチルール {#branch-rules-on-ci}

CIでは、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>が、各ビルドで選択的テストを行うかすべてのテストを実行するか、および各テストの実行内容を記録するかを決定するため、どのブランチでも同じ`./gradlew test`が機能します。デフォルトでは、デフォルトブランチ上のビルドはすべてのテストを実行し、その証拠の更新が必要な場合は各テストの実行内容を記録します。その他のブランチでは選択的テストが行われます。ルールの変更は **プロジェクト設定 → テスト選択** にあるダッシュボードで行います。<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>には、デフォルトブランチに直接プッシュするチーム、リリースブランチ、およびマージキューの例が記載されています。

このルールにはGradleプラグイン0.33.0以降が必要です。それより前のバージョンでは、CI上のすべてのビルドが選択的テストを行うため、次のように自分ですべてのテストを実行してください。 [すべてのテストを自分で実行する](#running-every-test-yourself) で説明しています。

### 追跡ファイル {#tracked-files}

テストが読み込むフィクスチャやリソースなど、カバレッジには表示されないもののテストに影響を与えるファイルがあります。それらをルートプロジェクトからの相対グロブとして`trackedFiles`にリスト化します。いずれかのファイルが変更されると、すべてのテストが実行されます。`!`で始まるパターンは、Tuistがデフォルトで追跡するファイルを含め、ファイルを除外します。

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **デフォルトは任意の場所でマッチし、独自のパターンはビルド内でマッチします**
>
> - **Tuistのデフォルト** はリポジトリの任意の深さでマッチします: ビルドスクリプト（`*.gradle`, `*.gradle.kts`), `gradle.properties`、バージョンカタログ、`gradle.lockfile`、Gradleラッパーのプロパティ、`buildSrc/**`, `build-logic/**`、およびツールチェーンのピン留め（`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties`は、ビルド内のファイル、その上位の任意のディレクトリ、およびリポジトリ内の他のすべてのプロジェクトのファイルにマッチします。
> - **独自のパターン**, （除外パターンを含め）は、ルートプロジェクトのディレクトリからの相対パスです。ルートプロジェクトが`android/`にある場合、, `app/src/test/resources/**`は`android/app/src/test/resources/**`を追跡し、`!**/*.md`は`android/`以下のMarkdownファイルの追跡のみを停止します。
>
> そのため、除外パターンでは他のプロジェクトのファイルがデフォルトにマッチするのを防ぐことはできません。そのためには [カバレッジパス](#monorepos) を使用します。

### モノレポ {#monorepos}

デフォルトの追跡ファイルは任意の深さでマッチするため、他のプロジェクトを含むリポジトリでは、他のプロジェクトの`gradle.properties`や`mise.toml`の変更がすべてのテストを実行させてしまいます。ビルドに属するファイルを<.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">カバレッジパス</.localized_link>で指定してください。:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuistはこれらを2つのステップで適用します。

1. **最初にパス。** パスの外にある変更ファイルは破棄されます。これらはテストを選択せず、すべてのテストを実行することもありません。
2. **残ったものに対する追跡ファイル。** Tuistのデフォルトを含む追跡ファイルのパターンは、残った変更ファイルに対してマッチングされます。

`paths`はデフォルトを無効にするのではなく、デフォルトがどのファイルを見るかを決定します。`paths`が`**`に設定された`android/`のルートプロジェクトの場合、`server/mise.toml`の変更は最初のステップで破棄されますが、`android/gradle.properties`の変更はデフォルトの`**/gradle.properties`にマッチし、すべてのテストを実行します。独自のファイルの追跡を停止するには、`!`パターンを [`trackedFiles`](#tracked-files).

インクルードビルドのディレクトリと、ルートプロジェクトのディレクトリ外にあるプロジェクトのディレクトリは、リポジトリ内にあれば自動的にパスに追加されます。パス外のコードを実行するテストは、そのコードが変更されても選択されないため、テストが実行する共有コードをリスト化してください。`paths`がない場合、リポジトリ全体が対象となります。

### すべてのテストを自分で実行する {#running-every-test-yourself}

> [!WARNING]
> **これらの設定はブランチルールより優先されます**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE`および`coverage`内の`scope`は、プロジェクトのブランチルールによる決定より優先されます。これらは、ルールを無視する0.33.0より前のGradleプラグインを使用する場合、または意図的に特定のジョブの動作を変更する場合に使用します。

`TUIST_TEST_SELECTIVE_TESTING=0` を使用すると、デフォルトブランチのCIジョブなど、すべてのテストを実行する必要があるビルドに対して選択的テストを無効にできます。.

#### 各テストの実行内容の記録 {#recording-what-each-test-executed}

Tuistは各テストが実行したコードに基づいて選択を行いますが、これはテストにスコープを限定したカバレッジを記録するビルドでのみ機能します。独自のスコープを指定しない場合、ブランチルールによって選択されます。それより前のプラグインでは、カバレッジ戦略が設定されている場合、選択をオフにしているビルドでもデフォルトでカバレッジがテストにスコープ限定されます。ビルドのカバレッジのみを報告するには、ビルドにスコープを限定します。

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

どちらのスコープでも同じカバレッジの数値をレポートします。`TUIST_TEST_COVERAGE` (`1`/`0`）でカバレッジをオンまたはオフにし、`TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）は、設定に関わらず1回のビルドのスコープを設定するため、CIでデフォルトブランチのみを記録させることができます。

| ビルドの動作 | コマンド |
| --- | --- |
| すべてのテストを実行し、各テストの実行内容を記録します（デフォルトブランチ） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| すべてのテストを実行し、カバレッジをレポートします | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 選択を行い、カバレッジをレポートし、各テストの実行内容を記録します | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 選択を行い、カバレッジをレポートします | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| カバレッジなしで選択します | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

これらのコマンドは、設定でカバレッジが有効になっていることを前提としています（`coverage { enabled = true }`）); `TUIST_TEST_COVERAGE=1`は、無効なビルドに対してカバレッジをオンにします。

記録なしで選択を行うビルドは、そのことを出力に表示します。Tuistが選択に使用する情報は更新されません。パスしたテストは次回も同じ記録から再度判断され、最後の記録ビルド以降に追加されたテストは常に実行されます。カバレッジなしのビルドは、テストが失敗した場合にも後続の選択のための痕跡を残しません。デフォルトブランチでは記録を行うビルドを維持してください。これにより記録が更新され、選択で見落とされたものを捕捉できます。

## 動作の仕組み {#how-it-works}

テストタスク（`./gradlew test` など）を実行するすべてのビルドは、, `check` や `build` を含む場合、実行前に Tuist に変更が影響する可能性のあるテストを問い合わせ、その決定内容を出力します。

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- 選択されたテストがないプロジェクトでは、テストタスクがスキップされます。他のプロジェクトでは、Tuist が選択しなかったテストがテストフィルターによって除外されます。
- 新しいテスト、前回失敗したテスト、変更されたテストファイル内のテスト、およびカバレッジが記録されていないテストは常に実行されます。パラメータ化されたテストは、そのメソッドが実行されるたびに全体として実行されます。
- フィルターは各テストタスクのビルドキャッシュキーの一部であるため、選択的実行は他のテストを選択した実行の結果を再利用することはありません。選択内容が変更されていない場合、設定キャッシュは保持されます。
- <.localized_link href="/guides/features/test-sharding/gradle">テストシャーディング</.localized_link>では、, `tuistPrepareTestShards` が一度だけ選択を行い、選択されたテストのみを計画するため、各シャードは残りをスキップします。
- 隔離されたテストは、これまでと同様にスキップされ続けます。

カバレッジが適用されず、すべてのテストが実行される場合があります。その理由は出力に表示されます。これは、最近のベースラインが存在しない場合や、ビルドスクリプト、バージョンカタログ、`gradle.properties`、Gradleラッパー、あるいはあなたの [追跡対象ファイル](#tracked-files)、またはTuistがチェックアウトされたコミットのファイルや、比較対象のベースラインを取得できていない場合（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Gitが追跡するファイルへの未コミットの変更も変更とみなされ、その結果すべてのテストが実行される場合、警告文に最大5つのファイルがリストされます。CIジョブが生成したものなどの未追跡ファイルはカウントされません。どのテストのカバレッジにも含まれず、どのパターンにも一致しない変更ファイルは、テストの選択対象になりません。選択によってビルドが失敗することはありません。Tuistに接続できない場合は、すべてのテストが実行されます。

> [!NOTE]
> **制限事項**
>
> 選択機能は各プロジェクトの設定を読み取るため、Isolated Projects や configuration on demand を使用するビルドでは無効になります。Gradle プラグインのテストのように TestKit を使用して Gradle ビルドを実行するテストは、Gradle 9.7 以降でのみ、そのビルドが実行するコードによって選択されます（<.localized_link href="/guides/features/test-code-coverage/gradle#testkit">Gradle ビルドを実行するテスト</.localized_link>を参照）。それより古い Gradle を使用している場合は、`trackedFiles` にプラグインのソースをリストアップしてください。カバレッジはテストが実行するコードのみを確認します。実際の入力がフィクスチャ、リソース、ネットワーク、または環境であるテストは、カバレッジ対象のコードが変更されなくても失敗する可能性があるため、デフォルトブランチでの完全な実行が重要になります。

> [!TIP]
> **テストカバレッジ**
>
> 選択的実行のカバレッジレポートには、スキップされたテストは含まれません。Tuist の<.localized_link href="/guides/features/test-code-coverage/gradle">コードカバレッジ</.localized_link>は、代わりに以前の実行からそれらのカバレッジを引き継ぐため、コミット全体のカバレッジ数値が完全に保たれます。
