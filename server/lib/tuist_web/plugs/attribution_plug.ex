defmodule TuistWeb.Plugs.AttributionPlug do
  @moduledoc """
  Reads where a visit came from for `Tuist.Marketing.Attribution`, from the
  URL and the `Referer` header only. It sets no cookie, writes nothing to the
  session and reads nothing from the visitor's device, so it needs no consent
  banner.

    * `:landing` (marketing and documentation pages): a request whose URL
      carries campaign parameters is answered `private, no-store`, so shared
      caches pass every one of them through to be counted. When it arrived
      from another site or without a `Referer`, and is not redirected, it is
      counted as a landing. Following a link within the site keeps the
      parameters (the marketing script carries them along) but has a
      same-site `Referer`, so it is not counted again.
    * `:signup` (the sign-up and sign-in pages): a visit from another site
      without campaign parameters is redirected to the same page with the site
      as `utm_source` and `referral` as `utm_medium`, so the page's URL carries
      the first touch like any campaign link. A visit from one of this site's
      marketing or documentation pages is redirected with that page as
      `from_page`, so the sign-up is counted by the page that led to it.
    * `:oauth_request` (an identity provider sign-in starting): the campaign
      the sign-up page passed along is held on the server for an hour under
      the OAuth `state` sent through the provider, for the callback to pick up.

    * `:landing` and `:agent_read` (Markdown pages): a successful page that a
      Cloudflare-verified bot or agent fetched
      (`TuistWeb.RemoteIp.cloudflare_bot_category/1`) is counted as an agent
      read. These fetches run no JavaScript, so the pageview beacon never
      sees them.

  Landings and held campaigns share an hourly budget per client address, so
  made-up campaign links sent in a loop cannot grow ClickHouse or Redis.
  Agent reads come only from bots Cloudflare verified, and share an hourly
  budget per site.
  """
  import Phoenix.Controller, only: [redirect: 2]
  import Plug.Conn

  alias Tuist.Marketing.Attribution
  alias TuistWeb.Marketing.Localization
  alias TuistWeb.RateLimit
  alias TuistWeb.RemoteIp

  @signup_entry_paths ["/users/register", "/users/log_in"]

  # Landings and held sign-up campaigns one client address can record per hour.
  @writes_per_client 20

  # Far above the few thousand pages verified bots fetch an hour; past it,
  # agent reads are dropped until the hour ends.
  @agent_reads_per_site_per_hour 50_000

  def init(action) when action in [:landing, :agent_read, :signup, :oauth_request], do: action

  def call(%Plug.Conn{method: "GET"} = conn, :agent_read), do: count_agent_read(conn)

  def call(%Plug.Conn{method: "GET"} = conn, :landing) do
    conn = conn |> fetch_query_params() |> count_agent_read()

    case Attribution.from_params(conn.query_params) do
      nil ->
        conn

      attribution ->
        # Counted on the way out, so a visit that a locale or legacy redirect
        # sends on to another page is counted once, on the page it ends on.
        # Controllers set their own cache-control later, so it is overridden
        # here too.
        register_before_send(conn, fn conn ->
          if conn.status not in 300..399 and not internal_navigation?(conn) and human?(conn) and within_budget?(conn) do
            Attribution.record_landing(attribution, conn.request_path, referrer_host(conn))
          end

          put_resp_header(conn, "cache-control", "private, no-store")
        end)
    end
  end

  # Only where sign-ups start: the other pages in the flow are reached through
  # redirects that keep the identity provider's page as the `Referer`.
  def call(%Plug.Conn{method: "GET", request_path: path} = conn, :signup) when path in @signup_entry_paths do
    conn = fetch_query_params(conn)

    case Map.merge(referral_campaign(conn), from_page(conn)) do
      additions when additions == %{} ->
        conn

      additions ->
        # Appended to the raw query, which keeps the page's own parameters
        # exactly as they came, nested and repeated ones included.
        query =
          [conn.query_string, URI.encode_query(additions)]
          |> Enum.reject(&(&1 == ""))
          |> Enum.join("&")

        conn
        |> redirect(to: path <> "?" <> query)
        |> halt()
    end
  end

  def call(%Plug.Conn{method: "GET"} = conn, :oauth_request) do
    conn = fetch_query_params(conn)

    case Attribution.signup_from_params(conn.query_params) do
      nil ->
        conn

      attribution ->
        # Keyed by the `state` of the provider redirect, exactly as the
        # provider sends it back to the callback.
        register_before_send(conn, fn conn ->
          with [location] <- get_resp_header(conn, "location"),
               %URI{query: query} when is_binary(query) <- URI.parse(location),
               %{"state" => state} <- URI.decode_query(query),
               true <- within_budget?(conn) do
            Attribution.hold(["oauth_state", state], attribution)
          end

          conn
        end)
    end
  end

  def call(conn, _action), do: conn

  defp count_agent_read(conn) do
    case RemoteIp.cloudflare_bot_category(conn) do
      nil ->
        conn

      category ->
        register_before_send(conn, fn conn ->
          site = Attribution.pageview_site(conn.host)

          if conn.status in 200..299 and is_binary(site) and
               match?(
                 {:allow, _count},
                 RateLimit.hit("agent-reads:#{site}", limit: @agent_reads_per_site_per_hour, window: to_timeout(hour: 1))
               ) do
            # `/marketing-markdown/runners` is the Markdown of `/runners` and
            # `/ko/docs-markdown/guides/x` of `/ko/docs/guides/x`, so each
            # counts as a read of that page.
            {page, locale} =
              conn.request_path |> String.replace_prefix("/marketing-markdown", "") |> Localization.counted_page()

            page = String.replace(page, ~r{\A/docs-markdown(?=/|\z)}, "/docs")

            Attribution.record_agent_read(%{
              site: site,
              path: page,
              locale: locale,
              category: category,
              user_agent: conn |> get_req_header("user-agent") |> List.first()
            })
          end

          conn
        end)
    end
  end

  # Every counted landing and held sign-up campaign is a write anyone can
  # cause with a made-up link, so one client address gets a budget a person
  # following campaign links never reaches. Past it, and when the limiter is
  # unavailable, the page is served as usual and the visit is just not counted.
  defp within_budget?(conn) do
    match?(
      {:allow, _count},
      RateLimit.hit("attribution:#{RemoteIp.get(conn)}", limit: @writes_per_client, window: to_timeout(hour: 1))
    )
  end

  defp referral_campaign(conn) do
    with nil <- Attribution.from_params(conn.query_params),
         host when is_binary(host) <- referrer_host(conn) do
      %{"utm_source" => host, "utm_medium" => "referral"}
    else
      _ -> %{}
    end
  end

  # The marketing or documentation page a visit left for the sign-up form,
  # read once from this site's `Referer` and then carried in the URL like a
  # campaign, so the sign-up can be counted by the page that led to it
  # (`Tuist.Marketing.Attribution.record_signup/1`). Kept as the page's
  # English path, as the pageview beacon counts it.
  defp from_page(conn) do
    param = Attribution.signup_page_param()

    with nil <- conn.query_params[param],
         [referer | _] <- get_req_header(conn, "referer"),
         %URI{host: host, path: path} when is_binary(path) <- URI.parse(referer),
         true <- same_host?(host, conn.host),
         page = path |> Localization.path_without_locale() |> trim_trailing_slash(),
         true <- Attribution.page_path?(page),
         %{type: type} when type in [:marketing, :docs] <- Phoenix.Router.route_info(TuistWeb.Router, "GET", page, host) do
      %{param => page}
    else
      _ -> %{}
    end
  end

  defp trim_trailing_slash("/"), do: "/"
  defp trim_trailing_slash(path), do: String.trim_trailing(path, "/")

  defp referrer_host(conn) do
    conn |> get_req_header("referer") |> List.first() |> Attribution.external_referrer_host(conn.host)
  end

  # A `Referer` from this site: a link followed within it, which carries the
  # campaign along but is not a new arrival. A missing `Referer` counts, as
  # apps and privacy settings often send none.
  defp internal_navigation?(conn) do
    case get_req_header(conn, "referer") do
      [referer | _] -> same_host?(URI.parse(referer).host, conn.host)
      [] -> false
    end
  end

  defp same_host?(host, own_host) when is_binary(host) and is_binary(own_host) do
    String.replace_prefix(String.downcase(host), "www.", "") ==
      String.replace_prefix(String.downcase(own_host), "www.", "")
  end

  defp same_host?(_host, _own_host), do: false

  defp human?(conn), do: conn |> get_req_header("user-agent") |> List.first() |> Attribution.human_user_agent?()
end
