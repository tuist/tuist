defmodule Tuist.Tests.Coverage.Gates.Check do
  @moduledoc """
  The `tuist/coverage` check run of a pull request's head commit, and who
  accepted it. `measured_sha` is the commit whose coverage it reports: the
  head itself, or the merge checkout the runs measured.

  `evaluated_at` is when a rule was first decided on the commit, whatever the
  result: the account's activation signal for coverage gates. It stays nil
  while no rule could be, so saving rules, a pipeline that measured nothing
  and a failed request to GitHub don't count.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "coverage_gate_checks" do
    field :head_sha, :string
    field :measured_sha, :string
    field :github_check_run_id, :integer
    field :conclusion, :string
    field :evaluated_at, :utc_datetime
    field :accepted_at, :utc_datetime
    field :accepted_by_handle, :string

    belongs_to :project, Tuist.Projects.Project, type: :integer
    belongs_to :accepted_by_user, Tuist.Accounts.User, type: :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(check, attrs) do
    check
    |> cast(attrs, [
      :project_id,
      :head_sha,
      :measured_sha,
      :github_check_run_id,
      :conclusion,
      :evaluated_at,
      :accepted_at,
      :accepted_by_handle,
      :accepted_by_user_id
    ])
    |> validate_required([:project_id, :head_sha, :measured_sha])
    |> foreign_key_constraint(:project_id)
    |> unique_constraint(:head_sha, name: "coverage_gate_checks_project_id_head_sha_index")
  end
end
