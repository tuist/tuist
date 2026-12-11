defmodule Atlas.MCP.Tools.BrowseUrl do
  @moduledoc """
  Open a URL in a real headless browser and return its rendered text content.

  Use this when a page needs JavaScript to produce its content: SPAs,
  client-side dashboards, sites that gate content behind framework hydration,
  or anything where `search_web` snippets are too thin. Prefer
  `fetch_url_content` for plain HTML, markdown, or JSON since it's faster
  and cheaper.

  Returns the post-JS title, the final URL after redirects, and the visible
  text content (truncated to a reasonable size).
  """

  use Atlas.MCP.Tool,
    name: "browse_url",
    schema: %{
      "type" => "object",
      "required" => ["url"],
      "properties" => %{
        "url" => %{
          "type" => "string",
          "minLength" => 1,
          "description" => "Public http or https URL to open in a headless browser."
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "additionalProperties" => false,
      "required" => ["title", "url", "content", "truncated"],
      "properties" => %{
        "title" => %{"type" => ["string", "null"]},
        "url" => %{"type" => "string"},
        "content" => %{"type" => "string"},
        "truncated" => %{"type" => "boolean"}
      }
    }

  alias Atlas.Browser
  alias Atlas.Moodboard.Resolver
  alias Atlas.Moodboard.SafeHTTP
  alias Atlas.URL, as: AtlasURL

  @private_host "This URL points to a local or private network host, which Atlas will not fetch."

  @impl EMCP.Tool
  def description, do: @moduledoc

  # Chrome resolves names itself, so the URL string alone says nothing about
  # where it connects. Check what the host resolves to before navigating, and
  # check the page's final address before returning its text, so a redirect to
  # an internal host is not read either. This is best effort: Chrome's own
  # lookup is not pinned to the checked address, so a rebinding DNS name and
  # subresource requests are not covered. Only a pinning egress proxy or a
  # network policy for Chrome closes that.
  def execute(_conn, %{"url" => url}) when is_binary(url) do
    with {:ok, uri} <- public_destination(url),
         {:ok, rendered} <- render(uri),
         :ok <- check_final_url(rendered.url) do
      {:ok, rendered}
    else
      {:error, :browser_pool_not_started} ->
        {:error, "The headless browser pool is not running in this environment."}

      {:error, reason} ->
        {:error, format_error(reason)}
    end
  end

  def execute(_conn, _args), do: {:error, "url is required."}

  defp public_destination(url) do
    with {:ok, uri} <- AtlasURL.validate_public(url) do
      case Resolver.resolve(uri.host) do
        {:ok, addresses} ->
          if Enum.all?(addresses, &SafeHTTP.public_address?/1), do: {:ok, uri}, else: {:error, @private_host}

        {:error, :dns_unavailable} ->
          {:error, "Could not resolve the host of #{url}."}
      end
    end
  end

  defp check_final_url(final_url) do
    case public_destination(final_url) do
      {:ok, _uri} -> :ok
      {:error, _reason} -> {:error, "The page ended at #{final_url}, which is not a public address Atlas will read."}
    end
  end

  defp render(uri), do: Browser.render(URI.to_string(uri))

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)
end
