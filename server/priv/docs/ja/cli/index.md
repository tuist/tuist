---
{
  "title": "CLI",
  "titleTemplate": ":title · Tuist",
  "description": "Tuist CLI、そのコマンド、およびワークフローに合わせた設定方法について。"
}
---
# CLI {#cli}

Tuist CLIはTuistと対話するためのインターフェースの1つであり、利用する際に最も一般的なものです。 <.localized_link href="/guides/features/projects">生成されたプロジェクト</.localized_link>。プロジェクトの生成、バイナリのキャッシュ、テストの実行、プレビューの共有などのコマンドを提供します。

## はじめに {#getting-started}

まだTuistをインストールしていない場合は、 <.localized_link href="/guides/install-tuist">インストールガイド</.localized_link> に従って進めてください。

インストールが完了したら、 `tuist` をターミナルで実行して、利用可能なコマンド一覧を確認できます：

```bash
tuist --help
```

## 設定 {#configuration}

CLIの動作は、 `tuist.toml` ファイルを通じて設定できます。詳細については、 <.localized_link href="/references/tuist-toml">tuist.tomlリファレンス</.localized_link> を参照してください。

## トラブルシューティング {#troubleshooting}

問題が発生した場合は、 <.localized_link href="/cli/debugging">デバッグガイド</.localized_link> にある、セッションログやネットワーク記録を含む問題診断ツールを確認してください。
