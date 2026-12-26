---
{
  "title": "Xcodeキャッシュ",
  "titleTemplate": ":title · キャッシュ · 機能 · ガイド · Tuist",
  "description": "TuistのXcodeキャッシュ統合により、ローカルおよびCIでのXcodeビルドを高速化します。"
}
---
# Xcodeキャッシュ {#xcode-cache}

TuistはXcodeコンパイルキャッシュをサポートしており、チームはビルドシステムのキャッシュ機能を活用してコンパイル成果物を共有できます。

XcodeキャッシュはXcode 26で導入されました。Xcodeビルドキャッシュと呼ばれることもあります。入力に基づいてキー付けされたコンパイル成果物を再利用し、Tuistのリモートキャッシュによりそれらの成果物をマシン間で共有できます。DerivedDataやClangモジュールキャッシュとの関係については、 <.localized_link href="/references/concepts/build-cache#xcode">Xcodeキャッシュとは？</.localized_link>を参照してください。キャッシュがビルドのどの部分を削減するか、およびプロジェクトで最初に修正すべき内容を確認するには、 [遅いビルド](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **モジュールキャッシュとの組み合わせ**
>
> Xcodeキャッシュと <.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link> は異なる粒度で動作し、互いに補完し合います。モジュールキャッシュは、ビルド実行前にモジュール全体を事前ビルドされた `.xcframework`に置き換える一方、Xcodeキャッシュはビルド中にコンパイル出力を再利用します。

> [!TIP]
> **開発者マシンでは、 `CompilationCache.noindex` クリーンアップ時に**
>
> を保持してください。デフォルトでは、コンパイルキャッシュストアは `DerivedData`内に存在するため、 `DerivedData` を削除すると、ビルド成果物と一緒にキャッシュも失われます。開発者マシンでは、ビルド成果物のみを削除することをお勧めします。そうすれば、再ビルド時にディスク上のストアからリプレイされ、何もフェッチする必要がありません。

## セットアップ {#setup}

Tuistアカウントとプロジェクトをまだお持ちでない場合は、以下を実行して作成できます。

```bash
tuist init
```

を用意し、 `Tuist.swift` を参照する `fullHandle`ファイルを作成したら、以下を実行してプロジェクトのキャッシュをセットアップできます。

```bash
tuist setup cache
```

このコマンドは、Swiftの [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) を作成し、起動時にローカルキャッシュサービスを実行します。このサービスはSwiftの [ビルドシステム](https://github.com/swiftlang/swift-build) がコンパイル成果物を共有するために使用します。最初は開発者マシンで実行し、その後は各CIジョブのセットアップの一部として実行してください。

CIでキャッシュをセットアップするには、 <.localized_link href="/guides/server/authentication#continuous-integration">認証済みであることを確認してください。</.localized_link>.

### キャッシュコンポーネントの更新 {#updating-the-cache-components}

キャッシュプロキシは、最後にセットアップを実行したTuistのインストールパスに固定されるのではなく、安定したランチャーを使用します。一度インストールされると、 `tuist setup cache` およびキャッシュが有効化された `tuist generate` 使用可能なターゲットは新しいTuistリリースへと更新されます。そのため、古いTuistに固定されたプロジェクトによって共有プロキシがダウングレードされることはありません。生成処理は既存のランチャーターゲットを更新するのみで、サービスのインストール、認証、プラグインの置換、プロキシの再起動は行いません。カスタムプラグイン、プロキシ、ソケット、またはレジストリのオーバーライドが指定されている場合、自動更新はスキップされます。

実行中のプロキシは、キャッシュリクエストが少なくとも30秒間なく、進行中のリクエストやバックグラウンド作業がなく、パブリケーションスプールが排出された後にのみ、新しいターゲットを採用します。その後終了し、launchdが選択されたCLIを起動して、サービスの引数と認証情報環境を保持します。実際にターゲットを採用したプロキシのみが、バンドルからディスク上のプラグインをアトミックに更新します。セットアップは、古いプロキシがまだ排出中である間に新しいプラグインをインストールすることはありません。インストールされたプラグインが見つからない場合、明示的なアイドル状態のセットアップが選択されたプロキシを再起動して更新を再試行します。レジストリとスプールを所有するプロキシは引き続き1つだけです。利用できないターゲットや排出されていないアップロードがある場合、アクティブなリクエストを中断するのではなく、切り替えが遅延されます。認証情報の更新は、切り替え前でも選択されたCLIに従うため、古いCLIインストールを削除しても、排出待ちのアップロードが孤立することはありません。

安定したランチャーより前に作成された既存のインストールには、1回の明示的な移行が必要です。ビルドが実行されていないときに以下を実行してください。

```bash
tuist setup cache
```

その移行後、Tuistを更新して通常の `tuist generate` を実行するだけで、プロキシとインストール済みプラグインを更新できます。CLIリリースごとにセットアップを再実行する必要はありません。同じパスで更新されたXcodeを含む、異なるXcodeを選択するには明示的なセットアップが引き続き必要です。設定が変更された場合、セットアップによって共有サービスが置き換えられる可能性があるため、まずマシン上のすべてのビルドが完了するのを待ってください。プロキシは以前のプラグインプロトコルと現在のプロトコルの両方をサポートしているため、Xcodeにすでに読み込まれている互換性のあるプラグインは、プロキシのアップグレード後も引き続き動作します。最新のプラグインを読み込むにはXcodeを完全に終了して再度開いてください。ただし、互換性のある読み込み済みプラグインの場合は即時再起動は不要です。リリースによって生成されるビルド設定が変更された場合は、プロジェクトを再生成してください。

選択したTuistのインストールは利用可能な状態に保ってください。ランチャーは起動、設定、および認証情報の更新にそれを使用します。ランチャーが更新されると、古いインストールは削除できます。選択した実行ファイルが削除されたか、または実行可能でなくなった場合、 `tuist setup cache` 利用可能なインストール（古いリリースであっても）を使用して、キャッシュを最初に破棄することなくターゲットを修復できます。安定した実行ファイルのエイリアスはパッケージマネージャーのアップグレードをまたいで保持され、シンボリックリンクはインストールの同一性を比較する際にのみ解決されます。起動時にプロキシは実際に起動されたバージョン（その場での更新や意図的なロールバックを含む）を記録し、同時に使用された最高バージョンを保持して、無関係な古いチェックアウトが使用可能なインストールを切り替えてしまうのを防ぎます。

リリースバージョンのないソースビルドCLIおよび明示的な `TUIST_CAS_PLUGIN_PATH` または `TUIST_CAS_PROXY_PATH` セットアップでは、自動バージョン選択の代わりに明示的な起動構成を使用します。それらのコンポーネントを再ビルドした後は、セットアップを再実行してください。セットアップはそれらの最新状態を確認し、置き換えの準備が完了した後でのみ、管理対象ターゲットの移行を無効にします。

`tuist teardown cache` ランチャーターゲットを削除する前にサービスを停止しますが、既存プロジェクト用の安定したプラグインは保持されます。サービスの停止に失敗した場合でも、そのランチャーは再起動や再削除の試行のために引き続き利用可能です。削除が正常に完了した後、生成処理によってサービスを再作成することはできません。

### Xcodeのビルド設定を構成する {#configure-xcode-build-settings}

既存のXcodeプロジェクトの場合、次のコマンドで出力されるビルド設定を `tuist setup cache` プロジェクトのビルド設定または既存の `.xcconfig` ファイルにコピーしてください。このコマンドはアカウントの構成を出力するだけで、構成ファイルを生成したりXcodeプロジェクトを編集したりすることはありません。 `$(inherited)` を拡張する際には `OTHER_SWIFT_FLAGS` を保持して、他のコンパイラオプションが維持されるようにしてください。

設定には以下のものが含まれます。

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

以下の点に注意してください。 `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`、および `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` は次のように追加する必要があります。 **ユーザー定義のビルド設定** 。これらはXcodeのビルド設定UIに直接表示されないためです。

> [!NOTE]
> **プラグインのパス**
>
> `libtuist_cas_plugin.dylib` はTuistに同梱されているコンパイルキャッシュプラグインであり、 `tuist` 実行ファイルの隣にあります。 `tuist setup cache` はそれを `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`、および `COMPILATION_CACHE_PLUGIN_PATH` はそのコピーを指します。このパスはすべてのマシンで同じであり、Tuistを更新しても変更されないため、この設定をプロジェクトと一緒にコミットできます。セットアップと新しく起動されたプロキシは、選択されたTuistバンドルからコピーを更新します。古いチェックアウトからセットアップを実行しても、新しいプラグインがダウングレードされることはありません。

> [!NOTE]
> **プロジェクトごとに1つのソケット**
>
> `tuist setup cache` はマシンごとに1つのキャッシュプロキシをインストールするため、すべてのプロジェクトが同じ `COMPILATION_CACHE_REMOTE_SERVICE_PATH`を使用します。 `tuist-instance` プラグインオプションがプロジェクトを識別します。
>
> Xcodeは `OTHER_SWIFT_FLAGS` のみをSwiftコンパイラに渡し、ビルドシステム自身が行うキャッシュルックアップには渡しません。それらのルックアップは、同じビルド内のSwiftコンパイラのオプションからプロジェクトを学習します。 `tuist build`, `tuist test` および `tuist xcodebuild` も、プロジェクトをそれらに直接渡します。Swiftコードを含まず、通常の `xcodebuild` やXcodeアプリなど別の方法でビルドされるプロジェクトは、ソケットパスの後にプロジェクトを追加できます。 `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`。そうしない場合、キャッシュプロキシがまだプロジェクトを認識していないマシン（ジョブ間でリセットされるCIマシンなど）での最初のビルドでは、すでにキャッシュされている一部のファイルが再コンパイルされる可能性があります。

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` はCおよびObjective-Cの**
>
> この設定を「キャッシュサービスが存在する場所」と解釈して、オプション扱いしてしまうことがあります。しかし、これはC、Objective-C、事前コンパイルされたモジュール、および事前コンパイルされたヘッダーを共有するかどうかを決定するスイッチでもあります。ビルドシステムは、リモートキャッシュサービスが構成されている場合にのみ、それらのキャッシュを実行します。これを省略してもSwiftのコンパイルは共有されますが、C/Objective-Cのすべてのファイルとすべてのモジュールは、そのプロジェクトを以前にビルドしたことのないマシンで再コンパイルされます。

> [!NOTE]
> **並行キャッシュルックアップ**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` ビルドシステムが各コンパイルに対して行うリモートキャッシュの参照を、ビルドの実行レーンで少しずつ処理するのではなく、ビルドの他の処理と並行して実行します。リモートキャッシュとの間で多くのコンパイルのミスや復元が発生するビルドほど、より早く完了します。

実行時にこれらの設定を指定することもできます。 `xcodebuild` 次のようなフラグを追加します。

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Xcode 27以降でのプレフィックスマッピング**
>
> Xcode 27以降では、 `tuist setup cache` も表示されます `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`、および `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`。これにより、コンパイルのキャッシュキーがプロジェクトおよび `DerivedData` の配置場所に依存しなくなります。これらをユーザー定義のビルド設定として追加します。これらを有効にするとすべてのキャッシュキーが変更されるため、次のビルドでキャッシュが再度構築されます。 `tuist generate` は、 `enableCaching` がオンの場合にこれらを自動的に設定します。
>
> コンパイラはマッピングされたパスをコードカバレッジデータにも書き込みますが、Xcodeはそれらを解決できないため、カバレッジレポートにはプレフィックスマッピングを使用してコンパイルされたすべてのソースが欠落することになります。表示される設定と、 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` の設定により、コードカバレッジを収集するビルドではプレフィックスマッピングが無効になります。 `tuist generate` も同じことを行います。これらのビルドでもコンパイルキャッシュは使用されますが、キャッシュキーはプロジェクトおよび `DerivedData` のパスに依存します。
>
> これらの設定を `xcodebuild` にコマンドラインで渡す際は、 `$(...)`を含む値をシングルクォートで囲みます。 `OTHER_SWIFT_FLAGS` の場合と同様です。そうしないと、シェルによってそれらが空の文字列に展開され、プレフィックスマッピングが無効になります。
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **生成されたプロジェクト**
>
> プロジェクトがTuistによって生成されている場合、これらの設定を手動で行う必要はありません。
>
> その場合、必要なのは `enableCaching: true` を `Tuist.swift` ファイル:
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### プレフィックスマッピングを使用したカバレッジ {#coverage-with-prefix-mapping}

デフォルトでは、生成されたプロジェクトはXcodeのカバレッジレポートと `xccov` を正常に機能させ続けるために、カバレッジビルドのプレフィックスマッピングを無効にします。チェックアウト間でカバレッジのコンパイルを共有可能にするには、これをオンにできます。

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

その `TUIST_COVERAGE_PREFIX_MAPPING` 環境変数（`1` または `0`）は `prefixMapping`より優先されます。このオプションはXcode 27以降に適用され、 `enableCaching`が必要です。カバレッジ `tuist test` アップロードはこれに対応しています。Tuistは `llvm-cov`を使用して実行を計測します。これはマッピングされたパスでソースを読み取り、リポジトリのファイルに紐付けます。Xcode独自のカバレッジレポートおよび `xccov` はそれらのソースを省略する場合があります。また、結果バンドルの `xccov` レポートにフォールバックするアップロードも、 `llvm-cov` のエクスポートに失敗した場合は同様です。マッピングされた `#filePath` 値は、ソースファイルからの相対パスでフィクスチャを検索するテストにも影響する可能性があります。代わりに、明示的なランタイムチェックアウトパスを通じてフィクスチャを解決してください。カバレッジを自分で処理する場合は、計測済みバイナリとそれぞれのターゲットの `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`を関連付けます。これにより、仮想プレフィックスがローカルディレクトリに再マップされます。プロジェクトごとのマッピングが有効な場合、あるターゲットのマップをすべてのバイナリに再利用しないでください。

coverage-prefix設定は、カバレッジアーティファクトに書き込まれるパスを制御するため、バイナリキャッシュおよび選択的テストのハッシュに影響します。このオプションを変更するか、 `TUIST_COVERAGE_PREFIX_MAPPING` を異なる値に設定すると、通常のビルドでもそれらのハッシュが無効になります。バイナリキャッシュと選択的テストの結果を共有する場合は、開発者とCIジョブ間で値を一貫させてください。

### 生成されたプロジェクトのデバッグ {#debugging-generated-projects}

復元されたネイティブモジュールには、リンクされたデバッグ情報とコンパイルキャッシュへのアクセスが必要です。Tuistは、dSYMとスライスごとのソースIDメタデータを使用してDebugおよびReleaseモジュールをウォームアップし、デバッグシンボルをオフにする構成（`GCC_GENERATE_DEBUGGING_SYMBOLS`）の場合でも生成します。その後、ターゲットを置き換える前に、コンシューマーの宣言済みソースに対してメタデータを検証します。メタデータが不足しているか互換性がない場合は、そのターゲットのソースが保持されます。スクリプトで生成された `.generated(...)` ソースには、検証可能なコンテンツチェックサムではなく宣言フィンガープリントがあるため、それらのターゲットはソースビルドのままとなり、ネイティブモジュールキャッシュには公開されません。実際のコンテンツチェックサムを持つ生成済みリソースアクセッサは引き続き対象となります。サポートされていないデバッグ情報は、関連しないプロダクトをブロックせずに影響を受けるターゲットの公開をスキップしますが、ソースの変更とキャンセルは依然としてウォームアップを失敗させます。キャッシュ形式が変更されるため、古いバージョンでウォームアップされたアーティファクトは再ウォームアップが必要です。

検証済みの置き換えの場合、Tuistはコンシューマーが所有するdSYM UUID plistにソース再配置を準備し、静的キャッシュコード専用のデバッグコンパニオンをリンクします。キャッシュされたバイナリを書き換えたり、LLDBの永続グローバルソースマップにプロデューサーソースパスをインストールしたりすることはありません。明示的なデバッガ初期化子とモジュールローダー設定が引き続き優先されます。CIでは（ `CI` または `JENKINS_URL` が設定されている場合）、これを行うスキームのプレアクションは変更なしで終了します。そこではデバッガがテストにアタッチされないためです。デバッグシンボルとソース再配置は、ソース相対のランタイムファイルアクセスやネイティブXcodeカバレッジレポートを修復しません。カバレッジバリアントの選択とLLVMエクスポートは引き続き個別の機能です。

次の機能では `enableCaching: true`、TuistはRunおよびTestアクションのLLDBソースマップを構成します。アクションにカスタムLLDB初期化子がある場合、Tuistは最初に解決済みのソースマップを書き込み、次にカスタム初期化子をソースとして読み込むことで、マップを拡張またはオーバーライドできるようにします。それ以外の場合、 `~/.lldbinit-Xcode` ファイルが存在する場合はそれを読み込み、 `~/.lldbinit`にフォールバックしてからソースマップを置き換えます。ホームファイルは1つだけ読み込まれ、二重読み込みを防ぎながらユーザーごとのデバッガ設定を復元します。置き換えにより、以前の実行からの古いマッピングが削除され、ホームファイルのソースマップより優先されます。存続させるべきソースマップエントリは、アクションのカスタム初期化子に記述してください。他のホーム設定は保持されます。Tuistのキャッシュ固有のモジュール検索パス、ローダー設定、およびClangフラグはその後適用され、それらの設定のユーザー値より優先されます。ホームファイルのエラーは、後続のコマンドの読み込みを停止することなく表示され続け、コマンドはエコーされません。この初期化子の保持は、モジュールキャッシュから復元されたバイナリに対してTuistがデバッグを構成する際にも、 `enableCaching` およびそれ以前のXcodeバージョンでも適用されます。

Xcode 27以降では、生成されたプロジェクトはXcodeのプロジェクトごとのプレフィックスマッピング（`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` および `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`）を、プロジェクトで設定しない限りオフにします。これらのプレフィックス（ `/^src`など）はプロジェクトごとに異なるディレクトリを指し、LLDBはデバッグ対象のターゲットのプロジェクトに対してのみそれらを解決します。代わりに、ソースはワークスペース全体のプレフィックスで記録されます： `/^root` Tuistルートディレクトリには `/^spm` Swiftパッケージのスクラッチディレクトリには、および `/^intermediates` および `/^products` ビルド出力にはが割り当てられます。これらはそれぞれ、すべてのプロジェクトで同じディレクトリを指すため、ブレークポイントはワークスペース内の任意のプロジェクトのソースで解決されます。

Tuistルート外のパスはマッピングされません。ルート外のプロジェクトのキャッシュキーはチェックアウト場所に依存するため、他のチェックアウトやマシンではキャッシュミスが発生します。チェックアウト場所に依存しないキーを保持するには、そのプロジェクトのマニフェストでプロジェクトごとのマッピングをオンにします：

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

これらの設定をその `Project`に渡します。別のプロジェクトのターゲットをデバッグする場合、LLDBはそのプロジェクトのソースを見つけることができません。マニフェストのプロジェクトベース設定はプロジェクトレベルのxcconfig値より優先されるため、マニフェスト自体で設定してください。

これらの設定を変更すると、コンパイルキャッシュのキー、バイナリキャッシュのハッシュ、および選択的テストのハッシュが変更されるため、それらのキャッシュは再度ウォームアップが必要です。チーム全体で選択を一貫させてください。

### キャッシュアップロードポリシー {#cache-upload-policy}

デフォルトでは、キャッシュサービスはリモートキャッシュに対してアーティファクトのダウンロードとアップロードの両方を行います。これは、 `xcodeCache` の `Tuist.swift` ファイル内のオプションで制御でき、読み取り専用モードを有効にすると、アーティファクトはダウンロードされますがアップロードされなくなります：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

一般的なパターンは、ローカル環境を読み取り専用に保ちつつ、ビルドが再現可能なCIからのみアーティファクトをプッシュすることです。これは、 `Environment.isCI`を使用して実現できます。これは、 `CI` ほとんどのCIプロバイダーによって設定される

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

環境変数をチェックします。この設定により、ローカルビルドはアップロードせずにキャッシュされたアーティファクトの恩恵を受け、CIビルドはチームの他のメンバーのためにキャッシュを充実させます。

アップロードポリシーは、 `tuist setup cache`を実行するマシン上でプロジェクトごとに記録されます。これを変更するには、 `upload` を更新し、 `tuist setup cache` を再度実行します。そして `tuist generate` Tuistがプロジェクトを生成する場合も同様です。その後のアップロードは、そのマシンのキャッシュを再起動せずに新しいポリシーに従います。同じプロジェクトのジョブを1台のマシンで同時に実行する場合、それらはポリシーを共有するため、最新の `tuist setup cache` がすべてのジョブのポリシーを決定します。

### ストアのサイズ制限 {#store-size-limit}

コンパイルキャッシュストアはビルドのたびに増加します。プロジェクトのストアサイズを制限するには、 `storeSizeLimit` を `Tuist.swift` ファイル:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuistは、キャッシュプロキシの起動時（ビルドが使用する前）およびビルドが実行されていない間は10分ごとに、プロジェクトの各ストアをチェックします。 `tuist setup cache` は、プロキシが実行されていない場合にプロキシを起動するため、 `tuist setup cache` ビルドの前および `tuist teardown cache` の後に実行されるCIジョブは、ジョブの開始時に長期間稼働するランナーのストアを制限します。新しいビルドが制限値の約半分まで書き込むと、ストア内の最も古いキャッシュ出力が削除されるため、ストアサイズは制限値付近に落ち着きます。ビルドの実行中はストアが制限値を超える可能性があり、制限値を設定した時点で既に超えていたストアも、新しいビルドがその分だけ書き込むと縮小します。デフォルトの場所のように複数のプロジェクトが同じストアを使用する場合、それらの制限値のうち最小値が適用されます。この制限は、 `tuist setup cache`を実行するすべてのマシンに適用されるため、制限値を変更した後は再度実行してください。既に実行中のキャッシュプロキシは実行を継続し、次のチェック時に新しい制限値を適用します。

### モジュールキャッシュのハッシュ {#module-cache-hashes}

コンパイルキャッシュの設定は、 <.localized_link href="/guides/features/projects/hashing">モジュールキャッシュのハッシュ</.localized_link>に含まれません。Tuistはすべての `COMPILATION_CACHE_*` ビルド設定、およびすべての `-cas-plugin-option` フラグとその値をハッシュから除外します。 `enableCaching` をオンまたはオフにしても、アップロードポリシーを変更しても、ターゲットのハッシュは維持されるため、 <.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link> で既にウォームアップ済みのバイナリは有効なままです。Xcodeキャッシュを使用する場合と使用しない場合のビルドを、同じモジュールキャッシュに対して比較できます。

> [!NOTE]
> **プレフィックスマッピング設定はハッシュ化されます**
>
> Xcode 27以降では、 `enableCaching: true` も設定します。 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`および `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 設定もハッシュ対象となります。これらの設定はモジュールキャッシュのハッシュに含まれるため、Xcode 27以降では、 `enableCaching` をオンまたはオフにすると、ターゲットのハッシュが変更されます。

### 大きな出力の一部の再利用 {#reusing-parts-of-large-outputs}

サーバーがサポートしている場合、Xcodeキャッシュは大きな出力をチャンク単位で転送し、以前のバージョンから変更されたチャンクのみを送受信します。チャンクは `DerivedData`とは別の小さなローカルキャッシュに保持されるため、コンパイルキャッシュのクリーンアップ後も残ります。小さな出力、古いサーバー、古いクライアントは、通常の出力全体の転送を使用します。

これにより、再コンパイルされる量ではなく、ダウンロードおよびアップロードされる量が削減されます。一致するチャンクがない初期状態のマシンでは、依然として出力全体がダウンロードされます。

### 継続的インテグレーション {#continuous-integration}

CI環境でキャッシュを有効にするには、ローカル環境と同じコマンドを実行する必要があります。 `tuist setup cache`.

ジョブで `xcode-select` または `DEVELOPER_DIR` を使って Xcode のバージョンを選択する場合は、必ず `tuist setup cache` より前に実行してください。Xcode 26 と Xcode 27 ではコンパイル出力の保存形式が異なるため、この順序を守らないと、一部の Tuist のバージョンでリモートキャッシュのヒットやアップロードが行われなくなります。

認証には、 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC認証</.localized_link> （サポートされているCIプロバイダーに推奨）または、 <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link> を `TUIST_TOKEN` 環境変数経由で使用できます。

OIDC認証を使用するGitHub Actionsのワークフロー例:
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

詳細は <.localized_link href="/guides/integrations/continuous-integration">継続的インテグレーションガイド</.localized_link> をご覧ください。トークンベースの認証や、Xcode Cloud、CircleCI、Bitrise、Codemagicなど、他のCIプラットフォームの例も紹介しています。

#### ジョブ間で状態を保持するランナー {#persistent-runners}

ジョブが `TUIST_TOKEN`（または非推奨の `TUIST_CONFIG_TOKEN`）で認証すると、`tuist setup cache` が起動するキャッシュサービスはそのトークンを LaunchAgent の設定と環境に保持します。サービスが実行されている間、同じ macOS ユーザーで実行されるジョブはすべてそれを読み取ることができます。Tuist や GitHub がホストするランナーなど、ジョブごとに破棄されるランナーは影響を受けません。

**セルフホストの GitHub Actions ランナーでは**, Tuist 4.222.0 以降、ジョブが終了すると（ジョブが失敗またはキャンセルされた場合でも）、サービスは自動的に停止します。数秒以内に LaunchAgent を削除し、最大2分かけて未完了のアップロードを完了させてから終了します。終了するまで、トークンは環境に残ったままです。複数のジョブがサービスを共有する場合、最後に `tuist setup cache` を実行したジョブが終了した後に停止します。macOS ユーザーごとにキャッシュサービスは1つだけ存在するため、トークンを使用してキャッシュをセットアップするジョブは、同じユーザーに対して自分または他のジョブが以前にセットアップしたサービスを置き換え、その後停止します。

> [!WARNING]
> **各ジョブで `tuist setup cache` を実行する**
>
> トークンを使用して1つのジョブで `tuist setup cache` を一度だけ実行し、後続のジョブでそのサービスに依存していた場合、それらのジョブはローカルキャッシュのみでビルドするようになります。キャッシュを使用する各ジョブに `tuist setup cache` を追加してください。ジョブ終了後もサービスを実行し続ける場合は、トークンを使用して `tuist setup cache` を実行するすべてのジョブで `--keep-running` を渡すか、`TUIST_SETUP_CACHE_KEEP_RUNNING=1` を設定します。これにより、`tuist teardown cache` を実行するまで、後続のジョブでトークンが読み取り可能な状態のままになります。.

**他の CI プロバイダー、および Tuist の旧バージョンでは**, サービスはジョブ終了後も実行され続けます。複数のジョブを実行するセルフホストの Mac では、トークンを設定するすべてのジョブの終了時に、失敗時にも実行されるステップでサービスを停止してください。たとえば、GitHub Actions では次のようにします。

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` はサービスを停止して LaunchAgent を削除しますが、トークンは必要ありません。進行中のアップロードを待機せず、同じ macOS ユーザーの他の実行中のビルドはローカルキャッシュのみを使用する状態になります。ステップが実行される前にマシンが停止した場合、そこで `tuist teardown cache` を実行するまでトークンがマシンに残ります。これは、このステップなしにそのようなジョブを実行したマシンにも同様に当てはまります。

どちらの場合も、完了しなかったアップロードはディスクに残り、そのマシンで次に `tuist setup cache` が実行された後に送信されます。ただし、コンパイルキャッシュストアが削除された場合、または1時間以上経過した場合は除きます。

Mac で複数のジョブを同時に実行する場合は、各ランナーに固有の macOS ユーザーを割り当ててください。フォークからのプルリクエストなど、信頼できないジョブを、シークレットを持つジョブと同じ macOS ユーザーで実行しないでください。それらのジョブには、ジョブごとに破棄されるランナーを使用してください。そのようなマシンで既に信頼できないジョブが実行されている場合は、トークンを取り消して新しいものを作成してください。

CI プロバイダーがサポートしている場合は、<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 認証</.localized_link>を優先してください。そのセッションもマシンに保存されますが、1 時間以内に期限切れになります。アカウントトークンには、ジョブに必要なスコープとプロジェクト、および有効期限のみを付与してください。

### CIでのコンパイルキャッシュストア {#compilation-cache-store-on-ci}

コンパイルキャッシュストアは、Xcodeがコンパイル出力を保存するローカルディレクトリです。 `COMPILATION_CACHE_CAS_PATH` ビルド設定によってその場所が設定され、デフォルトでは `CompilationCache.noindex` 内の `DerivedData`.

#### ステートフルストア {#stateful-store}

ビルド間でストアを保持するには、 `COMPILATION_CACHE_CAS_PATH` (および `TUIST_COMPILATION_CACHE_CAS_PATH` の `tuist cache`) を永続的な1つのパスに向け、そのサイズを [ストアサイズ制限](#store-size-limit).

## トラブルシューティング {#troubleshooting}

### ビルド時にXcodeキャッシュプロキシの失敗が警告される {#cas-proxy-failed}

ビルド時に次のような警告が表示され、Xcodeが `CAS error:` または `CAS operation failed:` を、最初にエラーが発生したコンパイルに応じてプレフィックスとして付加する場合、

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

コンパイルキャッシュが `tuist setup cache` がインストールしたローカルキャッシュプロキシに到達できなかったことを意味します。ビルド自体は成功しますが、影響を受けたコンパイルはリモートキャッシュヒットを得られないため、空のキャッシュでビルドした場合と同じように実行されます。アップロードされたデータはディスクに保持され、プロキシが再びリクエストを処理できるようになると送信されます。同じビルドの途中で復帰すればその時点で、間に合わなければ同じマシンでの次のビルド時に送信されます。ジョブ後に破棄されるCIマシンでは、これらは失われます。警告はビルドごとに1回、XcodeのIssueナビゲーターと `xcodebuild` の出力に表示されます。

プロキシが実行中かどうかを確認するには、警告に記載されているソケットをリッスンしているプロセスを探します。

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

コマンドを実行しても何も出力されない場合は、 `tuist setup cache` を実行してプロキシを再起動してください。CIでは、 `tuist setup cache` を `xcodebuild` の呼び出し前に実行してください。

### ビルドが極端に遅く、 `CAS error: deadlineExceeded` 警告が {#cas-deadline-exceeded}

ビルドが予想より大幅に長くかかり、Xcodeのビルドログに次のような警告が多数表示される場合、

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

または:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

その設定は `COMPILATION_CACHE_REMOTE_SERVICE_PATH` が何もリッスンしていないソケット、通常はプロジェクトごとのソケット (`~/.local/state/tuist/<org>_<project>.sock`) を指しています。これは、以前のバージョンのTuistが設定したものです。Tuistはもはやそのソケットを提供しません。Xcodeは即座に失敗するのではなく、コンパイルキャッシュのリクエストごとに接続を再試行するため、ビルドに1時間以上かかる可能性があり、Tuistはその動作を変更できません。

これを修正するには:

- **生成されたプロジェクト**: を `tuist generate` 再度実行してください。
- **その他のプロジェクト**: を `COMPILATION_CACHE_*` ビルド設定を `tuist setup cache` で説明されているように出力し、 [Xcodeのビルド設定を構成する](#configure-xcode-build-settings).

Xcodeキャッシュを使用していない場合は、 `COMPILATION_CACHE_*` の代わりにビルド設定を削除して実行します `tuist teardown cache`.

### `uploaded CAS output` アップロードが無効になっているにもかかわらずローカルに表示されます {#uploaded-cas-output-with-upload-disabled}

次の場合、 `xcodeCache: .xcodeCache(upload: false)` （または `upload: Environment.isCI` CI以外のマシン上）が設定されている場合でも、 `note: uploaded CAS output ...` がビルドログに表示されることがあります。 `xcodebuild` はそれらの呼び出しをスキップする方法を持たないため、Tuistは引き続きそれらを受け取りますが、Tuistサーバーには何もパブリッシュしません。ダッシュボードのメトリクスはこれを考慮しているため、誤ったアップロードトラフィックは報告されません。

## 関連 {#related}

詳しく見る [Tuistの共有キャッシュ](https://tuist.dev/cache) で、エンジニアリングチームとコーディングエージェントがビルド成果物をどのように再利用しているかを確認できます。
