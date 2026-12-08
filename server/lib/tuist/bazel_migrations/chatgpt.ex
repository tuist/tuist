defmodule Tuist.BazelMigrations.ChatGPT do
  @moduledoc """
  Sign in with ChatGPT for Zero to Bazel: the OAuth 2.0 authorization code
  flow with PKCE and OpenID Connect that OpenAI documents for websites
  (developers.openai.com/siwc/website), with the scope that lets the agent
  use the user's ChatGPT plan.

  Only Tuist's own client ID is ever used (`Environment.chatgpt_client_id/0`).
  Without it, `enabled?/0` is false and nobody can start a run.
  The access token is used only for the connected user's own runs, never
  another user's (Sign in with ChatGPT Terms §3.1).
  """
  import Ecto.Query

  alias Tuist.Accounts.User
  alias Tuist.BazelMigrations.ChatGPTConnection
  alias Tuist.Environment
  alias Tuist.Repo

  @issuer "https://auth.openai.com"
  @authorize_url "https://auth.openai.com/api/accounts/authorize"
  @token_url "https://auth.openai.com/api/accounts/oauth/token"
  @jwks_url "https://auth.openai.com/.well-known/jwks.json"
  @resource "https://api.openai.com/v1"
  # The agent gets the token once and runs for up to an hour.
  @refresh_margin_seconds 3900

  def enabled?, do: not is_nil(Environment.chatgpt_client_id())

  @doc """
  A fresh sign-in transaction: `state`, `nonce` and the PKCE verifier stay
  server-side (in the signed session), the challenge goes to OpenAI.
  """
  def transaction do
    verifier = random(64)
    %{state: random(32), nonce: random(32), verifier: verifier, challenge: challenge(verifier)}
  end

  def authorize_url(transaction, redirect_uri) do
    query =
      URI.encode_query(%{
        client_id: Environment.chatgpt_client_id(),
        redirect_uri: redirect_uri,
        response_type: "code",
        scope: Environment.chatgpt_scope(),
        resource: @resource,
        state: transaction.state,
        nonce: transaction.nonce,
        code_challenge: transaction.challenge,
        code_challenge_method: "S256"
      })

    @authorize_url <> "?" <> query
  end

  @doc "Exchanges the code, verifies the ID token and stores the user's connection."
  def complete(%User{} = user, code, transaction, redirect_uri) do
    form =
      maybe_secret(%{
        grant_type: "authorization_code",
        code: code,
        redirect_uri: redirect_uri,
        client_id: Environment.chatgpt_client_id(),
        code_verifier: transaction.verifier
      })

    with {:ok, tokens} <- token_request(form),
         {:ok, claims} <- verify_id_token(tokens["id_token"], transaction.nonce) do
      connect(user, tokens, claims)
    end
  end

  def connection(%User{id: user_id}), do: Repo.get_by(ChatGPTConnection, user_id: user_id)

  # Checks for the row without decrypting its tokens.
  def connected?(%User{id: user_id}),
    do: enabled?() and Repo.exists?(from(c in ChatGPTConnection, where: c.user_id == ^user_id))

  def disconnect(%User{id: user_id}) do
    Repo.delete_all(from(c in ChatGPTConnection, where: c.user_id == ^user_id))
    :ok
  end

  @doc """
  An access token for one of the user's own runs, refreshed unless it lasts
  longer than an agent run. Refreshing locks the connection's row, so two runs
  of the same user never spend the same (rotating) refresh token.
  """
  def access_token(%User{} = user) do
    case connection(user) do
      nil ->
        {:error, :chatgpt_not_connected}

      %ChatGPTConnection{} = connection ->
        if fresh?(connection), do: {:ok, connection.access_token}, else: locked_refresh(user)
    end
  end

  defp fresh?(connection), do: DateTime.diff(connection.expires_at, DateTime.utc_now()) > @refresh_margin_seconds

  defp locked_refresh(%User{id: user_id}) do
    Repo.transaction(
      fn ->
        connection = Repo.one!(from(c in ChatGPTConnection, where: c.user_id == ^user_id, lock: "FOR UPDATE"))

        case if(fresh?(connection), do: {:ok, connection.access_token}, else: refresh(connection)) do
          {:ok, token} -> token
          {:error, reason} -> Repo.rollback(reason)
        end
      end,
      timeout: 30_000
    )
  end

  defp refresh(%ChatGPTConnection{refresh_token: nil}), do: {:error, :chatgpt_reconnect_required}

  defp refresh(%ChatGPTConnection{} = connection) do
    form =
      maybe_secret(%{
        grant_type: "refresh_token",
        refresh_token: connection.refresh_token,
        client_id: Environment.chatgpt_client_id()
      })

    case token_request(form) do
      {:ok, tokens} ->
        connection =
          connection
          |> Ecto.Changeset.change(token_changes(tokens, connection.refresh_token))
          |> Repo.update!()

        {:ok, connection.access_token}

      {:error, :chatgpt_unavailable} ->
        {:error, :chatgpt_unavailable}

      {:error, _} ->
        {:error, :chatgpt_reconnect_required}
    end
  end

  defp connect(user, tokens, claims) do
    attrs =
      Map.merge(token_changes(tokens, nil), %{
        user_id: user.id,
        client_id: Environment.chatgpt_client_id(),
        subject: claims["sub"],
        email: if(claims["email_verified"] == true, do: claims["email"])
      })

    %ChatGPTConnection{}
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert(on_conflict: {:replace_all_except, [:id, :inserted_at]}, conflict_target: :user_id)
  end

  defp token_changes(tokens, previous_refresh_token) do
    %{
      access_token: tokens["access_token"],
      refresh_token: tokens["refresh_token"] || previous_refresh_token,
      scope: tokens["scope"],
      expires_at: DateTime.add(DateTime.utc_now(:second), tokens["expires_in"] || 3600)
    }
  end

  defp maybe_secret(form) do
    case Environment.chatgpt_client_secret() do
      nil -> form
      secret -> Map.put(form, :client_secret, secret)
    end
  end

  defp token_request(form) do
    case Req.post(@token_url, form: form, retry: false, redirect: false, receive_timeout: 15_000) do
      {:ok, %{status: 200, body: %{"access_token" => token} = body}} when is_binary(token) -> {:ok, body}
      {:ok, %{status: status}} when status in 400..499 -> {:error, :chatgpt_token_exchange_failed}
      _ -> {:error, :chatgpt_unavailable}
    end
  end

  # Only RS256 from OpenAI's fixed JWKS; issuer, audience, nonce and expiry are
  # all required.
  defp verify_id_token(token, nonce) when is_binary(token) and byte_size(token) < 65_536 do
    with {:ok, %{"kid" => kid, "alg" => "RS256"}} <- peek_header(token),
         {:ok, %{status: 200, body: %{"keys" => keys}}} <- Req.get(@jwks_url, retry: false, receive_timeout: 5_000),
         [key] <- Enum.filter(keys, &(&1["kid"] == kid and &1["kty"] == "RSA")),
         {true, %JOSE.JWT{fields: claims}, _} <- JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), ["RS256"], token),
         :ok <- validate_claims(claims, nonce) do
      {:ok, claims}
    else
      _ -> {:error, :chatgpt_invalid_id_token}
    end
  end

  defp verify_id_token(_, _), do: {:error, :chatgpt_invalid_id_token}

  defp peek_header(token) do
    {:ok, token |> JOSE.JWT.peek_protected() |> Map.get(:fields)}
  rescue
    _ -> :error
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_claims(claims, nonce) do
    now = System.os_time(:second)
    client_id = Environment.chatgpt_client_id()
    audience = List.wrap(claims["aud"])

    if claims["iss"] == @issuer and client_id in audience and
         (length(audience) == 1 or claims["azp"] == client_id) and
         is_integer(claims["exp"]) and claims["exp"] > now - 5 and
         is_binary(claims["sub"]) and claims["sub"] != "" and
         is_binary(claims["nonce"]) and Plug.Crypto.secure_compare(claims["nonce"], nonce) do
      :ok
    else
      :error
    end
  end

  defp random(bytes), do: bytes |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  defp challenge(verifier), do: :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)
end
