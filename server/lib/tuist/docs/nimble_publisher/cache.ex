defmodule Tuist.Docs.NimblePublisher.Cache do
  @moduledoc false

  alias Tuist.ContentCache
  alias Tuist.Docs.Loader

  require Logger

  # Loads the page index before the endpoint accepts requests. The scan makes
  # thousands of sequential file server calls, each waiting for a scheduler, so
  # on a busy node it can outlast the load timeout. Pages still load on first
  # request, and a failed preload leaves the index to the next request.
  def start_link(_opts) do
    with {:ok, pid} <- ContentCache.start_link(name: __MODULE__) do
      preload_page_sources()
      {:ok, pid}
    end
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}
  end

  # Loads only the requested locale through the per-page cache. Building every
  # locale at once renders thousands of translated pages in a single load.
  def pages(locale) do
    slugs()
    |> Enum.filter(&(&1 == "/#{locale}" or String.starts_with?(&1, "/#{locale}/")))
    |> Enum.map(&get_page/1)
  end

  def slugs do
    page_sources()
    |> Map.keys()
    |> Enum.sort()
  end

  def get_page(slug) do
    case Map.fetch(page_sources(), slug) do
      {:ok, page_source} ->
        ContentCache.get(__MODULE__, {:page, slug}, fn -> Loader.load_page_source!(page_source) end)

      :error ->
        nil
    end
  end

  def reload do
    ContentCache.reload(__MODULE__)
  end

  defp preload_page_sources do
    page_sources()
  rescue
    error -> Logger.error("Docs page index preload failed: #{Exception.message(error)}")
  end

  defp page_sources do
    ContentCache.get(__MODULE__, :page_sources, &Loader.load_page_sources!/0)
  end
end
