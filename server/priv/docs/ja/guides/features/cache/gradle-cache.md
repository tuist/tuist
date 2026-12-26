---
{
  "title": "Gradleビルドキャッシュ: CIとチーム向けのリモートキャッシュ設定",
  "titleTemplate": ":title · Tuist",
  "description": "Tuistプラグインとorg.gradle.caching=trueを使用してGradleのリモートビルドキャッシュを設定し、CIと開発者がタスクを再実行する代わりにタスク出力を再利用できるようにします。"
}
---
# Gradleビルドキャッシュ {#gradle-cache}

TuistはGradleのリモートビルドキャッシュです。そのGradleプラグインは [Gradleに組み込まれたビルドキャッシュ](https://docs.gradle.org/current/userguide/build_cache.html) を共有サーバーに接続し、CIと各開発者のマシンがタスクを再実行する代わりにタスク出力を再利用できるようにします。タスクの出力がすでにキャッシュされている場合、Gradleは実行をスキップしてTuistから結果を取得し、チーム全体とCI環境でのビルド時間を節約します。ビルドインサイトやテストインサイトなど、TuistがGradleビルドに追加するその他の機能については、 [TuistでGradleを使う](https://tuist.dev/build-systems/gradle)を参照してください。Develocityと比較している場合は、 [Develocity vs Tuist](https://tuist.dev/compare/develocity)を参照してください。Gradleのローカルおよびリモートビルドキャッシュがup-to-dateチェックや設定キャッシュとどのように異なるかについては、 <.localized_link href="/references/concepts/build-cache#gradle">ビルドキャッシュとは</.localized_link>を参照してください。遅いビルドのどの部分をキャッシュが削減するのか、そしてプロジェクトで最初に修正すべきことを見つけるには、 [遅いビルド](https://tuist.dev/solutions/slow-builds).

一度 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradleプラグイン</.localized_link> がインストールされたら、Gradleのビルドキャッシュを `gradle.properties` ファイル:

```properties
org.gradle.caching=true
```

これがないと、リモートキャッシュが設定されていてもGradleはビルドキャッシュサブシステムを有効化せず、すべてのタスクがキャッシュのヒットや登録なしに実行されます。有効化すると、GradleはTuistをリモートビルドキャッシュとして使用し、キャッシュヒット時にキャッシュされたタスク出力をダウンロードし、タスク実行後にアップロードします。

## キャッシュアップロードポリシー {#cache-upload-policy}

デフォルトでは、プラグインはリモートキャッシュに対してアーティファクトのダウンロードとアップロードの両方を行います。アップロードは `push` オプションを `buildCache` ブロックで制御できます:

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

一般的なパターンは、ビルドが再現可能なCIからのみアーティファクトをプッシュし、ローカル環境は読み取り専用にすることです:

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

この設定により、ローカルビルドはアップロードせずにキャッシュされたアーティファクトの恩恵を受け、CIビルドはチームの他のメンバーのためにキャッシュを充実させます。

## 継続的インテグレーション {#continuous-integration}

CI環境では、<.localized_link href="/guides/server/authentication#continuous-integration">認証ガイド</.localized_link>に記載されているいずれかの方法で認証してください。GitHub ActionsとCircleCI、および<.localized_link href="/guides/server/authentication#bitrise">トラストポリシー</.localized_link>を設定したBitriseでは、プラグインがCIプロバイダーのOIDCトークンを自動的に交換します。そのため、GitHub Actionsでは`permissions: id-token: write`を設定するだけで十分であり、`TUIST_TOKEN`シークレットやTuist CLIは不要です。ワークフローの例については、<.localized_link href="/guides/install-gradle-plugin#authenticate">チームと継続的インテグレーションの認証</.localized_link>を参照してください。
に記載されているいずれかの方法を使用して認証してください。 <.localized_link href="/guides/integrations/continuous-integration">継続的インテグレーションガイド</.localized_link> を参照してください。プロバイダー固有のCIの例については、

### ローカルビルドキャッシュの無効化 {#disabling-the-local-build-cache}

Gradleはローカルとリモートの両方のビルドキャッシュを保持します。ローカルビルドキャッシュはタスク出力をディスク上の `~/.gradle/caches/build-cache-1`.

に保存します。Tuistがリモートビルドキャッシュとして設定されている場合、CIではローカルビルドキャッシュを無効にすることをお勧めします。これにより、CIランナーに冗長なアーティファクトが保存されるのを防ぎ、ビルドが常にチームの他のメンバー向けに新しいエントリでリモートキャッシュを充実させることができます。

CIでGradleのローカルビルドキャッシュを無効にするには、 `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

で無効にします。これにより、ローカル開発用にローカルビルドキャッシュを有効にしたまま、アーティファクトの共有をTuistのリモートキャッシュが処理するCIでは無効にできます。

## 設定リファレンス {#configuration-reference}

その `buildCache` ブロックは以下をサポートします:

| オプション | 型 | デフォルト | 説明 |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | リモートビルドキャッシュが有効かどうか。 |
| `push` | `Boolean` | `true` | タスクの出力をリモートキャッシュにアップロードするかどうか。 |
| `allowInsecureProtocol` | `Boolean` | `false` | 安全でないHTTP接続を許可するかどうか。 |
