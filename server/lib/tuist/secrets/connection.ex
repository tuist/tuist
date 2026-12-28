defmodule Tuist.Secrets.Connection do
  @moduledoc """
  What can receive the secrets of a vault (`Tuist.Secrets.Vault`): the jobs of
  a `feature` that run the code of `project`, or of all the account's projects
  when `everywhere`. The database accepts exactly one of the two.

  It says where the secrets go, never which runs to trust: `Tuist.Secrets`
  decides that with one rule for each feature. `feature` is always
  `remote_builds` today. Another feature adds its own, with what names its
  code, so a vault never reaches one its admins didn't connect.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Projects.Project
  alias Tuist.Secrets.Vault

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "secret_vault_connections" do
    field :feature, :string
    field :everywhere, :boolean, default: false

    belongs_to :vault, Vault, type: UUIDv7
    belongs_to :project, Project

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def features, do: ["remote_builds"]

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:feature, :project_id, :everywhere])
    |> validate_required([:feature])
    |> validate_inclusion(:feature, features())
    |> validate_target()
  end

  # Everything is a choice too, not what leaving the project out means.
  defp validate_target(changeset) do
    if get_field(changeset, :everywhere) == is_nil(get_field(changeset, :project_id)),
      do: changeset,
      else: add_error(changeset, :project, "must be one of the account's projects, or * for all of them")
  end
end
