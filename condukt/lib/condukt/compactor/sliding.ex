defmodule Condukt.Compactor.Sliding do
  @moduledoc """
  Keeps at most the last N messages of the conversation.

  Once the history grows past `:keep`, Sliding drops `:batch` messages more
  than it needs to, keeping `keep - batch`. The history then starts with the
  same message for the next `batch` requests, so providers that cache a
  repeated prompt prefix keep serving it from cache. Trimming one message per
  request would change the start of every request and miss that cache each
  time.

  Tool results whose originating tool call has been dropped are also removed,
  since most providers reject orphaned tool results.

  ## Options

  - `:keep` - the most trailing messages to retain (default: `20`).
  - `:batch` - how many messages below `:keep` to cut to once it is exceeded
    (default: half of `:keep`). At least one message is kept unless `:keep`
    is `0`. `0` trims to exactly `:keep` on every request.

  When a native session compacts because the provider rejected a request as
  too long, it passes `context_overflow: true`. Sliding then keeps half as
  many messages as it otherwise would (half of `:keep`, or half of a shorter
  history), and at least one. That window starts before a batch of tool
  results rather than inside it, so recent tool calls keep their results.

  ## Example

      MyApp.Agent.start_link(
        compactor: {Condukt.Compactor.Sliding, keep: 40}
      )
  """

  @behaviour Condukt.Compactor

  alias Condukt.Message

  @default_keep 20

  @impl true
  def compact(messages, opts) do
    keep = Keyword.get(opts, :keep, @default_keep)

    cond do
      opts[:context_overflow] -> {:ok, trim(messages, overflow_keep(messages, keep))}
      length(messages) <= keep -> {:ok, messages}
      true -> {:ok, trim(messages, max(keep - Keyword.get(opts, :batch, div(keep, 2)), min(keep, 1)))}
    end
  end

  defp trim(messages, count) do
    messages
    |> Enum.take(-count)
    |> drop_orphaned_tool_results()
  end

  defp overflow_keep(messages, keep) do
    count = length(messages)
    cut = count - max(div(min(keep, count), 2), 1)

    batch =
      messages |> Enum.take(cut + 1) |> Enum.reverse() |> Enum.take_while(&(&1.role == :tool_result)) |> length()

    count - max(cut - batch, 0)
  end

  defp drop_orphaned_tool_results(messages) do
    valid_ids = tool_call_ids(messages)

    Enum.reject(messages, fn
      %Message{role: :tool_result, tool_call_id: id} ->
        not MapSet.member?(valid_ids, id)

      _ ->
        false
    end)
  end

  defp tool_call_ids(messages) do
    messages
    |> Enum.flat_map(fn
      %Message{role: :assistant, content: blocks} when is_list(blocks) ->
        for {:tool_call, id, _name, _args} <- blocks, do: id

      _ ->
        []
    end)
    |> MapSet.new()
  end
end
