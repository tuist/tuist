---
{
  "title": "Runners",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuist Runnersは、GitHub Actions、Buildkite、GitLab CI、Bitrise向けのマネージドmacOSおよびLinuxランナーです。キャッシュはコンピュートの近くに配置され、ローカルマシンと共有されます。"
}
---
# Runners {#runners}

Tuist Runnersは、GitHub Actions、Buildkite、GitLab CI、Bitriseパイプライン向けのマネージドmacOSおよびLinuxランナーです。CIプロバイダーのホストマシンでジョブを実行する代わりに、ジョブをTuistの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>に向けると、Tuistのフリート上で実行されます。これは、チームがすでに使用している<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>のすぐ隣に配置されており、ランナーエージェントのインストールやインフラの保守は不要です。マシンを変更する前にCIコストを把握するには、以下を参照してください。 [CIコスト](https://tuist.dev/solutions/ci-costs).

導入は通常、ジョブの1行の変更で行えます。

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Linux上のAndroidエミュレーター {#android-emulators}

Linuxランナーはすべてのプロファイルで `/dev/kvm` を介したハードウェアアクセラレーションによる仮想化を提供するため、Gradle Managed Devicesを含むx86_64 Androidエミュレータを追加の設定なしで実行できます。エミュレータをインストールし、数秒でスナップショットから起動する方法については、<.localized_link href="/guides/features/runners/android-emulators">Androidエミュレータ</.localized_link>を参照してください。.

## 同時実行数の制限 {#concurrency-limits}

各アカウントには、macOSおよびLinuxのvCPUとメモリの同時実行制限が個別に設定されています。Tuistがジョブを許可する前に、そのプラットフォームで現在実行中のすべてのジョブに対して、ジョブの<.localized_link href="/guides/features/runners/profiles#machine-shapes">マシンシェイプ</.localized_link>をチェックします。ジョブのvCPUとメモリの両方が残りの容量に収まる場合にのみジョブが開始され、それ以外の場合は容量が利用可能になるまでキューイングされたままになります。あるプラットフォームでの作業が、もう一方のプラットフォームの容量を消費することはありません。Airアカウントには固定の同時実行制限があります。macOSでは標準ジョブ2つ（16 vCPU / 48 GB）、Linuxでは16 vCPU / 64 GBです。ProおよびEnterpriseアカウントは、macOSでは標準ジョブ6つ（48 vCPU / 144 GB）、Linuxでは64 vCPU / 128 GBから始まり、Tuistは定期的な使用状況とアクティブなランナーと並行して実行できない最近のキューイングされた作業に基づいて、自動的にヘッドルームを追加します。制限が低い場合（macOSの標準ジョブ12個まで、またはLinuxの128 vCPU / 512 GBまで）、1時間に1回ほどの頻度で、すべてのキューイングされた作業に収まるように成長する可能性があります。それを超えると、1日に最大1回、かつ1回あたり最大50%ずつ、安全な上限まで増加します。これにより、急なバーストが無制限の同時実行を許可することはありません。自動調整は制限を増加させるのみです。既存の付与と契約上の最小容量は保持されます。アカウントの制限が高くても、マシンがすぐに利用可能であることは保証されません。

Airアカウントの同時実行制限は固定で、macOSの標準ジョブが2件（16 vCPU / 48 GB）、Linuxが16 vCPU / 64 GBです。ProおよびEnterpriseアカウントの初期値は、macOSの標準ジョブ6件（48 vCPU / 144 GB）およびLinuxの64 vCPU / 128 GBであり、Tuistは継続的な使用状況や、現在稼働中のランナーでは処理しきれない最近キューイングされたジョブに基づいて、自動的に余裕を追加します。制限値が低い段階（macOSの標準ジョブ12件以下、またはLinuxの128 vCPU / 512 GB以下）では、1時間に1回まで上限を引き上げることができ、その上限は過去1時間以内にアカウントで同時に実行またはキューイングされた最大ジョブ数に、さらに25%の余裕を加えた値になります。それ以上の上限値では、安全上限に達するまで、1日1回、かつ1回あたり最大50%までしか引き上がりません。これにより、突発的なジョブの増加によって無制限に同時実行数が許可されることを防ぎます。自動調整は上限の引き上げのみを行い、既存の付与上限や契約上の最小容量は維持されます。アカウントの上限が引き上げられても、マシンがすぐに利用可能になることは保証されません。

同時実行 **セクションには、各時間のピーク時の許可されたvCPUおよびメモリ使用量が、各時間の開始時点でわかっている制限の階段状の線とともに表示されます。赤いバーはその歴史的しきい値に達したことを示します。それだけではジョブが待機したことを証明するものではありません。1時間内の増加により、そのピークがバケット開始線より上になることがあります。現在の制限は各グラフの横に表示されます。履歴追跡が開始される前の期間には、想定される歴史的値ではなく、制限線が表示されません。** ワークフローが安全上限でキューイングされ続ける場合は、

お問い合わせ [お問い合わせください](mailto:contact@tuist.dev) インタラクティブアクセス

## ジョブが占有されているか実行中の間、そのランナーでシェルを開いたり、画面を監視したりできます。たとえば、失敗したビルドやスタックしたシミュレーターを調査する場合などです。どちらにもランナーにアタッチできるロールが必要であり、 {#interactive-access}

Viewer **ロールではできません。** ダッシュボード

Tuistが直接開始するジョブは、GitLabの保護ブランチと同様に厳格に管理されます。<.localized_link href="/guides/features/workflows">Workflows</.localized_link>の実行やリモートビルドのジョブは開始した本人のみがアクセスでき、トークンや人間を介さないエージェントが開始したジョブは他の誰にも公開されません。デフォルトブランチへのプッシュによって開始されたジョブ、またはシークレットを受け取ったジョブは、アカウントのシークレットを変更できる権限を持つユーザーのみがアクセスできます。シークレットを変更できる権限を持つユーザーは、それらのジョブをすべて閲覧できます。

| | CLI | プラットフォーム | シェル |
| --- | --- | --- | --- |
| ターミナル | **タブ（ジョブページ）** macOS | `tuist runner ssh <job>` | 画面 |
| VNC | **タブ（ジョブページ）** macOS | `tuist runner vnc <job>` | macOS |

どちらのコマンドも、Tuist runner ジョブ URL、GitHub Actions ジョブ URL、または GitHub Actions ワークフロージョブ ID を受け付けます。

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` は、Tuist サーバー経由でジョブの画面を `127.0.0.1` に公開し、Ctrl-C で停止するまで実行を継続します。VNC ビューアー用のワンタイムパスワードを出力し、macOS では「画面共有」で画面を開きます。Linux の TigerVNC や Remmina などの別のビューアーで接続する場合は `--no-open` を、空きポートではなくローカルポートを指定する場合は `--port` を使用してください。

ジョブが終了するとアクセスも終了します。デバッグのためにマシンを保持しておくには、検査したいステップの後に `sleep 1800` のような待機ステップを追加してください。

## ネットワークアクセス {#network-access}

ジョブはパブリックインターネットへのアウトバウンド接続を開くことができます。プライベートアドレス範囲（`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`）はブロックされ、ランナーはインバウンド接続を受け付けません。

| プラットフォーム | アウトバウンドポート |
| --- | --- |
| Linux | TCP 22 (SSH)、80 (HTTP)、443 (HTTPS)、および DNS |
| macOS | 全ポート |

SSH は `git@` 依存関係、SSH サブモジュール、デプロイキー、および `ssh` または `scp` によるデプロイをカバーします。Linux ワークフローで他のアウトバウンドポートが必要な場合は、 [お問い合わせください](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo グラフアクション {#struo-graph-actions}

<a id="once-graph-actions"></a>

Struo は、アカウントでリモート実行が有効化されており、サーバーが互換性のあるワーカー機能を公開している場合、Tuist の Linux ワーカー上で対象となるグラフコマンドアクションを実行できます。これは上記の CI プロバイダージョブとは別の、アクションレベルの実行です。セットアップ、イメージ要件、互換性チェックについては、<.localized_link href="/guides/features/runners/struo">Struo リモート実行</.localized_link>を参照してください。

## Tuist Runners を選ぶ理由 {#why-tuist-runners}

ほとんどの CI ランナープロバイダーは、より高性能なマシンと永続的なキャッシュ（通常は CI 実行にマウントし直す共有ボリューム）を提供することでジョブを高速化します。これは役立ちますが、ボリュームは単なるディスクに過ぎません。以前の CI 実行で残ったものをそのまま保持するだけで、ビルドが実行される場所に最新のアーティファクトだけを近くに保持するために複製されるわけではなく、コードがビルドされる他の場所に到達することはありません。

ビルドはもはや一箇所で行われるものではありません。同じコードが、開発者のラップトップ、CI、そしてますます増えるコーディングエージェントやその他の自動化環境でコンパイルされます。Tuist Runners が異なるのは、使用するビルドシステムに関係なく、それらの環境すべてがすでに読み書きしている同じ<.localized_link href="/guides/features/cache">キャッシュ</.localized_link>を共有しているためです。チームメンバーがラップトップでウォームアップしたアーティファクト、エージェントが生成したアーティファクト、または以前のビルドが残したアーティファクトは、ランナー上でもキャッシュヒットとなり、その逆も同様です。CI 用に別途ウォームアップする必要のあるキャッシュは存在せず、高速化は CI に限定されません。

それに加えて、キャッシュはランナーと同じプライベートネットワーク上に配置されているため、キャッシュの読み取りと書き込みはパブリックインターネットを通過するのではなく、内部に留まり、コンピューティングの近くに留まります。

まとめると:

- **あらゆる環境で共有** ランナーは、開発者のマシン、CI、およびコーディングエージェントと同じキャッシュを読み書きするため、どこで行われた作業もあらゆる場所でキャッシュをウォームアップします。
- **コンピューティングと同じ場所に配置** キャッシュトラフィックはパブリックな入り口を経由するのではなく、ランナーの隣の内部ネットワーク上に留まります。
- **スナップショットはランナーのストレージを使用します。** <.localized_link href="/guides/features/snapshots">スナップショット</.localized_link>イメージは、ランナー自身のストレージにアップロードおよびダウンロードされます。
- **後付けではない、統合されたシステム** キャッシュ、<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>, <.localized_link href="/guides/features/test-sharding">テストシャーディング</.localized_link>、および<.localized_link href="/guides/features/build-insights">ビルドインサイト</.localized_link>はすべて同じプロジェクトとアカウントに対して実行されるため、ランナーはビルドデータの独立したサイロにはなりません。
