---
{
  "title": "Amp",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "AmpワークスペースのorbをTuist Sandboxes（LinuxまたはmacOS）で実行するか、Tuist Macプラグインを使用してAmpスレッドにXcodeビルド用のMacを提供します。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) は、各スレッドのツールを [orb](https://ampcode.com/docs/orbs)、つまりスレッドのリポジトリがチェックアウトされたマシンで実行します。Tuistは、Ampワークスペースの [セルフホスト型orbプロバイダー](https://ampcode.com/docs/orbs/self-hosted)として機能します。これを選択した各スレッドは、LinuxまたはmacOS上で独自のTuist <.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>で実行されます。お客様自身で何かを実行したりホストしたりする必要はありません。

スレッドを現在のorbに維持したまま、Appleプラットフォームのコードのビルド、テスト、実行のみをMac上で行うには、 [Tuist Macプラグイン](#remote-mac) を代わりに使用してください。

## Ampの接続 {#connect}

AmpワークスペースとTuistアカウントの両方の管理者である必要があります。

1. Ampで、ワークスペースの **設定 → Orbs**, を開き、 **Add Orb Provider**, をクリックして名前を付けます（例: `tuist`）。メンバーはこの名前でプロバイダーを選択します。`aop_live_…`トークンをコピーしてください。Ampではこのトークンは一度しか表示されません。
2. プロバイダーの **Edit** ダイアログで、 **Orb types** を追加し、デフォルトを選択します。Linuxタイプは、 [Amp独自のorb](https://ampcode.com/docs/orbs/sizes-and-costs)のメモリに一致します。それぞれ、メモリ1GiBあたりvCPUの4分の1が保証され、マシンのコアにアイドル状態がある場合には最大16 vCPUまでバーストします（<.localized_link href="/guides/features/sandboxes#guaranteed-cpu">Guaranteed CPU</.localized_link>):

   | タイプ | シェイプ |
   | --- | --- |
   | `linux` | Linux、8 GiB RAM、保証vCPU 2 |
   | `linux-tiny` | Linux、2 GiB RAM、保証vCPU 0.5 |
   | `linux-small` | Linux、4 GiB RAM、保証vCPU 1 |
   | `linux-medium` | `linux`と同じ |
   | `linux-large` | Linux、16 GiB RAM、保証vCPU 4 |
   | `linux-xxlarge` | Linux、32 GiB RAM、保証vCPU 8 |
   | `linux-3xlarge` | Linux、44 GiB RAM、11 vCPU 保証 |
   | `macos` | デフォルトの Xcode を搭載した macOS、8 vCPU、8 GiB RAM |
   | `macos-xcode-<version>` | それを搭載した macOS [Xcode](#xcode)、8 vCPU、8 GiB RAM |

   Linux タイプのワークスペースは 10 GB、macOS タイプは 30 GB です。

3. Tuist で **サンドボックス** アカウントのダッシュボードで **接続** カードをクリックし、トークンを貼り付けます。

カードには **接続済み** と表示されます（Tuist がプロバイダーを提供している間）。1 つの Tuist アカウントで 1 つのプロバイダーを提供します。Amp でプロバイダーを使用できるユーザーは誰でも、接続された Tuist アカウント上で Orb を実行し、そのアカウントに課金されます。停止するには、 **切断** カードをクリックするか、Amp でプロバイダーをオフにします。

## スレッドの開始 {#start-a-thread}

Amp の新規スレッドコンポーザーで **Orb**, をクリックし、 **セルフホスト**, 配下から Tuist プロバイダーを選択し、`linux` よりも少ないリソースが必要なリポジトリには `linux-small` を、より多くのリソースが必要なリポジトリには `linux-large` のようにタイプを選択します。Amp CLI から:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

スレッドは生涯にわたりその Orb タイプを保持します。タイプが指定されていない場合、プロバイダーのデフォルトが使用されます。すべての新規スレッドで同じタイプを使用するには、 **デフォルトの Orb** の **設定 → Orbs**.

### Xcode の選択 {#xcode}

`macos` はデフォルトの<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>を実行します。別のバージョンを実行するには、ドットをダッシュに置き換えた名前で Orb タイプを追加します。`macos-xcode-26-1-1` は Xcode 26.1.1 を、`macos-xcode-27-0` は Xcode 27.0 を実行します。リポジトリでピン留めしている各 Xcode に対してタイプを追加し、他のタイプと同様にスレッドごとに選択します。

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

Tuist が提供していない Xcode のタイプは、新しい Orb の開始時に失敗します。Tuist がすでにその Xcode で開始した Orb は、Tuist がその Xcode の提供を停止した後も再開を続けます。

Amp はすべての Orb と同様に、リポジトリをクローンし、`.agents/setup` スクリプトを実行して Git 認証情報を設定します。各 Orb はアカウントの Tuist <.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を読み取ることもできます。.

## 一時停止と保持 {#retention}

スレッドがアイドル状態になると、Amp はその Orb を一時停止します。次のメッセージで、ファイルがそのままの状態で再開されます。

- **Linux:** 実行中のプロセスは一時停止後も維持されます。長時間一時停止されたorbはアーカイブストレージに移動し、次のメッセージ受信時に復元されます。通常はメモリや実行中のプロセスもそのまま引き継がれます。復元時はまず保存されたメモリがダウンロードされるため、数十秒かかる場合があります。Linuxのorbは、Ampによってスレッドのorbが削除されるまでファイルを保持します。
- **macOS:** 7 日間一時停止されているか、エラー状態にある Orb は削除されます。スレッドの次のメッセージは新しい Orb を開始し、Amp は `.agents/setup` を再度実行します。マシン上の最初の macOS Orb は Amp CLI をインストールするため、起動に最大 2 分かかることがあります。

Amp によって一時停止されずにアイドル状態を維持している Orb（たとえば、一時停止要求が届かなかった場合など）は、CPU をほとんど使用しない状態で 10 分後に一時停止されます。

## 任意のAmpスレッドからMacサイドカーを利用する {#remote-mac}

Tuist Mac プラグインは、Amp スレッドに Xcode、iOS シミュレーター、Homebrew を備えた macOS サンドボックスを提供します。スレッドは、たとえば Amp 独自の Linux Orb などで実行を継続します。Amp に作業を依頼すると、必要なときに Mac を起動します。

> 設定画面にダークモードの切り替えを追加し、iOS シミュレーターでアプリを実行して、スクリーンショットを表示してください。

Ampは実行環境でコードの編集を継続します。Macでの各コマンド実行前に、プラグインは`tuist sandbox sync`を実行し、Gitのignore対象外のファイル（コミット済みかどうかを問わず）をコピーし、以降は変更されたファイルのみをコピーします。ビルド成果物やMac上に作成されたその他のignore対象ファイルはそのまま残るため、ビルドはインクリメンタルに保たれます。このプラグインはこれらのツールと、Ampにそれらの使用タイミングと方法を指示する`remote-mac`スキルを追加します。

| ツール | 動作 |
| --- | --- |
| `tuist_mac_start` | スレッドのMacを作成または再利用し、同期します |
| `tuist_mac_shell` | 同期後、Mac上でコマンドを実行します |
| `tuist_mac_screenshot` | スレッド内にシミュレーターまたは画面を表示します |
| `tuist_mac_download` | ビルドされた`.app`などのファイルをコピーして戻します |
| `tuist_mac_stop` | スレッドのMacを削除します |

MacにはTuist CLIがインストールされており、miseでバージョンを固定している場合はプロジェクト固有のバージョンを実行します。`tuist_mac_shell`はmiseのshimを`PATH`の先頭に配置します。Tuist 4.218.0以降では、Mac上の各コマンドは<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">アカウントのキャッシュに個別にサインイン</.localized_link>します。4.215.0から4.217.xでは、Ampが最初に`tuist auth login`を実行します。

1つのスレッドは1台のMacを使用します。Ampは、`.xcode-version`などでリポジトリにピン留めされている<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>を`tuist_mac_start`に渡します。あるいは、任意のバージョンを指定することもできます（"use Xcode 26.1.1"）。指定がない場合、Macはリポジトリが<.localized_link href="/guides/features/sandboxes#repository-toolchain">`tuist.toml`で固定している</.localized_link>XcodeとmacOSで実行されます。いずれも指定されていない場合はデフォルトのバージョンが使用されます。MacはXcodeを保持し続けるため、切り替えるには一度停止して別のMacを起動する必要があります。Tuistはアイドル状態になるとMacを一時停止し、次のコマンドで再開します。タスクが完了するとAmpがMacを削除します。放置されたMacは30日間一時停止状態が続くと削除されます。Macは他のサンドボックスと同様に、Tuistアカウントの利用枠としてカウントされます。

### 設定 {#remote-mac-setup}

1. **プラグインをインストールします。** 1つのファイルです [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts)。Ampワークスペースの全員が利用できるようにするには、ワークスペース管理者がスレッド内でAmpに次のように指示します。

   > https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts をワークスペースプラグインに追加してください。

   Ampはこれをワークスペースの [プラグインリポジトリ](https://ampcode.com/docs/customize/global-plugins-and-skills) にコミットし、プッシュする前に確認を求めます。自分だけでインストールする場合は「my personal plugins」と指示するか、`.amp/plugins/tuist-mac.ts`としてリポジトリに保存してそのリポジトリ内でのみ使用します。プラグインはコピーです。更新するには、Ampに同じURLから最新バージョンに置き換えるよう指示します。
2. **TuistCLIをインストールします** Ampの実行環境にインストールします。orbsでは、リポジトリの [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) スクリプトに追加します。例: `mise use -g tuist@latest`、または `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **CLIがアカウントのサンドボックスを使用できるようにします。** orbsでは、<.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>の説明に従ってAmpワークスペースをTuistアカウントに接続します。これにより、orbsはサンドボックスへのアクセス権を持って自動的にサインインします。Linuxマシン上のAmp CLIなど他の環境では、アカウントメンバーとして`tuist auth login`を実行するか、`TUIST_MAC_TOKEN`を`account:sandboxes:write`スコープを持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>に設定し、Macがキャッシュを使用できるように`ci`も設定します。プラグインは`TUIST_TOKEN`の代わりに`TUIST_MAC_TOKEN`をCLIに渡すため、orbsにそのスコープを持たない`TUIST_TOKEN`が既に設定されている場合も、同様に設定してください。
4. **使用するアカウントを指定します**, リポジトリに`project = "<account>/<project>"`を含む`tuist.toml`がない場合。Linuxでは、CLIは`Tuist.swift`からアカウントを読み取れません。Ampプロジェクトの環境変数で`TUIST_MAC_ACCOUNT`をアカウントハンドルに設定します。設定がない場合、Ampは`Tuist.swift`の`fullHandle`からアカウントを`tuist_mac_start`に渡します。.

CLIは`tuist.dev`経由でのみMacにアクセスするため、ネットワークアクセスを制限している環境ではそのドメインのみを許可する必要があります。`PATH`にないCLIを使用するには、`TUIST_MAC_CLI`にそのパスを設定します。

Claude CodeやCursorなどAmpプラグインをサポートしていないエージェントでも、<.localized_link href="/guides/features/sandboxes#coding-agents">コーディングエージェント向けMacサイドカー</.localized_link>で説明されているように、Tuist MCPサーバーとCLIを通じて同じことができます。.

### AmpのmacOS Satellitesの代わりにTuist Macを使用する {#remote-mac-satellites}

Ampには独自のクラウドMacである [macOS Satellites](https://ampcode.com/docs/orbs/mac)もあり、ウェイトリストに参加したワークスペース向けにベータ版として提供されています。スレッドで両方を起動できる場合、Ampの組み込み指示はmacOSの作業をSatellitesに送信するため、プラグインが選択されることはほとんどありません。スレッドでTuist Macを使用するには、次のいずれかを行います。

- **自分用にmacOS Satellitesを無効にします。** 各メンバーは、 **Mac Satellites** の [設定 → 実験的機能](https://ampcode.com/settings/experimental-features).
- **ワークスペース全体で無効にします。** ワークスペースのorbsが [Tuist上で実行されている場合](#connect)、ワークスペース管理者が設定できます。 **Orbsの実行場所** へ **セルフホストのみ** Ampのワークスペース設定の **Orbs**. これを設定すると、エージェントはAmpがホストするサテライトを起動できなくなり、メンバーもAmp組み込みのOrbsを使用できなくなります。そのため、すべてのスレッドを独自のOrbプロバイダーで実行する場合にのみ、この設定を行ってください。
- **Tuist Macをリクエストする** プロンプト、またはAmpのワークスペース設定にあるワークスペースのエージェントガイダンスに「macOSの作業にはmacOSサテライトではなく`tuist_mac_*`ツールを使用する」と追加し、すべてのスレッドでこの指示に従うようにします。
