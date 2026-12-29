defmodule Tuist.Repo.Migrations.MoveXcode273BetaRunnerProfilesToRc do
  @moduledoc false
  use Ecto.Migration

  # Xcode 27.3 RC replaces the 27.3 beta channel in bundle-pre. Both run on
  # bundle-pre's pools, whose names carry the bundle rather than the Xcode, so
  # queued jobs keep their fleet and only the profiles move.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(profile_statement())
  end

  # Also used by the post-rollout reconciliation, after old replicas stop
  # saving beta profiles.
  def profile_statement do
    """
    UPDATE runner_profiles
       SET xcode_version = '27.3-rc', updated_at = NOW()
     WHERE platform = 'macos' AND xcode_version = '27.3-beta'
    """
  end

  # The rollback chart must already offer the RC; never restore a retired channel.
  def down, do: :ok
end
