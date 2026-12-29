defmodule Tuist.Repo.Migrations.AddActorColumnsToTestImpactRuns do
  @moduledoc """
  Who created each impact run, from the request's authentication: a dirty
  run can become a baseline that decides what later runs of the project
  skip, so its origin must be traceable.

  - `auth_subject`: the kind of credential (`user`, `project` or `account`),
    empty for runs created before this.
  - `actor_account_id`: the account of the user the request is attributed to
    (a user session, or an account token a user authorized), 0 otherwise.
  - `auth_token_id`: the account token's id, empty for other credentials.

  Columns with constant defaults are added without rewriting the table.
  """
  use Ecto.Migration

  def change do
    alter table(:test_impact_runs) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :auth_subject, :string, size: 16, null: false, default: ""
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :actor_account_id, :bigint, null: false, default: 0
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :auth_token_id, :string, size: 64, null: false, default: ""
    end
  end
end
