defmodule Tuist.Images.Registry do
  @moduledoc """
  Token issuer for the private registry that holds images Tuist builds for
  accounts (`accountImages.registry` in the chart).

  The registry verifies tokens against the signing certificate and holds no
  credentials itself. Each conversion gets a push token for its image's
  repository only, minted here and handed to the build. Runner nodes pull
  with one fleet password that `pull_token/2` trades for pull-only scopes,
  so no credential can write, and nothing outside the fleet can read.
  """

  alias Tuist.Environment

  @issuer "tuist"
  @pull_ttl 300
  @repository ~r/\Aaccounts\/[1-9][0-9]*\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  def host, do: Environment.account_image_registry_host()

  def configured? do
    Enum.all?(
      [host(), Environment.account_image_registry_signing_key(), Environment.account_image_registry_signing_cert()],
      &(is_binary(&1) and &1 != "")
    )
  end

  def repository(account_id, image_id), do: "accounts/#{account_id}/#{image_id}"

  @doc "A push and pull token for one image's repository, valid for `ttl` seconds."
  def push_token(account_id, image_id, ttl) do
    sign([%{"type" => "repository", "name" => repository(account_id, image_id), "actions" => ["pull", "push"]}], ttl)
  end

  @doc "A pull-only token for one image's repository, valid for `ttl` seconds."
  def repository_pull_token(account_id, image_id, ttl) do
    sign([%{"type" => "repository", "name" => repository(account_id, image_id), "actions" => ["pull"]}], ttl)
  end

  @doc """
  Exchanges the fleet pull password (any user but `token`) for a pull-only token over the requested
  `scope` strings (`repository:<name>:<actions>`). Push, delete and catalog
  scopes, and repositories outside `accounts/<account id>/<image id>`, are dropped rather
  than refused, as the registry token protocol expects.
  """
  def exchange("token", token, _scopes), do: verified(token)
  def exchange(_user, password, scopes), do: pull_token(password, scopes)

  defp pull_token(password, scopes) do
    expected = Environment.account_image_registry_pull_password()

    if configured?() and is_binary(expected) and expected != "" and is_binary(password) and
         Plug.Crypto.secure_compare(password, expected) do
      {:ok, sign(Enum.flat_map(scopes, &pull_access/1), @pull_ttl), @pull_ttl}
    else
      :error
    end
  end

  # A build presents its push token as a password (user `token`), since
  # Docker clients such as BuildKit only send basic credentials to the realm.
  # It gets the same token back while it is valid; it never widens.
  defp verified(token) when is_binary(token) do
    with true <- configured?(),
         jwk = JOSE.JWK.to_public(JOSE.JWK.from_pem(Environment.account_image_registry_signing_key())),
         {true, %JOSE.JWT{fields: %{"iss" => @issuer, "aud" => aud, "exp" => exp}}, _} <-
           JOSE.JWT.verify_strict(jwk, ["ES256"], token),
         true <- aud == host(),
         ttl when ttl > 0 <- exp - System.system_time(:second) do
      {:ok, token, ttl}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp verified(_token), do: :error

  defp pull_access(scope) do
    case String.split(scope, ":") do
      ["repository", name, actions] ->
        if Regex.match?(@repository, name) and "pull" in String.split(actions, ","),
          do: [%{"type" => "repository", "name" => name, "actions" => ["pull"]}],
          else: []

      _ ->
        []
    end
  end

  defp sign(access, ttl) do
    now = System.system_time(:second)
    jwk = JOSE.JWK.from_pem(Environment.account_image_registry_signing_key())
    [{:Certificate, der, _}] = :public_key.pem_decode(Environment.account_image_registry_signing_cert())

    claims = %{
      "iss" => @issuer,
      "sub" => "tuist",
      "aud" => host(),
      "iat" => now,
      "nbf" => now - 30,
      "exp" => now + ttl,
      "jti" => Ecto.UUID.generate(),
      "access" => access
    }

    {_, token} =
      jwk
      |> JOSE.JWT.sign(%{"alg" => "ES256", "typ" => "JWT", "x5c" => [Base.encode64(der)]}, claims)
      |> JOSE.JWS.compact()

    token
  end
end
