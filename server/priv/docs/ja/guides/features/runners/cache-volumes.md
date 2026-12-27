---
{
  "title": "キャッシュボリューム",
  "titleTemplate": ":title · ランナー · 機能 · ガイド · Tuist",
  "description": "GitHub Actions、Buildkite、GitLab CIを使用して、TuistのLinuxまたはmacOSランナージョブ間でXcode、モジュール、Gradleのキャッシュおよびその他の任意のディレクトリを保持します。"
}
---
# キャッシュボリューム {#cache-volumes}

Tuistランナーはジョブ間でキャッシュを保持できるため、新しいランナーもウォームスタートで開始できます。
各ジョブは、最後に保存された内容のプライベートな書き込み可能コピーを受け取ります。

- **管理対象キャッシュ** Xcodeのコンパイルキャッシュ、Tuistのモジュールキャッシュ、および
  Gradleのキャッシュを、それぞれ1つのステップで保持します。Tuistは各キャッシュの保存場所を把握しており、
  ストレージ内に保持します。
- **カスタムボリューム** パッケージマネージャーの
  ダウンロードキャッシュなど、任意のディレクトリを指定したキーで保持します。

これらのステップは、チェックアウトの後、キャッシュを使用するコマンドの前に追加します。
Tuistランナー以外では何も実行されず、キャッシュの問題で
ジョブが失敗することはありません。ステップは警告をログに記録し、ジョブは空の
キャッシュで続行されます。

> [!NOTE]
> macOS 27のランナーは、まだキャッシュボリュームやキャッシュされたチェックアウトをアタッチしません。それらの
> キャッシュステップは警告をログに記録し、ジョブは空のキャッシュで続行されます。また、
> `actions/checkout` は通常通りリポジトリをクローンします。

## 管理対象キャッシュ {#managed-caches}

ステップはキャッシュの保存場所を決定するだけです。既存のキャッシュ設定を維持してください。
`tuist setup cache`、またはコンパイルキャッシュを有効にするビルド設定（
<.localized_link href="/guides/features/cache/xcode-cache">Xcodeキャッシュガイド</.localized_link>を),
参照）、モジュールキャッシュの認証、および
Gradleのリモートビルドキャッシュ用の<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradleプラグイン</.localized_link>。
GitLab CIでは、`extends`が置き換えてしまうため、スニペットを`!reference`で結合します。
`before_script`.

### Xcodeキャッシュ {#xcode-cache}

macOSランナー上でXcodeのコンパイルキャッシュのストアを保持します。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### リモートキャッシュ経由で共有する {#xcode-remote-cache}

ボリュームはコンパイル出力をランナー上に保持するため、それを復元するジョブのみが
ウォームボリュームを再利用できます。ランナー間および開発者のマシンと共有するには、
Tuistの
<.localized_link href="/guides/features/cache/xcode-cache">リモートXcodeキャッシュ</.localized_link>を有効にしてください。:
`Tuist.swift` に `enableCaching` を設定し、ビルド前に `tuist setup cache` を実行
します。`tuist generate` はキャッシュ設定を追加します。Tuist がプロジェクトに対して行わない
`tuist setup cache`が出力する設定を手動で追加します。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

ストアはボリューム上に保持されます。ウォームボリュームを復元するジョブはそれを
ローカルで再利用し、空のボリュームで開始するジョブは
リモートキャッシュから出力を取得します。ボリュームが保存される前、ランナーは最大2分間
ジョブのアップロードがリモートキャッシュに到達するのを待機するため、保存されたストアが参照する
出力は、リモートキャッシュに存在しないものではありません。アップロードが時間内に完了しない場合、
ジョブによるボリュームへの変更は破棄されます。CIからのみアップロードするには、
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">キャッシュアップロードポリシー</.localized_link>を参照してください。.

### モジュールキャッシュ {#module-cache}

macOSランナー上でTuistのローカルキャッシュを保持します。
<.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link>のバイナリ、コンパイル済みマニフェスト、プラグイン、選択的テストの結果。

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### アプリごとのキャッシュ分離 {#separate-caches-per-app}

