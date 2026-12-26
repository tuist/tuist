---
{
  "title": "リリースカレンダー",
  "titleTemplate": ":title | セルフホスティング | Server | Guides | Tuist",
  "description": "TuistサーバーおよびKuraの最新バージョン、最近のリリース履歴、今後の安定版リリース予定。"
}
---

# リリースカレンダー {#release-calendar}

TuistサーバーとKuraの現在のバージョン、最近のリリース、および今後のリリースウィンドウを確認できます。チャネルの保証、イメージの固定、バックポートポリシーについては、<.localized_link href="/guides/server/self-host/release/channels">リリースチャネル</.localized_link>を参照してください。.

安定版への昇格は、<.localized_link href="/cli/release/calendar">CLIリリーストレイン</.localized_link>に合わせて、UTC時間毎週月曜日06:00に予定されています。次のリリース候補は、予定された昇格が成功した後にのみ切り出されます。障害が発生すると各コンポーネントの公開が独立して遅延する可能性があり、メンテナーはスケジュール外で公開することもあります。今後のウィンドウはあくまで計画であり、公開が約束されるものではありません。

パッチリリースとバックポートは週次スケジュールではなく、必要に応じて公開されます。以下の履歴には、公開されたリリースとリリースノート、および実際の公開日へのリンクがあります。

<.release_status status={@release_status} components="server,kura" />
