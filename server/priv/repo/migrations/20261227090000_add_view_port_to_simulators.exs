defmodule Tuist.Repo.Migrations.AddViewPortToSimulators do
  use Ecto.Migration

  # The port simstream serves a simulator's live view on, on its Mac. Unique
  # per Mac, so two simulators sharing one never serve on the same port.
  def change do
    alter table(:simulators) do
      add :view_port, :integer
    end

    create unique_index(:simulators, [:sandbox_id, :view_port], where: "view_port IS NOT NULL")
  end
end
