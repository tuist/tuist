defmodule Tuist.Docs.CLI do
  @moduledoc """
  Fetches and caches the CLI spec from the latest GitHub release,
  then generates documentation pages for each CLI command.
  """

  alias Tuist.Docs.CLI.Renderer

  require Logger

  @repo "tuist/tuist"
  @cache_key {:cli_spec_data, 4}
  @ttl to_timeout(hour: 1)
  @headers [{"accept", "application/json"}, {"user-agent", "tuist-server"}]

  def get_pages(opts \\ []) do
    case load(opts) do
      %{pages: pages} -> pages
      nil -> []
    end
  end

  def get_page(slug, opts \\ []) do
    case load(opts) do
      %{pages_by_slug: pages_by_slug} -> Map.get(pages_by_slug, slug)
      nil -> nil
    end
  end

  @doc """
  The newest CLI release, such as `4.220.1`, whose spec the pages show, or nil
  when GitHub could not be read.
  """
  def latest_release(opts \\ []) do
    case load(opts) do
      %{release: release} -> release
      nil -> nil
    end
  end

  def sidebar_items(opts \\ []) do
    case load(opts) do
      %{sidebar_items: items} -> items
      nil -> []
    end
  end

  defp load(opts) do
    cache = Keyword.get(opts, :cache, :tuist)

    case Cachex.get(cache, @cache_key) do
      nil -> fetch_and_cache(cache)
      {:ok, nil} -> fetch_and_cache(cache)
      {:ok, data} -> data
      {:error, _reason} -> nil
      data -> data
    end
  end

  defp fetch_and_cache(cache) do
    case fetch_spec() do
      {:ok, release, spec} ->
        pages = Renderer.build_pages(spec)

        data = %{
          release: release,
          pages: pages,
          pages_by_slug: Map.new(pages, &{&1.slug, &1}),
          sidebar_items: Renderer.build_sidebar(spec)
        }

        Cachex.put(cache, @cache_key, data, ttl: @ttl)
        data

      {:error, reason} ->
        Logger.warning("Failed to fetch CLI spec: #{inspect(reason)}")
        nil
    end
  end

  defp fetch_spec do
    with {:ok, tag} <- fetch_latest_cli_tag(),
         {:ok, spec} <- fetch_spec_json(tag) do
      {:ok, tag, spec}
    end
  end

  defp fetch_latest_cli_tag do
    url = "https://api.github.com/repos/#{@repo}/releases?per_page=100"

    case Req.get(url, headers: @headers) do
      {:ok, %{status: 200, body: releases}} when is_list(releases) ->
        # Pick the highest-semver CLI release rather than the first one GitHub
        # returns: the endpoint is ordered by publish date, so a backport patch
        # published after a newer minor would otherwise win. Bare-semver CLI
        # tags parse as a Version; scoped component tags ("server@1.2.3") don't.
        cli_release =
          releases
          |> Enum.filter(&match?({:ok, _}, Version.parse(&1["tag_name"] || "")))
          |> Enum.max_by(&Version.parse!(&1["tag_name"]), Version, fn -> nil end)

        case cli_release do
          nil -> {:error, :no_cli_release}
          release -> {:ok, release["tag_name"]}
        end

      {:ok, %{status: 200}} ->
        {:error, :invalid_release_response}

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_spec_json(tag) do
    url = "https://github.com/#{@repo}/releases/download/#{tag}/tuist.spec.json"

    case Req.get(url, headers: @headers) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        JSON.decode(body)

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
