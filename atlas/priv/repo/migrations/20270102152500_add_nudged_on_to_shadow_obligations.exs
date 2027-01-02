defmodule Atlas.Repo.Migrations.AddNudgedOnToShadowObligations do
  use Ecto.Migration

  def change do
    alter table(:shadow_obligations) do
      add :nudged_on, :date
    end
  end
end
