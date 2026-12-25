defmodule TuistWeb.Marketing.StaticArticlePlug do
  @moduledoc false
  @behaviour Plug

  alias Tuist.Marketing.Changelog
  alias TuistWeb.Marketing.EdgeCache
  alias TuistWeb.Marketing.MarketingBlogPostLive
  alias TuistWeb.Marketing.MarketingChangelogEntryLive

  def init(opts), do: opts

  # Only English sources exist. Leave localized redirects, missing articles and
  # interactive posts to the normal LiveView pipeline, including its session.
  def call(%{private: %{locale: "en", marketing_article: article}} = conn, _opts) do
    if EdgeCache.candidate?(conn), do: maybe_render(conn, article), else: conn
  end

  def call(conn, _opts), do: conn

  defp maybe_render(conn, :blog_post) do
    case MarketingBlogPostLive.find_post(conn.request_path) do
      %{live: false} = post ->
        conn
        |> prepare()
        |> MarketingBlogPostLive.assign_post(post, conn.request_path)
        |> render(MarketingBlogPostLive, :blog_post)

      _ ->
        conn
    end
  end

  defp maybe_render(conn, :changelog_entry) do
    if entry = Changelog.get_entry_by_id(conn.path_params["id"]) do
      conn
      |> prepare()
      |> MarketingChangelogEntryLive.assign_entry(entry)
      |> render(MarketingChangelogEntryLive, :changelog_entry)
    else
      conn
    end
  end

  defp prepare(conn) do
    Gettext.put_locale(conn.private.locale)
    EdgeCache.prepare(conn)
  end

  defp render(conn, view, template) do
    conn
    |> Phoenix.Controller.put_view(view)
    |> Phoenix.Controller.render(template, layout: false)
    |> Plug.Conn.halt()
  end

  def assign_fields(%Plug.Conn{} = conn, fields), do: Plug.Conn.merge_assigns(conn, fields)
  def assign_fields(%Phoenix.LiveView.Socket{} = socket, fields), do: Phoenix.Component.assign(socket, fields)
end
