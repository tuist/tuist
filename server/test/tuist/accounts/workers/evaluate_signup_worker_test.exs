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

  test "records a sign-up without a Radar session as unscored, without asking Stripe", %{user: user} do
    reject(&Req.post/2)

    assert :ok = perform_job(EvaluateSignupWorker, %{user_id: user.id, radar_session: nil})
    assert %{score: nil, risk_level: nil} = Repo.get!(SignupEvaluation, user.id)
  end

  test "gives up when Stripe refuses, and retries when it is down", %{user: user} do
    args = %{user_id: user.id, radar_session: "rse_123"}
    refused = %Req.Response{status: 403, body: %{"error" => %{"code" => "signal_type_access_denied"}}}

    expect(Req, :post, fn _url, _opts -> {:ok, refused} end)
    assert {:cancel, "Stripe answered 403 signal_type_access_denied"} = perform_job(EvaluateSignupWorker, args)

    expect(Req, :post, fn _url, _opts -> {:ok, %Req.Response{status: 503, body: ""}} end)
    assert {:error, _reason} = perform_job(EvaluateSignupWorker, args)

    refute Repo.get(SignupEvaluation, user.id)
  end
end
