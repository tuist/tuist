defmodule TuistWeb.Components.AgentEgressPolicy do
  @moduledoc """
  The egress policy picker of the agent integrations in Settings →
  Integrations: which of the account's policies an integration's new Linux
  sandboxes get (`Tuist.Sandboxes.EgressPolicies.agent_attrs/2`). Policies
  themselves are edited in Sandboxes → Network. Hidden while the account has
  none.
  """
  use TuistWeb, :html
  use Noora

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.EgressPolicies

  def policies(account), do: EgressPolicies.list(account.id)

  @doc "The policy ID a picker event carries, nil for the account's default."
  def policy_id(policy) when policy in [nil, "", "default"], do: nil
  def policy_id(policy), do: policy

  @doc "Points agent environment `id` at `policy`. Returns `:ok` or `{:error, message}`."
  def select(account, id, policy) do
    with {id, ""} <- Integer.parse(to_string(id)),
         {:ok, environment} <- Sandboxes.get_agent_environment(account, id),
         {:ok, _environment} <-
           Sandboxes.update_agent_environment(environment, %{egress_policy_id: policy_id(policy)}) do
      :ok
    else
      _ -> {:error, error_message()}
    end
  end

  def error_message, do: dgettext("dashboard_integrations", "Could not change the network policy. Try again.")

  attr :id, :string, required: true
  attr :selected, :string, required: true, doc: "The chosen policy's ID, nil for the account's default"
  attr :policies, :list, required: true
  attr :target, :any, required: true
  attr :environment_id, :integer, default: nil

  def policy_dropdown(assigns) do
    ~H"""
    <.dropdown
      :if={@policies != []}
      id={@id}
      size="medium"
      label={selected_label(@selected, @policies)}
      aria-label={dgettext("dashboard_integrations", "Network policy")}
    >
      <.menu_item
        value="default"
        label={default_label(@policies)}
        on_click="select_egress_policy"
        phx-target={@target}
        phx-value-id={@environment_id}
        phx-value-policy="default"
        selected={is_nil(@selected)}
      />
      <.menu_item
        :for={policy <- @policies}
        value={policy.id}
        label={policy.name}
        on_click="select_egress_policy"
        phx-target={@target}
        phx-value-id={@environment_id}
        phx-value-policy={policy.id}
        selected={@selected == policy.id}
      />
    </.dropdown>
    """
  end

  defp selected_label(selected, policies) do
    case Enum.find(policies, &(&1.id == selected)) do
      nil -> default_label(policies)
      policy -> policy.name
    end
  end

  # Says what the default means today, so nobody takes it for a restriction
  # the account doesn't have.
  defp default_label(policies) do
    case Enum.find(policies, & &1.default) do
      nil -> dgettext("dashboard_integrations", "Account default (open internet)")
      policy -> dgettext("dashboard_integrations", "Account default (%{policy})", policy: policy.name)
    end
  end
end
