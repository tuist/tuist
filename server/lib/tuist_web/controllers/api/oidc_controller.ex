defmodule TuistWeb.API.OIDCController do
  @moduledoc """
  Controller for OIDC token exchange.

  This controller handles the exchange of CI and workload OIDC tokens for
  short-lived Tuist access tokens. Supports built-in CI providers and account-configured workload identities with account-wide CI access.
  """

  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Authentication
  alias Tuist.Guardian
  alias Tuist.OIDC
  alias Tuist.Projects
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.DevinIntegrations
  alias Tuist.VCS
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.RemoteIp

  require Logger

  plug(
    TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  tags(["OIDC Authentication"])

  @token_ttl_seconds 3600
  # What agent environments an account connected (Amp workspaces, Claude Code
  # environments) get besides CI access.
  @agent_scopes ["ci", "account:sandboxes:write", "account:remote_builds:write"]
  @simulators_probe_workflow_ref "tuist/tuist/.github/workflows/simulators-probe.yml@refs/heads/main"

  operation(:exchange_token,
    summary: "Exchange an OIDC identity token for a Tuist access token.",
    description: """
    Exchange an OIDC token from a built-in CI provider or an account-configured workload identity provider
    for a short-lived Tuist access token.
    """,
    operation_id: "exchangeOIDCToken",
    request_body:
      {"OIDC token exchange request", "application/json",
       %Schema{
         title: "OIDCTokenExchangeRequest",
         type: :object,
         properties: %{
           account_handle: %Schema{
             type: :string,
             minLength: 1,
             maxLength: 255,
             description:
               "Required target Tuist account for custom workload identity providers. A matching account trust policy grants CI access to all current and future projects in that account."
           },
           token: %Schema{
             type: :string,
             description: "The OIDC JWT token from a supported CI or workload identity provider."
           }
         },
         required: [:token]
       }},
    responses: %{
      ok:
        {"Token exchange successful", "application/json",
         %Schema{
           title: "OIDCTokenExchangeResponse",
           type: :object,
           properties: %{
             access_token: %Schema{
               type: :string,
               description: "The Tuist access token to use for API requests."
             },
             expires_in: %Schema{
               type: :integer,
               description: "Token lifetime in seconds."
             }
           },
           required: [:access_token, :expires_in]
         }},
      bad_request: {"Unsupported provider or missing identity claims", "application/json", Error},
      unauthorized: {"Invalid or expired OIDC token", "application/json", Error},
      forbidden: {"No repository-linked projects or ambiguous repository account", "application/json", Error}
    }
  )

  def exchange_token(%{body_params: %{token: token}} = conn, _opts) do
    account_handle = Map.get(conn.body_params, :account_handle)

    with {:ok, claims} <- OIDC.claims(token, account_handle),
         {:ok, account, grant} <- authorized_account(claims, token, account_handle),
         ttl_seconds = token_ttl_seconds(claims),
         {:ok, access_token} <- generate_token(account, grant, ttl_seconds, RemoteIp.origin(conn)) do
      conn
      |> put_status(:ok)
      |> json(%{
        access_token: access_token,
        expires_in: ttl_seconds
      })
    else
      {:error, :invalid_token} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Invalid OIDC token format"})

      {:error, :unsupported_provider, issuer} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message:
            "Unsupported CI provider. Token issuer '#{issuer}' is not supported. Built-in providers: GitHub Actions and CircleCI. Configure other issuers, such as Bitrise, in account Authentication settings and provide account_handle."
        })

      {:error, :missing_repository_claim} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message:
            "OIDC token does not contain required repository information used to verify it with the GitHub project connection."
        })

      {:error, :bitrise_policy_required} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message:
            "Bitrise builds authenticate through a trust policy that names your Bitrise workspace or app, not through the repository connection. Create one in your Tuist account's Authentication settings and set TUIST_OIDC_ACCOUNT to your account handle. See https://tuist.dev/en/docs/guides/server/authentication#bitrise."
        })

      {:error, :oidc_account_required} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message: "Custom OIDC providers require account_handle. Set TUIST_OIDC_ACCOUNT to your Tuist account handle."
        })

      {:error, :token_not_yet_valid} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "OIDC token is not yet valid"})

      {:error, :invalid_signature} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "OIDC token signature verification failed"})

      {:error, :token_expired} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "OIDC token has expired"})

      {:error, :invalid_audience} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "OIDC token audience is not valid for Tuist"})

      {:error, :jwks_fetch_failed, jwks_uri} ->
        conn
        |> put_status(:internal_server_error)
        |> json(%{message: "Failed to fetch JWKS from identity provider: #{jwks_uri}"})

      {:error, :no_projects} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message: "No projects linked to the repository. Connect your project to GitHub in the Tuist dashboard first."
        })

      {:error, :amp_workspace_not_connected} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message:
            "This Amp workspace or project is not connected to a Tuist account. Connect it in your Tuist account's Integrations settings. Amp threads outside a workspace are not supported."
        })

      {:error, :claude_code_environment_not_connected} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message:
            "This Claude Code environment is not connected to a Tuist account. Connect it to a Tuist account with sandboxes to run its sessions on Tuist."
        })

      {:error, :devin_session_not_served} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message:
            "Tuist runs no sandbox for this Devin session. Devin sessions sign in to the Tuist account whose Devin integration runs them, on its tuist-linux or tuist-macos outpost."
        })

      {:error, :sandbox_command_not_running} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "The sandbox command this token was minted for is no longer running."})

      {:error, :ambiguous_amp_workspace, account_handles} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message:
            "This Amp workspace is connected to several Tuist accounts (#{Enum.join(account_handles, ", ")}). Set TUIST_OIDC_ACCOUNT to the account to authenticate as."
        })

      {:error, :ambiguous_repository, repository, account_handles} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message:
            "The repository '#{repository}' is linked to projects in multiple Tuist accounts (#{Enum.join(account_handles, ", ")}). Remove the extra connections in the Tuist dashboard so the repository is linked from a single account."
        })

      {:error, reason} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Token validation failed: #{inspect(reason)}"})
    end
  end

  defp authorized_account(%{amp_workspace_id: workspace_id, amp_project_id: project_id}, token, account_handle) do
    result =
      if workspace_id,
        do: Accounts.amp_workspace_account(workspace_id, project_id, account_handle),
        else: {:error, :amp_workspace_not_connected}

    case result do
      # An Orb of a connected workspace works like a member of the account, so
      # it can also start sandboxes and run commands in them, such as a Mac to
      # build on, and start remote builds, which reach no more than that.
      # Custom Amp trust policies stay CI-only, like other workload policies.
      {:ok, account, connection_id} ->
        {:ok, account,
         %{
           "all_projects" => true,
           "scopes" => @agent_scopes,
           "amp_workspace_connection_id" => connection_id
         }}

      {:error, :amp_workspace_not_connected} = error when is_binary(account_handle) ->
        with {:ok, identity} <- OIDC.amp_policy_claims(token, account_handle),
             {:ok, _account, _grant} = authorized <- authorized_account(identity) do
          authorized
        else
          _ -> error
        end

      error ->
        error
    end
  end

  # A session of a connected Claude Code environment runs on the account's
  # sandboxes, and gets CI access like a build would, for its cache. Like an
  # Amp Orb, it can also start sandboxes and run commands in them, such as a
  # Mac to build on, and start remote builds.
  defp authorized_account(%{claude_code_environment_id: environment_id}, _token, _account_handle) do
    with {:ok, account, id} <- Sandboxes.claude_code_environment_account(environment_id) do
      {:ok, account, %{"all_projects" => true, "scopes" => @agent_scopes, "agent_environment_id" => id}}
    end
  end

  # A Devin session Tuist runs for a connected integration builds with the
  # account's cache and reports its builds and tests, as CI does. Unlike
  # Claude Code sessions, it gets no sandbox access: anyone who can start
  # sessions in the Devin organization reaches it, and Devin runs its
  # session machines itself. A session Tuist doesn't run can still match the
  # account's own Devin trust policies.
  #
  # The grant names its integration, so disconnecting Devin revokes it
  # (`Tuist.Guardian`), and every attempt is logged with the session and
  # organization the token was signed for: the token itself says nothing
  # about which session used it.
  defp authorized_account(%{devin_org_id: org_id, devin_session_id: devin_id}, token, account_handle) do
    log = "Devin OIDC exchange: org_id=#{org_id} devin_id=#{devin_id}"

    case DevinIntegrations.session_account(org_id, devin_id) do
      {:ok, account, integration} ->
        Logger.info("#{log} integration_id=#{integration.id} account_id=#{account.id} outcome=granted")

        {:ok, account,
         %{
           "all_projects" => true,
           "scopes" => ["ci"],
           "devin_integration_id" => integration.id,
           "devin_org_id" => org_id
         }}

      {:error, :devin_session_not_served} = error when is_binary(account_handle) ->
        with {:ok, identity} <- OIDC.devin_policy_claims(token, account_handle),
             {:ok, account, _grant} = authorized <- authorized_account(identity) do
          Logger.info("#{log} account_id=#{account.id} outcome=granted_by_trust_policy")
          authorized
        else
          _ ->
            Logger.info("#{log} account_handle=#{inspect(account_handle)} outcome=denied")
            error
        end

      error ->
        Logger.info("#{log} outcome=denied")
        error
    end
  end

  # A command in a member sandbox exchanges the identity token Tuist minted
  # for it, while it runs, for the grant its starter's cache access allowed.
  defp authorized_account(%{sandbox_command: claims}, _token, _account_handle),
    do: CommandCredentials.account_grant(claims)

  defp authorized_account(identity, _token, _account_handle), do: authorized_account(identity)

  defp authorized_account(%{provider: :oidc} = identity) do
    with {:ok, account} <- Accounts.oidc_account_by_grants(identity) do
      {:ok, account, %{"all_projects" => true}}
    end
  end

  # The retiring Bitrise repository mapping: only allowlisted accounts get
  # it, and every attempt is logged so its use can be reviewed.
  defp authorized_account(%{legacy_bitrise: bitrise} = identity) do
    result = identity |> Map.delete(:legacy_bitrise) |> authorized_account()

    allowed? =
      case result do
        {:ok, account, _grant} -> account.id in OIDC.legacy_bitrise_account_ids()
        _error -> false
      end

    # The slugs and repository come from Bitrise app settings, so they're
    # inspected to keep them on one log line.
    Logger.warning(
      "Legacy Bitrise OIDC exchange: issuer=https://token.builds.bitrise.io " <>
        "app_slug=#{inspect(bitrise.app_slug)} workspace_slug=#{inspect(bitrise.workspace_slug)} " <>
        "repository=#{inspect(identity.repository)} #{legacy_bitrise_account(result)} " <>
        "outcome=#{if allowed?, do: "granted", else: "denied"}"
    )

    if allowed?, do: result, else: {:error, :bitrise_policy_required}
  end

  defp authorized_account(%{repository: repository} = identity) do
    # Built-in providers only prove github.com repositories, so a GitHub
    # Enterprise Server link with the same handle must not match.
    case Projects.projects_by_vcs_repository_full_handle(repository,
           preload: [:account],
           client_url: VCS.default_client_url()
         ) do
      [] ->
        {:error, :no_projects}

      projects ->
        with {:ok, account} <- single_account(projects, identity) do
          grant = %{"project_ids" => Enum.map(projects, & &1.id)}

          {:ok, account,
           grant
           |> Map.merge(simulators_probe_grant(account, identity))
           |> Map.merge(github_run_claim(identity))}
        end
    end
  end

  # The cloud simulators probe creates simulators on Tuist's own account. The
  # scope also reaches inside the account's sandboxes, so only that workflow
  # on main gets it: a repository's other workflows and branches stay CI-only,
  # since anyone who can push a branch runs those. `simulators_probe` keeps
  # its creates out of the time-to-ready target (`Tuist.Sandboxes.Simulators`).
  defp simulators_probe_grant(%{name: "tuist"}, %{
         repository: "tuist/tuist",
         workflow_ref: @simulators_probe_workflow_ref,
         ref: "refs/heads/main"
       }), do: %{"scopes" => ["ci", "account:sandboxes:write"], "simulators_probe" => true}

  defp simulators_probe_grant(_account, _identity), do: %{}

  # The workflow run the token was issued to, as GitHub signed it, so what the
  # token changes can be traced to it.
  defp github_run_claim(%{workflow_ref: _workflow_ref} = identity) do
    run = Map.take(identity, [:repository, :repository_id, :workflow_ref, :ref, :event_name, :run_id])
    %{"github_run" => Map.new(run, fn {key, value} -> {to_string(key), value} end)}
  end

  defp github_run_claim(_identity), do: %{}

  defp legacy_bitrise_account({:ok, account, _grant}), do: "account_id=#{account.id} account=#{account.name}"
  defp legacy_bitrise_account(_error), do: "account_id=none"

  # A token is scoped to one account, and project access requires the
  # token's account to own the project. If the identity maps to projects in
  # several accounts, no single token can serve every project, so
  # refuse the exchange instead of picking an account by row order.
  defp single_account(projects, %{repository: repository}) do
    case projects |> Enum.map(& &1.account) |> Enum.uniq_by(& &1.id) do
      [account] -> {:ok, account}
      accounts -> {:error, :ambiguous_repository, repository, accounts |> Enum.map(& &1.name) |> Enum.sort()}
    end
  end

  # Anthropic does not revoke a session token before its expiry, so nothing
  # derived from one outlives it.
  defp token_ttl_seconds(%{expires_at: expires_at}) when is_integer(expires_at),
    do: max(min(@token_ttl_seconds, expires_at - System.system_time(:second)), 1)

  defp token_ttl_seconds(_claims), do: @token_ttl_seconds

  defp generate_token(account, grant, ttl_seconds, origin) do
    # `preferred_username` names the account, which `tuist auth whoami` prints.
    claims =
      %{"type" => "account", "scopes" => ["ci"], "preferred_username" => account.name}
      |> Map.merge(grant)
      |> Map.merge(Authentication.origin_claims(origin))

    case Guardian.encode_and_sign(account, claims, ttl: {ttl_seconds, :second}) do
      {:ok, token, _full_claims} -> {:ok, token}
      error -> error
    end
  end
end
