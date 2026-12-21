defmodule Condukt.HistoryTest do
  use ExUnit.Case, async: true

  alias Condukt.History
  alias Condukt.Test.LLMProvider
  alias ReqLLM.Message
  alias ReqLLM.ToolCall

  defmodule Source do
    @behaviour Condukt.History

    @impl true
    def search(query, opts) do
      visible(opts, fn entries ->
        entries
        |> Enum.filter(fn entry ->
          String.contains?(String.downcase(entry.text), String.downcase(query)) and
            (is_nil(opts[:before_seq]) or entry.seq < opts[:before_seq])
        end)
        |> Enum.sort_by(& &1.seq, :desc)
        |> Enum.take(opts[:limit])
      end)
    end

    @impl true
    def read(first, last, opts) do
      visible(opts, fn entries ->
        entries
        |> Enum.filter(&(&1.seq >= first and &1.seq <= last))
        |> Enum.sort_by(& &1.seq)
        |> Enum.take(opts[:limit])
      end)
    end

    defp visible(opts, select) do
      Agent.get(opts[:store], fn state ->
        if state.allowed do
          {:ok, state.entries |> Enum.filter(&(&1.scope == opts[:scope])) |> select.()}
        else
          {:error, "sensitive source error that must not reach the model"}
        end
      end)
    end
  end

  defmodule InvalidSource do
    @behaviour Condukt.History

    @impl true
    def search(_query, opts), do: {:ok, opts[:entries]}
    @impl true
    def read(_first, _last, opts), do: {:ok, opts[:entries]}
  end

  defmodule RaisingSource do
    @behaviour Condukt.History

    @impl true
    def search(_query, _opts), do: raise("private database query and credentials")
    @impl true
    def read(_first, _last, _opts), do: raise("private authorization details")
  end

  defmodule FailingSource do
    @behaviour Condukt.History

    @impl true
    def search(_query, opts), do: fail(opts)
    @impl true
    def read(_first, _last, opts), do: fail(opts)

    defp fail(opts) do
      case opts[:failure] do
        :exit ->
          GenServer.call(opts[:store], {:query, "PRIVATE_QUERY_MARKER"})

        :throw ->
          throw({:unauthorized, "PRIVATE_QUERY_MARKER"})

        :wait ->
          send(opts[:test_pid], {:source_waiting, self()})
          receive do: (:never -> {:ok, []})
      end
    end
  end

  test "a native tool loop retrieves missing evidence and its later correction without crossing scope" do
    entries = [
      %{seq: 1, scope: :one, text: "Deployment identifier is release-old-17."},
      %{seq: 3, scope: :one, text: "Correction: deployment identifier is release-new-93."},
      %{seq: 4, scope: :two, text: "Deployment identifier is private-release-52."}
    ]

    {_store, [search, read]} = tools(entries)

    search_call = ToolCall.new("search", "history_search", JSON.encode!(%{query: "deployment"}))
    read_call = ToolCall.new("read", "history_read", JSON.encode!(%{from_seq: 1, to_seq: 3}))

    {model, model_id} =
      LLMProvider.model([
        LLMProvider.response(%Message{role: :assistant, content: [], tool_calls: [search_call]}, :tool_calls),
        LLMProvider.response(%Message{role: :assistant, content: [], tool_calls: [read_call]}, :tool_calls),
        LLMProvider.text_response("release-new-93")
      ])

    assert {:ok, "release-new-93"} =
             Condukt.AnonymousRun.run("What was the corrected deployment identifier?",
               model: model,
               tools: [search, read]
             )

    assert_receive {LLMProvider, :request, ^model_id, initial, opts}
    refute Enum.map_join(initial.messages, "", &text/1) =~ "release-old-17"
    refute Enum.map_join(initial.messages, "", &text/1) =~ "release-new-93"
    assert Enum.map(opts[:tools], & &1.name) == ["history_search", "history_read"]
    assert_receive {LLMProvider, :request, ^model_id, after_search, _opts}
    assert text(List.last(after_search.messages)) =~ "release-new-93"
    assert_receive {LLMProvider, :request, ^model_id, after_read, _opts}

    results = Enum.filter(after_read.messages, &(&1.role == :tool))
    assert length(results) == 2
    read_result = results |> List.last() |> text() |> JSON.decode!()

    assert Enum.map(read_result["messages"], &{&1["seq"], &1["text"]}) == [
             {1, "Deployment identifier is release-old-17."},
             {3, "Correction: deployment identifier is release-new-93."}
           ]

    refute Enum.map_join(after_read.messages, "", &text/1) =~ "private-release-52"
  end

  test "search is literal and pages newest-first across gaps" do
    entries = for seq <- 1..13, do: %{seq: seq * 2, scope: :one, text: "Match A.B%_ #{seq}"}
    {store, [search, _read]} = tools([%{seq: 27, scope: :one, text: "axbXX"} | entries])

    first = result(search, %{"query" => "a.b%_"})
    assert Enum.map(first["messages"], & &1["seq"]) == [26, 24, 22, 20, 18, 16, 14, 12, 10, 8]
    assert first["more"]
    assert first["next_before_seq"] == 8

    # Retention may remove an entry between pages; no cursor can revive it.
    Agent.update(store, &%{&1 | entries: Enum.reject(&1.entries, fn entry -> entry.seq == 4 end)})
    second = result(search, %{"query" => "a.b%_", "before_seq" => first["next_before_seq"]})
    assert Enum.map(second["messages"], & &1["seq"]) == [6, 2]
    refute second["more"]
    assert second["next_before_seq"] == nil
    assert result(search, %{"query" => "absent"})["messages"] == []
  end

  test "read ranges are inclusive, chronological and independently paginated" do
    entries = for seq <- [1, 3, 4, 7, 9, 10, 14], do: %{seq: seq, scope: :one, text: "message #{seq}"}
    {_store, [_search, read]} = tools(entries)

    first = result(read, %{"from_seq" => 3, "to_seq" => 14})
    assert Enum.map(first["messages"], & &1["seq"]) == [3, 4, 7, 9, 10]
    assert first["next_from_seq"] == 14
    second = result(read, %{"from_seq" => first["next_from_seq"], "to_seq" => 14})
    assert [%{"seq" => 14, "text" => "message 14", "next_offset" => nil}] = second["messages"]
    assert second["next_from_seq"] == nil
    assert result(read, %{"from_seq" => 11, "to_seq" => 13})["messages"] == []
  end

  test "snippets surround matches and Unicode continuations reconstruct the original text" do
    text = String.duplicate("é", 1599) <> "NEEDLE" <> String.duplicate("🦀", 801)
    {_store, [search, read]} = tools([%{seq: 7, scope: :one, text: text}])

    assert [%{"snippet" => snippet, "offset" => offset}] = result(search, %{"query" => "needle"})["messages"]
    assert snippet =~ "NEEDLE"
    assert offset > 0
    assert byte_size(snippet) <= 600

    first = result(read, %{"from_seq" => 7, "to_seq" => 7}) |> then(&hd(&1["messages"]))
    assert byte_size(first["text"]) == 3000

    second =
      result(read, %{"from_seq" => 7, "to_seq" => 7, "offset" => first["next_offset"]}) |> then(&hd(&1["messages"]))

    assert byte_size(second["text"]) == 3000

    third =
      result(read, %{"from_seq" => 7, "to_seq" => 7, "offset" => second["next_offset"]}) |> then(&hd(&1["messages"]))

    assert third["next_offset"] == nil
    assert first["text"] <> second["text"] <> third["text"] == text

    partial = result(read, %{"from_seq" => 7, "to_seq" => 7, "offset" => 1}) |> then(&hd(&1["messages"]))
    assert partial["offset"] == 2
    assert String.valid?(partial["text"])
  end

  test "escaped output stays bounded and row pagination loses no entries" do
    entries = for seq <- 1..6, do: %{seq: seq, scope: :one, text: String.duplicate(<<1>>, 3000)}
    {_store, [_search, read]} = tools(entries)

    pages =
      for seq <- 1..6 do
        assert {:ok, json} = read.call.(%{"from_seq" => seq, "to_seq" => 6}, %{})
        assert byte_size(json) < 20_000
        page = JSON.decode!(json)
        assert [%{"seq" => ^seq, "text" => text}] = page["messages"]
        assert text == String.duplicate(<<1>>, 3000)
        assert page["next_from_seq"] == if(seq < 6, do: seq + 1)
        page
      end

    assert length(pages) == 6
  end

  test "search cursors cover every match when JSON escaping shortens pages" do
    entries = for seq <- 1..13, do: %{seq: seq, scope: :one, text: String.duplicate(<<1>>, 600)}
    {_store, [search, _read]} = tools(entries)

    pages =
      nil
      |> Stream.unfold(fn
        :done ->
          nil

        cursor ->
          args = if cursor, do: %{"query" => <<1>>, "before_seq" => cursor}, else: %{"query" => <<1>>}
          assert {:ok, json} = Condukt.Tool.execute(search, args, %{})
          assert byte_size(json) < 20_000
          page = JSON.decode!(json)
          assert Enum.all?(page["messages"], &(&1["snippet"] == String.duplicate(<<1>>, 600)))
          seqs = Enum.map(page["messages"], & &1["seq"])
          {seqs, if(page["more"], do: page["next_before_seq"], else: :done)}
      end)
      |> Enum.to_list()

    assert length(hd(pages)) == 5
    assert List.flatten(pages) == Enum.to_list(13..1)
  end

  test "existing tools see authorization changes and do not expose source error details" do
    {store, [search, read]} = tools([%{seq: 1, scope: :one, text: "retained fact"}])
    assert result(search, %{"query" => "fact"})["messages"] != []
    assert result(read, %{"from_seq" => 1, "to_seq" => 1})["messages"] != []

    Agent.update(store, &%{&1 | allowed: false})
    assert {:error, error} = search.call.(%{"query" => "fact"}, %{})
    refute error =~ "sensitive"
    assert {:error, ^error} = read.call.(%{"from_seq" => 1, "to_seq" => 1}, %{})
  end

  test "raised source errors are sanitized at the model-facing execution boundary" do
    [search, read] = History.tools(RaisingSource)

    assert {:error, "History is unavailable or access was denied."} =
             Condukt.Tool.execute(search, %{"query" => "fact"}, %{})

    assert {:error, "History is unavailable or access was denied."} =
             Condukt.Tool.execute(read, %{"from_seq" => 1, "to_seq" => 1}, %{})
  end

  test "source exits and throws expose only a fixed error to the next model request and logs" do
    store = start_supervised!({Agent, fn -> nil end})
    stop_supervised!(Agent)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        for failure <- [:exit, :throw] do
          tools = History.tools({FailingSource, failure: failure, store: store})

          calls = [
            ToolCall.new("search", "history_search", JSON.encode!(%{query: "public query"})),
            ToolCall.new("read", "history_read", JSON.encode!(%{from_seq: 1, to_seq: 2}))
          ]

          {model, model_id} =
            LLMProvider.model([
              LLMProvider.response(%Message{role: :assistant, content: [], tool_calls: calls}, :tool_calls),
              LLMProvider.text_response("History unavailable")
            ])

          assert {:ok, "History unavailable"} =
                   Condukt.AnonymousRun.run("Look up earlier evidence", model: model, tools: tools)

          assert_receive {LLMProvider, :request, ^model_id, _initial, _opts}
          assert_receive {LLMProvider, :request, ^model_id, context, _opts}
          results = Enum.filter(context.messages, &(&1.role == :tool))
          assert length(results) == 2
          refute Enum.map_join(context.messages, "", &text/1) =~ "PRIVATE_QUERY_MARKER"
          assert Enum.all?(results, &(text(&1) =~ "History is unavailable or access was denied."))
        end
      end)

    refute log =~ "PRIVATE_QUERY_MARKER"
  end

  test "aborting a waiting history source still terminates the call without another model request" do
    call = ToolCall.new("search", "history_search", JSON.encode!(%{query: "public query"}))

    {model, model_id} =
      LLMProvider.model(LLMProvider.response(%Message{role: :assistant, content: [], tool_calls: [call]}, :tool_calls))

    session =
      start_supervised!(
        {Condukt.AnonymousAgent,
         model: model,
         tools: History.tools({FailingSource, failure: :wait, test_pid: self()}),
         load_project_instructions: false}
      )

    run = Task.async(fn -> Condukt.run(session, "Look up earlier evidence") end)
    assert_receive {:source_waiting, source}, 1000
    monitor = Process.monitor(source)
    assert {:ok, _} = Condukt.abort(session)
    assert Task.await(run) == {:error, :aborted}
    assert_receive {:DOWN, ^monitor, :process, ^source, :shutdown}, 1000
    assert_receive {LLMProvider, :request, ^model_id, _context, _opts}
    refute_received {LLMProvider, :request, ^model_id, _context, _opts}
  end

  test "invalid arguments cannot select another scope or reach the source" do
    # This module has no source callbacks; an invocation would return a source
    # error, not the actionable argument errors expected below.
    [search, read] = History.tools(__MODULE__)

    for args <- [
          %{},
          %{"query" => " "},
          %{"query" => String.duplicate("x", 201)},
          %{"query" => <<255>>},
          %{"query" => "x", "scope" => :two},
          %{"query" => "x", "before_seq" => nil},
          %{"query" => "x", "before_seq" => 1.5}
        ] do
      assert {:error, error} = search.call.(args, %{})
      assert error =~ "Provide a nonempty query"
    end

    for args <- [
          %{},
          %{"from_seq" => 2, "to_seq" => 1},
          %{"from_seq" => 0, "to_seq" => 1},
          %{"from_seq" => 1, "to_seq" => 1, "offset" => -1},
          %{"from_seq" => 1, "to_seq" => 1, "thread_id" => "other"}
        ] do
      assert {:error, error} = read.call.(args, %{})
      assert error =~ "Provide a positive inclusive"
    end
  end

  test "malformed, out-of-range and unordered source rows fail without disclosing text" do
    for entries <- [
          [%{seq: 1, text: "secret"}, %{seq: 1, text: "duplicate"}],
          [%{seq: 0, text: "invalid position"}],
          [%{seq: 2, text: <<255>>}],
          [%{seq: 2}],
          [%{seq: 2, text: "outside requested range"}]
        ] do
      [_search, read] = History.tools({InvalidSource, entries: entries})

      assert {:error, "History is unavailable or access was denied."} =
               read.call.(%{"from_seq" => 1, "to_seq" => 1}, %{})
    end
  end

  defp tools(entries) do
    store = start_supervised!({Agent, fn -> %{entries: entries, allowed: true} end})
    {store, History.tools({Source, store: store, scope: :one})}
  end

  defp result(tool, args) do
    assert {:ok, json} = tool.call.(args, %{})
    JSON.decode!(json)
  end

  defp text(%Message{content: parts}), do: Enum.map_join(parts, "", & &1.text)
end
