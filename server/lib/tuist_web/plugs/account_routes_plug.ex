defmodule TuistWeb.Plugs.AccountRoutesPlug do
  @moduledoc """
  Keeps links working around the account-level Pulse and Workflows pages.

  - `:legacy` permanently redirects the former `/:account/~/pulse/*` paths and
    `/:account/checks/run/:id`, which GitHub links to.
  - `:project_fallback` runs ahead of the account pages' authentication.
    `/:account/pulse` and `/:account/workflows` used to show a project of that name,
    handles now reserved. For an account without the page, such a project
    keeps its overview at `/:account/:project/analytics`, the same page.
  """
  import Phoenix.Controller, only: [redirect: 2]
  import Plug.Conn

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Checks
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Pulse

  def init(action), do: action

  def call(%{path_info: [account_handle, "~", "pulse" | rest]} = conn, :legacy) do
    redirect_to(conn, :moved_permanently, [account_handle, "pulse" | rest])
  end

  def call(%{path_info: [account_handle, "checks" | rest]} = conn, :legacy) do
    redirect_to(conn, :moved_permanently, [account_handle, "workflows" | rest])
  end

  def call(%{path_info: [account_handle, page]} = conn, :project_fallback) when page in ["pulse", "workflows"] do
    with %Account{} = account <- Accounts.get_account_by_handle(account_handle),
         false <- available?(page, account),
         %Project{} <- Projects.get_project_by_account_and_project_handles(account_handle, page) do
      redirect_to(conn, :found, [account_handle, page, "analytics"])
    else
      _ -> conn
    end
  end

  def call(conn, _action), do: conn

  defp available?("pulse", account), do: Pulse.available?(account)
  defp available?("workflows", account), do: Checks.available?(account)

  defp redirect_to(conn, status, segments) do
    # `path_info` keeps the request's percent-encoding.
    path = "/" <> Enum.join(segments, "/")
    path = if conn.query_string == "", do: path, else: path <> "?" <> conn.query_string

    conn
    |> put_status(status)
    |> redirect(to: path)
    |> halt()
  end
end
