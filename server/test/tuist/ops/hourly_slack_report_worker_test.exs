defmodule Tuist.Ops.HourlySlackReportWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.User
  alias Tuist.Ops.HourlySlackReportWorker
  alias Tuist.Repo
  alias Tuist.Slack
  alias TuistTestSupport.Fixtures.AccountsFixtures

  describe "perform/1" do
    test "reports the completed UTC hour even when cron insertion is slightly late" do
      user = AccountsFixtures.user_fixture(created_at: ~U[2026-09-10 19:15:00Z])
      organization = AccountsFixtures.organization_fixture(creator: user, created_at: ~U[2026-09-10 19:30:00Z])
      AccountsFixtures.user_fixture(created_at: ~U[2026-09-10 20:00:00Z])

      expected_message = [
        %{
          type: "section",
          text: %{
            type: "plain_text",
            text: """
            The following organizations and users have been created in test:
            2026-09-10 19:00 – 2026-09-10 20:00 UTC
            • Organization: #{organization.account.name}
            • User: #{user.account.name} - #{user.email}
            """
          }
        }
      ]

      expect(Slack, :send_message, fn ^expected_message, [channel: "#gtm"] -> :ok end)

      assert :ok =
               perform_job(HourlySlackReportWorker, %{}, inserted_at: ~U[2026-09-10 20:00:00.652089Z])
    end

    test "shows the multi-account risk of evaluated sign-ups, also after a long email" do
      created_at = ~U[2026-09-10 19:15:00Z]
      long_email = String.duplicate("a", 130) <> "@example.com"
      scored = AccountsFixtures.user_fixture(email: long_email, handle: "long-email", created_at: created_at)
      unscored = AccountsFixtures.user_fixture(created_at: created_at)
      not_evaluated = AccountsFixtures.user_fixture(created_at: created_at)
      Repo.insert!(%SignupEvaluation{user_id: scored.id, risk_level: "highest", score: 87.6})
      Repo.insert!(%SignupEvaluation{user_id: unscored.id})
      refused = AccountsFixtures.user_fixture(created_at: created_at)
      Repo.insert!(%SignupEvaluation{user_id: refused.id, refusal: "signal_type_access_denied"})
      sessionless = AccountsFixtures.user_fixture(created_at: created_at)

      Repo.insert!(%SignupEvaluation{
        user_id: sessionless.id,
        risk_level: "normal",
        score: 20.0,
        session_error: "script_failed"
      })

      expect(Slack, :send_message, fn [%{text: %{text: text}}], [channel: "#gtm"] ->
        lines = String.split(text, "\n")
        assert Enum.any?(lines, &(&1 =~ scored.account.name and &1 =~ "… - Multi-account risk: 88/100 (highest)"))
        assert "• User: #{unscored.account.name} - #{unscored.email} - Multi-account risk: no score" in lines
        assert "• User: #{not_evaluated.account.name} - #{not_evaluated.email}" in lines

        assert "• User: #{refused.account.name} - #{refused.email} - Multi-account risk: refused by Stripe (signal_type_access_denied)" in lines

        assert "• User: #{sessionless.account.name} - #{sessionless.email} - Multi-account risk: 20/100 (normal), no browser session (script failed)" in lines

        :ok
      end)

      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: ~U[2026-09-10 20:00:00Z])
    end

    test "returns ok without sending when the original reporting hour is empty" do
      AccountsFixtures.user_fixture(created_at: ~U[2026-09-10 20:05:00Z])
      Mimic.reject(&Slack.send_message/2)

      assert :ok =
               perform_job(HourlySlackReportWorker, %{},
                 inserted_at: ~U[2026-09-10 19:00:00Z],
                 scheduled_at: ~U[2026-09-10 20:15:00Z],
                 attempt: 12
               )
    end

    test "a delayed retry retains its original accounts and does not overlap the next hour's report" do
      earlier = AccountsFixtures.user_fixture(created_at: ~U[2026-09-10 18:30:00Z])
      newer = AccountsFixtures.user_fixture(created_at: ~U[2026-09-10 20:05:00Z])

      expect(Slack, :send_message, fn [%{text: %{text: text}}], [channel: "#gtm"] ->
        assert text =~ earlier.email
        refute text =~ newer.email
        {:error, "Slack API error: invalid_blocks"}
      end)

      assert {:error, "Slack API error: invalid_blocks"} =
               perform_job(HourlySlackReportWorker, %{}, inserted_at: ~U[2026-09-10 19:00:00.064802Z])

      expect(Slack, :send_message, fn [%{text: %{text: text}}], [channel: "#gtm"] ->
        assert text =~ "2026-09-10 18:00 – 2026-09-10 19:00 UTC"
        assert text =~ earlier.email
        refute text =~ newer.email
        :ok
      end)

      assert :ok =
               perform_job(HourlySlackReportWorker, %{},
                 inserted_at: ~U[2026-09-10 19:00:00.064802Z],
                 scheduled_at: ~U[2026-09-10 20:15:45.380297Z],
                 attempted_at: ~U[2026-09-10 20:15:46Z],
                 attempt: 12
               )

      expect(Slack, :send_message, fn [%{text: %{text: text}}], [channel: "#gtm"] ->
        assert text =~ newer.email
        refute text =~ earlier.email
        :ok
      end)

      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: ~U[2026-09-10 21:00:00.659457Z])
    end

    test "bounds large reports and long account lines below Slack's section limit" do
      organizations = List.duplicate(%Organization{account: %Account{name: String.duplicate("o", 300)}}, 10)

      users =
        List.duplicate(
          %User{
            account: %Account{name: String.duplicate("u", 300)},
            email: "signup@example.com",
            signup_evaluation: %SignupEvaluation{refusal: String.duplicate("r", 64), session_error: "session_failed"}
          },
          10_000
        )

      stub(Accounts, :new_organizations_in_period, fn _, _ -> organizations end)
      stub(Accounts, :new_users_in_period, fn _, _ -> users end)

      expect(Slack, :send_message, fn sections, [channel: "#gtm"] ->
        assert Enum.all?(sections, &(String.length(&1.text.text) <= 3000))
        text = Enum.map_join(sections, & &1.text.text)
        assert length(Regex.scan(~r/^• /m, text)) == 20
        assert text =~ "9990 more accounts not shown."
        assert text =~ "• Organization: "
        assert text =~ "• User: "
        :ok
      end)

      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: ~U[2026-09-10 20:00:00Z])
    end
  end
end
