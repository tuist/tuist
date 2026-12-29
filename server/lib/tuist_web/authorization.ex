defmodule TuistWeb.Authorization do
  @moduledoc """
  A module that provides functions for authorizing requests.
  """
  use Gettext, backend: TuistWeb.Gettext

  alias Tuist.Accounts
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.Preview
  alias Tuist.Authorization
  alias Tuist.Projects
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError

  def init(opts), do: opts

  # The browser `/ops` panel: an operator, and on Tuist-hosted a session that
  # itself signed in through the operator Workspace's Google SSO
  # (`Accounts.operator_session?/1`), so a password, passkey or other provider
  # session of an operator account doesn't open it.
  def call(conn, [:current_user, :read, :ops]) do
    authorize_operator!(Authentication.current_user(conn))
    authorize_operator_session!(conn.assigns[:current_user_session])
    conn
  end

  # `/api/ops`, authenticated with an API token rather than a browser session:
  # the operator check alone.
  def call(conn, [:current_user, :read, :ops_api]) do
    authorize_operator!(Authentication.current_user(conn))
    conn
  end

  def call(%Plug.Conn{assigns: %{current_preview: %Preview{} = preview}} = conn, [:current_user, :read, :preview]) do
    guard_can_user_read_entity(preview, conn)
  end

  def on_mount([:current_user, :read, :ops], _params, _session, socket) do
    authorize_operator!(Authentication.current_user(socket))
    authorize_operator_session!(socket.assigns[:current_user_session])
    {:cont, socket}
  end

  defp authorize_operator!(user) do
    cond do
      is_nil(user) ->
        raise UnauthorizedError, dgettext("dashboard", "You need to be authenticated to access this page.")

      Authorization.authorize(:ops_read, user, :ops) != :ok ->
        raise UnauthorizedError, dgettext("dashboard", "Only operations roles can access this page.")

      true ->
        :ok
    end
  end

  defp authorize_operator_session!(session) do
    if !Accounts.operator_session?(session) do
      raise UnauthorizedError,
            dgettext("dashboard", "Sign in with your Tuist Google Workspace account to access this page.")
    end
  end

  defp guard_can_user_read_entity(%Preview{} = preview, %Plug.Conn{} = conn) do
    user = Authentication.current_user(conn)
    preview = Tuist.Repo.preload(preview, :project)

    cond do
      is_nil(user) ->
        raise UnauthorizedError, dgettext("dashboard", "You need to be authenticated to access this page.")

      AppBuilds.authorize_preview_read(user, preview, preview.project) == :ok ->
        conn

      true ->
        raise NotFoundError,
              dgettext("dashboard", "The page you are looking for doesn't exist or has been moved.")
    end
  end

  @doc """
  Used for project routes to ensure a user can read the project.
  """
  def require_user_can_read_project(
        %{path_params: %{"account_handle" => account_handle, "project_handle" => project_handle}} = conn,
        _opts
      ) do
    user = Authentication.current_user(conn)

    require_user_can_read_project(%{
      user: user,
      account_handle: account_handle,
      project_handle: project_handle
    })

    conn
  end

  def require_user_can_read_project(%{user: user, account_handle: account_handle, project_handle: project_handle}) do
    project = Projects.get_project_by_account_and_project_handles(account_handle, project_handle)

    authorize_project!(user, project)

    project
  end

  def require_user_can_read_project(%{user: user, project: project}) do
    authorize_project!(user, project)

    project
  end

  defp authorize_project!(user, project) do
    if is_nil(project) or Authorization.authorize(:dashboard_read, user, project) != :ok do
      raise NotFoundError,
            "The page you are looking for doesn't exist or has been moved."
    end
  end
end
