defmodule Tuist.Repo.Migrations.AddDeclaredLicenseToOnceDependencies do
  use Ecto.Migration

  def change do
    alter table(:once_dependencies) do
      add :declared_license, :map
    end
  end
end
