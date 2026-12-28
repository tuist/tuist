defmodule Tuist.Repo.Migrations.RecordAmpCreatorVerificationTime do
  use Ecto.Migration

  def change do
    alter table(:sandboxes) do
      add :amp_creator_verified_at, :timestamptz
    end
  end
end
