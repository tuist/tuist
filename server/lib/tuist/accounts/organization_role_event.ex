defmodule Tuist.Accounts.OrganizationRoleEvent do
  @moduledoc """
  Append-only audit entry for an organization role change: a member added
  (`member_added`), their role changed (`member_role_changed`), or their
  membership removed (`member_removed`), with the acting user when there is one
  and the surface it came through.
  """
  use Ecto.Schema

  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "organization_role_events" do
    field :event_type, Ecto.Enum, values: [:member_added, :member_role_changed, :member_removed]

    field :source, Ecto.Enum, values: [:dashboard, :api, :mcp, :scim, :invitation, :sso, :organization_created, :system]

    field :previous_role, :string
    field :role, :string
    field :inserted_at, :utc_datetime_usec, read_after_writes: true

    belongs_to :organization, Organization
    belongs_to :actor_user, User
    belongs_to :member_user, User
  end
end
