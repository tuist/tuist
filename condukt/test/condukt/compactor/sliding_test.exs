defmodule Condukt.Compactor.SlidingTest do
  use ExUnit.Case, async: true

  alias Condukt.Compactor.Sliding
  alias Condukt.Message

  defp tool_call_msg(id, name \\ "read", args \\ %{}) do
    Message.assistant([{:tool_call, id, name, args}])
  end

  test "returns messages unchanged when below the keep threshold" do
    messages = for i <- 1..5, do: Message.user("hi #{i}")
    assert {:ok, ^messages} = Sliding.compact(messages, keep: 10)
  end

  test "cuts a batch below :keep once the history grows past it" do
    messages = for i <- 1..30, do: Message.user("hi #{i}")
    {:ok, kept} = Sliding.compact(messages, keep: 5, batch: 2)

    assert Enum.map(kept, & &1.content) == ["hi 28", "hi 29", "hi 30"]
  end

  test "with batch 0, keeps exactly :keep messages" do
    messages = for i <- 1..30, do: Message.user("hi #{i}")
    {:ok, kept} = Sliding.compact(messages, keep: 5, batch: 0)

    assert Enum.map(kept, & &1.content) == ["hi 26", "hi 27", "hi 28", "hi 29", "hi 30"]
  end

  # A session feeds each compacted history into its next request. The first
  # message must change only when a batch is cut, so a provider's prompt
  # cache can serve the requests in between.
  test "changes the start of a growing history only once per batch" do
    {_history, requests} =
      Enum.reduce(1..40, {[], []}, fn i, {history, requests} ->
        {:ok, history} = Sliding.compact(history ++ [Message.user("hi #{i}")], keep: 10, batch: 4)
        {history, [{i, hd(history).content, length(history)} | requests]}
      end)

    requests = Enum.reverse(requests)
    cuts = for {{_, a, _}, {i, b, _}} <- Enum.zip(requests, tl(requests)), a != b, do: i

    # Past 10 messages it cuts to 6, which grow back to 10 over the next 4 requests.
    assert cuts == [11, 16, 21, 26, 31, 36]
    assert requests |> Enum.map(&elem(&1, 2)) |> Enum.max() == 10
  end

  describe "after a context-length rejection" do
    test "keeps half of :keep" do
      messages = for i <- 1..30, do: Message.user("hi #{i}")
      {:ok, kept} = Sliding.compact(messages, keep: 10, context_overflow: true)
      assert Enum.map(kept, & &1.content) == ["hi 26", "hi 27", "hi 28", "hi 29", "hi 30"]
    end

    test "keeps half of a history shorter than :keep, and at least one message" do
      messages = for i <- 1..7, do: Message.user("hi #{i}")
      {:ok, kept} = Sliding.compact(messages, keep: 20, context_overflow: true)
      assert Enum.map(kept, & &1.content) == ["hi 5", "hi 6", "hi 7"]

      single = [Message.user("only")]
      assert Sliding.compact(single, keep: 20, context_overflow: true) == {:ok, single}
    end

    test "starts before a batch of tool results instead of orphaning it" do
      call =
        Message.assistant([
          {:tool_call, "x", "read", %{}},
          {:tool_call, "y", "read", %{}},
          {:tool_call, "z", "read", %{}}
        ])

      results = for id <- ["x", "y", "z"], do: Message.tool_result(id, "result #{id}")
      messages = [Message.user("u1"), Message.assistant("a1"), Message.user("u2"), call | results]

      assert Sliding.compact(messages, keep: 20, context_overflow: true) == {:ok, [call | results]}
    end
  end

  test "keeps 20 messages at most and cuts to 10 by default" do
    assert {:ok, kept} = Sliding.compact(for(i <- 1..20, do: Message.user("hi #{i}")), [])
    assert length(kept) == 20

    assert {:ok, kept} = Sliding.compact(for(i <- 1..21, do: Message.user("hi #{i}")), [])
    assert length(kept) == 10
  end
end
