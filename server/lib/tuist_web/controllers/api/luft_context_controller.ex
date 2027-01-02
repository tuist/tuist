defmodule TuistWeb.API.LuftContextController do
  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias TuistWeb.Authentication

  def personal(conn, _params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case eligible_user(conn) do
      %User{} = user -> json(conn, %{user_id: user.id})
      _ -> conn |> put_status(:forbidden) |> json(%{message: "Luft is not available."})
    end
  end

  # Authentication may carry a snapshot. Always check the current person.
  defp eligible_user(conn) do
    with %User{} = authenticated_user <- Authentication.app_user(conn) || {:error, :app_required},
         %User{active: true, disabled_at: nil} = user <- Accounts.get_user_by_id(authenticated_user.id),
         true <- FeatureFlags.luft_enabled?(user) do
      user
    else
      {:error, :app_required} -> {:error, :app_required}
      _ -> {:error, :not_found}
    end
  end

  def show(conn, %{"account_handle" => handle}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with %User{} = user <- eligible_user(conn),
         %Account{} = account <- Accounts.get_account_by_handle(handle),
         {:ok, people} <- people(user, account) do
      json(conn, %{
        user_id: user.id,
        account_id: account.id,
        organization_id: if(personal?(user, account), do: nil, else: account.organization_id),
        can_create_threads: Authorization.authorize(:account_luft_update, user, account) == :ok,
        people: Enum.map(people, &%{id: &1.id, handle: Accounts.member_reference(&1), active: &1.active})
      })
    else
      {:error, :app_required} ->
        conn |> put_status(:forbidden) |> json(%{message: "Only a signed-in user can access Luft."})

      _ ->
        conn |> put_status(:not_found) |> json(%{message: "Not found."})
    end
  end

  # The owner of an account that is also an organization keeps using Luft as
  # before the conversion until the organization has Luft.
  defp personal?(user, account) do
    account.user_id == user.id and
      (is_nil(account.organization_id) or not FeatureFlags.organization_luft_enabled?(account))
  end

  defp people(user, %Account{} = account) do
    if personal?(user, account), do: {:ok, [user]}, else: organization_people(user, account)
  end

  defp organization_people(_user, %Account{organization_id: nil}), do: {:error, :not_found}

  defp organization_people(user, %Account{organization_id: organization_id} = account) do
    with true <- FeatureFlags.organization_luft_enabled?(account),
         {:ok, %Organization{} = organization} <- Accounts.get_organization_by_id(organization_id),
         true <- Accounts.belongs_to_organization?(user, organization) do
      people =
        organization
        |> Accounts.get_organization_members()
        |> Enum.filter(&(&1.active and is_nil(&1.disabled_at)))
        |> Enum.uniq_by(& &1.id)

      {:ok, people}
    else
      _ -> {:error, :not_found}
    end
  end
end
