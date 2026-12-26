---
{
  "title": "継続的インテグレーション",
  "titleTemplate": ":title · Swift · Package Registries · 機能 · ガイド · Tuist",
  "description": "継続的インテグレーション環境でのTuist Registryの使い方について説明します。"
}
---
# 継続的インテグレーション (CI) {#continuous-integration-ci}

レジストリは、追加の認証設定なしにCI環境ですぐに使用できます。デフォルトでは、認証されていないリクエストのレート制限は **1分あたり1,000リクエスト** IPアドレスごとです。

より高いレート制限である **1分あたり20,000リクエスト**, `tuist registry login` を実行して認証できます。これには `TUIST_TOKEN` 環境変数の設定が必要です。<.localized_link href="/guides/server/authentication#account-tokens">認証ガイド</.localized_link>に従ってアカウントトークンを作成できます。.

> [!NOTE]
> 以下のキーチェーンの設定は、より高いレート制限を得るために `tuist registry login` を使用する場合にのみ必要です。ほとんどの場合、デフォルトの認証なしレート制限で十分であり、この手順は完全に省略できます。
>
> さらに、新しい事前ロック解除済みキーチェーンの作成は、パッケージのXcodeインテグレーションを使用する場合にのみ必要です。


`tuist registry login` はキーチェーンに認証情報を保存するため、CI環境でキーチェーンにアクセスできることを確認する必要があります。なお、 [Fastlane](https://fastlane.tools/) などの一部のCIプロバイダーや自動化ツールは、すでに一時キーチェーンを作成するか、作成するための組み込み方法を提供しています。ただし、以下のコードを使用してカスタムステップを作成し、キーチェーンを作成することもできます。
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

デフォルトのキーチェーンが作成され、ロック解除されていることを確認します _する前に_ `tuist registry login` を実行.

## 環境を跨いだインクリメンタルな解決 {#incremental-resolution-across-environments}

クリーン/コールドな解決は、レジストリを使用することでわずかに高速化されます。また、解決済みの依存関係をCIビルド間で永続化すれば、さらに大きな改善を実感できます。レジストリのおかげで、保存および復元が必要なディレクトリのサイズはレジストリなしの場合よりもはるかに小さくなり、所要時間も大幅に短縮されます。
デフォルトのXcodeパッケージインテグレーションを使用する際に依存関係をキャッシュするには、`xcodebuild`で依存関係を解決するときにカスタムの`clonedSourcePackagesDirPath`を指定するのが最適です。これは、`Tuist.swift`ファイルに以下を追加することで設定できます。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

さらに、`Package.resolved` のパスを見つける必要があります。`ls **/Package.resolved` を実行してパスを取得できます。パスは `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` のようになります。.

SwiftパッケージおよびXcodeProjベースのインテグレーションでは、プロジェクトのルートまたは`Tuist`ディレクトリに配置されるデフォルトの`.build`ディレクトリを使用できます。パイプラインを設定する際は、パスが正しいことを確認してください。

以下は、デフォルトのXcodeパッケージインテグレーションを使用する際に、依存関係を解決してキャッシュするためのGitHub Actionsのワークフロー例です。
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
