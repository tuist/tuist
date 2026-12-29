---
{
  "title": "Rex",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "コーディングエージェントの隣のRexペインで、TuistのMacおよびLinuxサンドボックスと、ライブiOSシミュレータを開きます。"
}
---
# Rex {#rex}

Tuistの<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>を [Rex](https://www.superlogical.com/rex) ターミナルの、コーディングエージェントの隣のペインで開きます。Xcodeを搭載したMac上のシェル、Linux上のシェル、またはタップや入力ができるライブiOSシミュレータです。

## インストール {#install}

Rex、Node.js 22.19以降、および `tuist auth login` でサインインした<.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>が必要です。次に、以下を実行します。

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

インストーラは、`@tuist/rex`パッケージ、Rexの`init.lua`への1行の追加、およびエージェントにその使い方を教えるスキルを追加します。

## ペインを開く {#open}

<.shortcut_key size="small">を押します⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>、次に<.shortcut_key size="small">O</.shortcut_key>を押し、Mac、Linuxマシン、またはシミュレーターを選択します。<.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>、次に<.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key>または<.shortcut_key size="small">S</.shortcut_key>で直接開きます。

シミュレーターペインでは、クリックでタップ、ドラッグでスワイプ、<.shortcut_key size="small">I</.shortcut_key>で入力（<.shortcut_key size="small">Esc</.shortcut_key>で停止）、<.shortcut_key size="small">H</.shortcut_key>でホーム、<.shortcut_key size="small">Q</.shortcut_key>で閉じます。再描画は秒に約4回行われます。

エージェントは、`tuist-rex open mac`および`tuist-rex open sim`を使用して同じペインを開くことができます。.

## 一時停止 {#pausing}

サンドボックスを使用する最後のペインを閉じると、プラグインはそれを一時停止し、ファイルを保持します。次のペインで再開されます。`tuist-rex pause`を実行してすべてを今すぐ一時停止するか、`tuist-rex delete <id>`を実行して1つを削除します。
