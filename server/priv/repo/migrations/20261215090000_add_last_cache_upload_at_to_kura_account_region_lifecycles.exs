defmodule Tuist.Repo.Migrations.AddLastCacheUploadAtToKuraAccountRegionLifecycles do
  use Ecto.Migration

  def change do
    alter table(:kura_account_region_lifecycles) do
      add :last_cache_upload_at, :timestamptz
    end
  end
end
