---
{
  "title": "アカウントとプロジェクト",
  "titleTemplate": ":title | サーバー | ガイド | Tuist",
  "description": "Tuistでアカウントとプロジェクトを作成・管理する方法を学びましょう。"
}
---
# アカウントとプロジェクト {#accounts-and-projects}

Tuistの一部の機能では、データの永続化や他のサービスとの連携を行うサーバーが必要です。サーバーと連携するには、ローカルプロジェクトに接続するアカウントとプロジェクトが必要です。

## アカウント {#accounts}

サーバーの利用にはアカウントが必要です。サインアップ時に最初の組織とともにアカウントが作成されるため、すぐにプロジェクトを配置できます。ハンドルはIDプロバイダー（例：GitHub）またはメールアドレスの最初の部分から取得され、これがユーザー名にもなります。

組織はプロジェクトを所有し、他のメンバーを招待して共同作業を行えます。組織は *ハンドル* で識別され、URLの構築時に使用されます。会社用など追加で作成でき、不要になった最初の組織は **設定** から削除できます。組織を削除すると、そのプロジェクトも削除されますが、サインインとユーザー名は保持されるため、そのハンドルを別の組織に使用することはできません。

組織の管理は<.localized_link href="/cli/organization">`tuist organization`</.localized_link>のサブコマンドから行えます。新しい組織を作成するには、次のコマンドを実行します。
```bash
tuist organization create {account-handle}
```

### 組織のメンバーシップ {#organization-membership}

ユーザーは、招待、自動シングルサインオン登録、または<.localized_link href="/guides/integrations/authentication/scim">System for Cross-domain Identity Managementプロビジョニング</.localized_link>を通じて組織のメンバーになることができます。.

組織のIDプロバイダーで認証するだけでは、メンバーシップは付与されません。組織の<.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">シングルサインオン登録ポリシー</.localized_link>によって、信頼されたドメインのユーザーに招待が必要か、自動的に参加できるかが決定されます。

管理者は、ダッシュボードまたは<.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link>からメンバーを招待できます。招待の受け入れ時に`user`以外のロールを付与するには、`--role admin`または`--role viewer`を指定します。招待は、送信者がそのロールで招待を送信できる権限を持っている間のみ有効です。送信者のロールが変更された場合、別の管理者が...から再送信できます **メンバー**. メンバーを削除すると、そのメンバーが送信した招待も削除されます。

### 役割 {#roles}

組織の各メンバーは、以下の3つの役割のいずれかを保持しています。

| 役割 | 付与される権限 |
| --- | --- |
| **管理者** | ユーザーができるすべてのことに加えて、組織の管理（メンバーと招待、プロジェクト、請求、トークン、Webhook、設定）を行います。 |
| **ユーザー** | 組織の作業の読み取りと実行（ビルドとテストの実行、キャッシュへの書き込み、プレビューの作成と削除、テストケースのステータスの変更）。 |
| **ビューアー** | 組織の作業を閲覧できますが、一切の変更は行えません。ダッシュボード、ビルド、テスト実行、不安定なテストおよび隔離されたテスト、プレビュー、バンドル、ランナーのアクティビティはすべて閲覧可能です。インタラクティブシェルやVNCセッションをランナーにアタッチすることはできません。マシン上でコマンドを実行することになるためです。実行のセッションアーカイブのダウンロードもできません。ログに認証情報が含まれている可能性があるためです。 |

誰かを招待する際に役割を選択し、後から **メンバー** ダッシュボードで変更できます。このように設定された役割は、後続のサインインで上書きされることはありません。

### 監査ログ {#audit-log}

**設定 > 監査ログ** アカウントのVault、Webhook、ワークロード信頼ポリシー、イメージ、およびAmpワークスペース接続への変更内容を、新しい順に表示します。イベントまたはリソースでフィルタリングできます。Vaultおよびシークレットの変更には、シークレットの値は含まれません。シークレットを受け取ったジョブは、各Vaultの<.localized_link href="/guides/features/remote-builds#secrets">アクティビティログ</.localized_link>に記載されています。.

管理者は監査ログを閲覧できます。ユーザーにも閲覧を許可するには、 **監査ログの閲覧** の **メンバー > ユーザー権限**.

ターミナルからも確認できます。

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

スクリプトから収集する場合、たとえば独自のログシステムにコピーする場合には、`account:audit_log:read` スコープおよびすべてのプロジェクトへのアクセス権を持つ<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>で `GET /api/accounts/{account_handle}/audit-log` を呼び出します。次のページを取得するには、レスポンスの `next_cursor` を `after` として渡します。

## プロジェクト {#projects}

プロジェクトは、リモートプロジェクトを通じてアカウントと統合する必要があります。GitHubとの比較を続けると、変更をプッシュするローカルリポジトリとリモートリポジトリを持つようなものです。<.localized_link href="/cli/project">`tuist project`</.localized_link>を使用して、プロジェクトを作成および管理できます。

プロジェクトはフルハンドルで識別され、これは組織ハンドルとプロジェクトハンドルを連結した結果です。たとえば、ハンドルが`tuist`の組織と、ハンドルが`tuist`のプロジェクトがある場合、フルハンドルは`tuist/tuist`になります。.

ローカルプロジェクトとリモートプロジェクトのバインドは、設定ファイルを通じて行われます。設定ファイルがない場合は、`Tuist.swift`に作成し、以下の内容を追加します。

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **Tuistプロジェクト専用機能**
>
> <.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link>などの一部の機能には、Tuistが管理するプロジェクトが必要であることに注意してください。Tuistを使用してプロジェクトを管理していない場合、これらの機能は使用できません。


プロジェクトのURLはフルハンドルを使用して構築されます。たとえば、公開されているTuistのダッシュボードは、次のURLでアクセスできます。 [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist)、`tuist/tuist`はプロジェクトのフルハンドルです。
