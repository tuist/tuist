defmodule Tuist.Repo.Migrations.AddAccountImageBuildMessage do
  use Ecto.Migration

  def change do
    alter table(:account_images) do
      add :build_message, :text
    end
  end
end
