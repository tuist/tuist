defmodule Tuist.MCP.Events.Subscription do
  @moduledoc false

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.User
  alias Tuist.MCP.Events.Catalog
  alias Tuist.Projects.Project
  alias Tuist.Vault.Binary

  @primary_key {:id, :string, autogenerate: false}
  schema "mcp_event_subscriptions" do
    belongs_to :user, User
    belongs_to :account_token, AccountToken, type: Ecto.UUID
    belongs_to :agent_registration, AgentRegistration, type: Ecto.UUID
    field :oauth_client_id, Ecto.UUID
    belongs_to :oauth_grant, Boruta.Ecto.Token, type: Ecto.UUID
    belongs_to :account, Account
    belongs_to :project, Project
    field :automation_id, Ecto.UUID
    field :event_name, :string
    field :protocol, Ecto.Enum, values: [:legacy, :extension], default: :legacy
    field :callback_url, Binary
    field :signing_secret, Binary
    field :refresh_before, :utc_datetime
    field :consecutive_timeouts, :integer, default: 0
    field :first_timeout_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def active_query(name, args, now) do
    query = from s in __MODULE__, where: s.event_name == ^name and s.refresh_before > ^now

    case {Catalog.target(name), args} do
      {{:project, :automation_alert}, %{"project_id" => project_id, "automation_id" => id}} when is_binary(id) ->
        where(query, [s], s.project_id == ^project_id and s.automation_id == ^id)

      {{:project, category}, %{"project_id" => project_id}} when category != :automation_alert ->
        where(query, [s], s.project_id == ^project_id)

      {{:account, _}, %{"account_id" => account_id}} ->
        where(query, [s], s.account_id == ^account_id and is_nil(s.project_id))

      _ ->
        where(query, false)
    end
  end

  def changeset(subscription, attrs) do
    subscription
    |> cast(attrs, [
      :id,
      :user_id,
      :account_token_id,
      :agent_registration_id,
      :oauth_client_id,
      :oauth_grant_id,
      :account_id,
      :project_id,
      :automation_id,
      :event_name,
      :protocol,
      :callback_url,
      :signing_secret,
      :refresh_before
    ])
    |> foreign_key_constraint(:automation_id)
    |> validate_required([
      :id,
      :user_id,
      :account_id,
      :event_name,
      :callback_url,
      :signing_secret,
      :refresh_before
    ])
  end
end
