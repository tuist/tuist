---
{
  "title": "継続的インテグレーション (CI)",
  "titleTemplate": ":title · 自動化 · ガイド · Tuist",
  "description": "CIワークフローでTuistを使用する方法を学びましょう。"
}
---
# 継続的インテグレーション (CI) {#continuous-integration-ci}

Tuistコマンドを [継続的インテグレーション](https://en.wikipedia.org/wiki/Continuous_integration) ワークフローで実行するには、CI環境にインストールする必要があります。 

認証はオプションですが、<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>などのサーバー側機能を利用する場合は必須です。Tuistをインストールした後にCIの実行時間を短縮し、コストを削減するには、 [遅いビルド](https://tuist.dev/solutions/slow-builds) および [CIコスト](https://tuist.dev/solutions/ci-costs).

以下のセクションでは、さまざまなCIプラットフォームでこれを行う方法の例を紹介します。Struoは独自のネイティブTuistプロバイダーを介して接続するため、Tuist CLIは必要ありません。詳細は [Struo](#struo) のワークフローを参照してください。

## Struo {#struo}

<a id="once"></a>

<.localized_link href="/guides/get-started/struo-project">Struoの始め方</.localized_link>からプロバイダーとキャッシュバインディングをコミットします。ジョブ内でStruoをインストールするには、 [Struoのインストール手順](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci)を使用し、キャッシュ可能な作業を実行する前に認証を行います。

GitHub ActionsおよびCircleCIは、TuistのヘッドレスOpenID Connectログインをサポートしています。<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC認証</.localized_link>の説明に従って、リポジトリをTuistプロジェクトに接続してください。GitHub Actionsでは、identity-tokenパーミッションを付与します。

```yaml
permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: jdx/mise-action@v2
      # Pin Struo in your repository's mise.toml.
      - run: struo auth login --provider tuist --no-browser
      - run: struo build MyTarget
      - run: struo test
```

ターゲットが必要とするツールチェーンを備えたOSを選択します。`MyTarget`を自身のターゲットに置き換え、既存のツールインストールワークフローを通じてStruoをピン留めします。生成されたセッションは、ジョブ中のキャッシュアクセス、レポート、成果物の公開に再利用されます。

他のプロバイダーでは、`TUIST_TOKEN` を必要な操作に対して認可された<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>に設定します。CIのシークレットストアに保存し、`struo.star` やワークフローのソースコードには絶対に保存しないでください。そのトークンを使用する場合、インタラクティブなログイン手順は不要です。

マルチワーカースイートの場合は、<.localized_link href="/guides/features/test-sharding/struo">Struoのテストシャーディング</.localized_link>に従ってください。アプリケーションを公開するには、明示的な<.localized_link href="/guides/features/previews/struo">Struoプレビュー公開</.localized_link>ステップを追加します。通常のビルドではプレビューは暗黙的に公開されません。

## 例 {#examples}

> [!WARNING]
> **複数のジョブを実行するセルフホストMac**
>
> ジョブで `TUIST_TOKEN` を設定すると、`tuist setup cache` が起動するサービスがトークンを保持し、同じ macOS ユーザーの他のジョブから読み取れる状態になります。セルフホストの GitHub Actions ランナーでは、Tuist 4.222.0 以降、ジョブ終了時にサービスが停止するため、各ジョブで `tuist setup cache` を実行してください。他のプロバイダーやそれ以前のバージョンの Tuist を使用している場合は、ジョブが失敗した場合でも、各ジョブの最後に `tuist teardown cache` を実行してください。詳細は<.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">ジョブ間で状態を保持するランナー</.localized_link>を参照してください。.

### GitHub Actions {#github-actions}

では [GitHub Actions](https://docs.github.com/en/actions) では、安全でシークレットレスな<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC認証</.localized_link>を使用できます。

::: code-group
```yaml [OIDC (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [OIDC (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
```yaml [Account token (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [Account token (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **OIDCの設定**
>
> OIDC認証を使用する前に、<.localized_link href="/guides/integrations/gitforge/github">GitHubリポジトリを</.localized_link>Tuistプロジェクトに接続する必要があります。OIDCを機能させるには、`permissions: id-token: write`が必要です。Tuist 4.218.0以降、CLIは最初のリクエストでIDトークンを交換するため、ワークフローに`tuist auth login`ステップは不要です。それ以前のバージョンでは、他のTuistコマンドの前に`tuist auth login`を実行します。または、`TUIST_TOKEN`シークレットで<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を使用することもできます。


> [!TIP]
> 環境間でTuistのバージョンを固定するために、Tuistプロジェクトで`mise use --pin`を使用することをお勧めします。このコマンドは、`mise.toml`ファイルにTuistのバージョンを固定します。


### Xcode Cloud {#xcode-cloud}

では [Xcode Cloud](https://developer.apple.com/xcode-cloud/)はXcodeプロジェクトを唯一の情報源として使用するため、 [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) スクリプトを追加してTuistをインストールし、必要なコマンド（例：`tuist generate`）を実行する必要があります。:

::: code-group

```bash [Mise]
#!/bin/sh

# Mise installation taken from https://mise.jdx.dev/continuous-integration.html#xcode-cloud
curl https://mise.run | sh # Install Mise
export PATH="$HOME/.local/bin:$PATH"

mise install # Installs the version from mise.toml

# Runs the version of Tuist indicated in the mise.toml file
mise exec -- tuist install --path ../ # `--path` needed as this is run from within the `ci_scripts` directory
mise exec -- tuist generate -p ../ --no-open # `-p` needed as this is run from within the `ci_scripts` directory
```
```bash [Homebrew]
#!/bin/sh
brew install --formula tuist@x.y.z

tuist generate
```
<!-- -->
:::

> [!NOTE]
> **認証**
>
> Xcode Cloudのワークフロー設定で`TUIST_TOKEN`環境変数を設定して、<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を使用します。


### CircleCI {#circleci}

では [CircleCI](https://circleci.com) では、安全でシークレットレスな<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC認証</.localized_link>を使用できます。

::: code-group
```yaml [OIDC (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    environment:
      TUIST_TOKEN: $TUIST_TOKEN
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **認証**
>
> OIDC認証を使用する前に、<.localized_link href="/guides/integrations/gitforge/github">GitHubリポジトリをTuistプロジェクトに接続</.localized_link>する必要があります。CircleCIのOIDCトークンには接続済みのGitHubリポジトリが含まれており、Tuistはこれを使用してプロジェクトへのアクセスを認可します。Tuist 4.218.0以降では、CLIが最初のリクエストでIDトークンを交換するため、`tuist auth login`ステップは不要です。それ以前のバージョンでは、他のTuistコマンドの前に`mise exec -- tuist auth login`を実行してください。あるいは、`TUIST_TOKEN`環境変数で<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を使用することもできます。


### Bitrise {#bitrise}

では [Bitrise](https://bitrise.io) <.localized_link href="/guides/server/authentication#bitrise">Bitriseのトラストポリシー</.localized_link>を利用することで、安全かつシークレットレスな認証を実現できます。

::: code-group
```yaml [OIDC (Mise)]
app:
  envs:
    - TUIST_OIDC_ACCOUNT: <account-handle>
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - get-identity-token@0:
          inputs:
          - audience: tuist
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **認証**
>
> OIDC認証を使用する前に、Bitriseワークスペースまたはアプリを指定する<.localized_link href="/guides/server/authentication#bitrise">トラストポリシー</.localized_link>を作成し、`TUIST_OIDC_ACCOUNT`をTuistアカウントのハンドルに設定します。Bitriseアプリの設定によってリポジトリが決定されるため、Tuistはトークンに含まれるリポジトリ名に基づいてBitriseビルドを認可しません。Tuist 4.218.0以降では、CLIが初回リクエスト時にIDトークンを交換するため、`tuist auth login`の実行は不要です。それ以前のバージョンでは、他のTuistコマンドより先に`mise exec -- tuist auth login`を実行してください。代わりに、`TUIST_TOKEN`環境変数を使用して<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を利用することもできます。


### Codemagic {#codemagic}

では [Codemagic](https://codemagic.io)では、ワークフローにTuistをインストールするための追加ステップを追加できます。

::: code-group
```yaml [Mise]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Mise
        script: |
          curl https://mise.jdx.dev/install.sh | sh
          mise install # Installs the version from mise.toml
      - name: Build
        script: mise exec -- tuist setup cache
```
```yaml [Homebrew]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Tuist
        script: |
          brew install --formula tuist@x.y.z
      - name: Build
        script: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **認証**
>
> <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、`TUIST_TOKEN`という名前のシークレット環境変数として追加します。.

### Appcircle {#appcircle}

では [Appcircle](https://appcircle.io)では、組み込みの [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) および [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) ワークフローステップを使用するか、 **Custom Script** ステップを **Git Clone** ステップの後に追加して、Tuistを自分でインストールします。

::: code-group
```bash [Mise]
cd $AC_REPOSITORY_DIR
curl https://mise.jdx.dev/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
mise install
mise exec -- tuist setup cache
```
```bash [Homebrew]
cd $AC_REPOSITORY_DIR
brew install --formula tuist@x.y.z
tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **ワークフローステップ**
>
> Tuist InstallステップはHomebrewでTuistをインストールし、`tuist generate`を実行します。 **Tuist Version** 入力を使用してバージョンを固定し、次にTuist Commandsステップを追加して、`tuist test`や`tuist build`などのコマンドを実行します。.

> [!NOTE]
> **認証**
>
> <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を作成し、`TUIST_TOKEN`という名前の変数として [環境変数グループ](https://docs.appcircle.io/build/build-environment-variables)に追加し、ビルド設定でそのグループを選択します。ロックアイコンを使用して、変数をシークレットとしてマークします。

## xcodebuildの出力フォーマット {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build`と`tuist xcodebuild test`は、`xcodebuild`の出力を次のフォーマッターで整形します [xcbeautify](https://github.com/cpisciotta/xcbeautify)ので、これらのコマンドを自分でxcbeautifyにパイプする必要はありません。GitHub Actionsでは、`GITHUB_ACTIONS`環境変数によって検出されると、TuistはxcbeautifyのGitHub Actionsレンダラーを使用します。これにより、コンパイラの警告、エラー、テストの失敗が実行サマリーやプルリクエストに注釈として表示されます。それ以外の環境ではターミナルレンダラーを使用し、出力がパイプされるか`NO_COLOR`が設定されている場合を除き、色付きで出力されます。

明確なエラーメッセージなしにビルドが失敗した場合など、`xcodebuild`のフォーマットされていない出力を印刷するには、`--verbose`を渡します。

ジョブでTuistを経由せずに`xcodebuild`を直接呼び出す場合は、自分でxcbeautifyにパイプし、`pipefail`を設定して、ビルドが失敗した場合にステップも失敗するようにします。

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## ランレポート {#run-report}

Tuistがランをアップロードすると、そのダッシュボードURLがログに出力されます。ログをスクレイピングせずにURLを取得するには（たとえば、ジョブが失敗したときにテストレポートのリンクをSlackに投稿したり、ランを独自のツールに渡したりする場合）、`tuist test`に`--run-report-path`を渡します（または`TUIST_RUN_REPORT_PATH`を設定します）。, `tuist xcodebuild test`、または`tuist xcodebuild build`に渡します。ランがアップロードされると、TuistはそのパスにJSONレポートを書き込みます。

```json
{
  "runId": "0193f8c1-...",
  "status": "success",
  "runURL": "https://tuist.dev/acme/app/runs/0193f8c1-...",
  "testRunURL": "https://tuist.dev/acme/app/tests/test-runs/...",
  "buildRunURL": "https://tuist.dev/acme/app/builds/build-runs/...",
  "testRuns": [
    {
      "scheme": "App",
      "succeeded": true,
      "totalTests": 42,
      "skippedTests": 0,
      "ranTests": 42,
      "failedTestNames": [],
      "ranTestModules": 3,
      "skippedTestModules": 5
    }
  ],
  "buildRuns": [
    { "scheme": "App", "succeeded": true, "durationInSeconds": 12.3 }
  ]
}
```

| フィールド | 型 | 説明 |
| - | - | - |
| `runId` | string | ランの一意の識別子。 |
| `status` | string | `"success"`または`"failure"`. |
| `runURL` | string | ランのダッシュボードURL。常に存在します。 |
| `testRunURL` | string? | テスト実行のダッシュボードURL。コマンドがテストを実行した際に存在します。 |
| `buildRunURL` | string? | ビルド実行のダッシュボードURL。コマンドがビルドを実行した際に存在します。 |
| `testRuns` | array | スキーマごとのテスト結果: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules`、および`skippedTestModules`。テストカウントはテストケース数であり、`skippedTests`は結果バンドルでスキップされたと報告されたものをカウントします。`skippedTestModules`は<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>によってスキップされたテストモジュールをカウントし、選択的テストが適用されなかった場合やランがテストシャードである場合は省略されます。 |
| `buildRuns` | array | スキーマごとのビルド結果: `scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL`と`buildRunURL`は独立しています。ビルドとテストの両方を行うコマンドは両方を書き込みますが、ログはそうできません。ログはランごとに1つのURLしか出力しません。

> [!NOTE]
> **レポートが書き込まれるタイミング**
>
> レポートはサーバーにアップロードされたランに対してのみ書き込まれます。これには認証が必要であり、CIでは自動的に行われます。パスは各ランの開始時にクリアされるため、レポートを生成しないランは、以前のランの古いレポートを残すのではなく、何も残しません。

GitLab CIでは、後続のジョブにURLを公開するために [`dotenv`レポート](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
