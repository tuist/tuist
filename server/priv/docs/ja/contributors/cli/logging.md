---
{
  "title": "ログ",
  "titleTemplate": ":title · CLI · Contributors · Tuist",
  "description": "Tuist CLIでのログの仕組みと、コントリビューター向けのガイドライン。"
}
---
# ログ {#logging}

CLIは [swift-log](https://github.com/apple/swift-log) ロギング用のインターフェースを採用しています。このパッケージはロギングの実装詳細を抽象化することで、CLIがロギングバックエンドに依存しないようにしています。ロガーはタスクローカルを用いて依存関係注入され、次のようにしてどこからでもアクセスできます。

```bash
Logger.current
```

> [!NOTE]
> タスクローカルは、 `Dispatch` またはデタッチタスクを使用する場合、値を伝播させません。そのため、これらを使用する場合は、値を取得して非同期操作に渡す必要があります。


## ログに出力すべき内容 {#what-to-log}

ログはCLIのUIではありません。問題が発生した際に診断するためのツールです。
そのため、提供する情報は多いほど良いです。
新機能を実装する際は、予期しない動作に遭遇した開発者の立場に立ち、どのような情報が役立つかを考えてください。
必ず適切な [ログレベル](https://www.swift.org/documentation/server/guides/libraries/log-levels.html)を使用するようにしてください。そうでなければ、開発者はノイズをフィルタリングできなくなります。
