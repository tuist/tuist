defmodule Tuist.Accounts.Workers.EvaluateSignupWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.Workers.EvaluateSignupWorker
  alias Tuist.Environment

  setup do
    stub(Environment, :stripe_api_key, fn -> "sk_test" end)
    %{user: user_fixture()}
  end

  test "records Stripe's score for the sign-up's email and device", %{user: user} do
    email = user.email

    expect(Req, :post, fn "https://api.stripe.com/v2/signals/account_evaluations", opts ->
      assert opts[:auth] == {:bearer, "sk_test"}
      assert %{account_details: %{data: %{contact_email: ^email}}} = opts[:json]

      assert opts[:json].account_activity_details.data.registration_attempt.client_details == %{
               radar_session: "rse_123"
             }

      {:ok,
       %Req.Response{
         status: 200,
         body: %{
           "id" => "acctevl_123",
           "evaluated_signals" => %{"user_multi_accounting" => %{"score" => "85.5", "risk_level" => "highest"}}
         }
       }}
    end)

    assert :ok = perform_job(EvaluateSignupWorker, %{user_id: user.id, radar_session: "rse_123"})

    assert %{score: 85.5, risk_level: "highest", stripe_evaluation_id: "acctevl_123"} =
             Repo.get!(SignupEvaluation, user.id)
  end

  test "scores the IP address and user agent when the browser gave no Radar session", %{user: user} do
    expect(Req, :post, fn _url, opts ->
      assert opts[:json].account_activity_details.data.registration_attempt.client_details == %{
               data: %{ip: "203.0.113.42", user_agent: "Mozilla/5.0"}
             }

      signal = %{"score" => "20.0", "risk_level" => "normal"}
      body = %{"id" => "acctevl_123", "evaluated_signals" => %{"user_multi_accounting" => signal}}
      {:ok, %Req.Response{status: 200, body: body}}
    end)

    args = %{user_id: user.id, ip: "203.0.113.42", user_agent: "Mozilla/5.0", session_error: "timeout"}
    assert :ok = perform_job(EvaluateSignupWorker, args)
    assert %{score: 20.0, session_error: "timeout", refusal: nil} = Repo.get!(SignupEvaluation, user.id)
  end

  test "records a sign-up with neither a session nor an address, without asking Stripe", %{user: user} do
    reject(&Req.post/2)

    assert :ok = perform_job(EvaluateSignupWorker, %{user_id: user.id, radar_session: nil})
    assert %{score: nil, risk_level: nil} = Repo.get!(SignupEvaluation, user.id)
  end

  test "records that Stripe was unavailable on the last attempt", %{user: user} do
    expect(Req, :post, fn _url, _opts -> {:error, %Req.TransportError{reason: :timeout}} end)
    args = %{user_id: user.id, ip: "203.0.113.42", session_error: "timeout"}

    assert {:error, _reason} = perform_job(EvaluateSignupWorker, args, attempt: 3, max_attempts: 3)
    assert %{refusal: "unavailable", session_error: "timeout"} = Repo.get!(SignupEvaluation, user.id)
  end

  test "retries when Stripe is down, and records its refusal", %{user: user} do
    args = %{user_id: user.id, radar_session: "rse_123"}
    refused = %Req.Response{status: 403, body: %{"error" => %{"code" => "signal_type_access_denied"}}}

    expect(Req, :post, fn _url, _opts -> {:ok, %Req.Response{status: 503, body: ""}} end)
    assert {:error, _reason} = perform_job(EvaluateSignupWorker, args)
    refute Repo.get(SignupEvaluation, user.id)

    expect(Req, :post, fn _url, _opts -> {:ok, refused} end)
    assert {:cancel, "Stripe answered 403 signal_type_access_denied"} = perform_job(EvaluateSignupWorker, args)
    assert %{score: nil, refusal: "signal_type_access_denied"} = Repo.get!(SignupEvaluation, user.id)
  end
end
