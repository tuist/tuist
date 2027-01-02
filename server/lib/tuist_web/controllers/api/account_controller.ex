defmodule TuistWeb.API.AccountController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.OAuth.Clients
  alias TuistWeb.API.Schemas.Account, as: AccountSchema
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.ValidationError
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  tags ["Account"]

  operation(:update_account,
    summary: "Update account",
    description: "Updates the given account",
    operation_id: "updateAccount",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ]
    ],
    request_body:
      {"Change account", "application/json",
       %Schema{
         type: :object,
         properties: %{
           handle: %Schema{
             type: :string,
             description: "The new account handle."
           }
         },
         required: []
       }},
    responses: %{
      ok: {"Account successfully updated", "application/json", AccountSchema},
      bad_request: {"Validation errors occurred", "application/json", ValidationError},
      unauthorized: {"You need to be authenticated to update your account.", "application/json", Error},
      forbidden: {"You don't have permission to update this account.", "application/json", Error},
      not_found: {"An account with this handle was not found.", "application/json", Error}
    }
  )

  def update_account(%{path_params: %{"account_handle" => handle}, body_params: params} = conn, _params) do
    current_user = Authentication.current_user(conn)

    with {:ok, account} <- get_account(handle),
         :ok <- authorize_update(current_user, account),
         # The field is called `handle` in the public API, but `name` in our domain.
         {handle, params} = Map.pop(params, :handle),
         params = Map.put(params, :name, handle),
         {:ok, account} <- Accounts.update_account(account, params) do
      conn
      |> put_status(:ok)
      |> json(%{id: account.id, handle: account.name})
    end
  end

  operation(:delete_account,
    summary: "Deletes an account",
    description: "Deletes the account with the given handle.",
    operation_id: "deleteAccount",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account to delete."
      ]
    ],
    responses: %{
      no_content: "The account was deleted",
      not_found: {"The account with the given handle was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def delete_account(%{path_params: %{"account_handle" => handle}} = conn, _params) do
    current_user = Authentication.current_user(conn) || oauth_account_deleter(conn)

    with {:ok, account} <- get_account(handle),
         {:ok, account} <- deletable(account, conn),
         :ok <- authorize_delete(current_user, account, conn),
         :ok <- delete(account, current_user, conn) do
      conn
      |> put_status(:no_content)
      |> json(%{})
    else
      {:error, :not_found, "account"} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Account #{handle} not found."})

      {:error, :organization_has_members} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "Remove the other members of #{handle} before deleting the account."})

      {:error, :dependent_credentials} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "Rotate or revoke the API keys you created in other organizations first."})

      {:error, reason} when reason in [:stale_identity, :forbidden] ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})
    end
  end

  # A person's account is also their username and sign-in, so no other admin of
  # its organization may rename it or delete the person.
  defp authorize_owner(user, %Account{user_id: owner_id}) when not is_nil(owner_id) and owner_id != user.id,
    do: {:error, :forbidden}

  defp authorize_owner(_user, _account), do: :ok

  # Nobody holds a permission on the account of a person who deleted their
  # organization, and it is still their username.
  defp authorize_update(%User{id: id}, %Account{user_id: id, organization_deleted_at: %DateTime{}}), do: :ok

  defp authorize_update(user, account) do
    with :ok <- Authorization.authorize(:organization_update, user, account), do: authorize_owner(user, account)
  end

  # The CLI calls this endpoint for `tuist organization delete`, the apps to
  # delete the person signed in. An account that is both tells them apart by
  # the caller, so the CLI never deletes the person behind an organization.
  defp cli?(conn), do: not is_nil(Headers.get_cli_version_string(conn))

  defp deletable(account, conn) do
    if cli?(conn) and Accounts.organization_deleted?(account),
      do: {:error, :not_found, "account"},
      else: {:ok, account}
  end

  defp authorize_delete(%User{id: id}, %Account{user_id: id, organization_deleted_at: %DateTime{}}, _conn), do: :ok

  defp authorize_delete(user, account, conn) do
    with :ok <- Authorization.authorize(:account_delete, user, account) do
      cond do
        cli?(conn) and Accounts.organization?(account) -> :ok
        is_nil(user.account) -> {:error, :forbidden}
        true -> authorize_owner(user, account)
      end
    end
  end

  defp delete(account, user, conn) do
    if cli?(conn) and Accounts.organization?(account) do
      Accounts.delete_workspace(account, user, :account_delete)
    else
      case Accounts.delete_account!(account) do
        {:error, reason} -> {:error, reason}
        _deleted -> :ok
      end
    end
  end

  # Keep account deletion separate from general Luft app access. Native clients
  # retain their existing path; only this configured confidential client opts in.
  defp oauth_account_deleter(conn) do
    with %User{} = user <- Authentication.oauth_user(conn),
         client_id when is_binary(client_id) <- Clients.luft_server_client_id(),
         bearer when is_binary(bearer) <- Authentication.get_authorization_token_from_conn(conn),
         %{client: %{id: ^client_id}, scope: scope} <- Boruta.AccessTokensAdapter.get_by(value: bearer),
         true <- "account:delete" in String.split(scope || "", " ", trim: true) do
      user
    else
      _ -> nil
    end
  end

  defp get_account(handle) do
    case Accounts.get_account_by_handle(handle) do
      %Account{} = account -> {:ok, account}
      nil -> {:error, :not_found, "account"}
    end
  end
end
