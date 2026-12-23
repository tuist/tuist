defmodule Tuist.Repo.Migrations.CreateSignupEvaluations do
  use Ecto.Migration

  def change do
    # Stripe Radar's estimate that a sign-up is one person opening another
    # account. One row per evaluated user, deleted with the user. A row
    # without a score is a sign-up whose browser gave no Radar session.
    create table(:signup_evaluations, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :stripe_evaluation_id, :string
      add :risk_level, :string
      add :score, :float
      add :inserted_at, :timestamptz, null: false
    end
  end
end
