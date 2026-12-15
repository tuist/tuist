defmodule Tuist.Repo.Migrations.AddTokenDigestToAccountTokens do
  @moduledoc """
  A keyed SHA-256 digest of an account token's secret (`Tuist.Accounts`),
  checked in microseconds instead of the bcrypt hash's hundreds of
  milliseconds. Tokens created before it get theirs the first time their
  bcrypt hash matches. The bcrypt hash stays, so a rollback still verifies
  every token.
  """
  use Ecto.Migration

  def change do
    alter table(:account_tokens) do
      add :token_digest, :binary
    end
  end
end
