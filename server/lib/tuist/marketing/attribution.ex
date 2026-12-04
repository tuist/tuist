defmodule Tuist.Marketing.Attribution do
  @moduledoc """
  Where visitors and new users come from, for Atlas' acquisition funnel.

  Attribution is read only from what a request already carries: the campaign
  parameters of the URL (`utm_*`, or `ref` as a source shorthand) and the
  `Referer` header. Nothing is stored on the visitor's device, not even in the
  session cookie: links carry the campaign from page to page up to the sign-up
  form, and across an identity provider's round trip it waits on the server,
  keyed by the OAuth `state` the round trip already carries. Three records come
  out of it:

    * `Tuist.Marketing.Attribution.Landing`: one anonymous ClickHouse row per
      visit that arrived from a campaign link on another site or app. It holds the
      campaign and landing path only, no visitor identifier.
    * `Tuist.Marketing.Attribution.Pageview`: one anonymous ClickHouse row per
      page a browser rendered on tuist.dev's marketing and documentation pages
      or struo.run, reported by a cookieless beacon after the page rendered,
      so CDN-cached pages are counted too. It stores no IP address or user
      agent, only a daily visitor hash (`visitor_hash/4`) that changes every
      UTC day, so it counts pageviews, visits (entrances) and unique visitors
      per day, never unique people across days.
    * `Tuist.Marketing.Attribution.SignupAttribution`: the first-touch
      campaign or referring site of a user who signed up in the browser,
      stored with the user and deleted with them.

  Atlas joins both with subscriptions to measure landings, signups and
  paying customers per source and campaign.
  """

  alias Tuist.KeyValueStore
  alias Tuist.Marketing.Attribution.Landing
  alias Tuist.Marketing.Attribution.Pageview
  alias Tuist.Marketing.Attribution.SignupAttribution

  @non_human_user_agent ~r/bot|crawl|spider|slurp|preview|headless|fetch|ChatGPT-User|python|curl|wget/i

  @campaign_params %{
    "utm_source" => :source,
    "utm_medium" => :medium,
    "utm_campaign" => :campaign,
    "utm_content" => :content,
    "utm_term" => :term
  }

  @max_length 200

  # Values a visitor's browser supplies end up in rankings that Atlas reads to
  # staff and their agents, so each is held to the shape of the thing it names
  # rather than stored as free text. A page is URL path characters only
  # (unreserved ones, without percent-encoding), a referrer is a host name, and
  # a campaign value is letters (with their combining marks), digits, spaces
  # and the separators campaign links use. Rejected values are dropped, never
  # cleaned into something else.
  @page_path ~r{\A/[A-Za-z0-9._~/-]*\z}
  @host_name ~r/\A[a-z0-9-]+(\.[a-z0-9-]+)*\z/
  @campaign_value ~r/\A[\p{L}\p{M}\p{N} ._~+\-:\/@|]+\z/u

  # Long enough to choose a username after the identity provider returns.
  @held_ttl to_timeout(hour: 1)

  @salt_grace_seconds 600

  def campaign_param_names, do: Map.keys(@campaign_params) ++ ["ref"]

  @doc """
  The campaign a URL's query parameters name, or nil when they name no
  source. `ref` stands in for `utm_source` when that is missing, as on links
  that only carry `?ref=newsletter`.
  """
  def from_params(params) when is_map(params) do
    attribution =
      Map.new(@campaign_params, fn {param, key} -> {key, clean(params[param])} end)

    source = attribution.source || clean(params["ref"])

    if source do
      attribution
      |> Map.put(:source, String.downcase(source))
      |> Map.update!(:medium, &(&1 && String.downcase(&1)))
    end
  end

  def from_params(_params), do: nil

  @doc """
  The host of a `Referer` from another site, without `www.`, or nil when the
  header is missing, unparseable, not a host name or points at `own_host`.
  """
  def external_referrer_host(referer, own_host) when is_binary(referer) do
    with %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) and host != "" <-
           URI.parse(referer),
         host = host |> String.downcase() |> String.replace_prefix("www.", ""),
         true <- byte_size(host) <= @max_length and Regex.match?(@host_name, host),
         false <- host == normalize_host(own_host) do
      host
    else
      _ -> nil
    end
  end

  def external_referrer_host(_referer, _own_host), do: nil

  @doc """
  The campaign parameters of `params`, to carry the campaign along a link.
  """
  def campaign_query(params) when is_map(params) do
    for name <- campaign_param_names(), value = clean(params[name]), into: %{}, do: {name, value}
  end

  def campaign_query(_params), do: %{}

  @doc "`path` with the campaign parameters of `params` added to its query."
  def with_campaign(path, params) do
    case campaign_query(params) do
      query when query == %{} -> path
      query -> path <> if(String.contains?(path, "?"), do: "&", else: "?") <> URI.encode_query(query)
    end
  end

  @doc """
  Keeps a sign-up's campaign on the server for an hour under `key`, while the
  visitor is away at an identity provider. Shared across server instances.
  """
  def hold(key, attribution) when is_list(key) and is_map(attribution) do
    KeyValueStore.put(["signup_attribution" | key], attribution, ttl: @held_ttl, persist_across_deployments: true)
    :ok
  end

  def hold(_key, _attribution), do: :ok

  @doc "The campaign `hold/2` kept under `key`, or nil."
  def held(key) when is_list(key) do
    if Enum.all?(key, &(is_binary(&1) and &1 != "")) do
      KeyValueStore.get(["signup_attribution" | key], persist_across_deployments: true)
    end
  end

  @doc """
  Counts a landing from a campaign link on `site` (tuist.dev, or struo.run
  from its pageview beacon's campaign entrances). Buffered into ClickHouse, so the request does
  not wait on the write.
  """
  def record_landing(%{source: source} = attribution, path, referrer_host, site \\ "tuist.dev") when is_binary(source) do
    Landing.Buffer.insert(%{
      id: UUIDv7.generate(),
      source: source,
      medium: attribution[:medium] || "",
      campaign: attribution[:campaign] || "",
      content: attribution[:content] || "",
      term: attribution[:term] || "",
      referrer_host: referrer_host || "",
      path: truncate(path),
      site: site,
      inserted_at: NaiveDateTime.utc_now()
    })

    :ok
  end

  @doc """
  The sites whose pages the pageview beacon counts: this server's own host
  (tuist.dev in production) and struo.run. Returns the site `host` belongs
  to, without `www.`, or nil for any other host.
  """
  def pageview_site(host) when is_binary(host) do
    host = normalize_host(host)
    if host in [normalize_host(URI.parse(Tuist.Environment.app_url()).host), "struo.run"], do: host
  end

  def pageview_site(_host), do: nil

  @doc """
  Whether `path` is a plain page path the pageview beacon may count: URL path
  characters only, without percent-encoding, at most 200 of them. Anything
  else is free text a visitor typed into the beacon, not a page of the site.
  """
  def page_path?(path) when is_binary(path), do: byte_size(path) <= @max_length and Regex.match?(@page_path, path)
  def page_path?(_path), do: false

  @doc """
  Counts a page a browser rendered on one of `pageview_site/1`'s sites:
  `%{site, path, locale, entrance, referrer_host, attribution, visitor_hash}`.
  `entrance` marks the first page of a visit (no `Referer`, or one from
  another site), `referrer_host` is that other site, `attribution` is the
  campaign the page's URL carried (`from_params/1`), which links carry along
  every page of the visit, and `visitor_hash` is `visitor_hash/4`'s, nil when
  it was unavailable. Buffered into ClickHouse.
  """
  def record_pageview(%{site: site, path: path} = view) when is_binary(site) and is_binary(path) do
    attribution = view[:attribution] || %{}

    Pageview.Buffer.insert(%{
      id: UUIDv7.generate(),
      site: site,
      path: truncate(path),
      locale: view[:locale] || "",
      entrance: view[:entrance] == true,
      referrer_host: view[:referrer_host] || "",
      source: attribution[:source] || "",
      medium: attribution[:medium] || "",
      campaign: attribution[:campaign] || "",
      content: attribution[:content] || "",
      visitor_hash: to_string(view[:visitor_hash]),
      inserted_at: NaiveDateTime.utc_now()
    })

    :ok
  end

  @doc """
  The daily visitor hash of a pageview on `site` from `ip` with `user_agent`
  on the UTC day `date`, or nil when the day's salt is unavailable.

  It is the first 16 bytes, hex-encoded, of SHA-256 over a random salt of the
  day, the site, the address and the user agent, the model Plausible and
  Fathom use. Neither the address nor the user agent is stored, and the salt
  is created once per day in shared Redis (`SET NX`, so every server instance
  uses the winner's) and expires shortly after the day ends. Once it is gone,
  nobody can recompute the hash from a guessed address, and the same browser
  hashes differently on the next day, so hashes count unique visitors per day
  only.

  Without shared Redis there is no salt every instance agrees on, and a salt
  of one instance would count one visitor once per instance, so the pageview
  is recorded without a hash instead.
  """
  def visitor_hash(site, ip, user_agent, date \\ Date.utc_today())

  def visitor_hash(site, ip, user_agent, date) when is_binary(site) and is_binary(ip) and is_binary(user_agent) do
    case daily_salt(date) do
      {:ok, salt} ->
        :sha256
        |> :crypto.hash([salt, 0, site, 0, ip, 0, user_agent])
        |> binary_part(0, 16)
        |> Base.encode16(case: :lower)

      {:error, _reason} ->
        nil
    end
  end

  def visitor_hash(_site, _ip, _user_agent, _date), do: nil

  defp daily_salt(date) do
    # Kept until a while after the day ends, so a view sent just before
    # midnight still finds it.
    expires_at = DateTime.new!(Date.add(date, 1), ~T[00:00:00], "Etc/UTC")
    ttl = max(DateTime.diff(expires_at, DateTime.utc_now()), 0) + @salt_grace_seconds

    case KeyValueStore.put_new(
           ["marketing_pageview_salt", Date.to_iso8601(date)],
           :crypto.strong_rand_bytes(32),
           ttl: to_timeout(second: ttl),
           persist_across_deployments: true
         ) do
      {:ok, salt} when is_binary(salt) and byte_size(salt) == 32 -> {:ok, salt}
      {:ok, _other} -> {:error, :invalid_salt}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Whether a `User-Agent` looks like a person's browser: previews, crawlers,
  agents fetching on someone's behalf and missing agents are not visits.
  This is a heuristic, not proof of a human.
  """
  def human_user_agent?(user_agent) when is_binary(user_agent),
    do: user_agent != "" and not Regex.match?(@non_human_user_agent, user_agent)

  def human_user_agent?(_user_agent), do: false

  @doc """
  The changeset that stores a new user's first touch, the map `from_params/1`
  returned.
  """
  def signup_changeset(user_id, attrs) do
    SignupAttribution.changeset(%SignupAttribution{user_id: user_id}, attrs)
  end

  defp clean(value) when is_binary(value) do
    value =
      value
      |> String.replace(~r/[[:cntrl:]]/u, "")
      |> String.trim()
      |> truncate()

    if Regex.match?(@campaign_value, value), do: value
  end

  defp clean(_value), do: nil

  # Postgres limits `varchar(255)` by code points, and one grapheme can hold
  # many (combining marks, emoji sequences), so cut by code points.
  defp truncate(value), do: value |> String.codepoints() |> Enum.take(@max_length) |> Enum.join()

  defp normalize_host(host) when is_binary(host), do: host |> String.downcase() |> String.replace_prefix("www.", "")
  defp normalize_host(_host), do: nil
end
