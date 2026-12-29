---
{
  "title": "Xcode",
  "titleTemplate": ":title · 選択的テスト · 機能 · ガイド · Tuist",
  "description": "Tuistが生成しないXcodeプロジェクトで、各テストがtuist xcodebuild testで記録したカバレッジに基づき、変更が影響を与えないテストをスキップします。"
}
---
# Xcodeでの選択的テスト {#selective-testing-for-xcode}

Tuistが生成しないXcodeプロジェクトでは、`tuist xcodebuild test` が過去のテスト実行で各テストがどのファイルを実行したかを記録し、以降の実行では変更がコードに影響を与えなかったテストをスキップします。XCTestおよびXCUITestテストで動作します。

> [!TIP]
> Tuistでプロジェクトを生成している場合は、代わりに<.localized_link href="/guides/features/selective-testing/generated-xcode-project">生成済みプロジェクトガイド</.localized_link>に従ってください。このガイドでは、ビルド前にハッシュがすでに合格しているテストターゲット全体もスキップされます。

## 前提条件 {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">コードカバレッジ</.localized_link>はCI実行時にアップロードされます。全テストを実行する実行では、各テストが実行したファイルが記録されます。
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0以降** テストターゲットによってリンクされます。Xcodeでパッケージを追加し、各テストターゲットの`TestCoverageAttribution`に追加します。 *Link Binary With Libraries* フェーズに追加します。アプリターゲットには絶対にリンクしないでください。これが含まれていないターゲットは常に実行されます。
- **macOSまたはシミュレータ** Tuistは、macOSおよびiOS、tvOS、watchOS、visionOSの各シミュレータで実行された各テストの実行内容を記録します。物理デバイス上での実行は記録されません。tvOS、watchOS、visionOSのシミュレータを利用するには、Tuist CLI 4.221.0-rc.4以降が必要です。
- **十分な頻度での完全なテスト実行** 全テストの実行がベースラインとなり、選択的実行は同じスキームとプラットフォームで、コミット履歴内の直近のベースラインと比較します。Tuist CLI 4.221.0-rc.1以降では、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>がどのCI実行をベースラインとするかを決定します。デフォルトでは、デフォルトブランチでのすべての実行が対象です。それより前のバージョンでは、以下のように`--no-selective-testing`を使用して手動で実行してください。

## セットアップ {#setup}

`Tuist.swift` のカバレッジアップロードの近くにカバレッジ戦略を設定します。

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

次に、`tuist xcodebuild`を使用してスキームを指定し、すべてのブランチで同じコマンドでテストを実行します。

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

ローカル実行では、`.coverage(local: true)`を渡すか`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`を設定しない限り、すべてのテストが実行されます。.

Tuistは、スキームのテストプラン（`-testPlan`、またはデフォルト）のテストターゲット、あるいはテストプランがない場合はそのテストアクションの中から、`-only-testing` と `-skip-testing` で絞り込んで選択します。選択されたテストがないテストターゲットは `-skip-testing` でスキップされるため、xcodebuildはそれらをビルドします。個々のテストは、テストプロセス内でTestCoverageAttributionによってスキップされます。出力には、選択されたテストの数、またはすべてのテストが実行される理由が表示されます。すべてのテストがスキップされた場合、xcodebuildは実行されず、Tuistは空の成功した実行を報告します。

### CIでのブランチルール {#branch-rules-on-ci}

CIでは、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>が、各実行でテストを選択するかすべて実行するか、および各テストの実行内容を記録するかどうかを決定するため、すべてのブランチで同じ`tuist xcodebuild test`が機能します。デフォルトでは、デフォルトブランチでの実行はすべてのテストを実行し、その証拠の更新が必要な場合に各テストの実行内容を記録し、他のすべてのブランチでは選択的テストを行います。ルールの変更は **プロジェクト設定 → テスト選択** ダッシュボードで行えます。<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>には、デフォルトブランチに直接プッシュするチーム、リリースブランチ、およびマージキューの例が記載されています。

