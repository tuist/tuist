defmodule Tuist.GuardianDatabaseAdapter do
  @moduledoc """
  Stores Guardian tokens while allowing the same signed token to be persisted more than once.
  """

  @behaviour Guardian.DB.Adapter

  alias Guardian.DB.EctoAdapter

  require Logger

  @default_schema_name "guardian_tokens"

  # `EctoAdapter` finds a record by the token's `jti` and `aud` alone. Whoever
  # holds a signing key could then put someone else's `sub` or more scopes under
  # the `jti` of a token of their own, so the rest must match what we issued too.
  @impl true
  def one(claims, options) do
    with %{claims: stored} = token <- EctoAdapter.one(claims, options) do
      claims = comparable(claims)
      stored = comparable(stored || %{})

      if claims == stored do
        token
      else
        different = for key <- Map.keys(Map.merge(claims, stored)), claims[key] != stored[key], do: key
        Logger.warning("Refused token #{claims["jti"]}: #{inspect(different)} differ from what was issued")
        nil
      end
    end
  end

  # JOSE decodes a claim's `null` as `:null`, which the record of a refreshed
  # token, made from those claims, holds as the string.
  defp comparable(%{} = claims), do: Map.new(claims, fn {key, value} -> {key, comparable(value)} end)
  defp comparable(claims) when is_list(claims), do: Enum.map(claims, &comparable/1)
  defp comparable(claim) when claim in [nil, :null], do: "null"
  defp comparable(claim), do: claim

  @impl true
  def insert(changeset, options) do
    prefix = Keyword.get(options, :prefix)
    repo = Keyword.fetch!(options, :repo)

    data =
      changeset
      |> Map.fetch!(:data)
      |> Ecto.put_meta(source: Keyword.get(options, :schema_name, @default_schema_name))
      |> Ecto.put_meta(prefix: prefix)

    repo.insert(%{changeset | data: data},
      prefix: prefix,
      on_conflict: :nothing,
      conflict_target: [:jti, :aud]
    )
  end

  @impl true
  defdelegate delete(record, options), to: EctoAdapter

  @impl true
  defdelegate delete_by_sub(subject, options), to: EctoAdapter

  @impl true
  defdelegate purge_expired_tokens(timestamp, options), to: EctoAdapter
end
