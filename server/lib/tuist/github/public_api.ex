defmodule Tuist.GitHub.PublicAPI do
  @moduledoc """
  Reads public github.com data. Authentication only raises the rate limit, so
  a missing or rejected credential never fails a read: requests use an
  installation token of the read-only App (`Environment.github_public_read_app/0`),
  else the personal access token, else no credential.
  """

  alias Tuist.Environment
  alias Tuist.GitHub.App

  require Logger

  # Pages wait for the mint, and a failed one only costs rate limit.
  @mint_options [retry: false, pool_timeout: 2_000, receive_timeout: 3_000]

  @doc "`Req.get/2` with the best available credential, repeated without one when GitHub refuses it."
  def get(url, opts) do
    case token() do
      nil ->
        Req.get(url, opts)

      token ->
        authenticated = Keyword.update(opts, :headers, [authorization(token)], &[authorization(token) | &1])

        case Req.get(url, authenticated) do
          {:ok, %{status: status}} when status in [401, 403] ->
            Logger.warning("GitHub refused the public read credential (#{status}); reading without it")
            Req.get(url, opts)

          result ->
            result
        end
    end
  end

  defp authorization(token), do: {"authorization", "Bearer #{token}"}

  defp token do
    case Environment.github_public_read_app() do
      nil -> personal_access_token()
      app -> installation_token(app) || personal_access_token()
    end
  end

  defp installation_token(%{installation_id: installation_id} = app) do
    case App.get_installation_token(installation_id, credentials: app, request_options: @mint_options) do
      {:ok, %{token: token}} ->
        token

      {:error, reason} ->
        Logger.warning("Could not mint a public read token: #{inspect(reason)}")
        nil
    end
  rescue
    # Signing raises on a malformed private key. Log the exception's name only:
    # its message can contain the key.
    error ->
      Logger.error("Could not mint a public read token: #{inspect(error.__struct__)}")
      nil
  end

  defp personal_access_token do
    case Environment.github_token_update_package_releases() do
      token when is_binary(token) and token != "" -> token
      _ -> nil
    end
  end
end
