defmodule Tuist.Repo.Migrations.AddSandboxPrebuildIntervalToProjects do
  use Ecto.Migration

  # How often Tuist runs a new prebuild of the project's connected repository
  # on its own, in hours (6, 24 or 168). NULL: never; only the first prebuild,
  # a changed prebuild script and explicit prebuilds.
  def change do
    alter table(:projects) do
      add :sandbox_prebuild_interval_hours, :integer
    end
  end
end
