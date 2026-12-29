---
{
  "title": "生成されたXcodeプロジェクト",
  "titleTemplate": ":title · 選択的テスト · 機能 · ガイド · Tuist",
  "description": "Tuist Selective Testingを使用して、最新の変更によって影響を受けるXcodeおよび生成されたプロジェクトのテストのみを実行し、継続的インテグレーションで数秒でフィードバックを得られます。"
}
---
# 生成されたXcodeプロジェクト {#generated-xcode-project}

プロジェクトが成長するにつれて、プッシュごとにすべてのテストを実行することはスケーラビリティが低下します。Tuistの選択的テストは、Tuistの<.localized_link href="/guides/features/projects/hashing">ハッシュアルゴリズム</.localized_link>に基づいて、前回のテスト実行以降に変更されたターゲットのテストのみを実行します。.

<.localized_link href="/guides/features/projects">生成されたプロジェクト</.localized_link>で選択的にテストを実行するには、`tuist test`コマンドを使用します。このコマンドは<.localized_link href="/guides/features/projects/hashing">ハッシュ化</.localized_link>を<.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link>と同じ方法で行い、成功するとハッシュを永続化して、将来の実行で何が変更されたかを判断します。将来の実行では、`tuist test`はハッシュを透過的に使用してテストを絞り込み、前回のテスト実行以降に変更されたもののみを実行します。

`tuist test`は<.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link>と直接統合され、ローカルまたはリモートストレージから可能な限り多くのバイナリを使用して、テストスイートの実行時のビルド時間を短縮します。選択的テストとモジュールキャッシュを組み合わせることで、CIでのテスト実行時間を劇的に短縮できます。

テスト実行がシミュレータのみをターゲットとする場合は、`--destination simulator`を渡して、`tuist test`がキャッシュされたバイナリのシミュレータスライスのみを使用およびダウンロードするようにします。<.localized_link href="/guides/features/cache/module-cache#destination-selection">宛先の選択</.localized_link>を参照してください。選択的テストのハッシュは、すべての`--destination`値で同じです。

## ビルドジョブとテストジョブの分離 {#separate-build-and-test-jobs}

選択的テストは、ビルドジョブとテストジョブの分離をサポートしています。ビルドジョブで`tuist test --build-only`を実行すると、Tuistはビルドが生成するプロダクトと一緒に`selective-testing-graph.json`ファイルを永続化できます。このグラフには選択的テストに必要なハッシュが含まれているため、テストジョブでプロジェクトを再生成したり、Swift Packageの依存関係を解決して実行するターゲットを特定したりする必要がありません。

Tuistは`--build-only`中にグラフを2箇所に書き込みます:

- `-testProductsPath`を渡した場合の`.xctestproducts`バンドル内.
- 派生データの`Build/Products/`ディレクトリ下にあるすべての`.xctestrun`ファイルの隣

いずれの出力もビルドされたプロダクトと一緒にキャッシュし、テストジョブで同じパスを`--without-building`に渡します。どちらの形式も機能します。

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

Tuistが入力の隣にそのグラフを見つけられない場合（たとえば、ビルドジョブで`tuist test --build-only`の代わりに通常の`xcodebuild build-for-testing`を使用した場合）、影響を受けるターゲットを計算できるように、プロジェクトの再生成にフォールバックします。このフォールバックには、テストジョブでSwift Packageの依存関係が解決されている必要があるため、事前に`tuist install`を実行するか、ジョブ間で`Tuist/.build`をキャッシュしてください。

グラフはビルド時のソースツリーを反映しています。テストジョブはビルドジョブと同じコミットに対して実行してください。両者の間でソースが変更されると、ハッシュがソースと一致しなくなり、選択的テストが新しいソースに対して実際に失敗するテストをスキップする可能性があります。

### どのフラグを使用すべきですか？ {#which-flag-should-i-use}

`.xctestrun`と`.xctestproducts`は2つの異なるXcode出力形式であり、移植性とパイプラインの簡便性のトレードオフになります。

