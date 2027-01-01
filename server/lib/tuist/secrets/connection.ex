defmodule Tuist.Secrets.Connection do
  @moduledoc """
  What can receive the secrets of a vault (`Tuist.Secrets.Vault`): the jobs of
  a `feature` that run one target's code. The database accepts only the target
  that belongs to the feature:

  - `remote_builds` names a `project`, or all the account's when `everywhere`.
  - `workflows` names a GitHub repository, since workflows need no project. There is
    no connection for all of them. `github_repository_id` is what counts, and
    `repository` the name it had: another repository can take a name over.

  It says where the secrets go, never which runs to trust: `Tuist.Secrets`
  decides that with one rule for each feature. A vault never reaches a feature
  its admins didn't connect.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Projects.Project
  alias Tuist.Secrets.Vault

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "secret_vault_connections" do
    field :feature, :string
    field :everywhere, :boolean, default: false
    field :github_repository_id, :integer
    field :repository, :string

    belongs_to :vault, Vault, type: UUIDv7
    belongs_to :project, Project

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def features, do: ["remote_builds", "workflows"]

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:feature, :project_id, :everywhere, :github_repository_id, :repository])
    |> validate_required([:feature])
    |> validate_inclusion(:feature, features())
    |> validate_target()
  end

  defp validate_target(%{changes: %{feature: "workflows"}} = changeset),
    do: validate_required(changeset, [:github_repository_id, :repository])

  # Everything is a choice too, not what leaving the project out means.
  defp validate_target(changeset) do
    if get_field(changeset, :everywhere) == is_nil(get_field(changeset, :project_id)),
      do: changeset,
      else: add_error(changeset, :project, "must be one of the account's projects, or * for all of them")
  end
end
