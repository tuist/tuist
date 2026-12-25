defmodule Tuist.MCP.Events.SubscriptionAuthorization do
  @moduledoc false

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentAuthCredential
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Authorization.Access
  alias Tuist.Authorization.Checks
  alias Tuist.Automations
  alias Tuist.MCP.Authorization
  alias Tuist.MCP.Events.Catalog
  alias Tuist.MCP.Events.OAuthGrants
  alias Tuist.MCP.Events.Subscription
  alias Tuist.OAuth.Clients
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Pulse
  alias Tuist.Repo

  def authorized_target(conn, name, args) do
    case Catalog.target(name) do
      {:project, :automation_alert} -> authorized_automation(conn, args)
      {:project, category} -> authorized_project(conn, args, category)
      {:account, category} -> authorized_account(conn, args, category)
      nil -> {:error, :unsupported_event}
    end
  end

  defp authorized_automation(conn, %{"automation_id" => id} = args) when is_binary(id) and byte_size(id) == 36 do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, user, credential, target} <- authorized_project(conn, Map.delete(args, "automation_id"), :automation_alert),
         true <- automation_in_project?(id, target.project_id) do
      {:ok, user, credential, Map.put(target, :automation_id, id)}
    else
      :error -> {:error, :invalid_arguments}
      false -> {:error, :unauthorized}
      error -> error
    end
  end

  defp authorized_automation(_conn, _args), do: {:error, :invalid_arguments}

  defp automation_in_project?(id, project_id) do
    is_binary(id) and match?({:ok, %{project_id: ^project_id}}, Automations.get_alert(id))
  end

  defp authorized_project(
         %{assigns: assigns} = conn,
         %{"account_handle" => account_handle, "project_handle" => project_handle} = args,
         category
       )
       when is_binary(account_handle) and is_binary(project_handle) and map_size(args) == 2 do
    with %AuthenticatedAccount{} = subject <- assigns[:current_subject],
         %User{} = user <- assigns[:current_user] || subject.issued_by,
         %Project{} = project <-
           Projects.get_project_by_account_and_project_handles(account_handle, project_handle),
         true <- member?(user, project.account),
         true <- reads?(user, project, category),
         true <- reads?(subject, project, category),
         {:ok, credential} <- credential(conn, user, subject) do
      {:ok, user, credential, %{account_id: project.account_id, project_id: project.id}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp authorized_project(_conn, _args, _category), do: {:error, :invalid_arguments}

  defp authorized_account(%{assigns: assigns} = conn, %{"account_handle" => account_handle} = args, category)
       when is_binary(account_handle) and map_size(args) == 1 do
    with %AuthenticatedAccount{} = subject <- assigns[:current_subject],
         %User{} = user <- assigns[:current_user] || subject.issued_by,
         %Account{} = account <- Accounts.get_account_by_handle(account_handle),
         true <- member?(user, account),
         true <- reads?(user, account, category),
         true <- reads?(subject, account, category),
         {:ok, credential} <- credential(conn, user, subject) do
      {:ok, user, credential, %{account_id: account.id, project_id: nil}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp authorized_account(_conn, _args, _category), do: {:error, :invalid_arguments}

  # Pulse has no token policy, so the user behind the credential decides
  # (`Tuist.Pulse.authorized?/2`). The credential needs the `mcp` scope, and an
  # account token must also belong to the account it subscribes to; other
  # credentials act for their user across that user's accounts.
  defp reads?(%User{} = user, account, :pulse), do: Pulse.authorized?(user, account)

  defp reads?(
         %AuthenticatedAccount{token_id: token_id, account: %Account{id: id}} = subject,
         %Account{id: account_id},
         :pulse
       )
       when not is_nil(token_id), do: id == account_id and mcp_scoped?(subject)

  defp reads?(%AuthenticatedAccount{} = subject, _account, :pulse), do: mcp_scoped?(subject)

  # Automation read policy is user-only. Also enforce the credential's project restrictions.
  defp reads?(%AuthenticatedAccount{} = subject, project, :automation_alert) do
    mcp_scoped?(subject) and Checks.project_access_permitted(subject, project)
  end

  defp reads?(subject, resource, category), do: Authorization.authorize(subject, :read, resource, category)

  defp mcp_scoped?(%AuthenticatedAccount{scopes: scopes}), do: is_list(scopes) and AccountToken.mcp_scope() in scopes

  defp member?(user, %Account{} = account) do
    Access.member?(Access.for(user, Repo.preload(account, :organization)))
  end

  defp member?(user, %Project{} = project) do
    member?(user, project |> Repo.preload(:account) |> Map.fetch!(:account))
  end

  defp credential(_conn, _user, %AuthenticatedAccount{token_id: token_id}) when not is_nil(token_id),
    do: {:ok, %{account_token_id: token_id}}

  defp credential(conn, %User{id: user_id}, %AuthenticatedAccount{
         issued_by: %User{id: user_id},
         agent_registration_id: registration_id
       })
       when is_binary(registration_id) do
    with ["Bearer " <> token] <- Plug.Conn.get_req_header(conn, "authorization"),
         {:ok, %{"agent_registration_id" => ^registration_id, "user_id" => ^user_id, "jti" => jti, "scopes" => scopes}} <-
           Authentication.access_claims(token),
         true <- "mcp" in scopes,
         %AgentRegistration{status: :claimed, claimed_by_user_id: ^user_id} <-
           Repo.get(AgentRegistration, registration_id),
         %AgentAuthCredential{revoked_at: nil, expires_at: expires_at} <-
           Repo.get_by(AgentAuthCredential, agent_registration_id: registration_id, jti: jti),
         true <- DateTime.after?(expires_at, DateTime.utc_now()) do
      {:ok, %{agent_registration_id: registration_id}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp credential(conn, %User{id: user_id}, %AuthenticatedAccount{issued_by: %User{id: user_id}}) do
    with ["Bearer " <> token] <- Plug.Conn.get_req_header(conn, "authorization"),
         {:ok, %{"client_id" => client_id, "user_id" => ^user_id}} <- Authentication.access_claims(token),
         {:ok, _} <- Ecto.UUID.cast(client_id),
         %Boruta.Ecto.Token{} = grant <- OAuthGrants.find_bearer(token, client_id, user_id),
         {:ok, root_id} <- OAuthGrants.root_id(grant) do
      {:ok, %{oauth_client_id: client_id, oauth_grant_id: root_id}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp credential(_conn, _user, _subject), do: {:error, :unauthorized}

  def authorized?(subscription) do
    now = DateTime.utc_now()
    user = Repo.get(User, subscription.user_id)
    {resource, category} = authorization_target(subscription)

    match?(%User{active: true}, user) and not is_nil(resource) and member?(user, resource) and
      DateTime.after?(subscription.refresh_before, now) and
      reads?(user, resource, category) and
      credential_active?(subscription, user, resource, category) and
      (category != :automation_alert or automation_in_project?(subscription.automation_id, resource.id))
  end

  defp authorization_target(%Subscription{event_name: name, account_id: account_id, project_id: project_id}) do
    case Catalog.target(name) do
      {:account, category} when is_nil(project_id) ->
        {Repo.get(Account, account_id), category}

      {:project, category} when not is_nil(project_id) ->
        case Repo.get(Project, project_id) do
          %Project{account_id: ^account_id} = project -> {project, category}
          _ -> {nil, category}
        end

      _ ->
        {nil, :test}
    end
  end

  defp credential_active?(%Subscription{oauth_client_id: client_id, oauth_grant_id: grant_id}, user, resource, category)
       when not is_nil(client_id) and not is_nil(grant_id) do
    case Clients.get_client(client_id) do
      %{refresh_token_ttl: refresh_token_ttl} when is_integer(refresh_token_ttl) ->
        case OAuthGrants.active_scope(grant_id, client_id, user.id, refresh_token_ttl) do
          {:ok, scope} ->
            scopes = String.split(scope, " ", trim: true)

            subject = %AuthenticatedAccount{
              account: Repo.preload(user, :account).account,
              scopes: scopes,
              all_projects: true,
              issued_by: user
            }

            reads?(subject, resource, category)

          :error ->
            false
        end

      _ ->
        false
    end
  end

  defp credential_active?(%Subscription{agent_registration_id: registration_id}, user, resource, category)
       when not is_nil(registration_id) do
    now = DateTime.utc_now()

    case Repo.get(AgentRegistration, registration_id) do
      %AgentRegistration{status: :claimed, claimed_by_user_id: user_id} when user_id == user.id ->
        active_credential? =
          Repo.exists?(
            from credential in AgentAuthCredential,
              where: credential.agent_registration_id == ^registration_id,
              where: is_nil(credential.revoked_at),
              where: credential.expires_at > ^now
          )

        subject = %AuthenticatedAccount{
          account: Repo.preload(user, :account).account,
          scopes: ["mcp"],
          all_projects: true,
          issued_by: user,
          agent_registration_id: registration_id
        }

        active_credential? and reads?(subject, resource, category)

      _ ->
        false
    end
  end

  defp credential_active?(%Subscription{account_token_id: token_id}, user, resource, category)
       when not is_nil(token_id) do
    case Repo.get(AccountToken, token_id) do
      %AccountToken{} = token ->
        token = Repo.preload(token, [:account, :projects])
        user_id = user.id

        subject = %AuthenticatedAccount{
          account: token.account,
          scopes: token.scopes,
          all_projects: token.all_projects,
          project_ids: Enum.map(token.projects, & &1.id),
          token_id: token.id
        }

        "mcp" in token.scopes and
          match?(%User{id: ^user_id}, Accounts.claimed_agent_registration_user(token.id)) and
          not Accounts.account_token_expired?(token) and
          reads?(subject, resource, category)

      _ ->
        false
    end
  end

  defp credential_active?(_subscription, _user, _resource, _category), do: false
end
