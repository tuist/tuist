defmodule Tuist.Repo.Migrations.AddOidcPolicyToRunnerBitriseConnections do
  @moduledoc """
  A Bitrise connection can name an OIDC trust policy instead of storing an API
  token, so the token becomes optional.
  """
  use Ecto.Migration

  def change do
    alter table(:runner_bitrise_connections) do
      add :oidc_policy_id, :string
      # Only drops NOT NULL; the type is unchanged.
      # excellent_migrations:safety-assured-for-next-line column_type_changed
      modify :api_token, :binary, null: true, from: {:binary, null: false}
    end
  end
end
