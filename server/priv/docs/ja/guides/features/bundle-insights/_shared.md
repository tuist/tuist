## タグ {#tags}

バンドルのアップロード時にタグを付加して、ビルドのフレーバー、環境、またはリリースチャネルを区別します。バンドルタグはBuild Insightsタグと同じ規則に従います。

```bash
tuist inspect bundle App.ipa --tags paid production
```

CIでは、カンマ区切りのタグを次のように設定することもできます。 `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

明示的な `--tags` 環境変数のタグを上書きします。タグには英数字、ハイフン、アンダースコアを使用でき、1つのバンドルにつき最大10個、1タグあたり最大50文字までです。同じオプションがAndroidバンドルにも適用されます。 `--json` はローカルのみで実行され、タグやバンドルはアップロードされません。

タグはバンドル名の横およびバンドル詳細に表示されます。ダッシュボードの **タグ** フィルターを使用してタグを入力し、バンドルリストに含めるか除外します。マッチングは完全一致かつ大文字と小文字を区別します。フィルタ演算子のラベルは **含む** および **含まない**: `paid` 一致しない `paid-extra`です。CLIからフィルタリングするには:

```bash
tuist bundle list --tags paid production
```

CLI、API（`?tags=paid,production`）、およびMCP `list_bundles` ツール（`tags: ["paid", "production"]`）は、 **すべての** タグを含むバンドルを返します。APIのアップロードは `bundle.custom_metadata.tags`を受け付け、リストおよび詳細レスポンスは `custom_metadata.tags`を返します。タグのない既存のバンドルはこれまでと同様に利用可能です。タグはバンドルリストをフィルタリングしますが、サイズチャートや自動比較および閾値のベースラインは変更しません。

既存のクライアントは、タグなしでバンドルのアップロードと読み取りを継続できます。更新されたクライアントは、 `custom_metadata`を省略する古いサーバーからのレスポンスも読み取れます。タグの保存とフィルタリングには、バンドルタグをサポートするサーバーバージョンが必要です。古いサーバーはアップロードメタデータを無視し、タグフィルターを拒否します。更新されたクライアントは、タグが指定されていない場合、アップロードメタデータとタグのクエリパラメータの両方を省略します。

## バンドルサイズの理解 {#understanding-sizes}

Tuistは、分析されたすべてのバンドルについて2つの値を報告します。

- **インストールサイズ**: デバイスにインストールされた後にアプリが占有する領域。
- **ダウンロードサイズ**: ユーザーがダウンロードする圧縮サイズ。Appleバンドルの場合、これは `.ipa` （アーカイブのサイズ）に対してのみ報告され、 `.xcarchive` または `.app` の入力では利用できません。

サイズはバイト単位で保存され、10進法の慣習を使用して表示されます。1 MBは1,000,000バイト、1 GBは1,000,000,000バイトです。これはAppleがストレージとアプリサイズを報告する際に使用する慣習と同じです（ [Appleデバイスでストレージ容量がどのように測定されるか](https://support.apple.com/en-us/102119)）。733,446,863バイトのインストールサイズは733.4 MBと表示されます。

## 継続的インテグレーション {#continuous-integration}

バンドルサイズの経時変化を追跡するには、CIでバンドルを分析します。まず、CIが <.localized_link href="/guides/server/authentication#continuous-integration">認証済みであること</.localized_link>.

Tuistは、バンドルを報告するプロジェクトも把握する必要があります。まだプロジェクトを接続していない場合は、実行してください `tuist init`、またはハンドルを自分で宣言します:

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

使用 <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> SwiftマニフェストのないGradleプロジェクトなどに使用します。両方のファイルが存在する場合、 `Tuist.swift` が優先されます。

GitHub Actionsワークフローの例:

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

設定後、バンドルサイズの推移を時系列で確認できます:

![バンドルサイズグラフ](/images/guides/features/bundle-size/bundle-size-graph.png)

## プルリクエスト/マージリクエストのコメント {#pullmerge-request-comments}

> [!WARNING]
> **Gitフォージの統合が必要です**
>
> プルリクエスト/マージリクエストへの自動コメントを取得するには、 <.localized_link href="/guides/server/accounts-and-projects">Tuistプロジェクト</.localized_link> をGitフォージと統合します: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>、または <.localized_link href="/guides/integrations/gitforge/entire">全体</.localized_link>.

Tuistプロジェクトが [GitHub](https://github.com)などのGitプラットフォームに接続されると、実行するたびにTuistがプルリクエスト/マージリクエストに直接コメントを投稿します: `tuist inspect bundle`:

![検証済みバンドルを含むGitHubアプリのコメント](/images/guides/features/bundle-size/github-app-with-bundles.png)

## サイズしきい値 {#size-thresholds}

> [!WARNING]
> **Gitフォージの統合が必要です**
>
> サイズしきい値を使用するには、 [Tuist GitHubアプリ](https://github.com/apps/tuist) をプロジェクトに接続します。これはプロジェクトの統合ページから行えます。

サイズしきい値を使用すると、ベースラインブランチと比較してバンドルサイズが設定されたパーセンテージまたは絶対サイズを超えて増加した場合に、プルリクエストをブロックできます。しきい値に違反すると、TuistはPRコミットにGitHub Check Runを作成し、サイズの増加が解決されるまでマージをブロックします:

![バンドルサイズのしきい値超過を示すPRステータスチェック](/images/guides/features/bundle-size/github-pr-check-status.png)

Check Runには、ベースラインサイズ、現在のサイズ、および設定された単位での変更が表示されます。増加が意図的なものであれば、GitHub UIから **承認** ボタンをクリックして直接承認できます:

![しきい値違反を示すGitHub Check Run](/images/guides/features/bundle-size/github-check-run-threshold.png)

### 設定 {#size-thresholds-configuration}

しきい値を設定するには、プロジェクトの **設定 > バンドル** タブに移動します:

![バンドルサイズのしきい値設定](/images/guides/features/bundle-size/bundle-size-thresholds.png)

選択 **インストールサイズ** または **ダウンロードサイズ**, を選択し、 **しきい値の種類**:

- **パーセンテージ (%)**: ベースラインサイズに対する相対的な増加を制限します。小数のパーセンテージなど `0.47` がサポートされています。既存のパーセンテージしきい値は、設定された値と動作を維持します。
- **絶対サイズ (MB)**: ベースラインサイズに関係なく、固定量による増加を制限します。入力 `1.5` とすると、最大 1.5 MB の増加が許可されます。MB は十進単位を使用します: 1 MB = 1,000,000 バイト。値は正の整数バイト数に解決される必要があります。

![絶対バンドルサイズ増加しきい値の設定](/images/guides/features/bundle-size/absolute-size-threshold.png)

どちらのタイプも、設定された **ベースラインブランチ** の同じ名前のバンドルと比較されます。同じバンドルタイプ（例: `.app` または `.ipa`）、および少なくとも 1 つの共通プラットフォームが必要です。したがって、シミュレータ `.app` はシミュレータ `.app` のアップロードとのみ比較されます。オプションの **バンドル名** はルールをそのバンドルに制限します。増加が **を超える場合にのみ** チェックは失敗します。増加が同じ場合、サイズが変更されていない場合、および減少した場合はパスします。一致するベースラインがないか、選択したメトリックの記録されたサイズがない場合、ルールはスキップされます。絶対制限ではゼロサイズのベースラインがサポートされています。パーセンテージ増加は未定義であるため、パーセンテージ制限は引き続きそれをスキップします。

### 受け入れ可能なユーザーの制限 {#size-thresholds-approvals}

デフォルトでは、リポジトリへの書き込みアクセス権を持つ誰でもサイズ増加を受け入れできます。これは、GitHub がそのボタンを表示する対象であるためです。絞り込むには、 **受け入れ可能なユーザー** を **設定 > バンドル**:

- **全員**: がデフォルトです。リポジトリへの書き込みアクセス権を持つ全員。
- **選択した GitHub ユーザー**: 追加した GitHub ユーザー名のみ。

リストにいないユーザーが操作すると、説明付きでチェックは失敗したままになり、ボタンは使用可能なユーザーのために残ります。