1つのリポジトリのジョブは、そのXcodeキャッシュとモジュールキャッシュを共有します。ジョブが
異なるアプリをビルドする場合は、`key`を使用して各アプリに独自のキャッシュを割り当て、ジョブが
そのアプリが生成したキャッシュを復元できるようにします。各キーは独立したボリューム（`tuist-xcode-<key>`または
`tuist-module-<key>`）となり、それぞれ独自の容量、保存回数、保持期間を持ちます。キーは最大
64文字の英数字、`.`、, `_`、または`-`で構成されます。キーを指定しないジョブは、引き続き
デフォルトキャッシュ

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

モジュールキャッシュは同じ入力を受け取ります（GitLab CIでは`TUIST_MODULE_CACHE_KEY`）。
キーをサポートしていないランナーイメージは警告を表示し、共有キャッシュを使用します。

### Gradleキャッシュ {#gradle-cache}

Gradleユーザーホームの`caches`および`wrapper`ディレクトリをLinuxおよび
macOSランナー上で保持します: 依存関係、変換済みのjar、コンパイル済みのビルドスクリプト、
およびGradleディストリビューション。ステップの前に`GRADLE_USER_HOME`を設定する場合は、
それらのディレクトリに対する`cache: gradle`などの他のキャッシュを無効にしてください。
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradleキャッシュも`key`を指定でき（GitLab CIでは`TUIST_GRADLE_CACHE_KEY`）、
同一リポジトリ内のプロジェクトはそれぞれ独立したキャッシュ（`tuist-gradle-<key>`）を保持します。Gradleは
デーモン停止時にのみユーザーホームをクリーンアップするため、このステップではジョブの
初回ビルドで代わりにクリーンアップを行い、後続のビルドはそのままにします。

## カスタムボリューム {#custom-volumes}

