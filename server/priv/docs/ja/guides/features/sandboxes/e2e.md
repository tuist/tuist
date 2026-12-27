---
{
  "title": "e2e",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "Tuist Macサンドボックス内のリモートiOSシミュレーターで、LinuxまたはmacOSからe2eテストおよびエージェント駆動のiOSチェックを実行します。"
}
---
# e2e {#e2e}

実行 [e2e](https://e2e.com/docs) LinuxまたはmacOSのワークステーション、あるいはCIランナーから実行します。その際、iOSアプリはTuist <.localized_link href="/guides/features/sandboxes">Macサンドボックス</.localized_link>内のシミュレーターで動作します。自動テストと、e2eのMCPサーバーを通じてアプリの検査、タップ、キャプチャを行うエージェントの両方で、同じターゲットを使用します。

## インストールと認証 {#install}

22.x系ではNode.js 22.22.3以降、またはNode.js 24.8以降が必要です。また、`PATH`に`tuist sandbox port-forward`が利用可能なTuist CLIも必要です。.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

CIでは、対話的にサインインする代わりに、保存された<.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>から`account:sandboxes:write`スコープを持つ`TUIST_TOKEN`を設定します。

## iOSでのテスト実行 {#test}

シミュレーターの設定アプリを開くiOSターゲットを含む`e2e.config.ts`を作成します。

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

このスモークテストを`tests/settings.e2e.ts`として保存します。:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

独自のアプリをテストするには、`app`を`{ appPath: "./artifacts/MyApp.app" }`に置き換えます。まず、AppleシリコンiOSシミュレーター用にアプリをビルドします。アダプターは`.app`バンドルをインストールします。アプリのコンパイルや、物理デバイス用にビルドされた`.ipa`のインストールは行いません。

## エージェントにシミュレーターへのアクセスを許可 {#mcp}

エージェント内で`npx e2e mcp --target ios`をstdio MCPサーバーとして登録します。その際、作業ディレクトリを`e2e.config.ts`を含むフォルダーに設定します。エージェントに`ios`セッションを開き、アプリを監視し、表示されているコントロールをタップして、スクリーンショットを撮影するよう指示します。終了したらセッションを閉じます。

## シミュレーターとサンドボックスのライフサイクル {#lifecycle}

アダプターのデフォルトはXcode 26.6、iOS 26.5、およびiPhone 17 Proです。これらを変更するには、`xcode`を, `runtime`、および`device`を互換性のあるXcodeバージョン、CoreSimulatorランタイム、およびデバイスタイプ識別子と共に`tuistSimulators()`に渡します。

各ワーカーまたはMCPセッションは、課金対象のMacサンドボックスを割り当て、認証済みトンネル経由で接続します。アダプターはティアダウン時にサンドボックスを削除します。クリーンアップ前にクライアントが終了した場合、サンドボックスには30分間のランタイム制限が適用されます。アダプターはiOSシミュレーターのみをサポートします。
