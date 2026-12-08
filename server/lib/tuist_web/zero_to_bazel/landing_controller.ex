defmodule TuistWeb.ZeroToBazel.LandingController do
  use TuistWeb, :controller

  alias Tuist.BazelMigrations
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Marketing.StructuredMarkup
  alias TuistWeb.ZeroToBazel
  alias TuistWeb.ZeroToBazel.LandingHTML

  def show(conn, _params) do
    if not BazelMigrations.enabled?(conn.assigns[:current_user]), do: raise(NotFoundError)

    # Until launch, the page exists only for users the flag names, and even
    # their copy tells crawlers to stay away.
    launched? = BazelMigrations.launched?()
    conn = if launched?, do: conn, else: put_resp_header(conn, "x-robots-tag", "noindex, nofollow")

    conn
    |> put_layout(false)
    |> put_view(LandingHTML)
    |> render(:show,
      head_title: "Migrate to Bazel with remote caching · Zero to Bazel",
      head_description: LandingHTML.description(),
      canonical_url: ZeroToBazel.landing_url(),
      head_structured_data: [
        %{
          "@context" => "https://schema.org",
          "@type" => "WebApplication",
          "name" => "Zero to Bazel",
          "url" => ZeroToBazel.landing_url(),
          "applicationCategory" => "DeveloperApplication",
          "operatingSystem" => "Linux",
          "description" => LandingHTML.description(),
          "publisher" => %{"@type" => "Organization", "name" => "Tuist", "url" => "https://tuist.dev"}
        },
        StructuredMarkup.get_faq_structured_data(LandingHTML.faqs())
      ],
      static: true,
      noindex: not launched?
    )
  end
end
