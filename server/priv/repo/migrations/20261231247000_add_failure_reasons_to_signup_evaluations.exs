defmodule Tuist.Repo.Migrations.AddFailureReasonsToSignupEvaluations do
  use Ecto.Migration

  def change do
    alter table(:signup_evaluations) do
      # Why the browser gave no Radar session.
      add :session_error, :string
      # Stripe's error code when it declined to score the sign-up.
      add :refusal, :string
    end
  end
end
