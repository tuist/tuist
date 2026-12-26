---
{
  "title": "Struoプレビュー",
  "titleTemplate": ":title · プレビュー · Tuist",
  "description": "StruoのネイティブTuistプロバイダーを通じて、Android、Appleシミュレーター、およびmacOSアプリケーションのプレビューを公開します。"
}
---
# Struoプレビュー {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) アプリケーション成果物をTuistに公開できるため、チームメンバーはローカルで再ビルドせずにビルドを試せます。 [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 以降、およびアーティファクトレシーバーを備えたTuistサーバーを使用してください。

## 宛先の設定

<.localized_link href="/guides/get-started/struo-project">Struoを始める</.localized_link>を完了したら、ワークスペースの`struo.star`にアーティファクトバインディングを追加します。プロバイダーがすでにキャッシュ用に設定されている場合はそれを再利用し、Struoは1つしか受け付けないため、既存の`use_infrastructure`呼び出しに`artifacts`を追加してください:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

レシーバーは、不明なインターフェースを含め、完全なセット、メンバーマニフェスト、およびペイロードを保持します。サポートされているネイティブインターフェースは、プロジェクトのデフォルトの可視性、アクセス、および配布設定を使用して、非同期にプレビューへ投影されます。汎用アーティファクトの内容は、パブリックプロジェクトでも非公開のままです。レシートはアーティファクトの保存を確認するものであり、プレビュー処理の完了を示すものではありません。このURLを開くと、プロジェクトのプレビューリストが表示されます。

## 対象となるアプリケーション

Appleプロジェクションは、macOSでエクスポートされたアドホック署名付きmacOSおよびシミュレーターアプリケーションの `dev.struo.apple-install.v2` メタデータを受け入れます。物理デバイス用アプリケーションは対象外です。Androidプロジェクションは、検証済み署名を持つ `dev.struo.android-install.v1` メタデータを受け入れます。Struoは、デバッグ署名された非計装APKの自動公開のみを承認します。不明なインターフェースは、プレビューを作成せずにアーティファクトとしてダウンロード可能なままです。Androidインストールリンクは、ペイロードがコンテンツダイジェストで保存されている場合でも、 `.apk` ファイル名を保持します。

## ビルド後の公開をオプトインする

同じ`use_infrastructure`呼び出しでアプリケーションを列挙します:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

リクエストされたすべてのビルドは成功する必要があります。自動公開には、クロージャー全体に対するプロデューサーの承認と、このマシン、ワークスペース、正確なエンドポイント、ターゲット、および安定したTuistプロジェクトの宛先に対するローカル承認も必要です。ポリシーまたは承認がない場合、アーティファクト公開のネットワークリクエストは行われません。通常のStruoビルドでは、暗黙の公開による副作用は発生しません。

同じ保持済み公開を再生すると、リモートレシートが検証され、再アップロードが回避されます。これは `tuist share` の重複ビルド動作とは異なります。.

## 保持期間

ホストされたTuistでは、アーティファクトの公開は30日後に期限切れになります。セルフホストインスタンスでは `TUIST_APP_PREVIEW_RETENTION_DAYS` が使用されます。未設定のままにすると、このファミリーの期限切れが無効になります。期限切れのレコードはトームストーンとして残り、同じインテントを再生しても再有効化することはできません。既存の `tuist share` の署名、可視性、および配布ワークフローは変更されません。

参照: <.localized_link href="/guides/features/previews#run-a-preview">プレビューの実行</.localized_link> 公開されたビルドの実行、アクセス、トラック、およびREADMEバッジについては、

## Appleプレビュー

対象となるAppleシミュレーターおよびmacOSプレビューについては、 <.localized_link href="/guides/features/previews/run/macos">Tuist macOSコンパニオンアプリの手順</.localized_link>を参照してください。物理デバイス用アプリケーションは、引き続きStruo公開の対象外です。