安定した`key`と`path`を選択し、依存関係のインストール前にボリュームをアタッチします。
パスは空または存在しない状態である必要があります。同じディレクトリに書き込むアーカイブキャッシュや
アーティファクトの復元を削除してください。複数のディレクトリを
1つのボリュームに保持するには、以下を参照してください。
[1つのボリュームに複数のディレクトリ](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### 1つのボリュームに複数のディレクトリ {#several-directories-in-one-volume}

1つのボリュームに複数のディレクトリを保持できます。GitHub Actionsでは、1行につき1つのパスをリストします。
Buildkiteでは`path`をリストに設定し、GitLab CIではディレクトリごとに1回ずつ`--path`を渡します。
空行と周囲の空白は無視されます。

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **共有容量** すべてのパスはボリュームの容量を共有し、
  一緒に復元および保存されます。
- **小さく関連するディレクトリをグループ化します。** 大きいまたは頻繁に変更されるディレクトリには
  専用のボリュームを割り当てます。
- **ネスト禁止** 1つのボリューム内のパスは、互いに含まれていてはなりません。
- **リストを変更すると、コールドスタートになります。** 各パスはボリューム内の独自のディレクトリに保存され、
  パスの記述方法によって識別されます。1つのパスと複数のパスを切り替える、
  またはパスの追加、削除、書き換えを行うと、そのレイアウトが変更されます。
  変更後の最初のジョブは、影響を受けるパスに対してコールドスタートから開始されます。
  リストから削除されたパスのコンテンツは、
  削除するまでボリューム内に残ります。

### キーの仕組み {#how-keys-work}

キーは時間とともに変化するボリュームに名前を付けます。これは固定された
`actions/cache`のキーのようなスナップショットの名前ではありません。

- **1つのキーにつき1つのボリューム** 各キーはリポジトリ（Buildkiteではパイプライン、
  GitLab CIではプロジェクト）、プラットフォーム、CPUアーキテクチャ、およびユーザーにスコープされます。
  それをアタッチするすべてのジョブは最後に保存された内容から開始され、対象となる
  ジョブは変更を同じボリュームに保存し戻します。
- **キーを安定させる** キーにバージョンやロックファイルのハッシュを含めないでください。
  `actions/cache` では、`deps-${{ hashFiles('Package.resolved') }}` のようなキーは
  変更があるたびに新しいエントリを作成し、`restore-keys` は古いエントリにフォールバックします。
  ここでは、新しいキーは新しい空のボリュームを意味します。変更後の最初のジョブは
  コールドスタートとなり、古いボリュームは期限切れになるまで残ります。キーはそのままにし、
  ツールに内容の更新を任せてください。パッケージマネージャーは、まだ有効なものを
  再利用します。
- **部分一致なし** リストアキーはありません。まだ保存されていないキーは
  空のまま開始されます。
- **`tuist-` で始まるキーはTuist自身のキャッシュ用に予約されており、** ボリュームがアタッチされる前に
  拒否されます。
- **意図的にリセットする** ジョブを空の状態から開始したい場合は、キーを変更するか、ボリュームを
  削除します。
- **`tuist-` キーはTuistに任せる** 管理対象のキャッシュは、
  `tuist-` で始まるキーを使用するため、独自のボリュームには別の名前を指定してください。

Linuxでは、パスは通常のディレクトリとしてマウントされるため、ツールは
`deps`、, `_build`、`node_modules` などの通常の場所を使用できます。通常の `.gitignore` ルールを維持してください。
macOSでは、パスはシンボリックリンクです。`~/.npm` などのダウンロードキャッシュを;
使用してください。キャッシュディレクトリを置き換える `node_modules` やツールは
サポートされていません。`.gitignore` で末尾にスラッシュのないワークスペースリンクを無視してください。.

## 変更の保存 {#saving-changes}

管理対象キャッシュとカスタムボリュームは、成功したジョブの変更を
独自リポジトリの任意のブランチから保存します。

| プロバイダー | 変更を保存するジョブ |
| --- | --- |
| GitHub Actions | リポジトリ自体からのプッシュ、スケジュール、手動ディスパッチ、プルリクエスト、およびマージキューのジョブ |
| Buildkite | プルリクエストを含む、パイプラインのリポジトリのWebhookおよびスケジュールビルド |
| GitLab CI | プロジェクトのプッシュ、スケジュール、およびWebパイプライン、ならびに接続に<.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">APIアクセストークン</.localized_link>がある場合の独自のマージリクエストのパイプライン |

他のジョブもキャッシュを使用できますが、それらの変更は破棄されます。これには以下が含まれます。
フォークからのプルリクエスト、フォークのプルリクエストをビルドするマージキューのジョブ、
`pull_request_target` ジョブ、Buildkite ビルドの開始元が
API またはダッシュボード、フォークからの GitLab マージリクエスト、マージトレイン
それをビルドするパイプライン、API アクセストークンなしの GitLab マージリクエスト、および Buildkite と GitLab のタグビルド。GitHub Actions では、
タグプッシュのジョブはブランチプッシュのジョブと同様に保存されます。ボリュームを変更しないジョブは、保存された
バージョンをそのまま保持します。Runnerプロファイルで保存するブランチを絞り込むことができます。詳細は
[保存するブランチの選択](#choose-which-branches-save).

並行ジョブは独立して動作し、異なるジョブからの変更はマージされません。
認証情報や置き換え不可能なデータをキャッシュしないでください。

### 保存するブランチの選択 {#choose-which-branches-save}

管理対象キャッシュとカスタムボリュームを保存するブランチを変更できます。
**Runners → Profiles**, を開き、ジョブが使用するプロファイルを編集して、 **キャッシュの保存
元**. ジョブは要求したプロファイルを使用します。GitHub Actionsの`runs-on:`、
Buildkiteのキュー、またはGitLab CIの`tags:`で指定します。設定は、そのプロファイル上のジョブが使用するすべての
ボリューム（後から作成されたボリュームを含む）に適用されます。

![「キャッシュの保存元」セクションを展開し、「デフォルトブランチ」をオンにして、「develop」と「release/* 」を追加ブランチとして追加したRunnerプロファイルフォーム](/images/guides/features/runners/save-cache-from.png)

デフォルトでは、リポジトリからのすべての成功したジョブが変更を保存します。
特定のブランチからのみ保存するには、 **特定のブランチに限定**:

- **デフォルトブランチ** を有効にすると、各リポジトリのデフォルトブランチのジョブが保存できるようになります。これを
  オフにすると、追加ブランチからのみ保存されます。
- 「 **追加ブランチ**, 」の下に、保存するブランチ名を最大20個追加します。
  `*`をワイルドカードとして使用します。`release/*`は`release/1.0`にマッチします。.

「 [変更の保存](#saving-changes) 」に記載されたジョブは、
ブランチがマッチする際に変更を保存します。GitHub Actionsのプッシュおよび手動ディスパッチの実行では、
マッチする名前のタグも対象となります。

With **特定のブランチに限定** の場合、GitHub Actions のマージキューのジョブが保存されるのは
追加のブランチが `gh-readonly-queue/*` のようにキューを指定している場合のみです。`*`
単体ではそれらを含みません。マージキューのジョブは、ビルドするキュー内のプル
リクエストのいずれかがフォークからのものである場合、または Tuist が GitHub で
いずれもフォークからのものではないと確認できない場合は、何も保存しません。

他のブランチのジョブもキャッシュを使用できますが、それらの変更は
破棄されます。フォークからのプルリクエストなど、決して保存しないジョブは、
マッチするブランチでも保存しません。これらの設定を絞り込んだり、プロファイルを削除したりすると
許可されなくなった保留中の変更を破棄します。削除されたプロファイルのフォールバック先は
すべてのブランチからの保存になります。

## 容量と保持期間 {#capacity-and-retention}

Xcodeキャッシュの初期容量は **30 GB**. モジュールキャッシュ、Gradleキャッシュ、および
各カスタムボリュームの初期容量は **20 GB**. キャッシュまたはボリュームに
別の容量（`1gb` から `100gb` までのGB単位の整数）を設定します:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradleキャッシュとカスタムボリュームは同じ `size` 入力を受け付けます
(GitLab CI では `TUIST_GRADLE_CACHE_SIZE` と `TUIST_VOLUME_SIZE`、`--size` は
`tuist-cache-volume`).
大きいサイズを指定すると、次のジョブからコンテンツを保持したままボリュームが拡張されます。
小さいサイズを指定すると、ボリュームが次に削除または期限切れになった後に適用されます。ジョブが
同じキャッシュに対して異なるサイズを要求した場合、最大サイズが適用されるため、各サイズは
1箇所で宣言してください。

これらはすべて、 **ジョブによるマウントがない状態が7日間続くと期限切れになり、**, その次のジョブは
空のボリュームで開始されます。TuistはXcodeおよびモジュール
キャッシュを容量に合わせて整理し、GradleキャッシュステップではGradleが
各ジョブの初回ビルドから7日間使用されていないエントリ。

カスタムボリュームは古い依存関係を自動で整理しません。ツール側のクリーンアップ設定を使用して
容量を小さく保ってください。容量がいっぱいのボリュームへの書き込みはジョブを失敗させる可能性があります。保存された
コンテンツが **80%** に達し、ジョブがスペース不足になった場合、
次のジョブは空のボリュームで開始され、その変更が新しい
保存状態として開始されます。

## ボリュームの検査と削除 {#inspecting-and-clearing-volumes}

「 **Runners → Volumes** 」を開いて、使用済みスペース、キャッシュヒット率、およびジョブ履歴を確認します。
Xcode、モジュール、およびGradleキャッシュもここに表示されます。

アカウント管理者は **ボリュームを削除** を選択して、ボリュームとその
保存されたコンテンツを削除できます。実行中のジョブはプライベートコピーを保持しますが、それを保存し戻すことはできず、
同じキーを使用する次のジョブは空のボリュームで開始されます。
削除されたボリュームはリストに表示されなくなります。

ターミナルまたはワークフローからボリュームを削除するには、そのIDを確認し、
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

同じ操作は
[API](https://tuist.dev/api/docs#tag/runners) として `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
、および [MCPサーバー](/guides/features/agentic-coding/mcp) として
`delete_runner_volume` を使用できます。いずれもアカウントの管理権限または
`account:runners:write` スコープを持つトークンが必要です。
