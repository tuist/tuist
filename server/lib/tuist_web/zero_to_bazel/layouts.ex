defmodule TuistWeb.ZeroToBazel.Layouts do
  @moduledoc """
  Zero to Bazel's own HTML document. It shares nothing with the dashboard or
  the marketing site (no layout, scripts, styles or Noora) and carries no
  design of its own yet: just the head search engines read and the page.
  Pages set `head_title`, `head_description`, `canonical_url`, and
  optionally `head_structured_data`, `noindex` and `static` (no JavaScript).
  """
  use TuistWeb, :html

  import TuistWeb.CSP, only: [get_csp_nonce: 0]

  alias TuistWeb.Marketing.StructuredMarkup

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <title>{@head_title}</title>
        <meta name="description" content={@head_description} />
        <meta :if={assigns[:noindex]} name="robots" content="noindex, nofollow" />
        <link :if={!assigns[:noindex]} rel="canonical" href={@canonical_url} />
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content="Zero to Bazel" />
        <meta property="og:title" content={@head_title} />
        <meta property="og:description" content={@head_description} />
        <meta :if={!assigns[:noindex]} property="og:url" content={@canonical_url} />
        <meta name="twitter:card" content="summary" />
        <link rel="icon" href={~p"/favicon.ico"} />
        <script
          :for={data <- StructuredMarkup.get_json_serialized_structured_data(assigns)}
          nonce={get_csp_nonce()}
          type="application/ld+json"
        >
          <%= raw data %>
        </script>
        <%!-- The landing page is plain HTML; only the flow needs the LiveView client. --%>
        <script
          :if={!assigns[:static]}
          defer
          phx-track-static
          src={~p"/zero-to-bazel/assets/bundle.js"}
        >
        </script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end
end
