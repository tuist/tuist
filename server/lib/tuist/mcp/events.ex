defmodule Tuist.MCP.Events do
  @moduledoc """
  The Model Context Protocol event subscription entry point.
  """

  alias Tuist.MCP.Events.Catalog
  alias Tuist.MCP.Events.Subscriptions

  defdelegate list(), to: Catalog
  defdelegate subscribe(conn, params), to: Subscriptions
  defdelegate unsubscribe(conn, params), to: Subscriptions

  def extension?(%{
        "_meta" => %{
          "io.modelcontextprotocol/clientCapabilities" => %{
            "extensions" => %{"io.modelcontextprotocol/events" => settings}
          }
        }
      })
      when is_map(settings), do: true

  def extension?(_params), do: false
end
