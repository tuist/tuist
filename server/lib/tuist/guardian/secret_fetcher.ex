defmodule Tuist.Guardian.SecretFetcher do
  @moduledoc """
  Lets `Tuist.Guardian` change its signing key without invalidating the tokens
  it already issued.

  Tokens are signed with the configured `:secret_key`
  (`TUIST_SECRET_KEY_TOKENS`) and carry a `kid` derived from it. A token is
  verified with the key its `kid` names: that key, or the verify-only
  `:previous_secret_key` (`TUIST_SECRET_KEY_TOKENS_PREVIOUS`). A token without
  a `kid` was signed before keys had ids, so with the key that was current
  then: the previous key while one is set, otherwise the current one.

  To rotate without signing anyone out, first set the previous key to the new
  value and deploy, so every pod verifies tokens signed with it. Then swap the
  two and deploy again. This relies on the `kid` that tokens carry since
  November 2026: wait 30 days after upgrading from an older version. Unset the
  previous key once every token signed with it has expired: OAuth refresh tokens
  live 30 days, CLI refresh tokens four weeks.

  Whoever holds a leaked key can sign tokens for anyone. To end that before the
  30 days are over, set `:previous_secret_key_access_until`
  (`TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL`) at the swap, to 24 hours
  after the last server signing with it stops: access tokens live at most that
  long. From then on the previous key verifies
  only refresh tokens, which are worth nothing unless they are exactly as the
  database recorded them, and which `Tuist.Authentication` never accepts as a
  credential.
  """

  @behaviour Guardian.Token.Jwt.SecretFetcher

  use Guardian.Token.Jwt.SecretFetcher

  @impl true
  def fetch_signing_secret(mod, _opts) do
    case mod.config(:secret_key) do
      key when is_binary(key) -> if present?(key), do: {:ok, jwk(key)}, else: {:error, :secret_not_found}
      _ -> {:error, :secret_not_found}
    end
  end

  @impl true
  def fetch_verifying_secret(mod, headers, _opts) do
    keys = Enum.filter([mod.config(:secret_key), mod.config(:previous_secret_key)], &(is_binary(&1) and present?(&1)))

    key =
      case headers do
        %{"kid" => kid} -> Enum.find(keys, &(kid(&1) == kid))
        _ -> List.last(keys)
      end

    if key, do: {:ok, jwk(key)}, else: {:error, :secret_not_found}
  end

  @doc """
  The key id a token signed with `key` carries. A truncated hash, so it names
  the key without revealing it.
  """
  def kid(key), do: :sha256 |> :crypto.hash(key) |> binary_part(0, 12) |> Base.url_encode64(padding: false)

  @doc """
  Whether a verified token may still be used, given the key that signed it.
  """
  def accepted?(mod, token, claims) do
    refresh_token?(claims) or not previous_key?(mod, token) or previous_key_signs_access?(mod)
  end

  @doc "Whether the previous key still verifies tokens other than refresh tokens."
  def previous_key_signs_access?(mod) do
    case mod.config(:previous_secret_key_access_until) do
      nil -> true
      until -> DateTime.before?(Tuist.Time.utc_now(), until)
    end
  end

  @doc """
  Whether the token only buys new tokens. The API's refresh tokens have the
  type `refresh` and OAuth's, which Boruta names, `refresh_token`.
  """
  def refresh_token?(claims), do: claims["typ"] in ["refresh", "refresh_token"]

  defp previous_key?(mod, token) do
    {:ok, verifying} = fetch_verifying_secret(mod, JOSE.JWT.peek_protected(token).fields, [])
    {:ok, signing} = fetch_signing_secret(mod, [])
    verifying != signing
  end

  # A blank key is unset, not a key: a whitespace-only previous key would
  # otherwise verify tokens with a value anyone can guess.
  defp present?(key), do: String.trim(key) != ""

  # Guardian copies a JWK's `kid` into the header of the tokens it signs.
  defp jwk(key), do: key |> JOSE.JWK.from_oct() |> Map.update!(:fields, &Map.put(&1, "kid", kid(key)))
end
