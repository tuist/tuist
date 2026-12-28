defmodule Tuist.OIDC do
  @moduledoc """
  OIDC token validation for CI and workload identity providers.

  Supported providers:
  - GitHub Actions
  - CircleCI
  - Amp orbs, through account-connected Amp workspaces
  - Claude Code cloud sessions, through account-connected Claude Code
    environments (session tokens, `sk-ant-cc-<JWT>`)
  - Devin sessions Tuist runs through an account's Devin integration
    (`Tuist.Sandboxes.DevinIntegrations.session_account/2`), with the token
    Devin's `devin-oidc token --audience tuist` exchanges for them
  - Commands in member sandboxes, through the identity token Tuist minted
    for each (`Tuist.Sandboxes.CommandCredentials`)
  - Configured workload identity providers, including Bitrise: its
    repository claims come from the app's settings, which any app admin can
    point at any repository, so an account trusts its own Bitrise workspace
    or app through a trust policy instead. Until 2027-01-01, a Bitrise token
    exchanged without an account handle still maps to the GitHub repository
    it names when that repository's projects belong to an account in
    `legacy_bitrise_account_ids/0`, so those customers' builds keep working
    while they move over
  """

  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.Accounts.User
  alias Tuist.KeyValueStore
  alias Tuist.OIDC.Workload
  alias Tuist.ReportActor
  alias Tuist.Sandboxes.CommandCredentials

  @clock_skew_seconds 60
  @jwks_cache_ttl to_timeout(minute: 15)

  @github_actions_issuer "https://token.actions.githubusercontent.com"
  @github_actions_enterprise_issuer_prefix "https://token.actions.githubusercontent.com/"
  @github_actions_jwks_uri "https://token.actions.githubusercontent.com/.well-known/jwks"
  @circleci_issuer_prefix "https://oidc.circleci.com/org/"
  @amp_issuer "https://ampcode.com/api/workload-identity"
  # Not a built-in provider: see the module documentation.
  @bitrise_issuer "https://token.builds.bitrise.io"
  @bitrise_repository_cutoff ~U[2027-01-01 00:00:00Z]
  @audience "tuist"
  # Amp recommends an audience that names the relying service.
  @amp_audience "https://tuist.dev"
  # https://code.claude.com/docs/en/self-hosted-environments-identity
  @claude_code_token_prefix "sk-ant-cc-"
  @claude_code_issuer "ccr"
  @claude_code_jwks_uri "https://api.anthropic.com/v1/code/.well-known/jwks.json"
  # https://docs.devin.ai/product-guides/oidc
  @devin_issuer "https://app.devin.ai"
  @devin_jwks_uri "https://app.devin.ai/.well-known/jwks.json"

  def claims(token, account_handle \\ nil)

  # Anthropic marks the tokens of sessions in self-hosted environments with
  # this prefix; Anthropic-hosted sessions' tokens carry another one and are
  # signed by other keys.
  def claims(@claude_code_token_prefix <> token, _account_handle) when byte_size(token) <= 16_384,
    do: claude_code_claims(token)

  def claims(token, account_handle) when is_binary(token) and byte_size(token) <= 16_384 do
    if CommandCredentials.token?(token),
      do: CommandCredentials.claims(token),
      else: issuer_claims(token, account_handle)
  end

  def claims(_, _), do: {:error, :invalid_token}

  defp issuer_claims(token, account_handle) do
    with {:ok, issuer} <- peek_issuer(token) do
      case provider(issuer) do
        {:ok, :devin} ->
          devin_claims(token)

        {:ok, provider} ->
          builtin_claims(token, issuer, provider)

        error ->
          cond do
            OIDCTrustPolicy.reserved_issuer?(issuer) -> error
            issuer == @bitrise_issuer and account_handle in [nil, ""] -> legacy_bitrise_claims(token, issuer)
            true -> Workload.claims(token, issuer, account_handle)
          end
      end
    end
  end

  # A session token proves a session in one environment, named in `aud` and
  # `ccr:pool_id`; other tokens of self-hosted environments (environment
  # secrets, runner tokens, work orders) share the keys but not the role.
  defp claude_code_claims(token) do
    with {:ok, @claude_code_issuer} <- peek_issuer(token),
         {:ok, claims} <- verify(token, @claude_code_jwks_uri, ["ES256"]),
         %{"ccr:role" => "session_worker", "ccr:pool_id" => "ccpool_" <> _ = environment_id, "exp" => exp} <- claims,
         :ok <- audience_includes(claims, environment_id) do
      {:ok, %{claude_code_environment_id: environment_id, expires_at: exp}}
    else
      {:ok, _issuer} -> {:error, :invalid_token}
      %{} -> {:error, :invalid_token}
      error -> error
    end
  end

  # Devin signs a session's exchanged tokens for the audience it was asked
  # for, naming the session and its organization; the general token a
  # session holds has no audience, so it is refused here.
  defp devin_claims(token) do
    with {:ok, claims} <- verify(token, @devin_jwks_uri),
         :ok <- audience_includes(claims, @audience),
         %{"org_id" => "org-" <> _ = org_id, "devin_id" => "devin-" <> _ = devin_id, "exp" => exp} <- claims do
      {:ok, %{devin_org_id: org_id, devin_session_id: devin_id, expires_at: exp}}
    else
      %{} -> {:error, :invalid_token}
      error -> error
    end
  end

  @doc """
  A Devin token's identity under `account_handle`'s trust policies, for
  Devin sessions Tuist doesn't run, which an account can still trust like any
  workload identity.
  """
  def devin_policy_claims(token, account_handle), do: Workload.claims(token, @devin_issuer, account_handle)

  @doc """
  The verified claims of a GitHub Actions token minted for `audience`.
  Unlike `claims/2`, it accepts no other provider and returns every claim.
  """
  def github_actions_claims(token, audience)
      when is_binary(token) and byte_size(token) <= 16_384 and is_binary(audience) do
    with {:ok, issuer} <- peek_issuer(token),
         {:ok, :github_actions} <- provider(issuer),
         {:ok, claims} <- verify(token, @github_actions_jwks_uri),
         :ok <- audience_includes(claims, audience) do
      {:ok, claims}
    else
      {:ok, _provider} -> {:error, :unsupported_provider}
      {:error, reason, _detail} -> {:error, reason}
      error -> error
    end
  end

  def github_actions_claims(_, _), do: {:error, :invalid_token}

  @doc """
  The identity a coding agent presents to the MCP endpoint with its own token:
  an Amp orb's ID token minted for `audience`, the origin of the MCP URL (what
  `${amp:id-token}` sends), or a Claude Code session token. Returns the same
  identities as `claims/2` for those providers and refuses every other token.
  """
  def agent_claims(@claude_code_token_prefix <> token, _audience) when byte_size(token) <= 16_384,
    do: claude_code_claims(token)

  def agent_claims(token, audience) when is_binary(token) and byte_size(token) <= 16_384 and is_binary(audience) do
    with {:ok, @amp_issuer} <- peek_issuer(token),
         {:ok, claims} <- verify(token, amp_jwks_uri()),
         :ok <- audience_includes(claims, audience),
         %{"token_use" => "exchanged"} <- claims do
      {:ok, amp_identity(claims)}
    else
      {:ok, _issuer} -> {:error, :invalid_token}
      %{} -> {:error, :invalid_token}
      error -> error
    end
  end

  def agent_claims(_, _), do: {:error, :invalid_token}

  @doc """
  Verifies an Amp token against the account's custom trust policies, which
  predate Amp workspace connections and also cover personal threads.
  """
  def amp_policy_claims(token, account_handle), do: Workload.claims(token, @amp_issuer, account_handle)

  @doc """
  The signed creator of an Amp thread, for attribution only, never authorization.

  Amp signs `user_id` and `thread_id` as the thread's creator and orb, so they
  are read directly instead of rebuilding `sub`, whose layers depend on who
  owns the thread's workspace and project and differ for personal projects.

  `:invalid_token` means the token can never prove a creator. A signature
  that fails to verify may instead come from a key Amp rotated in after the
  key set was cached, so it is returned as `:invalid_signature`.
  """
  def amp_creator(token, audience) when is_binary(token) and byte_size(token) <= 16_384 and is_binary(audience) do
    with {:ok, @amp_issuer} <- peek_issuer(token),
         {:ok, claims} <- verify(token, amp_jwks_uri()),
         :ok <- audience_includes(claims, audience),
         %{"token_use" => "exchanged", "user_id" => user_id, "thread_id" => thread_id} <- claims,
         true <- is_binary(user_id) and Regex.match?(~r/\Auser_[A-Za-z0-9_-]{1,120}\z/, user_id),
         {:ok, thread_uuid} <- amp_thread_uuid(thread_id) do
      name =
        Enum.find(
          [claims["preferred_username"], claims["name"], claims["email"], user_id],
          &ReportActor.valid_identifier?/1
        )

      {:ok,
       %{
         user_id: user_id,
         thread_id: "T-" <> thread_uuid,
         name: name,
         email: amp_creator_email(claims),
         username: if(ReportActor.valid_identifier?(claims["preferred_username"]), do: claims["preferred_username"])
       }}
    else
      {:error, :jwks_fetch_failed, _jwks_uri} -> {:error, :jwks_unavailable}
      {:error, :invalid_signature} -> {:error, :invalid_signature}
      _ -> {:error, :invalid_token}
    end
  rescue
    _ -> {:error, :invalid_token}
  end

  def amp_creator(_, _), do: {:error, :invalid_token}

  defp amp_creator_email(%{"email_verified" => true, "email" => email})
       when is_binary(email) and byte_size(email) in 1..254 do
    if String.valid?(email) and User.email_valid?(email), do: email
  end

  defp amp_creator_email(_), do: nil

  defp amp_thread_uuid("T-" <> uuid), do: Ecto.UUID.cast(uuid)
  defp amp_thread_uuid(_), do: :error

  defp audience_includes(%{"aud" => audience}, audience), do: :ok

  defp audience_includes(%{"aud" => audiences}, audience) when is_list(audiences) do
    if audience in audiences, do: :ok, else: {:error, :invalid_audience}
  end

  defp audience_includes(_claims, _audience), do: {:error, :invalid_audience}

  defp builtin_claims(token, issuer, provider) do
    with {:ok, jwks_uri} <- jwks_uri(provider, issuer),
         {:ok, claims} <- verify(token, jwks_uri),
         :ok <- validate_audience(claims, provider) do
      identity_from_claims(claims, provider)
    end
  end

  # Existing Bitrise builds keep the repository mapping until customers have
  # moved to a trust policy; after the cutoff they must use one.
  defp legacy_bitrise_claims(token, issuer) do
    if DateTime.before?(Tuist.Time.utc_now(), @bitrise_repository_cutoff),
      do: builtin_claims(token, issuer, :bitrise),
      else: {:error, :bitrise_policy_required}
  end

  @doc """
  The accounts that may still receive the legacy Bitrise repository mapping
  before the cutoff: those whose Bitrise builds relied on it when it was
  retired. Configured per deployment, so nobody else gets it.
  """
  def legacy_bitrise_account_ids, do: Tuist.Environment.legacy_bitrise_account_ids()

  defp peek_issuer(token) do
    case JOSE.JWT.peek_payload(token) do
      %JOSE.JWT{fields: %{"iss" => issuer}} when is_binary(issuer) and byte_size(issuer) in 1..512 -> {:ok, issuer}
      _ -> {:error, :invalid_token}
    end
  rescue
    _ -> {:error, :invalid_token}
  end

  defp provider(@github_actions_issuer), do: {:ok, :github_actions}

  # Enterprises that enable `include_enterprise_slug` get tokens scoped to their
  # own issuer, `https://token.actions.githubusercontent.com/<enterprise-slug>`.
  # They are signed by the same keys as the default issuer.
  defp provider(@github_actions_enterprise_issuer_prefix <> slug = issuer) do
    if slug != "" and not String.contains?(slug, "/") do
      {:ok, :github_actions}
    else
      {:error, :unsupported_provider, issuer}
    end
  end

  defp provider(@amp_issuer), do: {:ok, :amp}
  defp provider(@devin_issuer), do: {:ok, :devin}

  defp provider(@circleci_issuer_prefix <> org_id = issuer) do
    if org_id == "" do
      {:error, :unsupported_provider, issuer}
    else
      {:ok, :circleci}
    end
  end

  defp provider(issuer), do: {:error, :unsupported_provider, issuer}

  defp jwks_uri(:github_actions, _issuer), do: {:ok, @github_actions_jwks_uri}

  defp jwks_uri(:bitrise, _issuer), do: {:ok, "#{@bitrise_issuer}/.well-known/jwks"}

  defp jwks_uri(:amp, _issuer), do: {:ok, amp_jwks_uri()}

  defp jwks_uri(:circleci, issuer), do: {:ok, "#{issuer}/.well-known/jwks-pub.json"}

  defp amp_jwks_uri, do: "#{@amp_issuer}/jwks.json"

  # Workspace connections follow Amp's trust guidance and accept only tokens
  # printed by `amp orb id-token`. Other tokens, and personal threads without
  # a workspace, can still match the account's custom trust policies.
  defp identity_from_claims(%{"token_use" => "exchanged"} = claims, :amp), do: {:ok, amp_identity(claims)}
  defp identity_from_claims(_claims, :amp), do: {:ok, %{amp_workspace_id: nil, amp_project_id: nil}}

  defp identity_from_claims(claims, :bitrise) do
    with {:ok, repository} <- repository_from_claims(claims, :bitrise) do
      {:ok,
       %{
         repository: repository,
         legacy_bitrise: %{app_slug: claims["app_slug"], workspace_slug: claims["workspace_slug"]}
       }}
    end
  end

  # The workflow file, the branch it ran on and the event that started it, all
  # GitHub's word, so the exchange can grant one workflow more than its
  # repository gets, what the token changes can be traced to its run, and a
  # default branch run can be told from a pull request's.
  defp identity_from_claims(claims, :github_actions) do
    with {:ok, repository} <- repository_from_claims(claims, :github_actions) do
      {:ok,
       %{
         repository: repository,
         repository_id: claims["repository_id"],
         workflow_ref: claims["job_workflow_ref"],
         ref: claims["ref"],
         event_name: claims["event_name"],
         run_id: claims["run_id"]
       }}
    end
  end

  defp identity_from_claims(claims, provider) do
    with {:ok, repository} <- repository_from_claims(claims, provider) do
      {:ok, %{repository: repository}}
    end
  end

  defp repository_from_claims(claims, :github_actions) do
    case claims["repository"] do
      nil -> {:error, :missing_repository_claim}
      repository -> {:ok, repository}
    end
  end

  defp repository_from_claims(claims, :bitrise) do
    owner = claims["repository_owner"]
    slug = claims["repository_slug"]
    repo_url = claims["repository_url"] || ""

    if owner && slug && github_repository_url?(repo_url) do
      {:ok, "#{owner}/#{slug}"}
    else
      {:error, :missing_repository_claim}
    end
  end

  defp repository_from_claims(claims, :circleci) do
    case claims["oidc.circleci.com/vcs-origin"] do
      "github.com/" <> repo -> {:ok, repo}
      _ -> {:error, :missing_repository_claim}
    end
  end

  # Like Amp's trust recipes, the subject must name the same workspace (and
  # project) as the custom claims. A subject without a project segment, as
  # `--subject-scope workspace` mints, proves only the workspace.
  defp amp_identity(claims) do
    workspace_id = amp_uuid(claims["workspace_id"])
    project_id = amp_uuid(claims["project_id"])

    subject = if is_binary(claims["sub"]), do: claims["sub"], else: ""

    case String.split(subject, ":") do
      ["workspace", ^workspace_id, "project", ^project_id | _] ->
        %{amp_workspace_id: workspace_id, amp_project_id: project_id}

      ["workspace", ^workspace_id, "project" | _] ->
        %{amp_workspace_id: nil, amp_project_id: nil}

      ["workspace", ^workspace_id | _] ->
        %{amp_workspace_id: workspace_id, amp_project_id: nil}

      _ ->
        %{amp_workspace_id: nil, amp_project_id: nil}
    end
  end

  defp amp_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp github_repository_url?(url) do
    String.starts_with?(url, "https://github.com/") or
      String.starts_with?(url, "git@github.com:")
  end

  defp verify(token, jwks_uri, algorithms \\ ["RS256"]) do
    with {:ok, kid} <- peek_kid(token),
         {:ok, jwks} <- fetch_jwks(jwks_uri),
         {:ok, claims} <- verify_signature(token, jwks, kid, algorithms),
         :ok <- validate_expiration(claims),
         :ok <- validate_not_before(claims) do
      {:ok, claims}
    end
  end

  defp peek_kid(token) do
    with [header_b64 | _] <- String.split(token, "."),
         {:ok, header_json} <- Base.url_decode64(header_b64, padding: false),
         {:ok, header} <- JSON.decode(header_json) do
      {:ok, header["kid"]}
    else
      _ -> {:error, :invalid_token}
    end
  end

  defp fetch_jwks(jwks_uri) do
    cache_key = ["oidc", "jwks", jwks_uri]

    KeyValueStore.get_or_update(cache_key, [ttl: @jwks_cache_ttl], fn ->
      case Req.get(jwks_uri, connect_options: [timeout: 10_000], redirect: false) do
        {:ok, %{status: 200, body: body}} -> {:ok, body}
        _ -> {:error, :jwks_fetch_failed, jwks_uri}
      end
    end)
  end

  defp verify_signature(token, %{"keys" => keys}, kid, algorithms) do
    with {:ok, key} <- find_key(keys, kid),
         {true, %JOSE.JWT{fields: fields}, _jws} <-
           JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), algorithms, token) do
      {:ok, fields}
    else
      _ -> {:error, :invalid_signature}
    end
  end

  defp verify_signature(_, _, _, _), do: {:error, :invalid_signature}

  defp find_key(keys, nil), do: {:ok, List.first(keys)}

  defp find_key(keys, kid) do
    case Enum.find(keys, &(&1["kid"] == kid)) do
      nil -> {:error, :key_not_found}
      key -> {:ok, key}
    end
  end

  defp validate_expiration(%{"exp" => exp}) when is_integer(exp) do
    if exp > DateTime.to_unix(DateTime.utc_now()) do
      :ok
    else
      {:error, :token_expired}
    end
  end

  defp validate_expiration(_), do: {:error, :token_expired}

  defp validate_not_before(%{"nbf" => nbf}) when is_integer(nbf) do
    if nbf <= DateTime.to_unix(DateTime.utc_now()) + @clock_skew_seconds, do: :ok, else: {:error, :token_not_yet_valid}
  end

  defp validate_not_before(%{"nbf" => _}), do: {:error, :invalid_token}
  defp validate_not_before(_), do: :ok

  defp validate_audience(claims, :amp), do: audience_includes(claims, @amp_audience)

  defp validate_audience(%{"aud" => @audience}, provider) when provider in [:github_actions, :bitrise], do: :ok

  defp validate_audience(%{"aud" => audiences}, provider)
       when is_list(audiences) and provider in [:github_actions, :bitrise] do
    if @audience in audiences do
      :ok
    else
      {:error, :invalid_audience}
    end
  end

  defp validate_audience(_claims, provider) when provider in [:github_actions, :bitrise], do: {:error, :invalid_audience}

  defp validate_audience(_claims, _provider), do: :ok
end
