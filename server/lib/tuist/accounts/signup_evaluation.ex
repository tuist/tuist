defmodule Tuist.Accounts.SignupEvaluation do
  @moduledoc """
  Stripe Radar's estimate, from 0 to 100, that a sign-up is one person opening
  another account (its `user_multi_accounting` signal). `risk_level` is
  Stripe's band for the score: `normal`, `elevated` or `highest`. Both are nil
  when the browser gave no Radar session, such as with Stripe's script blocked.
  Nothing acts on it: it is recorded to learn whether it finds free compute abuse.
  """
  use Ecto.Schema

  @primary_key false
  schema "signup_evaluations" do
    belongs_to :user, Tuist.Accounts.User, primary_key: true
    field :stripe_evaluation_id, :string
    field :risk_level, :string
    field :score, :float

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
