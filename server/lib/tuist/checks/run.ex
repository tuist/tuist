defmodule Tuist.Checks.Run do
  @moduledoc """
  What one event of an account's repository started: the plan Struo made of it and the jobs
  of the triggers it matched (`Tuist.Checks`).

  `revision` is the commit under test and `definition_revision` the one the
  triggers are read from. A `trusted` run tests a push GitHub reported to the
  repository's default branch, the only kind whose jobs write the shared cache
  and receive the account's secrets (`Tuist.Secrets`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Checks.Job

  @events ~w(vcs.ref_changed vcs.change_proposed schedule manual)
  @unfinished ~w(planning running)
  @statuses @unfinished ++ ~w(passed failed cancelled skipped)
  @repository ~r"\A(?!\.{1,2}/)[A-Za-z0-9_.-]+/(?!\.{1,2}\z)[A-Za-z0-9_.-]+\z"
  @sha ~r/\A[0-9a-f]{40}\z/

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "check_runs" do
    field :repository, :string
    field :public_repository, :boolean, default: false
    # GitHub's ID of it, which outlives a rename and is never used again.
    field :github_repository_id, :integer
    field :idempotency_key, :string
    field :event, :string
    field :ref, :string
    field :revision, :string
    field :base, :string
    field :definition_revision, :string
    field :pull_request_number, :integer
    field :trusted, :boolean, default: false
    field :status, :string, default: "planning"
    field :error, :string
    field :plan, :map
    field :plan_workflow_job_id, :integer
    field :github_check_run_id, :integer
    field :finished_at, :utc_datetime
    field :created_by_token_id, Ecto.UUID

    belongs_to :account, Account, type: :integer
    belongs_to :created_by_user, User, type: :integer
    has_many :jobs, Job, preload_order: [asc: :position]

    timestamps(type: :utc_datetime)
  end

  def events, do: @events
  def repository_format, do: @repository
  def statuses, do: @statuses
  def unfinished_statuses, do: @unfinished
  def finished?(%__MODULE__{status: status}), do: status not in @unfinished

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :id,
      :account_id,
      :repository,
      :idempotency_key,
      :event,
      :ref,
      :revision,
      :base,
      :definition_revision,
      :pull_request_number,
      :trusted,
      :created_by_token_id,
      :created_by_user_id
    ])
    |> validate_required([:account_id, :repository, :idempotency_key, :event, :ref, :revision, :definition_revision])
    |> validate_format(:repository, @repository, message: "must be an owner/name")
    |> validate_length(:repository, max: 255)
    |> validate_inclusion(:event, @events)
    |> validate_format(:ref, ~r"\Arefs/(heads|tags)/[^\s\x00-\x1f\x7f~^:?*\[\\]+\z",
      message: "must be a full ref, such as refs/heads/main"
    )
    |> validate_length(:ref, max: 255)
    |> validate_format(:revision, @sha, message: "must be a full lowercase commit SHA")
    |> validate_format(:base, @sha, message: "must be a full lowercase commit SHA")
    |> validate_format(:definition_revision, @sha, message: "must be a full lowercase commit SHA")
    |> validate_length(:idempotency_key, max: 255)
  end
end
