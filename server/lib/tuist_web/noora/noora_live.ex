defmodule TuistWeb.Noora.NooraLive do
  @moduledoc """
  Serves the Noora documentation at `/noora` and `/noora/:page`.
  """
  use TuistWeb, :live_view

  import TuistWeb.Noora.Components

  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Noora.Pages

  def mount(_params, session, socket) do
    {:ok,
     socket
     |> TuistWeb.Authentication.mount_current_user(session)
     |> assign(:support_chat_disabled?, true)
     # English-only and unlisted until the documentation is complete.
     |> assign(:head_noindex, true)}
  end

  def handle_params(params, url, socket) do
    page =
      case params do
        %{"page" => slug} -> Pages.find(slug) || raise NotFoundError, "Noora page not found"
        _ -> Pages.introduction()
      end

    path = URI.parse(url).path
    user = socket.assigns.current_user

    cond do
      not Pages.team_only?(page) or Pages.team_member?(user) ->
        {:noreply,
         socket
         |> assign_example_assigns(page)
         |> assign(:page, page)
         |> assign(:framed_example, framed_example(page, params))
         |> assign(:current_path, path)
         |> assign(:head_title, head_title(page))
         |> assign(:head_description, page.description())}

      # Team pages ask visitors to sign in, and come back here after.
      is_nil(user) ->
        {:noreply, redirect(socket, to: sign_in_path(path))}

      # Signed in, but not on the team: the page doesn't exist for them.
      true ->
        raise NotFoundError, "Noora page not found"
    end
  end

  # A device example's frame (docs_example) loads the page with its id, to
  # render that example alone.
  defp framed_example(page, %{"example" => id}) when is_binary(id) do
    Enum.find(page.examples(), &(&1.id == id)) || raise NotFoundError, "Noora example not found"
  end

  defp framed_example(_page, _params), do: nil

  defp sign_in_path(return_to), do: ~p"/docs/login?#{%{return_to: return_to}}"

  # A page whose examples react to their events gives each of them assigns
  # to start from, by example id (TuistWeb.Noora.Page). They start over on
  # another page, and stay while the same page patches.
  defp assign_example_assigns(%{assigns: %{page: page}} = socket, page), do: socket

  defp assign_example_assigns(socket, page) do
    example_assigns = if function_exported?(page, :example_assigns, 0), do: page.example_assigns(), else: %{}
    assign(socket, :example_assigns, example_assigns)
  end

  # An example's Reset button (docs_example) puts its assigns back.
  def handle_event("noora_docs_reset_example", %{"example" => id}, %{assigns: %{page: page}} = socket) do
    case Map.fetch(page.example_assigns(), id) do
      {:ok, initial} -> {:noreply, update(socket, :example_assigns, &Map.put(&1, id, initial))}
      :error -> {:noreply, socket}
    end
  end

  # Examples render real components, some of which emit events (a dismissed
  # alert, a changed toggle). Pages with example assigns update each
  # example's; on other pages the documentation has no state to update.
  def handle_event(event, params, %{assigns: %{page: page}} = socket) do
    if function_exported?(page, :handle_example_event, 3) do
      {:noreply,
       update(socket, :example_assigns, fn by_example ->
         Map.new(by_example, fn {id, assigns} -> {id, page.handle_example_event(event, params, assigns)} end)
       end)}
    else
      {:noreply, socket}
    end
  end

  def render(%{framed_example: %{}} = assigns) do
    ~H"""
    <main class="noora-docs-device-preview">
      {apply(@page, @framed_example.function, [
        Map.put(Map.get(@example_assigns, @framed_example.id, %{}), :__changed__, nil)
      ])}
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <.docs_shell page={@page} current_user={@current_user} current_path={@current_path}>
      <article id={"noora-page-#{@page.slug()}"} data-part="article">
        <.docs_page_header page={@page} />
        {if function_exported?(@page, :content, 1), do: @page.content(%{__changed__: nil})}
        <.docs_example
          :for={example <- @page.examples()}
          page={@page}
          example={example}
          example_assigns={@example_assigns[example.id]}
        />
        <.docs_guidelines page={@page} />
        <.docs_api_reference page={@page} />
        <.docs_page_footer page={@page} current_user={@current_user} />
      </article>
    </.docs_shell>
    """
  end

  defp head_title(Pages.Introduction), do: "Noora · Tuist"
  defp head_title(page), do: "#{page.title()} · Noora · Tuist"
end