- **`-testProductsPath` (`.xctestproducts` — 新しいパイプラインに推奨。** これは自己完結型のディレクトリです。ビルドされた`.xctest`バイナリとその`.xctestrun`ファイルが内部に存在し、パスはバンドルルートからの相対パスになるため、どこに配置しても有効な状態が保たれます。
- **`-xctestrun`（生の`.xctestrun`） — すでに派生データを中心に構築されたパイプラインがある場合に使用します。** `xcodebuild build-for-testing`はデフォルトで`<derivedData>/Build/Products/`のトップに`.xctestrun`を書き込み、そのツリーの他の場所にあるテストバンドルを指します。別のジョブでこれを再利用するには、`Build/Products/`内のパスをそのまま保持する必要があります。

新規に開始する場合は、`-testProductsPath`を優先してください。すでに派生データをキャッシュしている既存のパイプラインにTuistを組み込む場合は、ビルドジョブが`tuist test --build-only`を通じて実行される限り、`-xctestrun`でも同じ高速パスが得られます。.

いずれの入力モードも`-workspace`/`-project`/`-scheme`とも排他的であるため、パススルー引数に`-xctestrun`または`-testProductsPath`が含まれる場合、Tuistはそれらのフラグをスキップし、選択されたターゲットを`-only-testing`を通じて転送します。.

> [!WARNING]
> **モジュールレベルとファイルレベルの粒度**
>
> コード内のテストとソースの依存関係を検出できないため、デフォルトの選択的テストの最大粒度はターゲットレベルです。 [カバレッジ戦略](#coverage-based-test-selection) によって単一のテストまで絞り込みます。したがって、選択的テストのメリットを最大化するために、ターゲットは小さく焦点を絞った状態に保つことをお勧めします。


## カバレッジベースのテスト選択 {#coverage-based-test-selection}

デフォルトでは、選択的テストはハッシュがすでに合格したテストターゲット全体をスキップします。`.coverage()`戦略はさらに進んで、残りのテストターゲット内で、以前の実行でのコードカバレッジが変更したファイルを一切含まないテストもスキップします。これはXCTestおよびXCUITestテスト、および [Swift Testing](#swift-testing) 用に設定されたスイートのテストで機能します。`Tuist.swift`で有効化します。:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

ローカルでの `tuist test` は、デフォルトの戦略と同様にスコープ内のすべてのテストを実行します。ローカルでも選択的に実行するには、`local: true` を渡します。:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) は、マニフェストの内容に関わらず、1回の実行においてローカルでの選択的テストのオン/オフを切り替えます。

この戦略には以下が必要です。

- **CI実行時にカバレッジがアップロードされます。** Tuistは、すべてのテストの実行でアップロードされたテストごとのカバレッジに基づいてテストを選択します。カバレッジをアップロードしない実行を含め、すべての実行で選択が行われます。詳細は [各テストの実行内容を記録する](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0以降** [テストターゲットによってリンクされる](#linking-testcoverageattribution)。各テストが実行するファイルを記録し、Tuistが選択しなかったテストをスキップします。これがないターゲットは、デフォルトの場合と同様に、ターゲット全体がスキップされるだけです。
- **macOSまたはシミュレーター。** Tuistは、実機ではなく、macOSおよびiOS、tvOS、watchOS、visionOSの各シミュレーターで実行された各テストの情報を記録します。tvOS、watchOS、およびvisionOSのシミュレーターには、Tuist CLI 4.221.0-rc.4以降が必要です。
- **フルテスト実行を十分な頻度で** すべてのテストの実行がベースラインとなり、各テストが実行した内容を記録します。選択的実行は、同じプラットフォーム上のコミット履歴内の最近の実行と比較し、ベースラインがない場合はカバレッジを適用しません。Tuist CLI 4.221.0-rc.1以降では、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>がどのCI実行を対象とするかを決定します。デフォルトでは、デフォルトブランチ上のすべての実行が対象です。ルールによって決定されたフル実行は、`--no-selective-testing` と同様に、すでにハッシュがパスしたターゲットも実行します。それ以前のバージョンでは、次のように自分で実行してください。 [各テストの実行内容を記録する](#recording-what-each-test-executed) で説明しています。

この戦略を有効にすると、`tuist test` はすでにハッシュがパスしたターゲットをスキップし、残りのターゲットのうち変更が影響を与える可能性のあるテストを Tuist に問い合わせます。影響を受けるテストがないターゲットはビルドされません。新しいテスト、前回失敗したテスト、変更されたテストファイル内のテスト、およびカバレッジが記録されていないテストは常に実行されます。

カバレッジが適用されない場合があり、出力にその理由が表示されます。ハッシュがパスしなかったターゲットのすべてのテストが、デフォルトの選択的テストと同様に実行されます。これは、同じプラットフォームに最近のベースラインがない場合、変更が 5,000 個を超えるファイルに影響する場合、または `Package.resolved` のようにテストに影響を与える可能性のあるファイルが変更された場合に発生します。, `Project.swift`、または `.xcconfig` です。すべてのテストを実行するには、`--no-selective-testing` を渡します。.

### CIでのブランチルール {#branch-rules-on-ci}

CIでは、プロジェクトの<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>が、各実行でテストを選択するかすべて実行するか、および各テストの実行内容を記録するかどうかを決定するため、すべてのブランチで同じ `tuist test` が機能します。デフォルトでは、デフォルトブランチ上の実行はすべてのテストを実行し、その証拠の更新が必要な場合に各テストの実行内容を記録します。それ以外のブランチでは選択的実行が行われます。ルールの変更は **プロジェクト設定 → テスト選択** ダッシュボードで変更します。<.localized_link href="/guides/features/selective-testing#branch-rules">ブランチルール</.localized_link>には、デフォルトブランチに直接プッシュするチーム、リリースブランチ、およびマージキューの例が記載されています。

このルールにはTuist CLI 4.221.0-rc.1以降が必要です。それ以前のバージョンでは、CI上のすべての実行で選択的テストが行われるため、次のようにしてすべてのテストを自分で実行してください。 [すべてのテストを自分で実行する](#recording-what-each-test-executed) で説明しています。

### 追跡ファイル {#tracked-files}

README など、どのテストのカバレッジにも含まれない変更ファイルは、テストを選択しません。しかし、カバレッジに表示されなくてもテストに影響を与えるファイルがあります。テストが読み取るフィクスチャ、実行時に読み込まれるリソース、または生成されたファイルなどです。これらを `Tuist.swift` のディレクトリからの相対パスのグロブパターンとして追跡ファイルにリストアップすると、それらのいずれかが変更されたときに、ハッシュがパスしなかったターゲットのすべてのテストが実行されます。

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

独自のパターンは Tuist のデフォルトに追加されます。`Package.resolved`、, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved`、および `.xcode-version` です。`!` で始まるパターンは、Tuist のデフォルトを含め、一致するファイルを除外します。

> [!NOTE]
> **デフォルトは任意の場所で一致し、独自のパターンはプロジェクト内で一致します**
>
> - **Tuist のデフォルトは** リポジトリの任意の深さで一致するため、`Package.resolved` はプロジェクト内、その上位のディレクトリ、およびリポジトリ内の他のすべてのプロジェクトで追跡されます。例外は `.xcode-version` で、リポジトリのルートでのみ追跡されます。
> - **独自のパターンは、**, 除外を含め、`Tuist.swift` のディレクトリからの相対パスです。`Tuist.swift` が `ios/` にある場合、, `Tests/Fixtures/**` は `ios/Tests/Fixtures/**` を追跡し、`!**/project.pbxproj` は `ios/` 以下の `project.pbxproj` ファイルの追跡のみを停止します。

実行の Selective Testing タブにある Config タブには、Tuist のデフォルトを含む実行で使用されたすべてのパターンがリストされ、変更されたファイルが一致したパターンにマークが付けられます。

> [!NOTE]
> **テストカバレッジ**
>
> Xcode のものを含め、単一の実行のレポートを読み取るカバレッジツールは、テストスイート全体が実行されたと想定するため、選択的実行のレポートにはスキップされたテストが含まれません。Tuist の<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">コードカバレッジ</.localized_link>は、代わりに、各実行で記録する<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">ターゲットレベルのカバレッジ</.localized_link>を使用して、スキップされたテストターゲットのカバレッジを以前の実行から引き継ぎます。

### モノレポ {#monorepos}

デフォルトの追跡ファイルは任意の深さで一致するため、他のプロジェクトを含むリポジトリでは、他のプロジェクトの `Package.resolved` または `.xcconfig` の変更によってすべてのテストが実行されます。<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">カバレッジパス</.localized_link>を使用して、プロジェクトに属するファイルを指定します。:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist はこれらを 2 つのステップで適用します。

1. **まずパス。** パス外の変更ファイルは破棄されます。これらはテストを選択せず、全テストを実行させることもありません。
2. **残りのファイルに対する追跡ファイル。** Tuist のデフォルトを含む追跡ファイルのパターンは、残った変更ファイルに対して一致チェックされます。

`paths` はデフォルトを無効にするのではなく、デフォルトがどのファイルを見るかを決定します。`ios/` にあるプロジェクトで `paths: ["**"]` を使用している場合、`backend/Package.resolved` の変更は最初のステップで破棄されますが、`ios/Package.resolved` の変更はデフォルトに一致し、すべてのテストを実行します。独自のファイルの追跡を停止するには、`!` パターンを [`trackedFiles`](#tracked-files).

プロジェクトがリポジトリ内からビルドするローカル Swift パッケージは、パスに自動的に追加されます。パス外のコードを実行するテストは、そのコードが変更されても選択されないため、テストが実行する共有コードをリストアップします。`paths` がない場合、リポジトリ全体が対象となります。

### TestCoverageAttribution のリンク {#linking-testcoverageattribution}

パッケージを `Tuist/Package.swift` に追加し、マイナーバージョンにピン留めします。0.x のマイナーリリースで記録内容が変更される可能性があるためです。

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

次に、テストターゲットに追加します。アプリターゲットには絶対に追加しないでください。

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist はデフォルトでパッケージを静的フレームワークとしてリンクします。XCTest のみのターゲットはパッケージ内の何も参照しないため、リンカーはそれを破棄し、それに伴い記録とスキップも破棄されます。テストターゲットの `OTHER_LDFLAGS` に `-ObjC` を追加するか、`Tuist/Package.swift` でパッケージを動的にリンクしてください。:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing にはライブラリが参加できる監視 API がないため、そのテストにはスイートに TestCoverageAttribution の `.coverageAttribution` トレイトが必要です。このトレイトは、それを持つスイートにネストされているスイートにも適用されます。これを持たないスイートのテストはテストごとのカバレッジを記録しないため、ターゲットが実行されるたびに実行されます。

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **テストは重複してはなりません。** Swift Testing はデフォルトでプロセスのテストを並列実行し、カバレッジカウンターは同時に実行されるテストを区別できないため、それらのテストは独自のカバレッジを記録せず、常に実行されます。`.serialized` はスイート独自のテストのみを順序付けるため、ターゲットにスイートが 1 つしかない場合にのみ十分です。XCTest には何も必要ありません。並列テストは各テストクローンを独自のプロセスで実行します。
- **テストターゲットごとに並列化をオフにします。** Xcodeはこの設定を各テストターゲットに適用するため、選択的テストを適用したいターゲットに対してのみオフにでき、スキームの他のターゲットは並列実行を継続します。個別のスキームは不要です。テスト対象のターゲットに設定します。`.testableTarget(target: "CheckoutTests", parallelization: .disabled)`。これにより、そのターゲットのXCTestテストがクローンなしで実行されます。Tuistが生成するスキームはプロジェクトの`testingOptions`から値を取得し、`.parallelizable`または`.swiftTestingOnlyParallelizable`が含まれていない限りオフになります。`tuist test`に`-parallel-testing-enabled YES`または`NO`を渡すと、その実行における全ターゲットの設定がオーバーライドされます。
- **スキップにはSwift 6.3 (Xcode 26.4)以降が必要です。** このトレイトはTuistが選択しなかったテストをキャンセルし、スキップされたものとしてレポートします。以前のバージョンでは、テストは引き続きカバレッジを記録しますが、Tuistが選択しなかったテストも実行されます。

### 常に実行されるテスト {#tests-that-always-run}

カバレッジはテストが実行するコードのみを確認します。実際の入力がフィクスチャ、リソース、ネットワーク、または環境であるテストは、カバーされているコードが変更されていなくても失敗する可能性があります。これをスキップ不可としてマークすると、Tuistが選択していない場合でも実行されます。

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

これは実行されるテストターゲットにのみ適用されます。すでにハッシュがパスしたターゲット、またはTuistがテストを一つも選択しなかったターゲットは全体としてスキップされ、決して開始されないため、そのスキップ不可のテストも実行されません。

詳細は [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) のすべてのオプションを参照してください。

### 選択内容の検証 {#inspecting-a-selection}

テスト実行のSelective Testingタブには、カバレッジが何を選択したかとその理由が表示されます。同じデータはCLIからも利用でき、スクリプト用に`--json`を使用したり、<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocolサーバー</.localized_link>を通じてエージェントに提供したりできます。:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

カバレッジが適用されない場合でも、テストはカバレッジベースの選択としてカウントされます。その理由には、`tracked_file_changed`など、カバレッジが判断できなかった理由が表示されます。.

### 各テストの実行内容を記録する {#recording-what-each-test-executed}

> [!WARNING]
> **これらの設定はブランチルールより優先されます**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` および `Tuist.swift` 内の `scope` は、プロジェクトのブランチルールによる決定よりも優先されます。これらは、ルールを無視する4.221.0-rc.1より前のTuist CLIで使用するか、特定のジョブの動作を意図的に変更する場合に使用します。

Tuistは各テストが実行したファイルに基づいて選択を行います。これは、テストにスコープ設定されたカバレッジをアップロードする実行のみを記録します。独自のスコープが設定されていない場合、ブランチルールによって選択されます。それ以前のCLIでは、カバレッジ戦略が設定されている場合、選択をオフにする実行でも、デフォルトでカバレッジはテストにスコープ設定されます。その実行のカバレッジのみをアップロードするには、スコープをその実行に設定します。

```swift
coverage: .coverage(upload: true, scope: .run)
```

記録にはテストプロセスでの TestCoverageAttribution が必要であり、Swift Testing の場合は [重複しない](#swift-testing)。実行にスコープされた実行ではどちらも不要なため、Swift Testing の並列処理を維持できます。`TUIST_TEST_COVERAGE` (`1`/`0`）はカバレッジのアップロードのオン/オフを切り替え、`TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）は `Tuist.swift` の設定に関係なく1回の実行のスコープを設定するため、CIでデフォルトブランチでのみ記録できます。

| 実行の内容 | コマンド |
| --- | --- |
| すべてのテストを実行し、各テストの実行内容を記録（デフォルトブランチ） | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| すべてのテストを実行し、カバレッジをアップロード | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| 選択し、カバレッジをアップロードして各テストの実行内容を記録 | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| 選択し、カバレッジをアップロード | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| 選択のみ（カバレッジなし） | `TUIST_TEST_COVERAGE=0 tuist test` |

これらのコマンドは `Tuist.swift` で `upload: true` が設定されていることを前提としています. `TUIST_COVERAGE_UPLOAD` も引き続き機能し、`TUIST_TEST_COVERAGE` より優先されます。また、`TUIST_TEST_SELECTIVE_TESTING=0` は `--no-selective-testing` と同様に選択をオフにします.

記録を伴わない選択的テスト実行は、その旨を出力に表示します。このような実行はTuistの選択基準を更新しません。パスしたテストは次回も同じ記録に基づいて再度判断され、前回の記録実行以降に追加されたテストは常に実行されます。カバレッジを記録しない実行は、テストが失敗しても後続の選択のための痕跡を残しません。デフォルトブランチでは記録を伴う実行を維持してください。これにより記録が更新され、選択的テストで見逃された問題も検出できます。

## プル/マージリクエストのコメント {#pullmerge-request-comments}

> [!WARNING]
> **Git forgeの統合が必要です**
>
> 自動プル/マージリクエストコメントを取得するには、<.localized_link href="/guides/server/accounts-and-projects">Tuistプロジェクト</.localized_link>をGit forgeと統合します。<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>、または<.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


Tuistプロジェクトが次のようなGitプラットフォームに接続され、 [GitHub](https://github.com)を使用し始め、CIワークフローの一部として`tuist test`を使用すると、Tuistは実行されたテストとスキップされたテストを含めて、プル/マージリクエストに直接コメントを投稿します。
![Tuist Previewリンクを含むGitHubアプリのコメント](/images/guides/features/selective-testing/github-app-comment.png)


## ダッシュボードでのミスの調査 {#investigating-misses-on-the-dashboard}

以前キャッシュされたテストターゲットがミスとして表示された場合、 **Selective Testing** タブでは、ハッシュを生成した入力を詳しく確認できます。行を展開すると、コンポーネントごとのサブハッシュ（ソース、依存関係、環境変数、プロジェクトおよびターゲットの設定、Info.plist、エンタイトルメント、ヘッダーなど）が表示されるため、実行間でドリフトした入力を特定できます。

Selective Testingカードの上部にある **Copy as JSON** ボタンを使用して、すべての選択的テストターゲットをハッシュとサブハッシュと共にエクスポートします。2回の実行間でJSONを比較することは、テストターゲットのハッシュがドリフトした際に変更された入力を確認する最も迅速な方法です。
