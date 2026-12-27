---
{
  "title": "Xcodeプレビュー",
  "titleTemplate": ":title · プレビュー · Tuist",
  "description": "既存のXcodeプロジェクトおよびTuistで生成したプロジェクトからアプリケーションのプレビューを共有します。"
}
---
# Xcodeプレビュー

アプリケーションをビルドし、`tuist share` を使って Tuist プロジェクトに公開します。事前に <.localized_link href="/guides/get-started/existing-xcode-project">既存の Xcode プロジェクト</.localized_link> または <.localized_link href="/guides/get-started/generated-xcode-project">生成されたプロジェクト</.localized_link> のガイドでプロジェクトを接続しておいてください。

## ビルドと共有

Tuistで生成したプロジェクトの場合:

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

既存のXcodeプロジェクトの場合:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

scheme、project、workspaceの名前を各自の環境に合わせて置き換えてください。Releaseビルドを共有するには、ビルド時に `-configuration Release` を、共有時に `--configuration Release` を使用します。

## 実機

受信者のデバイスにインストールできるように、プロビジョニングプロファイルを使用して実機ビルドに署名する責任はユーザーにあります。シミュレーターSDKではなく実機をターゲットにしてビルドします。

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

すでにエクスポート済みのIPAを共有することもできます。

```bash
tuist share App.ipa
```

受信者はモバイルデバイスでIPAプレビューリンクを開いてアプリケーションをインストールできます。認証とプロジェクトのプレビュー公開設定は引き続き適用されます。

## CIとビルド番号

既存の <.localized_link href="/guides/integrations/continuous-integration">CI 認証</.localized_link> を利用し、新しいビルドごとに `CFBundleVersion` を一意にします。たとえば、GitHub Actions' <code v-pre>${{ github.run_number }}</code>を使用します。同じバイナリとビルド番号を `tuist share` で再度アップロードしても、複製が作成されるのではなく失敗します。

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

公開されたビルドの実行、アクセス、トラック、READMEバッジについては <.localized_link href="/guides/features/previews#run-a-preview">プレビューの実行</.localized_link> を参照してください。

<!-- @snippet: ./_tuist-share -->

受信者は <.localized_link href="/guides/features/previews/run/macos">Tuist macOSアプリ</.localized_link> または <.localized_link href="/guides/features/previews/run/ios">iPhoneアプリ</.localized_link> をビルドシステムとの連携とは独立して使用できます。iPhoneアプリのガイドでは、Tuist SDKを使用した <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">アプリ内アップデート通知</.localized_link> についても説明しています。
