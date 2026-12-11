defmodule Atlas.Slack.URLContent do
  @moduledoc false

  use Condukt.Tool

  alias Atlas.Moodboard.SafeHTTP
  alias Atlas.URL, as: AtlasURL

  @max_content_chars 12_000
  # The page is read whole before its text is cut to @max_content_chars, and
  # script-heavy HTML runs well past SafeHTTP's 2 MB preview default.
  @max_body_bytes 10_000_000
  @request_timeout 10_000

  @impl true
  def name, do: "fetch_url_content"

  @impl true
  def description do
    """
    Fetch and read the text content of a public URL. Use this when a reply
    depends on the contents of a linked page or document. This only supports
    public HTML, plain text, markdown, XML, and JSON resources.
    """
  end

  @impl true
  def parameters do
    %{
      type: "object",
      required: ["url"],
      properties: %{
        url: %{type: "string", minLength: 1, description: "The public http or https URL to read."}
      }
    }
  end

  @impl true
  def call(%{"url" => url}, _context) do
    fetch(url)
  end

  # Fetch through SafeHTTP, which resolves the host, rejects any private or
  # reserved answer, and connects to the address it checked, on every redirect.
  # Checking the URL string alone let a public-looking name (or a redirect to
  # one) reach in-cluster services. SafeHTTP speaks HTTPS only, so http:// links
  # are upgraded rather than read in plain text.
  def fetch(url) when is_binary(url) do
    with {:ok, uri} <- AtlasURL.validate_public(url),
         {:ok, response} <- request(URI.to_string(upgrade_to_https(uri)), uri.scheme == "http") do
      normalize_response(response)
    end
  end

  def fetch(_url), do: {:error, "Provide a valid http or https URL."}

  defp upgrade_to_https(%URI{scheme: "http"} = uri), do: %{uri | scheme: "https", port: 443}
  defp upgrade_to_https(uri), do: uri

  defp request(url, upgraded?) do
    case SafeHTTP.fetch(url, timeout: @request_timeout, max_bytes: @max_body_bytes) do
      {:ok, response} ->
        {:ok, response}

      {:error, :unsafe_url} ->
        {:error,
         "Atlas will not fetch this URL: it, or a page it redirects to, is not a well-formed public HTTPS address on a public network host."}

      {:error, :fetch_failed} when upgraded? ->
        {:error, "Atlas reads pages over HTTPS only, and #{url} could not be fetched."}

      {:error, :redirect_rejected} ->
        {:error, "Too many redirects, or a redirect without a location, while fetching #{url}."}

      {:error, :dns_unavailable} ->
        {:error, "Could not resolve the host of #{url}."}

      {:error, reason} ->
        {:error, "Could not fetch the URL: #{inspect(reason)}."}
    end
  end

  defp normalize_response(%{status: status} = response) when status >= 200 and status < 300 do
    content_type = normalized_content_type(response)

    with {:ok, title, content} <- extract_content(String.replace_invalid(response.body), content_type) do
      {content, truncated?} = truncate_content(content)

      {:ok,
       %{
         final_url: response.url,
         content_type: content_type || "unknown",
         title: blank_to_nil(title),
         content: content,
         truncated: truncated?,
         redirects_followed: response.redirects
       }}
    end
  end

  defp normalize_response(%{status: status, url: url}) do
    {:error, "Received HTTP #{status} while fetching #{url}."}
  end

  defp extract_content(body, content_type)
       when content_type in [nil, "text/plain", "text/markdown", "text/x-markdown", "application/xml", "text/xml"] do
    readable_result(nil, normalize_plain_text(body))
  end

  defp extract_content(body, content_type) when content_type in ["text/html", "application/xhtml+xml"] do
    {title, content} = extract_html(body)
    readable_result(title, content)
  end

  defp extract_content(body, "application/json") do
    content =
      with {:ok, decoded} <- Jason.decode(body),
           {:ok, json} <- Jason.encode(decoded, pretty: true) do
        json
      else
        _ -> body
      end

    readable_result(nil, normalize_plain_text(content))
  end

  defp extract_content(_response, nil) do
    {:error, "The URL did not return a supported text content type."}
  end

  defp extract_content(_response, content_type) do
    {:error,
     "Unsupported content type #{content_type}. Only public HTML, plain text, markdown, XML, and JSON are supported."}
  end

  defp readable_result(title, content) do
    case blank_to_nil(content) do
      nil -> {:error, "The URL did not contain readable text content."}
      readable -> {:ok, title, readable}
    end
  end

  defp extract_html(html) do
    title =
      Regex.run(~r/<title\b[^>]*>(.*?)<\/title>/is, html, capture: :all_but_first)
      |> List.first()
      |> decode_html_entities()
      |> normalize_inline_text()

    content =
      html
      |> strip_tag_contents("script")
      |> strip_tag_contents("style")
      |> strip_tag_contents("noscript")
      |> then(&Regex.replace(~r/<li\b[^>]*>/i, &1, "\n- "))
      |> then(&Regex.replace(~r/<br\s*\/?>/i, &1, "\n"))
      |> then(
        &Regex.replace(
          ~r/<\/(p|div|section|article|aside|header|footer|nav|tr|table|ul|ol|h[1-6])>/i,
          &1,
          "\n"
        )
      )
      |> then(&Regex.replace(~r/<!--.*?-->/s, &1, ""))
      |> then(&Regex.replace(~r/<[^>]+>/, &1, " "))
      |> decode_html_entities()
      |> normalize_plain_text()

    {title, content}
  end

  defp strip_tag_contents(html, tag) do
    Regex.replace(~r/<#{tag}\b[^>]*>.*?<\/#{tag}>/is, html, "")
  end

  defp truncate_content(content) when is_binary(content) do
    truncated? = String.length(content) > @max_content_chars
    {String.slice(content, 0, @max_content_chars), truncated?}
  end

  defp normalized_content_type(%{headers: headers}) do
    case List.keyfind(headers, "content-type", 0) do
      nil -> nil
      {_, value} -> value |> String.downcase() |> String.split(";", parts: 2) |> List.first() |> String.trim()
    end
  end

  defp normalize_plain_text(text) when is_binary(text) do
    text
    |> String.replace("\r\n", "\n")
    |> String.replace("\r", "\n")
    |> String.replace("\u00A0", " ")
    |> String.split("\n")
    |> Enum.map(&normalize_inline_text/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
    |> String.trim()
  end

  defp normalize_inline_text(nil), do: nil

  defp normalize_inline_text(text) when is_binary(text) do
    text
    |> String.replace(~r/\s+/u, " ")
    |> String.replace(~r/\s+([.,;:!?])/u, "\\1")
    |> String.trim()
    |> blank_to_nil()
  end

  defp decode_html_entities(nil), do: nil

  defp decode_html_entities(text) when is_binary(text) do
    text
    |> decode_numeric_entities(~r/&#(\d+);/, 10)
    |> decode_numeric_entities(~r/&#x([0-9a-fA-F]+);/, 16)
    |> String.replace("&nbsp;", " ")
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
  end

  defp decode_numeric_entities(text, regex, base) do
    Regex.replace(regex, text, fn _match, codepoint ->
      codepoint
      |> String.to_integer(base)
      |> maybe_codepoint()
    end)
  end

  defp maybe_codepoint(codepoint) when codepoint in 0..0x10FFFF do
    <<codepoint::utf8>>
  rescue
    ArgumentError -> ""
  end

  defp maybe_codepoint(_codepoint), do: ""

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
