defmodule Tuist.Ops.HourlySlackReportWorker do
  @moduledoc """
  Reports new organizations, users and billing review alerts to #gtm for the UTC hour preceding job insertion.
  Retries retain the original window, and large reports include a bounded preview.
  A user whose sign-up Stripe Radar evaluated (`Tuist.Accounts.SignupEvaluation`)
  carries the score, from 0 to 100, that they already have other accounts, or
  that Stripe refused, and why the browser gave no Radar session if it did not.
  """
  use Oban.Worker

  alias Tuist.Accounts
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.User
  alias Tuist.Ops.BillingReview
  alias Tuist.Slack

  @max_accounts 20
  @max_line_length 120
  # Slack rejects a section over 3000 characters, and a line with its risk can
  # take 270.
  @lines_per_section 10

  @impl Oban.Worker
  def perform(%Oban.Job{inserted_at: inserted_at}) do
    # Oban moves scheduled_at on retry; inserted_at keeps the original reporting hour.
    end_at = DateTime.from_unix!(div(DateTime.to_unix(inserted_at), 3600) * 3600)
    start_at = DateTime.add(end_at, -1, :hour)

    organizations_and_users =
      Accounts.new_organizations_in_period(start_at, end_at) ++ Accounts.new_users_in_period(start_at, end_at)

    alerts = BillingReview.alerts(start_at, end_at, @max_accounts)
    window = "#{Calendar.strftime(start_at, "%Y-%m-%d %H:%M")} – #{Calendar.strftime(end_at, "%Y-%m-%d %H:%M")} UTC"

    sections =
      review_sections(alerts, window) ++ signup_sections(organizations_and_users, @max_accounts - length(alerts), window)

    if sections == [] do
      :ok
    else
      Slack.send_message(
        Enum.map(sections, fn text ->
          %{type: "section", text: %{type: "plain_text", text: text <> "\n"}}
        end),
        channel: "#gtm"
      )
    end
  end

  defp review_sections([], _window), do: []

  defp review_sections([[_, _, _, total] | _] = alerts, window) do
    header = "Manual billing verification review in #{Tuist.Environment.env()}:\n#{window}"

    lines =
      for [id, reasons, escalated, _] <- alerts do
        priority = if escalated, do: "Priority (elevated/highest Radar) — ", else: ""
        "• #{priority}Account #{id}: #{Enum.map_join(reasons, "; ", &reason/1)}"
      end

    sections(header, lines, total)
  end

  defp reason("token"), do: "same-domain broad token pattern within 5 min of signup"
  defp reason("amp"), do: "verified Amp creator shared across fresh accounts"
  defp reason("air"), do: "100% of an Air allowance within 72 hours"

  defp signup_sections([], _limit, _window), do: []

  defp signup_sections(accounts, limit, window) do
    header = "The following organizations and users have been created in #{Tuist.Environment.env()}:\n#{window}"
    lines = accounts |> Enum.take(limit) |> Enum.map(&account_line/1)
    sections(header, lines, length(accounts))
  end

  defp sections(header, lines, total) do
    omitted = total - length(lines)
    overflow = if omitted > 0, do: ["… #{omitted} more accounts not shown."], else: []

    case lines |> Enum.chunk_every(@lines_per_section) |> Enum.map(&Enum.join(&1, "\n")) do
      [] -> [header | overflow]
      [first | rest] -> [header <> "\n" <> first | rest ++ overflow]
    end
  end

  defp account_line(account) do
    line =
      case account do
        %Organization{account: account} -> "• Organization: #{account.name}"
        %User{} = user -> "• User: #{Accounts.member_reference(user)} - #{user.email}"
      end

    # The score goes after the cut, so that a long handle or email cannot hide it.
    truncate(line) <> multi_account_risk(account)
  end

  defp truncate(line) do
    if String.length(line) > @max_line_length do
      String.slice(line, 0, @max_line_length - 1) <> "…"
    else
      line
    end
  end

  defp multi_account_risk(%User{signup_evaluation: %SignupEvaluation{} = evaluation}),
    do: " - Multi-account risk: #{outcome(evaluation)}#{missing_session(evaluation)}"

  defp multi_account_risk(_account), do: ""

  defp outcome(%SignupEvaluation{refusal: "unavailable"}), do: "Stripe unavailable"
  defp outcome(%SignupEvaluation{refusal: refusal}) when is_binary(refusal), do: "refused by Stripe (#{refusal})"
  defp outcome(%SignupEvaluation{score: nil}), do: "no score"
  defp outcome(%SignupEvaluation{score: score, risk_level: risk_level}), do: "#{round(score)}/100 (#{risk_level})"

  defp missing_session(%SignupEvaluation{session_error: nil}), do: ""

  defp missing_session(%SignupEvaluation{session_error: error}),
    do: ", no browser session (#{String.replace(error, "_", " ")})"
end
