---
{
  "title": "プロジェクト",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "XcodeプロジェクトをSwiftで記述し、Tuistで一貫して生成します。マージコンフリクトを排除し、依存関係をグラフとしてモデル化し、モジュールキャッシュを活用します。"
}
---
# 生成プロジェクト {#generated-projects}

Tuistの生成プロジェクトは、複雑さとコストを許容範囲内に抑えつつ、これらの課題を克服するための現実的な代替案です。Xcodeプロジェクトを基本要素として扱い、将来のXcodeアップデートに対する耐性を確保すると同時に、Xcodeプロジェクトの生成を活用して、モジュラー化に焦点を当てた宣言的APIをチームに提供します。Tuistはプロジェクト宣言を使用して、モジュラー化の複雑さを簡素化し、さまざまな環境でのビルドやテストなどのワークフローを最適化し、Xcodeプロジェクトの進化を促進し、誰もがアクセスできるようにします。

## 仕組み {#how-does-it-work}

生成プロジェクトを始めるには、次のものを使用してプロジェクトを定義するだけです。 **Tuistのドメイン固有言語（DSL）**. 具体的には、`Workspace.swift`や`Project.swift`といったマニフェストファイルを使用します。Swift Package Managerを使用したことがある方なら、非常に似たアプローチです。

プロジェクトを定義したら、Tuistはそれを管理し操作するためのさまざまなワークフローを提供します。

- **生成:** これは基盤となるワークフローです。Xcodeと互換性のあるXcodeプロジェクトを作成するために使用します。
- **<.localized_link href="/cli/build">ビルド</.localized_link>:** このワークフローはXcodeプロジェクトを生成するだけでなく、`xcodebuild`を使用してコンパイルも行います。
- **<.localized_link href="/cli/test">テスト</.localized_link>:** ビルドワークフローと同様に動作し、Xcodeプロジェクトの生成に加えて、`xcodebuild`を利用してテストを実行します。

## Xcodeプロジェクトの課題 {#challenges-with-xcode-projects}

Xcodeプロジェクトが拡大するにつれて、 **組織は生産性の低下に直面する可能性があります。** これは、信頼性の低いインクリメンタルビルド、問題に直面した開発者によるXcodeのグローバルキャッシュの頻繁なクリア、脆弱なプロジェクト設定など、いくつかの要因によるものです。迅速な機能開発を維持するために、組織は通常、さまざまな戦略を検討します。

一部の組織は、次のようなJavaScriptベースの動的ランタイムを使用してプラットフォームを抽象化することで、コンパイラを回避することを選択します。 [React Native](https://reactnative.dev/)。このアプローチは効果的な場合もありますが、 [プラットフォームのネイティブ機能へのアクセスを複雑にします。](https://shopify.engineering/building-app-clip-react-native)。他の組織は、 **コードベースのモジュラー化**, を選択します。これにより明確な境界が確立され、コードベースが扱いやすくなり、ビルド時間の信頼性が向上します。しかし、Xcodeプロジェクトの形式はモジュラー化用に設計されていないため、少数の人しか理解できない暗黙的な設定や頻繁なコンフリクトが発生します。これによりバスの因子が悪化し、インクリメンタルビルドが改善される可能性はありますが、ビルドが失敗したときに開発者が依然としてXcodeのビルドキャッシュ（派生データなど）を頻繁にクリアすることがあります。これに対処するために、一部の組織は **Xcodeのビルドシステムを放棄し、** などの代替案を採用します。 [Buck](https://buck.build/) や [Bazel](https://bazel.build/)。しかし、これには [高い複雑さとメンテナンスの負担が伴います。](https://bazel.build/migrate/xcode).


## 代替案 {#alternatives}

### Swift Package Manager {#swift-package-manager}

Swift Package Manager（SPM）は主に依存関係に焦点を当てていますが、Tuistは異なるアプローチを提供します。Tuistでは、SPM統合のためのパッケージを定義するだけでなく、プロジェクト、ワークスペース、ターゲット、スキームなど、使い慣れた概念を使用してプロジェクトを形成します。

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) は、協調作業を行うXcodeプロジェクトのコンフリクトを減らし、Xcodeの内部動作のいくつかの複雑さを簡素化するために設計された専用プロジェクトジェネレーターです。ただし、プロジェクトは次のようなシリアライズ可能な形式を使用して定義されます。 [YAML](https://yaml.org/)。Swiftとは異なり、追加のツールを組み込まずに抽象化やチェックをベースに構築することはできません。XcodeGenは検証と最適化のために依存関係を内部表現にマッピングする方法を提供しますが、それでも開発者はXcodeの細かな仕様に直面することになります。このため、XcodeGenは次のような用途に適した基盤となる可能性があります。 [ビルドツール](https://github.com/MobileNativeFoundation/rules_xcodeproj)、Bazelコミュニティで見られるようなアプローチですが、健全かつ生産的な環境の維持を目指す包括的なプロジェクトの発展には最適ではありません。現在XcodeGenを使用している場合は、 [XcodeGenとTuist](https://tuist.dev/compare/xcodegen) では、既存のXcodeGenプロジェクトでどのTuist機能が動作するかを説明しています。Tuistが生成するプロジェクトへ移行するには、 <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">移行ガイド</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) はリモートキャッシュ機能で知られる高度なビルドシステムであり、主にその能力からSwiftコミュニティで人気を集めています。しかし、Xcodeおよびそのビルドシステムの拡張性の限界を考慮すると、Bazelのシステムへの置き換えには多大な労力とメンテナンスが必要です。BazelとXcodeの統合に多額の投資を行っている企業の一覧を見ても明らかなように、このオーバーヘッドに耐えられるのは豊富なリソースを持つごく一部の企業だけです。興味深いことに、コミュニティは [ツール](https://github.com/MobileNativeFoundation/rules_xcodeproj) を利用し、BazelのXcodeGenを使用してXcodeプロジェクトを生成しています。これにより、BazelファイルからXcodeGen YAML、そして最終的にXcodeプロジェクトへと、複雑な変換の連鎖が生じます。このような多層的な間接変換はトラブルシューティングを複雑にし、問題の診断と解決をより困難にします。
