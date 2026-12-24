defmodule TuistWeb.IntegrationInstallationController do
  @moduledoc "Organization selection for verified, provider-initiated installations and Entire installs started on entire.com."
  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.EntireTrails
  alias Tuist.GitHub.Installations
  alias Tuist.Origin
  alias Tuist.Origin.Signatures
  alias Tuist.Repo
  alias Tuist.VCS
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.BadRequestError

  @doc """
  Stores verified provider proof for the chooser. `github_account` is the GitHub account that owns
  the installation, as verified by `Tuist.GitHub.InstallationAuthorization`.
  """
  def select(conn, provider, proof, github_account \\ nil) when provider in [:github, :origin, :entire] do
    user = Authentication.current_user(conn)

    conn
    |> put_session(:integration_installation, %{
      provider: provider,
      proof: proof,
      github_account: github_account,
      user_id: user.id,
      issued_at: System.system_time(:second)
    })
    |> redirect(to: ~p"/integrations/installation")
  end

  def show(conn, _params) do
    pending = pending!(conn)
    user = Authentication.current_user(conn)
    accounts = eligible_accounts(user, pending.provider)

    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    # Only an installation on a personal GitHub account connects without asking, and only when the
    # user's own Tuist account is the sole choice and nobody else belongs to it. GitHub organization installations and Origin receipts
    # (which don't say whether the namespace is personal) always ask: a new user's personal account is
    # usually the only choice until they're added to their team's organization.
    case {accounts, pending} do
      {[%{user_id: user_id} = account], %{provider: :github, github_account: %{type: :user}}} when user_id == user.id ->
        if Accounts.organization_shared?(Repo.preload(account, :organization).organization, user),
          do: render_chooser(conn, pending),
          else: complete_installation(conn, pending, user, account)

      _ ->
        render_chooser(conn, pending)
    end
  end

  def create(conn, %{"account_id" => account_id}) when is_binary(account_id) do
    pending = pending!(conn)
    user = Authentication.current_user(conn)

    with {account_id, ""} <- Integer.parse(account_id),
         {:ok, account} <- Accounts.get_account_by_id(account_id) do
      complete_installation(conn, pending, user, account)
    else
      _ -> invalid_request!()
    end
  end

  def create(_conn, _params), do: invalid_request!()

  def delete(conn, _params) do
    conn |> delete_session(:integration_installation) |> redirect(to: ~p"/dashboard")
  end

  @doc """
  The accounts the user can connect an installation to: the organizations they administer and their
  personal account, limited for Entire to accounts with Trail insights enabled. Shared with
  `TuistWeb.IntegrationInstallationAccountsLive`, which refreshes the list when the user's
  organization memberships change.
  """
  def eligible_accounts(user, provider \\ nil) do
    {:ok, account} = Accounts.get_account_by_id(user.account.id)

    user
    |> Accounts.get_user_organization_accounts()
    |> Enum.map(& &1.account)
    |> Enum.concat([account])
    |> Enum.uniq_by(& &1.id)
    |> Enum.filter(
      &(Authorization.authorize(:account_integrations_update, user, &1) == :ok and installable?(&1, provider))
    )
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  defp installable?(account, :entire), do: EntireTrails.enabled?(account)
  defp installable?(_account, _provider), do: true

  defp render_chooser(conn, pending) do
    conn
    |> put_view(html: TuistWeb.IntegrationInstallationHTML)
    |> render(:show,
      head_title: dgettext("dashboard_auth", "Choose an organization · Tuist"),
      provider: provider_name(pending.provider),
      provider_id: pending.provider,
      github_account: Map.get(pending, :github_account)
    )
  end

  # Entire installs continue on entire.com; the start action rechecks authorization and binds the
  # callback to this browser session.
  defp complete_installation(conn, %{provider: :entire}, _user, account) do
    conn
    |> delete_session(:integration_installation)
    |> redirect(to: ~p"/integrations/entire/start?#{%{account_handle: account.name}}")
  end

  defp complete_installation(conn, pending, user, account) do
    with :ok <- Authorization.authorize(:account_integrations_update, user, account),
         {:ok, _installation} <- attach(pending, account) do
      conn
      |> delete_session(:integration_installation)
      |> redirect(to: ~p"/#{account.name}/settings/integrations")
    else
      {:error, :github_host_conflict} ->
        raise BadRequestError,
              dgettext("dashboard", "This account already has a GitHub App registered for a different GitHub host.")

      _ ->
        invalid_request!()
    end
  end

  defp pending!(conn) do
    user = Authentication.current_user(conn)

    case get_session(conn, :integration_installation) do
      %{user_id: user_id, issued_at: issued_at, provider: provider} = pending
      when user_id == user.id and provider in [:github, :origin, :entire] and is_integer(issued_at) ->
        if (System.system_time(:second) - issued_at) in -60..600, do: pending, else: invalid_request!()

      _ ->
        invalid_request!()
    end
  end

  defp attach(%{provider: :origin, proof: receipt}, account) do
    with {:ok, claims} <- Signatures.verify_receipt(receipt, nil) do
      Origin.attach_installation(account, claims)
    end
  end

  defp attach(%{provider: :github, proof: installation_id}, account) do
    Installations.attach(account, VCS.default_client_url(), installation_id)
  end

  defp provider_name(:github), do: "GitHub"
  defp provider_name(:origin), do: "Cursor Origin"
  defp provider_name(:entire), do: "Entire"

  defp invalid_request! do
    raise BadRequestError, dgettext("dashboard", "Invalid installation request. Please try again.")
  end
end
