defmodule Tuist.Accounts.Workers.EvaluateSignupWorker do
  @moduledoc """
  Asks Stripe Radar how likely a sign-up is one person opening another account,
  and records the answer (`Tuist.Accounts.SignupEvaluation`). It runs outside
  the sign-up, which therefore never waits for Stripe or fails with it.

  The evaluation names the user by email instead of a Stripe customer, so that
  a sign-up does not create one: accounts get theirs when they first need billing.

  A browser that gave no Radar session is evaluated by its IP address and user
  agent, Stripe's documented fallback.
  """
  # A Radar session expires shortly after the browser creates it, so a late
  # retry has nothing left to evaluate.
  use Oban.Worker, queue: :default, max_attempts: 3

  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.Repo

  require Logger

  @url "https://api.stripe.com/v2/signals/account_evaluations"
  # The API is in preview, and preview versions are pinned by date.
  @stripe_version "2026-12-16.preview"
  @signal "user_multi_accounting"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id} = args} = job) do
    evaluation = %SignupEvaluation{user_id: user_id, session_error: args["session_error"]}

    case {Repo.get(User, user_id), client_details(args)} do
      {nil, _client_details} -> :ok
      {%User{}, nil} -> record(evaluation)
      {%User{email: email}, client_details} -> evaluate(job, evaluation, email, client_details)
    end
  end

  @impl Oban.Worker
  def backoff(_job), do: 5

  defp client_details(%{"radar_session" => session}) when is_binary(session), do: %{radar_session: session}

  defp client_details(%{"ip" => ip} = args) when is_binary(ip) do
    case args["user_agent"] do
      nil -> %{data: %{ip: ip}}
      user_agent -> %{data: %{ip: ip, user_agent: user_agent}}
    end
  end

  defp client_details(_args), do: nil

  defp evaluate(job, evaluation, email, client_details) do
    response =
      Req.post(@url,
        auth: {:bearer, Environment.stripe_api_key()},
        headers: [{"stripe-version", @stripe_version}],
        json: %{
          account_details: %{data: %{contact_email: email}},
          requested_signals: [@signal],
          account_activity_details: %{
            data: %{
              type: "registration_attempt",
              registration_attempt: %{client_details: client_details}
            }
          }
        },
        retry: false,
        receive_timeout: 10_000
      )

    case response do
      {:ok, %Req.Response{status: 200, body: %{"evaluated_signals" => %{@signal => signal}} = body}} ->
        record(%{
          evaluation
          | stripe_evaluation_id: body["id"],
            risk_level: signal["risk_level"],
            score: score(signal["score"])
        })

      # Such as an account without Radar Pro or an expired session: a retry
      # gets the same answer.
      {:ok, %Req.Response{status: status, body: body}} when status in 400..499 and status != 429 ->
        code = error_code(body)
        Logger.warning("sign-up evaluation refused by Stripe", status: status, error_code: code)
        record(%{evaluation | refusal: String.slice(code || "HTTP #{status}", 0, 64)})
        {:cancel, "Stripe answered #{status} #{code}"}

      {:ok, %Req.Response{status: status}} ->
        unavailable(job, evaluation, "Stripe answered #{status} without a score")

      {:error, exception} ->
        unavailable(job, evaluation, exception)
    end
  end

  # The last attempt leaves a record, or the sign-up would look unevaluated.
  defp unavailable(%Oban.Job{attempt: attempt, max_attempts: max_attempts}, evaluation, reason) do
    if attempt >= max_attempts, do: record(%{evaluation | refusal: "unavailable"})
    {:error, reason}
  end

  defp record(evaluation) do
    Repo.insert!(evaluation, on_conflict: :nothing, conflict_target: :user_id)
    :ok
  end

  # Stripe sends decimals as strings.
  defp score(score) when is_binary(score) do
    case Float.parse(score) do
      {score, _rest} -> score
      :error -> nil
    end
  end

  defp score(score) when is_number(score), do: score / 1
  defp score(_score), do: nil

  defp error_code(%{"error" => %{"code" => code}}), do: code
  defp error_code(_body), do: nil
end
