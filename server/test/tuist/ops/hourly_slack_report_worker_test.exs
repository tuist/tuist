defmodule Tuist.Ops.HourlySlackReportWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.User
  alias Tuist.Billing.AirUsageNotification
  alias Tuist.Ops.BillingReview
  alias Tuist.Ops.HourlySlackReportWorker
  alias Tuist.Repo
  alias Tuist.Slack
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  @start ~U[2026-09-10 19:00:00Z]
  @end_at ~U[2026-09-10 20:00:00Z]

  describe "billing verification review" do
    test "token cohorts and signup priority survive detachment without duplicate accounts" do
      users =
        for i <- 1..3 do
          user = AccountsFixtures.user_fixture(email: "signup#{i}@audit.example", created_at: DateTime.add(@start, -20))

          user
          |> token(["account:runners:write"], @start)
          |> Ecto.Changeset.change(created_by_user_id: user.id, creator_kind: "user")
          |> Repo.update!()

          AccountsFixtures.unlink_user(user)
          user
        end

      first = hd(users)
      Repo.insert!(%SignupEvaluation{user_id: first.id, risk_level: "highest", score: 95.0})
      id = first.account.id
      assert [[^id, ["token"], true, 3], _, _] = BillingReview.alerts(@start, @end_at, 20)
    end

    test "a third matching fast token crosses the hour boundary without exposing the pattern" do
      scopes = ["account:sandboxes:write", "account:runners:write"]

      [first, second, third, late, different] =
        for i <- 1..5 do
          AccountsFixtures.user_fixture(email: "member#{i}@private.example", created_at: DateTime.add(@start, -20))
        end

      token(first, scopes, DateTime.add(@start, -3))
      token(second, scopes, DateTime.add(@start, -1))
      token(late, scopes, DateTime.add(@start, 280))
      token(different, ["account:sandboxes:write"], @start)
      Repo.insert!(%SignupEvaluation{user_id: third.id, risk_level: "highest", score: 92.0})
      assert [] == BillingReview.alerts(@start, @end_at, 20)

      token(third, Enum.reverse(scopes), DateTime.add(@start, 2))

      expect(Slack, :send_message, fn [%{text: %{text: text}}], [channel: "#gtm"] ->
        assert text =~ "Manual billing verification review"
        assert text =~ "Priority (elevated/highest Radar) — Account #{third.account.id}:"
        assert text =~ "Account #{first.account.id}: same-domain broad token"
        assert text =~ "Account #{second.account.id}: same-domain broad token"
        refute text =~ "private"
        refute text =~ "sandboxes:write"
        refute text =~ "secret"
        :ok
      end)

      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: @end_at)
      assert [] == BillingReview.alerts(@end_at, DateTime.add(@end_at, 1, :hour), 20)
    end

    test "matching narrow tokens and broad tokens with different domains or names stay quiet" do
      for {domain, name, i} <- [{"a", "one", 1}, {"a", "one", 2}, {"a", "two", 3}, {"b", "one", 4}] do
        user = AccountsFixtures.user_fixture(email: "member#{i}@#{domain}.example", created_at: DateTime.add(@start, -20))
        token(user, ["project:cache:write"], @start, "narrow")
        token(user, ["account:runners:write"], @start, name)
      end

      Mimic.reject(&Slack.send_message/2)
      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: @end_at)
    end

    test "only the first 100% Air notice per metric counts, before 72 hours, irrespective of recipient" do
      user = fresh_user(DateTime.add(@start, -71, :hour))
      other = fresh_user(DateTime.add(@start, -72, :hour))
      notify(user, user, 80, DateTime.add(@start, -10))
      notify(other, other, 100, @start)
      notify(user, user, 100, @start)
      notify(user, other, 100, DateTime.add(@start, 5))
      id = user.account.id
      assert [[^id, ["air"], false, 1]] = BillingReview.alerts(@start, @end_at, 20)
    end

    test "a verified Amp creator needs distinct fresh accounts and only new links repeat" do
      [one, two, three] = for _ <- 1..3, do: fresh_user(DateTime.add(@start, -1, :hour))
      orb(one, @start)
      orb(one, DateTime.add(@start, 1))
      orb(two, DateTime.add(@end_at, -10), @end_at)
      assert [] == BillingReview.alerts(@start, @end_at, 20)

      Repo.insert!(%SignupEvaluation{user_id: two.id, risk_level: "elevated", score: 75.0})
      notify(two, two, 100, @end_at)
      AccountsFixtures.unlink_user(two)
      next = DateTime.add(@end_at, 1, :hour)
      orb(one, next)
      orb(three, next)
      id = two.account.id
      assert [[^id, ["air", "amp"], true, 2]] = BillingReview.alerts(@end_at, next, 1)
      new_id = three.account.id
      assert [[^new_id, ["amp"], false, 1]] = BillingReview.alerts(next, DateTime.add(next, 1, :hour), 20)
    end
  end

  defp fresh_user(time) do
    user = AccountsFixtures.user_fixture(created_at: time)
    user.account |> Ecto.Changeset.change(created_at: DateTime.to_naive(time)) |> Repo.update!()
    user
  end

  defp token(user, scopes, time, name \\ "private-token") do
    Repo.insert!(%AccountToken{
      account_id: user.account.id,
      name: name,
      encrypted_token_hash: "secret-#{name}",
      scopes: scopes,
      inserted_at: time
    })
  end

  defp notify(owner, recipient, threshold, time) do
    Repo.insert!(%AirUsageNotification{
      account_id: owner.account.id,
      user_id: recipient.id,
      threshold: threshold,
      metric: :runner_minutes,
      usage: threshold,
      limit: 100,
      period_start: ~U[2026-09-01 00:00:00Z],
      inserted_at: time
    })
  end

  defp orb(user, time, verified_at \\ nil) do
    [account: user.account, inserted_at: time]
    |> SandboxesFixtures.sandbox_fixture()
    |> Ecto.Changeset.change(amp_creator_user_id: "private-creator", amp_creator_verified_at: verified_at)
    |> Repo.update!()
  end

  describe "perform/1" do
    test "reports a signup without a legacy handle" do
      user = [created_at: @start] |> AccountsFixtures.user_fixture() |> AccountsFixtures.unlink_user()

      expect(Slack, :send_message, fn [%{text: %{text: text}}], _ ->
        assert text =~ "User: user:#{user.id} - #{user.email}"
        :ok
      end)

      assert :ok = perform_job(HourlySlackReportWorker, %{}, inserted_at: @end_at)
    end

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
