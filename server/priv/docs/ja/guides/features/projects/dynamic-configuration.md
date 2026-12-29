---
{
  "title": "動的な設定",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "環境変数を使用してプロジェクトを動的に設定する方法を学びます。"
}
---
# 動的な設定 {#dynamic-configuration}

プロジェクトの生成時にプロジェクトを動的に設定する必要が生じるシナリオがいくつかあります。たとえば、プロジェクトが生成される環境に応じて、アプリ名、バンドルID、またはデプロイターゲットを変更したい場合があります。Tuistは、マニフェストファイルからアクセスできる環境変数を介してこれをサポートしています。

## 環境変数による設定 {#configuration-through-environment-variables}

Tuistでは、マニフェストファイルからアクセスできる環境変数を介して設定を渡すことができます。例:

```bash
TUIST_APP_NAME=MyApp tuist generate
```

複数の環境変数を渡したい場合は、スペースで区切ります。例:

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## マニフェストからの環境変数の読み取り {#reading-the-environment-variables-from-manifests}

変数へのアクセスには [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment) 型を使用します。環境で定義されている、またはコマンド実行時にTuistに渡される`TUIST_XXX`という規則に従う変数は、`Environment`型を使用してアクセスできます。アクセサは`TUIST_`プレフィックスを除いたキャメルケースの変数名を使用するため、`TUIST_APP_NAME`は`Environment.appName`として、`TUIST_ENABLE_ANALYTICS`は`Environment.enableAnalytics`として読み取られます。マニフェストがCIで評価されているかどうかを確認するには、`Environment.isCI`ブール値を使用します。次の例では`TUIST_APP_NAME`を読み取ります。:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

変数にアクセスすると、`Environment.Value?`型のインスタンスが返されます。これは以下のいずれかの値を取ります。

| ケース | 説明 |
| --- | --- |
| `.string(String)` | 変数が文字列を表す場合に使用されます。 |

以下のヘルパーメソッドのいずれかを使用して、文字列またはブール型の `Environment` 変数を取得することもできます。これらのメソッドでは、ユーザーが毎回一貫した結果を得られるようにデフォルト値を渡す必要があります。これにより、上記で定義した appName() 関数を定義する必要がなくなります。

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## 追加の環境変数のマニフェストへの転送 {#forwarding-additional-environment-variables-to-manifests}

デフォルトでは、`TUIST_`でプレフィックスが付いた変数、および`CI`と`DEVELOPER_DIR`のみが、`Project.swift`, `Workspace.swift`, 、`Package.swift`、およびプロジェクト記述ヘルパーを評価するサブプロセスに転送されます。これにより、生成が決定論的となり、無関係なシェル変数やCI変数によるマニフェストキャッシュの無効化が防止されます。

マニフェストが自分で制御できない変数（たとえば、すでに`OPENSWIFTUI_LIBRARY_TYPE`を読み取っているサードパーティの`Package.swift`）を読み取る必要がある場合は、生成オプションの`manifestEnvironment`を介して`Tuist.swift`でそれらを宣言します。各エントリはリテラル名、またはプレフィックスマッチング用の`*`で終わる名前のいずれかです。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            manifestEnvironment: [
                "OPENSWIFTUI_*",
                "MY_VAR",
            ]
        )
    )
)
```

リストされた変数はマニフェストキャッシュのハッシュに参加するため、その値の変更は期待通りにキャッシュを無効化します。リストされていない変数はマニフェスト評価から隠されたままになります。
