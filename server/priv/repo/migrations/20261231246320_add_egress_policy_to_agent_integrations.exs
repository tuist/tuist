defmodule Tuist.Repo.Migrations.AddEgressPolicyToAgentIntegrations do
  use Ecto.Migration

  @tables [:sandbox_agent_environments, :devin_integrations, :amp_integrations]

  # The egress policy an integration's new Linux sandboxes get instead of the
  # account's default (`Tuist.Sandboxes.EgressPolicies.agent_attrs/2`). NULL
  # is the default, which a deleted policy falls back to. Every existing row
  # is NULL, so there is nothing for validation to scan. Staging already has
  # the columns: this ran there under earlier numbers. Postgres would skip
  # them but still add their foreign keys again, so those are dropped first.
  def up do
    for table <- @tables do
      drop_if_exists constraint(table, "#{table}_egress_policy_id_fkey")

      alter table(table) do
        add_if_not_exists :egress_policy_id,
                          references(:sandbox_egress_policies,
                            type: :uuid,
                            on_delete: :nilify_all,
                            validate: false
                          )
      end
    end
  end

  def down do
    for table <- @tables do
      alter table(table) do
        # excellent_migrations:safety-assured-for-next-line column_removed
        remove_if_exists :egress_policy_id, :uuid
      end
    end
  end
end
