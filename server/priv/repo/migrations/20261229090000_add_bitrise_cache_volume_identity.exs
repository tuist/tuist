defmodule Tuist.Repo.Migrations.AddBitriseCacheVolumeIdentity do
  use Ecto.Migration

  def change do
    alter table(:runner_bitrise_builds) do
      add :cache_volume_identity, :map
    end
  end
end
