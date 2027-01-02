defmodule Atlas.Repo.Migrations.CreateDomainSecurity do
  use Ecto.Migration

  def change do
    create table(:domain_monitors, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :string, null: false
      add :profile, :string, null: false
      add :selectors, {:array, :string}, null: false, default: []
      add :target, :string
      add :expires, :date
      add :auto_renew, :boolean
      add :trademark, :text
      add :dispute, :text
      add :enabled, :boolean, null: false, default: true
      add :result, :map, null: false, default: %{}
      add :checked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:domain_monitors, [:name])

    create table(:domain_observations, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :domain_id, references(:domain_monitors, type: :uuid), null: false
      add :snapshot, :map, null: false
      add :events, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:domain_observations, [:domain_id, :inserted_at])
  end
end
