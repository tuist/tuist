---
{
  "title": "ハッシュ",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuistのハッシュ機能がバイナリキャッシングと選択的テストをどのように支えているかについて。"
}
---
# ハッシュ {#hashing}

次のような機能 <.localized_link href="/guides/features/cache">キャッシング</.localized_link> や選択的テストの実行には、ターゲットが変更されたかどうかを判定する方法が必要です。Tuistは依存関係グラフ内の各ターゲットのハッシュを計算し、ターゲットが変更されたかどうかを判定します。ハッシュは以下の属性に基づいて計算されます。

- ターゲットの属性（名前、プラットフォーム、プロダクトなど）
- ターゲットのファイル
- ターゲットの依存関係のハッシュ

## キャッシュの属性 {#cache-attributes}

さらに、 <.localized_link href="/guides/features/cache">キャッシング</.localized_link>のハッシュを計算する際は、以下の属性もハッシュ化されます。

### Swiftのバージョン {#swift-version}

ターゲットとバイナリ間のSwiftバージョンの不一致によるコンパイルエラーを防ぐため、`/usr/bin/xcrun swift --version`コマンドを実行して取得したSwiftのバージョンをハッシュ化します。

> [!NOTE]
> **モジュールスタビリティ**
>
> バイナリキャッシングの以前のバージョンでは、`BUILD_LIBRARY_FOR_DISTRIBUTION`ビルド設定に依存して [モジュールスタビリティ](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) を有効にし、任意のコンパイラバージョンでバイナリを使用できるようにしていました。しかし、モジュールスタビリティをサポートしていないターゲットを含むプロジェクトではコンパイルの問題を引き起こしました。生成されたバイナリはコンパイルに使用されたSwiftバージョンに紐付けられ、そのSwiftバージョンはプロジェクトのコンパイルに使用されたものと一致している必要があります。


### 設定 {#configuration}

キャッシュハッシュの計算時、Tuistは各プロジェクトとターゲットの設定を解決済みのビルド設定にスコープします。それは`--configuration`で指定された名前、それがなければプロジェクトの`defaultConfiguration`、それもなければ最初のデバッグ設定です。Tuistは、その設定の名前、バリアント、ビルド設定、および設定ファイルの内容を、それに適用される共有ベース設定と一緒にハッシュ化します。他の設定を追加、削除、または変更しても、解決済み設定のキャッシュハッシュには影響しません。解決済み設定のみが重要であるため、明示的な`--configuration`で満たされたキャッシュは、フラグを渡さずに同じ設定に解決されるコマンドによって読み取ることができます。

## デバッグ {#debugging}

環境や実行間でキャッシングを使用する際に非決定論的な動作に気づいた場合、それは環境間の違いやハッシュロジックのバグに関連している可能性があります。この問題をデバッグするには、以下の手順に従うことをお勧めします。

1. `tuist hash cache` または `tuist hash selective-testing`（<.localized_link href="/guides/features/cache">Binary Caching</.localized_link>または<.localized_link href="/guides/features/selective-testing">選択的テスト</.localized_link>のハッシュ）を実行してハッシュをコピーし、プロジェクトディレクトリ名を変更した上で再度コマンドを実行します。ハッシュは一致するはずです。
2. ハッシュが一致しない場合、生成されたプロジェクトが環境に依存している可能性が高いです。どちらの場合も`tuist graph --format json`を実行し、グラフを比較します。あるいは、プロジェクトを生成し、`project.pbxproj`ファイルを次のようなdiffツールで比較します。 [Diffchecker](https://www.diffchecker.com).
3. ハッシュが同じでも環境間（例：CIとローカル）で異なる場合は、同じ [設定](#configuration) と [Swiftのバージョン](#swift-version) がすべての場所で使用されていることを確認してください。SwiftのバージョンはXcodeのバージョンに紐付けられているため、Xcodeのバージョンが一致していることを確認してください。

ハッシュが依然として非決定論的である場合は、お知らせいただければデバッグをお手伝いします。


> [!NOTE]
> **より良いデバッグ体験の計画**
>
> デバッグ体験の向上はロードマップに含まれています。違いを理解するためのコンテキストが不足しているprint-hashesコマンドは、ツリー構造を使用してハッシュ間の違いを表示する、よりユーザーフレンドリーなコマンドに置き換えられる予定です。