このルールにはTuist CLI 4.221.0-rc.1以降が必要です。それより前のバージョンでは、CI上のすべての実行が選択的テストを行うため、以下のように手動ですべてのテストを実行してください。詳細は [手動ですべてのテストを実行する](#running-every-test-yourself) に記載されています。

### 追跡ファイル {#tracked-files}

どのテストのカバレッジにも含まれない変更ファイル（READMEなど）は、どのテストも選択しません。しかし、カバレッジには現れてもテストに影響を与えるファイルがあります。テストが読み込むフィクスチャ、実行時にロードされるリソース、または生成されたファイルなどです。これらを追跡ファイルとして、`Tuist.swift`のディレクトリからの相対グロブパターンでリスト化すると、それらのいずれかが変更された場合にすべてのテストが実行されます。

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

独自のパターンはTuistのデフォルトに追加されます: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved`および`.xcode-version`。`!`で始まるパターンは、Tuistのデフォルトを含め、一致するファイルを除外します。

> [!NOTE]
> **`project.pbxproj` は追跡ファイルです**
>
> このファイルが変更されると、ビルド設定が含まれているため、すべてのテストが実行されます。ファイル参照を持つプロジェクトでは、ファイルの追加、削除、名前変更のたびに変更されます。Xcode 16以降で作成される同期フォルダーを持つプロジェクトでは、変更される頻度ははるかに低くなります。

> [!NOTE]
> **デフォルトは任意の場所で一致し、独自のパターンはプロジェクト内で一致します**
>
> - **Tuistのデフォルト** はリポジトリの任意の深さで一致するため、`Package.resolved`はプロジェクト内、その上位の任意のディレクトリ、およびリポジトリ内の他のすべてのプロジェクトで追跡されます。例外は`.xcode-version`で、これはリポジトリのルートでのみ追跡されます。
> - **独自のパターン**, （除外パターンを含め）は`Tuist.swift`のディレクトリからの相対パスです。`Tuist.swift`が`ios/`にある場合、, `Tests/Fixtures/**`は`ios/Tests/Fixtures/**`を追跡し、`!**/project.pbxproj`は`ios/`以下の`project.pbxproj`ファイルの追跡のみを停止します。

実行のSelective TestingタブにあるConfigタブには、Tuistのデフォルトを含め、その実行で使用されたすべてのパターンがリストされ、変更されたファイルが一致したパターンにマークが付けられます。

### モノレポ {#monorepos}

デフォルトの追跡ファイルは任意の深さで一致するため、他のプロジェクトを含むリポジトリでは、他のプロジェクトの`Package.resolved`や`.xcconfig`の変更があなたのすべてのテストを実行させてしまいます。<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">カバレッジパス</.localized_link>で、あなたのプロジェクトに属するファイルを指定してください。:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuistはこれらを2つのステップで適用します。

1. **まずパス。** パス外の変更ファイルは破棄されます。これらはどのテストも選択せず、すべてのテストを実行することもありません。
2. **残ったファイルに対する追跡ファイル。** Tuistのデフォルトを含む追跡ファイルパターンは、残った変更ファイルに対して一致判定されます。

`paths`はデフォルトを無効にするのではなく、デフォルトがどのファイルを参照するかを決定します。`ios/`内のプロジェクトで`paths: ["**"]`を指定した場合、`backend/Package.resolved`の変更は最初のステップで破棄されますが、`ios/Package.resolved`の変更はデフォルトに一致し、すべてのテストを実行します。独自のファイルの追跡を停止するには、`!`パターンを [`trackedFiles`](#tracked-files).

プロジェクトがリポジトリ内から参照しているローカルSwiftパッケージは、自動的にパスに追加されます。パス外のコードを実行するテストは、そのコードが変更されても選択されないため、テストが実行する共有コードをリスト化してください。`paths`を指定しない場合、リポジトリ全体が対象となります。

### 手動ですべてのテストを実行する {#running-every-test-yourself}

Tuist CLI 4.221.0-rc.1より前のバージョンでは、CI上のすべての実行が選択的テストを行うため、ベースラインの取得元（デフォルトブランチなど）で手動ですべてのテストを実行してください。

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **これらの設定はブランチルールより優先されます**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE`および`Tuist.swift`内の`scope`は、プロジェクトのブランチルールによる決定より優先されます。これらは、ルールを無視するTuist CLI 4.221.0-rc.1より前のバージョンで使用するか、特定のジョブの動作を意図的に変更するために使用します。

`TUIST_TEST_COVERAGE`および`TUIST_TEST_COVERAGE_SCOPE`は、<.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">生成されたプロジェクトのガイド</.localized_link>と同様に機能します。.

## ビルドジョブとテストジョブの分離 {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` はビルド前に決定し、テスト成果物に選択内容を保存するため、同じ成果物に対する `tuist xcodebuild test-without-building` でそれが適用されます。

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

<.localized_link href="/guides/features/test-sharding">テストシャーディング</.localized_link>を使用すると、各シャードが選択内容の自身の分担分をスキップします。
