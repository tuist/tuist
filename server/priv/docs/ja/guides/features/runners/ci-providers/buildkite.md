---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CIプロバイダー · Runners · 機能 · ガイド · Tuist",
  "description": "Tuist Runnersで最初のBuildkiteジョブを実行しましょう。クラスターを接続し、Tuistプロファイルに合わせてキューに名前を付け、ステップから指定します。"
}
---
# Buildkite {#buildkite}

TuistはBuildkiteクラスター内のセルフホスト型キューを監視し、そこで検出されたジョブをフリート上で実行します。パイプラインは引き続きBuildkite上で実行され、変更されるのは計算リソースのみです。フリートでジョブを実行するには、3つの設定変更が必要です。クラスターを接続し、Tuistの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>に合わせてキューに名前を付け、ステップからそのキューを指定します。

1. **クラスターを接続** Buildkiteでクラスターを開き、 **エージェントトークン**, に移動してトークンを作成します。トークンは `bkct_` で始まります。Tuistダッシュボードで、 **設定 → 統合**, に移動し、 **接続** をBuildkiteカードで選択し、組織のスラッグとトークンを入力します。トークンは暗号化して保存され、再度表示されることはありません。後で組織を変更したりトークンをローテーションしたりするには、カードのフィールドを編集して **変更を保存**. を選択します。Tuistは1分以内にクラスターの監視を開始します。
2. **Tuistプロファイルに合わせてキューに名前を付ける** 有効化されたすべてのアカウントには、すぐに使える2つの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>、, `linux` と `macos` が用意されており、ジョブのキューキーがプロファイルのラベルと一致するとジョブがピックアップされます。クラスター内で `tuist-linux` と `tuist-macos` というキーを持つセルフホスト型キューを作成し、ステップからそのいずれかを指定します。

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **プッシュして監視** ジョブはキューに入れられ、ランナーによって取得され、 **Runners** セクションにストリーミングされ、ログ、ステップ、マシンのメトリクスを追跡できます。ランナーはジョブ内で、そのジョブにスコープ限定されたクレデンシャルを使用してログを送信するため、Buildkite APIトークンは必要ありません。

## 一時停止と切断 {#pausing-and-disconnecting}

Buildkiteキューへのディスパッチを一時停止すると、Tuistはそのキューから新しいジョブを取得しなくなります。すでに実行中のジョブには影響しません。

以下のBuildkiteカードにある **設定 → 統合** でクラスターを切断すると、Tuistによるクラスターの監視が完全に停止します。

## キャッシュボリューム {#cache-volumes}

<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>を使用して、Xcode、モジュール、Gradleのキャッシュやその他のディレクトリをジョブ間で保持します。チェックアウト後、およびそれらを使用するコマンドの前に追加します。
