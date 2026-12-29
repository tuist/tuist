defmodule Tuist.Runners.RemoteBuilds.RemoteBuild do
  @moduledoc """
  What a remote build adds to its API runner job: the project, the GitHub
  repository whose CI cache volumes it reads, the uploaded source it checks
  out (a bundle of the commit, when `source_bundle`) and the working-tree
  patch it applies, and the Preview its app became.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Projects.Project

  @primary_key {:workflow_job_id, :integer, autogenerate: false}
  schema "runner_remote_builds" do
    # `build` or `test` (xcodebuild), or `gradle`.
    field :action, :string
    # The scheme, or a Gradle build's command line.
    field :scheme, :string
    field :repository_id, :integer
    field :source_id, Ecto.UUID
    field :source_bundle, :boolean, default: false
    # The short-lived account token the job's last claim received, which
    # uploads its Preview (`RemoteBuilds.preview_upload/1`).
    field :token_id, Ecto.UUID
    field :preview_id, Ecto.UUID
    # Who queued it: the user, and the account token when one authenticated
    # the request. The token's ID outlives the token.
    field :created_by_token_id, Ecto.UUID
    # Retain the connection's type and ID after the account disconnects it.
    field :created_by_connection, :map
    # Whether whoever queued it may manage the account's build secrets, which
    # only then reach the job (`RemoteBuilds.put_acquisition/2`). A build runs
    # code its creator controls, so its secrets are theirs to read.
    field :receives_secrets, :boolean, default: false

    belongs_to :account, Account
    belongs_to :project, Project
    belongs_to :created_by_user, User

    timestamps(type: :utc_datetime)
  end

  def changeset(remote_build, attrs) do
    remote_build
    |> cast(attrs, [
      :workflow_job_id,
      :account_id,
      :project_id,
      :action,
      :scheme,
      :repository_id,
      :source_id,
      :source_bundle,
      :created_by_user_id,
      :created_by_token_id,
      :created_by_connection,
      :receives_secrets
    ])
    |> validate_required([:workflow_job_id, :account_id, :project_id, :action, :scheme])
    |> validate_inclusion(:action, ["build", "test", "gradle"])
  end
end
