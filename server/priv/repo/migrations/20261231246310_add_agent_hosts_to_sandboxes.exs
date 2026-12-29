defmodule Tuist.Repo.Migrations.AddAgentHostsToSandboxes do
  use Ecto.Migration

  # The hosts an agent's sandbox reaches whatever its egress policy
  # (`Tuist.Sandboxes.Egress`). NULL for sandboxes no agent runs in. Staging
  # already has the column: this ran there under earlier version numbers.
  def up do
    alter table(:sandboxes) do
      add_if_not_exists :agent_hosts, {:array, :string}
    end
  end

  def down do
    alter table(:sandboxes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :agent_hosts, {:array, :string}
    end
  end
end
