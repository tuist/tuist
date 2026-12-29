defmodule AtlasWeb.LayoutLive do
  @moduledoc """
  Assigns shared data for dashboard LiveViews and requires an authenticated user.
  """

  use AtlasWeb, :live_view

  alias Atlas.Accounts
  alias Atlas.Audit
  alias Atlas.Demo
  alias Atlas.Users
  alias AtlasWeb.DemoLiveGuard
  alias AtlasWeb.EventScopes

  @search_palette_result_limit 10

  def on_mount(:default, _params, session, socket) do
    mount_authenticated(session, socket)
  end

  def on_mount({:scope, scope}, _params, session, socket) when is_binary(scope) do
    mount_authenticated(session, socket, scope: scope)
  end

  defp load_user(%{"user_id" => user_id}) when is_binary(user_id), do: Users.get_user(user_id)
  defp load_user(_session), do: nil

  defp mount_authenticated(session, socket, opts \\ []) do
    case if(Demo.enabled?(), do: Demo.user(), else: load_user(session)) do
      nil ->
        {:halt, redirect(socket, to: ~p"/login")}

      user ->
        case Keyword.get(opts, :scope) do
          nil ->
            finish_mount(socket, user)

          scope ->
            if Users.has_scope?(user, scope) do
              finish_mount(socket, user)
            else
              {:halt,
               socket
               |> put_flash(:error, gettext("You do not have access to that page."))
               |> redirect(to: ~p"/commercial/sales")}
            end
        end
    end
  end

  defp finish_mount(socket, user) do
    socket = socket |> assign_user(user) |> assign_search_palette() |> AtlasWeb.PresenceLive.attach()
    if Demo.enabled?(), do: DemoLiveGuard.attach(socket), else: {:cont, EventScopes.attach(socket)}
  end

  defp assign_user(socket, user) do
    if !Demo.enabled?(), do: Audit.put_context(%{actor: user, interface: "dashboard"})

    socket
    |> assign(:current_user, user)
    |> assign(:current_path, "/")
    |> assign(:favicon_href, default_favicon_href())
    |> push_event("set-favicon", %{href: default_favicon_href()})
    |> attach_hook(:assign_current_path, :handle_params, fn _params, url, socket ->
      %{path: current_path} = URI.parse(url)
      {:cont, assign(socket, :current_path, current_path)}
    end)
  end

  defp assign_search_palette(socket) do
    socket
    |> assign(:search_palette_query, "")
    |> assign(:search_palette_accounts, [])
    |> assign(:search_palette_form, to_form(%{"query" => ""}, as: :search_palette))
    |> attach_hook(:search_palette, :handle_event, &handle_search_palette_event/3)
  end

  defp handle_search_palette_event("search_palette_search", %{"search_palette" => %{"query" => query}}, socket) do
    accounts =
      case String.trim(query) do
        "" ->
          []

        trimmed ->
          [query: trimmed]
          |> Accounts.list_accounts()
          |> Enum.take(@search_palette_result_limit)
      end

    {:halt,
     socket
     |> assign(:search_palette_query, query)
     |> assign(:search_palette_accounts, accounts)
     |> assign(:search_palette_form, to_form(%{"query" => query}, as: :search_palette))}
  end

  defp handle_search_palette_event(_event, _params, socket), do: {:cont, socket}

  def default_favicon_href, do: ~p"/favicon-32x32.png"
end
