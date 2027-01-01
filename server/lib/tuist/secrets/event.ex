defmodule Tuist.Secrets.Event do
  @moduledoc """
  An append-only entry of the log of an account's secrets (`Tuist.Secrets`). It
  never holds a value.

  A change (`vault_created`, `vault_deleted`, `connected`, `disconnected`,
  `secret_created`, `value_changed`, `secret_deleted`) names the user or token
  that made it and the `source` it came through. A delivery (`delivered`) and a
  `refused` one name the job, and as the user or token whoever started it. Only
  entries about a secret name one. `project` is `*` when a connection covers all
  of them. A connection to workflows names a `repository` instead.
  """
  use Ecto.Schema

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User

  schema "secret_events" do
    field :vault_id, UUIDv7
    field :vault_name, :string
    field :secret_id, UUIDv7
    field :secret_name, :string
    field :type, :string
    field :source, :string
    field :token_id, Ecto.UUID
    field :token_name, :string
    field :feature, :string
    field :repository, :string
    field :project, :string
    field :workflow_job_id, :integer
    field :commit_sha, :string
    field :inserted_at, :utc_datetime_usec, read_after_writes: true

    belongs_to :account, Account
    belongs_to :user, User
  end

  def types,
    do:
      ~w(vault_created vault_deleted connected disconnected secret_created value_changed secret_deleted delivered refused)
end
