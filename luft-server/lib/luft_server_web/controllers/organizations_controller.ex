defmodule LuftServerWeb.OrganizationsController do
  @moduledoc """
  The signed-in person's Tuist organizations. Tuist owns accounts and
  organizations; Luft reads and creates them through the Tuist API, so an
  organization made in Luft is the same one in Tuist and vice versa.
  """
  use LuftServerWeb, :controller

  alias LuftServer.Sessions
  alias LuftServer.Tuist.API
  alias LuftServer.Tuist.Scope
  alias LuftServerWeb.Plugs.Authenticate

  # Tuist lists every organization the person belongs to, but only those with
  # Luft enabled serve Luft data; the rest would fail as not found.
  def index(conn, _params) do
    with_access_token(conn, fn token ->
      with {:ok, organizations} <- API.list_organizations(token),
           {:ok, enabled} <- luft_enabled(conn.assigns.session, organizations) do
        json(conn, %{organizations: enabled})
      end
    end)
  end

  def create(conn, %{"name" => name}) when is_binary(name) do
    with_access_token(conn, fn token ->
      with {:ok, organization} <- API.create_organization(token, name) do
        conn |> put_status(:created) |> json(organization)
      end
    end)
  end

  def create(conn, _params),
    do: conn |> put_status(:unprocessable_entity) |> json(%{error: "name is required"})

  defp luft_enabled(session, organizations) do
    organizations
    |> Task.async_stream(&{&1, Scope.load(session, &1.name)}, max_concurrency: 8, timeout: 30_000)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {organization, {:ok, _scope}}}, {:ok, enabled} ->
        {:cont, {:ok, [organization | enabled]}}

      {:ok, {_organization, {:error, :not_found}}}, acc ->
        {:cont, acc}

      {:ok, {_organization, {:error, reason}}}, _acc ->
        {:halt, {:error, reason}}
    end)
    |> case do
      {:ok, enabled} -> {:ok, Enum.reverse(enabled)}
      error -> error
    end
  end

  defp with_access_token(conn, fun) do
    result =
      with {:ok, token} <- Sessions.access_token(conn.assigns.session) do
        fun.(token)
      end

    case result do
      %Plug.Conn{} = conn ->
        conn

      {:error, reason} when reason in [:reauthenticate, :unauthorized] ->
        Authenticate.unauthorized(conn)

      {:error, {:invalid, message}} ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: message})

      {:error, _reason} ->
        conn |> put_status(:bad_gateway) |> json(%{error: "tuist_unavailable"})
    end
  end
end
