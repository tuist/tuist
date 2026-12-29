defmodule Tuist.Accounts.SignupEvaluation do
  @moduledoc """
  Stripe Radar's estimate, from 0 to 100, that a sign-up is one person opening
  another account (its `user_multi_accounting` signal). `risk_level` is
  Stripe's band for the score: `normal`, `elevated` or `highest`. Both are nil
  when Stripe refused to score the sign-up, and `refusal` is then its error
  code, or `unavailable` when it never answered.

  `session_error` says why the browser gave no Radar session: `script_failed`
  (Stripe's script did not load, such as with an ad blocker), `session_failed`
  (Stripe's script gave an error), `timeout`, or `missing` (no reason came with
  the form). Stripe then scores the IP address and user agent, which tell it less.

  Elevated and highest bands prioritize behavioral alerts for manual billing
  verification review. Radar alone never triggers an alert or restricts access.
  """
  use Ecto.Schema

  @primary_key false
  schema "signup_evaluations" do
    belongs_to :user, Tuist.Accounts.User, primary_key: true
    field :stripe_evaluation_id, :string
    field :risk_level, :string
    field :score, :float
    field :session_error, :string
    field :refusal, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
