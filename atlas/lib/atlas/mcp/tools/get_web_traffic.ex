defmodule Atlas.MCP.Tools.GetWebTraffic do
  @moduledoc "Reads the traffic of tuist.dev and struo.run per page, blog post, referring site and campaign."

  use Atlas.MCP.Tool,
    name: "get_web_traffic",
    schema: %{
      "type" => "object",
      "required" => ["start_date", "end_date"],
      "properties" => %{
        "start_date" => %{"type" => "string", "format" => "date", "description" => "First day (UTC), YYYY-MM-DD."},
        "end_date" => %{"type" => "string", "format" => "date", "description" => "Last day (UTC), inclusive."},
        "site" => %{
          "type" => "string",
          "enum" => Atlas.WebTraffic.sites(),
          "description" => "Only this site. Omit for both."
        },
        "limit" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 100,
          "description" => "Rows per ranking (pages, blog posts, referrers, campaigns). Default 25."
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["sites", "excluded", "series", "pages", "blog_posts", "referrers", "campaigns"],
      "properties" => %{
        "sites" => %{"type" => "array", "items" => %{"type" => "object"}},
        "excluded" => %{"type" => "object"},
        "series" => %{"type" => "array", "items" => %{"type" => "object"}},
        "pages" => %{"type" => "array", "items" => %{"type" => "object"}},
        "blog_posts" => %{"type" => "array", "items" => %{"type" => "object"}},
        "referrers" => %{"type" => "array", "items" => %{"type" => "object"}},
        "campaigns" => %{"type" => "array", "items" => %{"type" => "object"}}
      }
    }

  alias Atlas.MCP.Tools.TuistPostgres
  alias Atlas.WebTraffic

  @max_days 366

  @impl EMCP.Tool
  def description do
    "Read the human website traffic of tuist.dev (marketing and documentation pages) and struo.run for a date range. " <>
      "pageviews are pages a browser rendered; visits are entrances (a pageview with no referrer or one from another " <>
      "site). There are no unique visitors: nothing identifies a person, so the same person returning is another visit. " <>
      "Bots are filtered heuristically (declared crawlers, previews, scripts, automated browsers, per-address rate " <>
      "limits), not verified. Internal smoke-test campaigns and scraper/GitHub-mirror referrers are left out of every " <>
      "figure and reported under excluded. Returns per site the totals, the equally long period before (previous_*), " <>
      "tracking_since and comparable (false when the earlier period predates tracking, so a jump is not growth); a daily " <>
      "series; and rankings of pages (pageviews, and visits that landed on them), blog_posts (paths under /blog/, each " <>
      "with first_seen), referrers and campaigns (utm_source/medium/campaign/content of entrances). tuist.dev paths are " <>
      "unlocalized (/ko/blog/x counts as /blog/x). Read-only."
  end

  def execute(_conn, args) do
    with :ok <- TuistPostgres.ensure_available(),
         {:ok, range} <- range(args),
         {:ok, report} <- WebTraffic.report(range, site: site(args), limit: limit(args)) do
      {:ok, json(report)}
    else
      {:error, :not_configured} -> {:error, "The Tuist server is not reachable from this environment."}
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, _reason} -> {:error, "The Tuist server could not measure web traffic."}
    end
  end

  defp range(%{"start_date" => start_date, "end_date" => end_date})
       when is_binary(start_date) and is_binary(end_date) do
    with {:ok, start_date} <- Date.from_iso8601(start_date),
         {:ok, end_date} <- Date.from_iso8601(end_date),
         diff when diff >= 0 and diff < @max_days <- Date.diff(end_date, start_date) do
      {:ok, {start_date, end_date}}
    else
      _ -> {:error, "start_date and end_date must be YYYY-MM-DD dates, in order, at most #{@max_days} days apart."}
    end
  end

  defp range(_args), do: {:error, "start_date and end_date are required."}

  defp site(%{"site" => site}) when is_binary(site), do: if(site in WebTraffic.sites(), do: site)
  defp site(_args), do: nil

  defp limit(%{"limit" => limit}) when is_integer(limit), do: limit
  defp limit(_args), do: 25

  defp json(%Date{} = date), do: Date.to_iso8601(date)
  defp json(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp json(value) when is_map(value), do: Map.new(value, fn {key, value} -> {to_string(key), json(value)} end)
  defp json(value) when is_list(value), do: Enum.map(value, &json/1)
  defp json(value), do: value
end
