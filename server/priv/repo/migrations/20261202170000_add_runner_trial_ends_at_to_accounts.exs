defmodule Tuist.Repo.Migrations.AddRunnerTrialEndsAtToAccounts do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :runner_trial_ends_at, :timestamptz
    end
  end
end
