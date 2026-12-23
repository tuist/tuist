defmodule Tuist.Tests.Coverage.Gates.Approver do
  @moduledoc """
  A GitHub account allowed to accept a project's failed coverage check under
  the `selected` approval policy. `github_id` is what authorization compares,
  since a username can change hands; the handle is kept for display.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "coverage_gate_approvers" do
    field :github_handle, :string
    field :github_id, :string

    belongs_to :project, Tuist.Projects.Project, type: :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(approver, attrs) do
    approver
    |> cast(attrs, [:github_handle, :github_id, :project_id])
    |> validate_required([:github_handle, :github_id, :project_id])
    |> foreign_key_constraint(:project_id)
    |> unique_constraint(:github_handle, name: "coverage_gate_approvers_project_id_github_id_index")
  end
end
