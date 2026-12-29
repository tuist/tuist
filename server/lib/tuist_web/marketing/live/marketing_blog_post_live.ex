defmodule TuistWeb.Marketing.MarketingBlogPostLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.CSP, only: [get_csp_nonce: 0]
  import TuistWeb.Marketing.StructuredMarkup

  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.Blog.CoverArtwork
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.Marketing.Localization
  alias TuistWeb.Marketing.MarketingBlogCovers
  alias TuistWeb.Marketing.StaticArticlePlug

  on_mount {TuistWeb.Authentication, :mount_current_user}

  embed_templates "marketing_blog_post_live/*"

  def render(assigns), do: blog_post(assigns)

  def mount(_params, _session, socket) do
    {:ok, assign(socket, :csp_nonce, get_csp_nonce())}
  end

  def handle_params(_params, url, socket) do
    uri = URI.parse(url)
    request_path = Localization.path_without_locale(uri.path)
    post = find_post(request_path)

    if is_nil(post) do
      raise NotFoundError
    end

    if Enum.any?(Blog.available_locales(post), &(Localization.localized_href(request_path, &1) == uri.path)) do
      current_path = if(is_nil(uri.query), do: uri.path, else: "#{uri.path}?#{uri.query}")
      {:noreply, assign_post(socket, post, current_path)}
    else
      target = %URI{path: post.slug, query: uri.query}
      {:noreply, redirect(socket, to: URI.to_string(target))}
    end
  end

  def assign_post(target, post, current_path) do
    author = Blog.get_authors()[post.author]
    post_image_url = post_image_url(post)

    # A post with cover artwork puts its dark variant on the social card
    # instead of the raster image.
    head_image_url =
      if MarketingBlogCovers.cover?(post) do
        Tuist.Environment.app_url(
          path: OpenGraph.image_path(:marketing_blog_cover, slug: CoverArtwork.basename(post)),
          marketing: true
        )
      else
        post_image_url
      end

    # The redesigned page closes with the three most recent other posts;
    # get_posts/0 is already newest-first.
    read_next_posts =
      Blog.current_posts()
      |> Enum.reject(&(&1.slug == post.slug))
      |> Enum.take(3)

    target
    |> StaticArticlePlug.assign_fields(
      current_path: current_path,
      head_available_locales: Blog.available_locales(post),
      post: post,
      author: author,
      read_next_posts: read_next_posts,
      head_title: post.title,
      head_description: post.excerpt,
      head_keywords: post.tags,
      head_fediverse_creator: author["fediverse_username"],
      head_image: head_image_url,
      post_image_url: post_image_url,
      head_twitter_card: "summary_large_image"
    )
    |> assign_article_head_meta(published_at: post.date, author_url: Blog.get_post_author_url(post))
    |> put_structured_data([
      get_blog_post_structured_markup_data(post),
      get_breadcrumbs_structured_data([
        {dgettext("marketing", "Tuist"), Tuist.Environment.app_url(path: ~p"/")},
        {dgettext("marketing", "Blog"), Tuist.Environment.app_url(path: ~p"/blog")},
        {post.title, Tuist.Environment.app_url(path: post.slug)}
      ])
    ])
  end

  def find_post(path) do
    slug = String.trim_trailing(path, "/")
    Enum.find(Blog.get_posts(), &(&1.slug == slug))
  end

  defp post_image_url(post) do
    path =
      post.og_image_path ||
        OpenGraph.image_path(:marketing_text, title: post.title)

    Tuist.Environment.app_url(path: path, marketing: true)
  end

  def render_post_body(post, assigns) do
    if post.live do
      {rendered, _} =
        Code.eval_quoted(post.body_template, [assigns: assigns], Macro.Env.prune_compile_info(__ENV__))

      rendered
    else
      post.body
      |> TuistWeb.Marketing.MarketingHTML.content_html()
      |> raw()
    end
  end
end
