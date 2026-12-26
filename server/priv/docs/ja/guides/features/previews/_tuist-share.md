## tuist shareで追跡 {#share-tracks}

`tuist share`で公開するワークフローでは、`--track`を使用してトラックを選択します。

```bash
tuist share App --track beta
tuist share App --track nightly
```

## リリースノート {#release-notes}

環境グループにはトラックを、個別のビルドの目的にはリリースノートを使用します。

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

`App`をアプリ名、アプリケーションファイルのパス、または実行可能ファイルの配布先とその`--executable`オプションに置き換えます。リリースノートはオプションのプレーンテキストで、最大10,000文字までです。最初の空でない行はプレビューリストに1行のスニペットとして表示されるため、ビルド番号やその他の識別情報が一目でわかります。長い行は切り詰められますが、詳細ページには完全なノートが表示されます。検索は表示名と、スニペットに表示されていない行を含む完全なリリースノートにマッチします。`--release-notes "$(< release-notes.txt)"`のように、複数行のノートもサポートされています。これらはアプリの表示名やトラックを変更しません。

### 互換性 {#preview-metadata-compatibility}

リリースノートは、ビルドが属するプレビューを変更しません。プレビューが最初に受け取ったノートは保持されます。後のアップロードでノートがないプレビューにノートを追加することはできますが、既存のノートを上書きまたは消去することはできません。リリースノートの機能が存在する前にアップロードされたプレビューは、ノートがなくても有効なままです。

セルフホスト型のデプロイメントでは、リリースノートとトラックフィルタリングをサポートするサーバーバージョンと、更新されたクライアントが必要です。古いサーバーはノートを無視します。リストエンドポイントのトラックおよび検索フィルタについては、 [APIリファレンス](https://tuist.dev/api/docs).

## プル/マージリクエストのコメント {#pullmerge-request-comments}

> [!WARNING]
> **Gitフォージの統合が必要です**
>
> 自動でプル/マージリクエストにコメントを投稿するには、 <.localized_link href="/guides/server/accounts-and-projects">リモートプロジェクト</.localized_link> をGitフォージと統合します。 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>、または <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

TuistプロジェクトをGitプラットフォームに接続したら、 <.localized_link href="/cli/share">`tuist share`</.localized_link> をCIでのアプリケーションビルド成功後に追加します。Tuistはプル/マージリクエストに直接プレビューリンクを投稿するため、レビュアーはローカルでビルドせずにテストできます。

![Tuist Previewリンクを含むGitHubアプリのコメント](/images/guides/features/github-app-with-preview.png)

## 自動化 {#automations}

CIステップを追加せずにテスターに通知するには、 **プレビュー公開** <.localized_link href="/guides/features/automations#project-events">Automations</.localized_link>で選択し、SlackまたはWebhookアクションを追加します。

カスタムCIワークフローの場合は、`--json`を使用して`tuist share`からJSON出力を取得します。:

```bash
tuist share --json
```

結果は、CIからSlackメッセージを投稿するなどのカスタム自動化に使用できます。`url`キーには完全なプレビューリンクが含まれ、`qrCodeURL`はデバイスでプレビューを開くためのQRコード画像を指します。

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
