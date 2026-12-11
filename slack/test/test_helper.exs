Mimic.copy(Slack.Captcha)
Mimic.copy(Slack.Invitations)
Mimic.copy(Slack.Notifier)
Mimic.copy(Req)

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Slack.Repo, :manual)
