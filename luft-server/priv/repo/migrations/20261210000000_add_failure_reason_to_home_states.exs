defmodule LuftServer.Repo.Migrations.AddFailureReasonToHomeStates do
  use Ecto.Migration

  def change do
    alter table(:home_states) do
      add :failure_reason, :string
    end
  end
end
