defmodule Tuist.Repo.Migrations.AddWakeAndBackgroundToSandboxes do
  @moduledoc """
  `sandbox_ports.wake`: a request to the exposure resumes its paused or
  archived persistent sandbox instead of being refused.

  `sandbox_commands.background`: a command in a persistent sandbox that keeps
  no residency, so the sandbox sleeps around it and the process resumes with
  the sandbox, such as a server an exposure with `wake` serves.
  """
  use Ecto.Migration

  def change do
    alter table(:sandbox_ports) do
      # A constant default is metadata-only on PostgreSQL 11+: no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :wake, :boolean, null: false, default: false
    end

    alter table(:sandbox_commands) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :background, :boolean, null: false, default: false
    end
  end
end
