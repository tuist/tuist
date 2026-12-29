---
{
  "title": "プロファイル",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Runnerプロファイルは、runs-onから参照してTuist Runnersのプラットフォーム、サイズ、Ubuntuリリース、またはXcodeバージョンを選択するための、名前付きマシンシェイプです。"
}
---
# プロファイル {#profiles}

ある **プロファイル** は、アカウントスコープの名前付きマシンシェイプです。ワークフローの `runs-on` から参照し、Tuistが一致するRunnerにジョブをルーティングします。プロファイルは、インフラストラクチャの選択（プラットフォーム、サイズ、Ubuntuリリース、またはXcodeバージョン）をすべてのワークフローファイルに散在させるのではなく、一箇所にまとめて保持し、CIが指し示すための安定したラベルを提供します。

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

ラベルは、プロファイル名に `tuist-` プレフィックスを付けたものです。`macos` という名前のプロファイルは `runs-on: tuist-macos` となり、`linux-large` という名前のプロファイルは `runs-on: tuist-linux-large` となります。マッチングは大文字と小文字を区別しません。

## デフォルトプロファイル {#default-profiles}

Runnersが有効になっているすべてのアカウントは、2つのプロファイルで開始されるため、何も設定せずにフリートを使用できます。

{{runner_default_profiles_table}}

どちらも、それぞれのプラットフォームのデフォルトの<.localized_link href="/guides/features/runners/profiles#machine-shapes">シェイプ</.localized_link>を指しています。これらは **保護されており**, 、削除できず、ワークフローが依存するラベルは常に解決されます。シェイプやXcodeバージョンは変更でき、他のサイズやXcodeバージョン用の追加プロファイルを作成することもできます。

## マシンシェイプ {#machine-shapes}

RunnersはmacOS（Appleシリコン、Macフリート上で仮想化）とLinuxで利用できます。各プロファイルは、以下のカタログからマシンシェイプ（`(vCPUs, memory)` のペア）を1つ固定します。

### Linux {#linux}

{{runner_linux_shapes_table}}

Linuxプロファイルは、 **Ubuntuリリースも選択します**, 。macOSプロファイルがXcodeバージョンを選択するのと同じ方法です。

- **Ubuntu 24.04** (`ubuntu-24.04`）、新しいプロファイルのデフォルトです。
- **Ubuntu 22.04** (`ubuntu-22.04`）、まだそれを必要とするワークフロー用。GitHubは22.04ホステッドイメージを非推奨とし、2027年4月17日に削除します。それまでに移行する計画を立ててください。

プロファイルは変更するまで選択したリリースに留まるため、新しいデフォルトがジョブを勝手に別のOSに移動させることはありません。24.04でビルドされたバイナリには新しいglibc（2.39）が必要であり、古いシステムでは実行できない場合があります。また、システムPythonは仮想環境外での `pip install` を拒否します（PEP 668）。Runnerは `ImageOS` を (`ubuntu24` または `ubuntu22`）を、GitHubホステッドRunnerと同じように設定するため、セットアップアクションは適切なリリース用のビルドを選択します。

すべてのLinuxプロファイルは、`/dev/kvm` を介して<.localized_link href="/guides/features/runners/android-emulators">ハードウェアアクセラレーション対応のAndroidエミュレーター</.localized_link>をサポートしています。専用のKVMプロファイルは不要です。

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB の macOS シェイプは、18 コア M5 Pro の半分にあたる 9 vCPU / 24 GB の仮想マシン上で実行されます。プロファイル、ランナー名、同時実行数制限、課金では引き続き 8 vCPU / 24 GB と表記されますが、料金も同じです。

大きなmacOSシェイプはフリート内のより少ないマシンで実行されるため、それを要求するジョブは、より小さなシェイプの同じジョブよりも開始まで長く待つことがあります。ジョブがCPUに制限されている場合は大きなシェイプを選択し、それ以外の場合はデフォルトのシェイプを維持してください。わからない場合は、両方でジョブを実行し、ダッシュボードで所要時間を比較してください。

macOSプロファイルは **Xcodeバージョンも固定します**. このバージョンは、そのXcodeがプリインストールされたRunnerイメージを選択するため、ジョブはツールチェーンがすでに揃った状態で開始されます。各イメージに含まれるその他のすべてについては、<.localized_link href="/guides/features/runners/images">イメージ</.localized_link>を参照してください。現在サポートされているバージョンは次のとおりです。

{{runner_macos_xcode_versions}}

> [!NOTE]
> カタログは、ハードウェアとXcodeリリースの追加に伴って進化します。ダッシュボードの **新しいプロファイル** フォームと `tuist runner profile catalog` には、常にアカウントで現在利用可能なシェイプ、Xcodeバージョン、およびUbuntuリリースが表示されるため、それらを真実の情報源として扱ってください。

macOS Runnerの名前には、実行するmacOSバージョン、プロファイルのXcodeバージョン、およびそのシェイプが表示されます。たとえば `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f` のようになります。この名前は、ジョブの **ジョブのセットアップ** ステップ（GitHub上）およびTuistダッシュボードのジョブの詳細に表示されます。

## プロファイルの作成 {#creating-a-profile}

1. 開く: **Runners → プロファイル** アカウントダッシュボードのセクション
2. 選択: **新しいプロファイル**.
3. 名前を付け、プラットフォームを選択し、シェイプを選択します。Linuxの場合はUbuntuのリリースも選択し、macOSの場合はXcodeのバージョンを選択します。
4. 保存したら、ワークフローから `runs-on: tuist-<name>` で参照します。.

コマンドラインからプロファイルを管理することもできます。プロファイルの作成、変更、削除には、ダッシュボードの場合と同様にアカウントの管理者権限、または `account:runners:write` スコープを持つアカウントトークンが必要です。

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

エージェントは <.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link> を通じて同じ操作を行えます。.

たとえば、8 vCPU / 32 GBのシェイプで `linux-large` という名前のプロファイルの場合:

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

または、デフォルトの `macos` プロファイルが最新を追跡している間、ジョブを古いツールチェーンで実行できるように、Xcode `26.4.1` に固定された `xcode-26-4` という名前のmacOSプロファイルの場合:

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
