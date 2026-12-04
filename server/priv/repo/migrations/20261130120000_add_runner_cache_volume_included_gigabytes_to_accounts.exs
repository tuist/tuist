defmodule Tuist.Repo.Migrations.AddRunnerCacheVolumeIncludedGigabytesToAccounts do
  use Ecto.Migration

  # The cache volume storage included in an account's billing period when its
  # contract grants more than the storage Price's free tier. NULL keeps the
  # default. A nullable column without a default rewrites nothing.
  def change do
    alter table(:accounts) do
      add :runner_cache_volume_included_gigabytes, :integer
    end
  end
end
