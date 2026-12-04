defmodule TuistWeb.LayoutComponents do
  @moduledoc ~S"""
  A collection of components for layouts.
  """
  use TuistWeb, :live_component

  import TuistWeb.CSP, only: [get_csp_nonce: 0]

  alias TuistWeb.Utilities.SEO

  def head_favicon_links(assigns) do
    ~H"""
    <link
      :for={
        {href, type, sizes} <- [
          {~p"/favicon.ico", nil, "any"},
          {~p"/favicon.svg", "image/svg+xml", nil},
          {~p"/favicon-32x32.png", "image/png", "32x32"},
          {~p"/favicon-16x16.png", "image/png", "16x16"}
        ]
      }
      rel="icon"
      href={href}
      type={type}
      sizes={sizes}
      data-favicon-success={~p"/images/favicon-success.png"}
      data-favicon-failure={~p"/images/favicon-failure.png"}
      data-favicon-in-progress={~p"/images/favicon-in-progress.png"}
    />
    """
  end

  def head_support_chat_script(assigns) do
    ~H"""
    <script
      :if={!Map.get(assigns, :support_chat_disabled?, false)}
      defer
      nonce={get_csp_nonce()}
      src={
        URI.parse("https://atlas.tuist.dev")
        |> URI.append_path("/support/chat.js")
        |> URI.to_string()
      }
    >
    </script>
    """
  end

  defp default_description do
    dgettext(
      "dashboard",
      "Tuist is a build platform for engineering teams and their coding agents. It supports build and test workflows across Xcode, Gradle, Bazel, Elixir, and Rust; Struo support is in canary. Features vary by toolchain, and Rust compilation caching is experimental."
    )
  end

  defp description(%{head_description: description}) when is_binary(description), do: description

  defp description(%{selected_project: %{name: name}, selected_account: %{name: account}} = assigns) do
    page = assigns |> Map.get(:head_title, "Overview") |> String.split(" · ") |> List.first()

    dgettext(
      "dashboard",
      "%{page} for %{project} on Tuist. Explore the project's build, test, and cache insights.",
      page: page,
      project: "#{account}/#{name}"
    )
  end

  defp description(_assigns), do: default_description()

  def head_canonical_link(assigns) do
    ~H"""
    <link
      rel="canonical"
      href={SEO.canonical_url(assigns[:head_canonical_path] || assigns[:current_path])}
    />
    """
  end

  def head_meta_meta_tags(assigns) do
    ~H"""
    <meta name="description" content={description(assigns)} />
    <%= if not is_nil(assigns[:head_keywords]) do %>
      <meta name="keywords" content={assigns[:head_keywords] |> Enum.join(", ")} />
    <% end %>
    <meta
      property="og:url"
      content={SEO.canonical_url(assigns[:head_canonical_path] || assigns[:current_path])}
    />
    <meta property="og:type" content={assigns[:head_og_type] || "website"} />
    <meta property="og:title" content={assigns[:head_title] || "Tuist"} />
    <meta property="og:description" content={description(assigns)} />
    <meta
      :if={not is_nil(assigns[:head_site_name])}
      property="og:site_name"
      content={assigns[:head_site_name]}
    />
    <meta
      :if={not is_nil(assigns[:head_published_time])}
      property="article:published_time"
      content={assigns[:head_published_time]}
    />
    <meta
      :if={not is_nil(assigns[:head_modified_time])}
      property="article:modified_time"
      content={assigns[:head_modified_time]}
    />
    <meta
      :if={not is_nil(assigns[:head_article_author])}
      property="article:author"
      content={assigns[:head_article_author]}
    />
    <meta
      :if={not is_nil(assigns[:head_fediverse_creator])}
      name="fediverse:creator"
      content={assigns[:head_fediverse_creator]}
    />

    <%= if is_nil(assigns[:head_image]) do %>
      <meta
        property="og:image"
        content={Tuist.Environment.app_url(path: "/images/open-graph/card.jpeg")}
      />
    <% else %>
      <meta property="og:image" content={assigns[:head_image]} />
    <% end %>
    <%= case Map.get(assigns, :head_image_dimensions, {1920, 1080}) do %>
      <% {width, height} -> %>
        <meta property="og:image:width" content={width} />
        <meta property="og:image:height" content={height} />
      <% nil -> %>
    <% end %>
    """
  end

  def head_x_meta_tags(assigns) do
    ~H"""
    <%= if is_nil(assigns[:head_twitter_card]) do %>
      <meta name="twitter:card" content="summary" />
    <% else %>
      <meta name="twitter:card" content={assigns[:head_twitter_card]} />
    <% end %>
    <meta name="twitter:site" content="@tuistdev" />
    <%= if is_nil(assigns[:head_image]) do %>
      <meta
        name="twitter:image"
        content={Tuist.Environment.app_url(path: "/images/open-graph/card.jpeg")}
      />
    <% else %>
      <meta name="twitter:image" content={assigns[:head_image]} />
    <% end %>
    <meta name="twitter:title" content={assigns[:head_title] || "Tuist"} />
    <meta name="twitter:description" content={description(assigns)} />
    <meta
      property="twitter:domain"
      content={Tuist.Environment.app_url(path: "/") |> URI.parse() |> Map.get(:host)}
    />
    <meta
      property="twitter:url"
      content={SEO.canonical_url(assigns[:current_path])}
    />
    """
  end

  attr(:page_section, :string, default: nil)

  def head_analytics_scripts(assigns) do
    analytics_enabled =
      Tuist.Environment.analytics_enabled?() and not Map.get(assigns, :analytics_disabled?, false)

    analytics_opts = %{
      enabled: analytics_enabled,
      collector_url: Tuist.Environment.faro_collector_url(),
      app_name: "tuist-web",
      app_version: Tuist.Environment.version(),
      environment: to_string(Tuist.Environment.env()),
      page_section: assigns.page_section,
      # The cookieless pageview beacon (`shared/js/pageviews.mjs`) runs only
      # on Tuist's own public pages, never on a self-hosted instance.
      pageviews:
        Tuist.Environment.tuist_hosted?() and assigns.page_section in ["marketing", "docs"] and
          not Map.get(assigns, :analytics_disabled?, false)
    }

    assigns =
      assigns
      |> assign(:analytics_opts, analytics_opts)
      |> assign(
        :glossia_enabled,
        Tuist.Environment.prod?() and Tuist.Environment.tuist_hosted?() and
          not Map.get(assigns, :analytics_disabled?, false)
      )

    ~H"""
    <script
      :if={@glossia_enabled}
      async
      nonce={get_csp_nonce()}
      data-domain="tuist.dev"
      src="https://glossia.ai/assets/glossia-web.js"
    >
    </script>
    <script nonce={get_csp_nonce()}>
      globalThis.analytics = <%= raw JSON.encode!(@analytics_opts) %>;
    </script>
    """
  end
end
