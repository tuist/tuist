defmodule Condukt.Compactor.ToolResultPruneTest do
  use ExUnit.Case, async: true

  alias Condukt.Compactor.ToolResultPrune
  alias Condukt.Message

  defp tool_call_msg(id, name \\ "read", args \\ %{}) do
    Message.assistant([{:tool_call, id, name, args}])
  end

  test "elides oversized old tool results and keeps recent ones intact" do
    big = String.duplicate("x", 5_000)

    messages = [
      Message.user("u"),
      tool_call_msg("a"),
      Message.tool_result("a", big),
      tool_call_msg("b"),
      Message.tool_result("b", big),
      tool_call_msg("c"),
      Message.tool_result("c", big)
    ]

    {:ok, pruned} = ToolResultPrune.compact(messages, keep_recent: 1, max_size: 1_000)

    [_, _, a_result, _, b_result, _, c_result] = pruned

    assert a_result.content =~ "<elided"
    assert b_result.content =~ "<elided"
    assert c_result.content == big
  end

  test "sizes an error result as the model sees it instead of crashing" do
    messages = [
      Message.user("u"),
      tool_call_msg("a"),
      Message.tool_result("a", {:error, String.duplicate("e", 5_000)}),
      tool_call_msg("b"),
      Message.tool_result("b", {:error, "Offset 816 is beyond end of file"}),
      tool_call_msg("c"),
      Message.tool_result("c", "recent")
    ]

    {:ok, pruned} = ToolResultPrune.compact(messages, keep_recent: 1, max_size: 1_000)

    [_, _, big_error, _, small_error, _, _] = pruned

    assert big_error.content =~ "<elided"
    assert small_error.content == {:error, "Offset 816 is beyond end of file"}
  end

  test "after a context-length rejection, elides oversized recent tool results too" do
    big = String.duplicate("x", 5_000)

    messages = [
      Message.user("u"),
      tool_call_msg("a"),
      Message.tool_result("a", big),
      tool_call_msg("b"),
      Message.tool_result("b", "tiny")
    ]

    {:ok, pruned} = ToolResultPrune.compact(messages, keep_recent: 5, max_size: 1_000, context_overflow: true)

    assert [_, _, %{content: "<elided: 5000 bytes>"}, _, %{content: "tiny"}] = pruned
  end

  test "leaves small tool results alone even when out of the recent window" do
    messages = [
      tool_call_msg("a"),
      Message.tool_result("a", "tiny"),
      tool_call_msg("b"),
      Message.tool_result("b", "tiny"),
      tool_call_msg("c"),
      Message.tool_result("c", "tiny")
    ]

    {:ok, pruned} = ToolResultPrune.compact(messages, keep_recent: 1, max_size: 1_000)

    assert Enum.all?(pruned, fn
             %Message{role: :tool_result, content: c} -> c == "tiny"
             _ -> true
           end)
  end

  test "encodes non-binary tool result content before measuring size" do
    payload = %{"data" => String.duplicate("y", 5_000)}

    messages = [
      tool_call_msg("a"),
      Message.tool_result("a", payload),
      tool_call_msg("b"),
      Message.tool_result("b", "recent")
    ]

    {:ok, [_, a_result, _, b_result]} =
      ToolResultPrune.compact(messages, keep_recent: 1, max_size: 1_000)

    assert a_result.content =~ "<elided"
    assert b_result.content == "recent"
  end

  # A session feeds each compacted history into its next request. Already sent
  # messages must change only when a batch is elided, so a provider's prompt
  # cache can serve the requests in between.
  test "elides old tool results a batch at a time" do
    big = String.duplicate("x", 5_000)

    {_history, changed} =
      Enum.reduce(1..12, {[], []}, fn i, {history, changed} ->
        id = "c#{i}"

        {:ok, next} =
          ToolResultPrune.compact(history ++ [tool_call_msg(id), Message.tool_result(id, big)], keep_recent: 3)

        {next, if(Enum.take(next, length(history)) == history, do: changed, else: [i | changed])}
      end)

    assert Enum.reverse(changed) == [4, 7, 10]
  end

  test "keeps between keep_recent - batch + 1 and keep_recent results intact" do
    big = String.duplicate("x", 5_000)
    messages = Enum.flat_map(1..4, fn i -> [tool_call_msg("c#{i}"), Message.tool_result("c#{i}", big)] end)

    intact = fn opts ->
      {:ok, pruned} = ToolResultPrune.compact(messages, opts)
      Enum.count(pruned, &(&1.role == :tool_result and &1.content == big))
    end

    assert intact.(keep_recent: 3) == 1
    assert intact.(keep_recent: 3, batch: 2) == 2
    assert intact.(keep_recent: 3, batch: 0) == 3
  end
end
