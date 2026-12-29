## CIでのビルドインサイト {#continuous-integration}

CIでビルドインサイトを追跡するには、CIが <.localized_link href="/guides/server/authentication#continuous-integration">認証されていることを確認してください。</.localized_link>.

Xcodebuildを使用するCIでは、以下を行う必要があります。
- 使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> を呼び出す際の `xcodebuild` アクションに適用します。
- 追加 `-resultBundlePath` を `xcodebuild` コマンドに追加します。

がない場合、 `-resultBundlePath`必要なアクティビティログと結果バンドルが生成されず、 `tuist inspect build` ビルドを分析できません。
