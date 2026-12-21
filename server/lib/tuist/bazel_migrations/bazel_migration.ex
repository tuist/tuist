defmodule Tuist.BazelMigrations.BazelMigration do
  @moduledoc """
  One Zero to Bazel run: a consented migration of one repository at one
  commit, its per-step progress, and the pull request it may open.

  `steps` maps a step key to `%{"state" => ..., "detail" => ..., "at" => ...}`.
  It holds step states, bounded summaries (counts, file names), up to six
  activity labels and the latest illustration under `agent_progress`, never repository contents
  or logs. Agent activity does not certify any check.

  `deliverable` is the one piece of repository content kept: the Bazel build
  files Tuist accepted from the agent (`Tuist.BazelMigrations.Deliverable`),
  encrypted, with their SHA-256. Validation and the pull request both use
  this copy, never the agent's sandbox; it is cleared once the pull request
  is open.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Vault.Binary

  @steps ~w(checkout reference migrate build test parity control cache)
  @statuses ~w(queued running verified failed publishing published)

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "bazel_migrations" do
    field :repository, :string
    field :base_branch, :string
    field :base_sha, :string
    field :project_name, :string
    field :status, :string, default: "queued"
    field :steps, :map, default: %{}
    field :error, :string
    field :deliverable, Binary, redact: true
    field :deliverable_sha256, :string
    field :branch, :string
    field :pr_url, :string
    field :consented_at, :utc_datetime
    field :verified_at, :utc_datetime
    field :approved_at, :utc_datetime
    field :published_at, :utc_datetime

    belongs_to :account, Tuist.Accounts.Account
    belongs_to :user, Tuist.Accounts.User
    belongs_to :project, Tuist.Projects.Project

    timestamps(type: :utc_datetime)
  end

  def steps, do: @steps
  def statuses, do: @statuses

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:repository, :base_branch, :project_name])
    |> validate_required([:repository, :base_branch, :project_name])
    |> validate_format(:repository, ~r/\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/)
    |> validate_format(:base_branch, ~r/\A[A-Za-z0-9._\/-]{1,200}\z/)
    |> validate_format(:project_name, ~r/\A[a-z0-9][a-z0-9-]{0,62}\z/,
      message: "use lowercase letters, numbers and hyphens"
    )
  end
end
