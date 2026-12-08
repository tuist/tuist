defmodule TuistWeb.Marketing.PageviewController do
  @moduledoc """
  Receives the cookieless pageview beacon of the public sites, tuist.dev's
  marketing and documentation pages and struo.run (see
  `assets/shared/js/pageviews.mjs`), and counts it through
  `Tuist.Marketing.Attribution.record_pageview/1`.

  The beacon sends the page URL and `document.referrer` as a `text/plain`
  body, so a cross-site page needs no CORS preflight. A click on a "Talk to
  us" booking link sends the page URL with `k` set to `talk_to_us`, which is
  counted through `Tuist.Marketing.Attribution.record_conversion/3` instead of
  as a view. The IP address and user
  agent are never stored or logged: the address keys a rate limit, the user
  agent filters out declared crawlers, and both go only into the daily visitor
  hash (`Tuist.Marketing.Attribution.visitor_hash/4`). Every request is
  answered 204, counted or not, so the response tells a caller nothing.

  Anyone can send this beacon, and its paths, referrers and campaigns are
  ranked in Atlas for staff and their agents, so only plain page paths are
  counted (`Tuist.Marketing.Attribution.page_path?/1`), free-text referrers
  and campaigns are dropped, and writes are capped per address and per site.
  """
  use TuistWeb, :controller

  alias Tuist.Marketing.Attribution
  alias TuistWeb.Marketing.Localization
  alias TuistWeb.RateLimit
  alias TuistWeb.RemoteIp

  @max_body_bytes 4_096

  # Far above what a person reading pages sends; past it, views are dropped.
  @views_per_client_per_hour 300

  # Far above either site's real traffic. It bounds what visitors spread over
  # many addresses can write; past it, the site's views are dropped until the
  # hour ends.
  @views_per_site_per_hour 10_000

  def create(conn, _params) do
    conn =
      case read_body(conn, length: @max_body_bytes) do
        {:ok, body, conn} ->
          maybe_record(conn, body)
          conn

        {_more_or_error, _body_or_reason, conn} ->
          conn

        {:error, _reason} ->
          conn
      end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(:no_content, "")
  end

  defp maybe_record(conn, body) do
    with {:ok, %{"u" => url} = payload} when is_binary(url) <- JSON.decode(body),
         %URI{scheme: scheme, host: host, path: path, query: query} when scheme in ["http", "https"] and is_binary(host) <-
           URI.parse(url),
         site when is_binary(site) <- Attribution.pageview_site(host),
         true <- from_site?(conn, site),
         user_agent = conn |> get_req_header("user-agent") |> List.first(),
         true <- Attribution.human_user_agent?(user_agent),
         ip = RemoteIp.get(conn),
         {page, locale} = page(site, path),
         true <- Attribution.page_path?(page),
         {:allow, _count} <-
           RateLimit.hit("pageview:#{ip}",
             limit: @views_per_client_per_hour,
             window: to_timeout(hour: 1)
           ),
         {:allow, _count} <-
           RateLimit.hit("pageview-site:#{site}", limit: @views_per_site_per_hour, window: to_timeout(hour: 1)) do
      case payload["k"] do
        # A click on a "Talk to us" booking link, counted by the page it was
        # clicked on, with no visitor hash, instead of as a view of that page.
        "talk_to_us" ->
          Attribution.record_conversion("talk_to_us", site, page)

        nil ->
          referrer = if is_binary(payload["r"]), do: payload["r"]
          entrance = not same_site?(referrer, site)
          referrer_host = Attribution.external_referrer_host(referrer, site)
          attribution = query |> decode_query() |> Attribution.from_params()

          Attribution.record_pageview(%{
            site: site,
            path: page,
            locale: locale,
            entrance: entrance,
            referrer_host: referrer_host,
            attribution: attribution,
            visitor_hash: Attribution.visitor_hash(site, ip, user_agent)
          })

          if site == "struo.run" and entrance, do: maybe_record_landing(conn, attribution, page, referrer_host)

        _unknown ->
          :ok
      end
    end
  end

  # struo.run is served elsewhere, so its campaign entrances reach Tuist only
  # through this beacon. tuist.dev's are recorded by `AttributionPlug` when the
  # page is requested; recording them here too would count them twice.
  defp maybe_record_landing(conn, %{source: _source} = attribution, page, referrer_host) do
    case RateLimit.hit("attribution:#{RemoteIp.get(conn)}", limit: 20, window: to_timeout(hour: 1)) do
      {:allow, _count} -> Attribution.record_landing(attribution, page, referrer_host, "struo.run")
      _deny -> :ok
    end
  end

  defp maybe_record_landing(_conn, _attribution, _page, _referrer_host), do: :ok

  # Browsers send `Origin` on every POST, the beacon's included, so a page of
  # another site cannot count views for ours.
  defp from_site?(conn, site) do
    case get_req_header(conn, "origin") do
      [origin | _] -> Attribution.pageview_site(URI.parse(origin).host || "") == site
      [] -> false
    end
  end

  defp same_site?(referrer, site) when is_binary(referrer),
    do: Attribution.pageview_site(URI.parse(referrer).host || "") == site

  defp same_site?(_referrer, _site), do: false

  # tuist.dev serves each page under every locale (`/ko/blog/...`), so a page
  # is counted under its English path, with the locale kept beside it.
  # Trailing slashes are dropped so `/blog/` and `/blog` are one page.
  defp page(site, path) do
    path = if path in [nil, ""], do: "/", else: path

    {page, locale} =
      if site == Attribution.pageview_site(URI.parse(Tuist.Environment.app_url()).host || "") do
        unlocalized = Localization.path_without_locale(path)
        locale = path |> String.split("/", trim: true) |> List.first()
        {unlocalized, if(unlocalized != path and locale in Localization.all_locales(), do: locale, else: "")}
      else
        {path, ""}
      end

    {if(page == "/", do: page, else: String.trim_trailing(page, "/")), locale}
  end

  defp decode_query(nil), do: %{}

  defp decode_query(query) do
    URI.decode_query(query)
  rescue
    ArgumentError -> %{}
  end
end
