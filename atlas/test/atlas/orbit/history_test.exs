defmodule Atlas.Orbit.HistoryTest do
  use Atlas.DataCase, async: true
  use Mimic

  import Atlas.OrbitFixtures

  alias Atlas.Audit.Activity
  alias Atlas.Orbit
  alias Atlas.Orbit.Agent
  alias Atlas.Orbit.Message
  alias Atlas.Orbit.ModelFence
  alias Atlas.Orbit.Participant
  alias Atlas.Orbit.Run
  alias Atlas.Orbit.Runs
  alias Atlas.Orbit.Thread
  alias Atlas.Orbit.Tools
  alias Atlas.Repo
  alias Ecto.Adapters.SQL.Sandbox

  test "the native tool loop searches and reads evidence omitted from its context" do
    {_owner, _thread, run} = running()
    original = append(run, %{kind: "human", body: "Deployment identifier is release-old-17."})
    correction = append(run, %{kind: "human", body: "Correction: deployment identifier is release-new-93."})

    for index <- 1..43, do: append(run, %{kind: "human", body: "Unrelated update #{index}"})

    question = append(run, %{kind: "human", body: "What was the corrected release ID?"})

    recent =
      Message
      |> where([message], message.thread_id == ^run.thread_id)
      |> order_by([message], desc: message.position)
      |> limit(40)
      |> Repo.all()
      |> Enum.reverse()

    Process.flag(:trap_exit, true)
    owner = self()
    trace = Condukt.TraceContext.new()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:condukt, :agent, :start],
      fn _, _, _, _ ->
        if Condukt.TraceContext.current() == trace, do: Sandbox.allow(Repo, owner, self())
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    plug = fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = JSON.decode!(raw)
      results = Enum.filter(body["messages"], &(&1["role"] == "tool"))

      response =
        case results do
          [] ->
            refute raw =~ "release-old-17"
            refute raw =~ "release-new-93"
            assert raw =~ question.body
            assert raw =~ "Unrelated update 43"
            tool_call("history_search", %{"query" => "deployment identifier"})

          [search] ->
            result = JSON.decode!(search["content"])
            assert Enum.map(result["messages"], & &1["seq"]) == [correction.position, original.position]
            tool_call("history_read", %{"from_seq" => original.position, "to_seq" => correction.position})

          [_search, read] ->
            result = JSON.decode!(read["content"])
            assert Enum.map(result["messages"], & &1["text"]) == [original.body, correction.body]
            completion(%{"role" => "assistant", "content" => "The corrected identifier is release-new-93."})
        end

      Req.Test.json(conn, response)
    end

    opts =
      plug
      |> client_opts()
      |> ModelFence.wrap(run, self())
      |> Keyword.merge(tools: Tools.build(run), system_prompt: Agent.system_prompt(), load_project_instructions: false)

    pid = start_supervised!({Agent, opts})
    Sandbox.allow(Repo, self(), pid)

    assert {:ok, "The corrected identifier is release-new-93."} =
             Condukt.run(pid, Agent.transcript(recent, run.id), trace_context: trace)

    assert Repo.aggregate(from(message in Message, where: message.run_id == ^run.id and message.kind == "tool"), :count) ==
             2
  end

  test "search finds literal identifiers beyond 40 messages, returns corrections first and reads original evidence" do
    {owner, thread, run} = running()
    original = append(run, %{kind: "human", body: "Use release%_id = old-17."})
    correction = append(run, %{kind: "human", body: "Correction: RELEASE%_ID is new-93, not old-17."})

    for index <- 1..43, do: append(run, %{kind: "human", body: "Unrelated update #{index}"})

    {:ok, other, _} = Orbit.create_private(owner, %{"request_id" => Ecto.UUID.generate()})
    Repo.insert!(%Message{thread_id: other.id, kind: "human", body: "release%_id = other-thread", position: 1, seq: 1})
    append(run, %{kind: "human", body: "releaseXXid is not a literal match"})

    result = call(run, "history_search", %{"query" => "release%_id"})
    assert Enum.map(result["messages"], & &1["seq"]) == [correction.position, original.position]
    assert hd(result["messages"])["snippet"] == correction.body
    refute result["more"]

    read = call(run, "history_read", %{"from_seq" => original.position, "to_seq" => correction.position})
    assert Enum.map(read["messages"], & &1["text"]) == [original.body, correction.body]
    assert Enum.map(read["messages"], & &1["seq"]) == [original.position, correction.position]
    assert Repo.get!(Thread, thread.id).required_scopes == []

    # Identical calls replay; a fresh equivalent search excludes the retrieval cards.
    assert call(run, "history_search", %{"query" => "release%_id"}) == result
    assert call(run, "history_search", %{"query" => "RELEASE%_ID"}) == result

    audits = Repo.all(from activity in Activity, where: activity.action == "thread.history_read")
    assert length(audits) == 3
    assert Enum.all?(audits, &(&1.actor_id == owner.id and &1.interface == "worker"))
    refute inspect(audits) =~ "new-93"
    refute inspect(audits) =~ "release%_id"
  end

  test "only retained shared text is exposed, never private catch-ups or encrypted replay and device fields" do
    {_owner, _thread, run} = running()
    recipient = user_fixture()

    append(run, %{
      kind: "system",
      recipient_id: recipient.id,
      notice_kind: "private_handoff",
      body: "",
      private_body: "hidden private marker"
    })

    tool =
      append(run, %{
        kind: "tool",
        tool_name: "get_account",
        tool_status: "succeeded",
        tool_input: "retained input",
        tool_output: "retained result",
        tool_result: "hidden replay marker",
        device_input: "hidden device input marker",
        device_output: "hidden device output marker"
      })

    assert call(run, "history_search", %{"query" => "hidden"})["messages"] == []
    assert [%{"seq" => seq}] = call(run, "history_search", %{"query" => "retained result"})["messages"]
    assert seq == tool.position

    read = call(run, "history_read", %{"from_seq" => 1, "to_seq" => tool.position})
    assert [%{"text" => "retained input\nretained result"}] = read["messages"]
    refute inspect(read) =~ "hidden"
  end

  test "search and read paginate without gaps and long Unicode text can be recovered after truncation" do
    {_owner, _thread, run} = running()
    messages = for index <- 1..12, do: append(run, %{kind: "human", body: "Evidence #{index}"})

    page = call(run, "history_search", %{"query" => "Evidence"})
    assert Enum.map(page["messages"], & &1["seq"]) == Enum.map(Enum.reverse(Enum.drop(messages, 2)), & &1.position)
    assert page["more"]
    older = call(run, "history_search", %{"query" => "Evidence", "before_seq" => page["next_before_seq"]})
    assert Enum.map(older["messages"], & &1["seq"]) == Enum.map(Enum.reverse(Enum.take(messages, 2)), & &1.position)
    refute older["more"]

    range = %{"from_seq" => hd(messages).position, "to_seq" => List.last(messages).position}
    first = call(run, "history_read", range)
    second = call(run, "history_read", %{range | "from_seq" => first["next_from_seq"]})
    third = call(run, "history_read", %{range | "from_seq" => second["next_from_seq"]})

    assert Enum.map(first["messages"] ++ second["messages"] ++ third["messages"], & &1["seq"]) ==
             Enum.map(messages, & &1.position)

    assert third["next_from_seq"] == nil

    long = append(run, %{kind: "human", body: String.duplicate("é", 3100) <> "identifier-final-93"})
    bounds = %{"from_seq" => long.position, "to_seq" => long.position}

    assert [%{"text" => prefix, "next_offset" => 3000, "truncated" => true}] =
             call(run, "history_read", bounds)["messages"]

    assert prefix == String.duplicate("é", 3000)

    assert [%{"text" => tail, "next_offset" => nil, "truncated" => false}] =
             call(run, "history_read", Map.put(bounds, "offset", 3000))["messages"]

    assert prefix <> tail == long.body

    assert [%{"snippet" => snippet, "offset" => 2940}] =
             call(run, "history_search", %{"query" => "identifier-final-93"})["messages"]

    assert snippet == String.duplicate("é", 160) <> "identifier-final-93"
  end

  test "escaped and multibyte evidence stays valid JSON and pages without losing messages" do
    {_owner, _thread, run} = running()
    body = String.duplicate("\x01", 2999) <> "😀"
    messages = for _ <- 1..5, do: append(run, %{kind: "human", body: body})
    range = %{"from_seq" => hd(messages).position, "to_seq" => List.last(messages).position}

    pages =
      Enum.reduce(1..5, {[], range}, fn _, {found, args} ->
        page = call(run, "history_read", args)
        assert [%{"text" => ^body, "truncated" => false}] = page["messages"]
        {found ++ page["messages"], %{range | "from_seq" => page["next_from_seq"]}}
      end)

    assert {found, %{"from_seq" => nil}} = pages
    assert Enum.map(found, & &1["seq"]) == Enum.map(messages, & &1.position)
  end

  test "history calls and cached results reauthorize current membership, scopes, cancellation and attempt" do
    owner = user_fixture()
    member = user_fixture()
    {:ok, thread} = Orbit.create_shared(owner, %{"title" => "Research", "participant_ids" => [member.id]})
    participant = Repo.get_by!(Participant, thread_id: thread.id, user_id: member.id)
    run = Repo.insert!(%Run{thread_id: thread.id, acting_user_id: member.id, status: "running", trigger_seq: 0})
    append(run, %{kind: "human", body: "private evidence"})
    args = %{"query" => "evidence"}
    assert call(run, "history_search", args)["messages"] != []
    Repo.delete!(participant)
    assert {:error, _} = Tools.call(run.id, 0, "history_search", args)

    Repo.update!(Ecto.Changeset.change(run, acting_user_id: owner.id))
    Repo.update!(Ecto.Changeset.change(thread, required_scopes: ["finance:read"]))
    assert {:error, _} = Tools.call(run.id, 0, "history_search", args)
    Repo.update!(Ecto.Changeset.change(thread, required_scopes: []))

    Repo.update!(Ecto.Changeset.change(thread, status: "archived"))
    assert {:error, _} = Tools.call(run.id, 0, "history_read", %{"from_seq" => 1, "to_seq" => 100})
    Repo.update!(Ecto.Changeset.change(thread, status: "active"))

    Repo.update!(Ecto.Changeset.change(run, acting_user_id: owner.id, cancel_requested_at: DateTime.utc_now()))
    assert {:error, _} = Tools.call(run.id, 0, "history_search", args)
    Repo.update!(Ecto.Changeset.change(run, acting_user_id: owner.id, cancel_requested_at: nil, resume_count: 1))
    assert {:error, _} = Tools.call(run.id, 0, "history_search", args)
    assert Tools.build(run) == []
  end

  test "evidence retrieved before membership revocation is discarded at settlement" do
    for {name, args} <- [
          {"history_search", %{"query" => "restricted evidence"}},
          {"history_read", %{"from_seq" => 1, "to_seq" => 100}}
        ] do
      owner = user_fixture()
      member = user_fixture()
      {:ok, thread} = Orbit.create_shared(owner, %{"title" => "Research", "participant_ids" => [member.id]})
      participant = Repo.get_by!(Participant, thread_id: thread.id, user_id: member.id)
      run = Repo.insert!(%Run{thread_id: thread.id, acting_user_id: member.id, status: "running", trigger_seq: 0})
      append(run, %{kind: "human", body: "restricted evidence: release-93"})
      test_pid = self()

      stub(Repo, :all, fn query ->
        result = Mimic.call_original(Repo, :all, [query])

        if match?(%Ecto.Query{from: %{source: %Ecto.SubQuery{}}}, query) do
          send(test_pid, {:retrieved, self(), result})
          assert_receive :continue_history, 5_000
        end

        result
      end)

      task =
        Task.async(fn ->
          Sandbox.allow(Repo, test_pid, self())
          Mimic.allow(Repo, test_pid, self())
          Tools.call(run.id, 0, name, args)
        end)

      assert_receive {:retrieved, reader, evidence}, 5_000
      assert inspect(evidence) =~ "restricted evidence: release-93"
      Repo.delete!(participant)
      send(reader, :continue_history)

      assert {:error, reason} = Task.await(task)
      refute reason =~ "release-93"
      card = Repo.get_by!(Message, run_id: run.id, tool_name: name)
      assert card.tool_status == "cancelled"
      assert card.tool_output == ""
      assert card.tool_result == nil
    end
  end

  test "research history retrieval and replay stay bound to each active parent" do
    {_owner, _thread, run} = running()
    original = append(run, %{kind: "human", body: "deployment evidence: release-17"})
    search_args = %{"query" => "deployment evidence"}
    read_args = %{"from_seq" => original.position, "to_seq" => original.position}

    first_parent = append(run, %{kind: "tool", run_id: run.id, tool_name: "task", tool_status: "running"})
    first_tools = Tools.build(run, first_parent.id)
    first_search = Enum.find(first_tools, &(&1.name == "history_search"))
    first_read = Enum.find(first_tools, &(&1.name == "history_read"))
    assert {:ok, first_result} = first_search.call.(search_args, %{})
    assert {:ok, read_result} = first_read.call.(read_args, %{})
    assert [%{"text" => "deployment evidence: release-17"}] = JSON.decode!(read_result)["messages"]

    correction = append(run, %{kind: "human", body: "deployment evidence corrected: release-93"})
    assert {:ok, ^first_result} = first_search.call.(search_args, %{})

    second_parent = append(run, %{kind: "tool", run_id: run.id, tool_name: "task", tool_status: "running"})
    second_tools = Tools.build(run, second_parent.id)
    second_search = Enum.find(second_tools, &(&1.name == "history_search"))
    second_read = Enum.find(second_tools, &(&1.name == "history_read"))
    assert {:ok, second_result} = second_search.call.(search_args, %{})
    assert Enum.map(JSON.decode!(second_result)["messages"], & &1["seq"]) == [correction.position, original.position]
    assert {:ok, ^read_result} = second_read.call.(read_args, %{})

    cards =
      Repo.all(from message in Message, where: message.run_id == ^run.id and not is_nil(message.parent_message_id))

    assert length(cards) == 4
    assert Enum.frequencies_by(cards, & &1.parent_message_id) == %{first_parent.id => 2, second_parent.id => 2}

    {:ok, _} = Runs.with_attempt(run.id, 0, fn _, _ -> Orbit.touch!(first_parent, %{tool_status: "succeeded"}) end)
    Repo.update!(Ecto.Changeset.change(second_parent, inserted_at: DateTime.add(DateTime.utc_now(), -61, :second)))

    for {parent, search, read} <- [
          {first_parent, first_search, first_read},
          {second_parent, second_search, second_read}
        ] do
      assert Tools.build(run, parent.id) == []
      assert {:error, _} = search.call.(search_args, %{})
      assert {:error, _} = read.call.(read_args, %{})
      assert {:error, _} = search.call.(%{"query" => "release-93"}, %{})
      assert {:error, _} = read.call.(%{read_args | "to_seq" => correction.position}, %{})
    end

    assert Repo.all(from message in Message, where: message.run_id == ^run.id and not is_nil(message.parent_message_id)) ==
             cards
  end

  test "malformed arguments cannot widen the thread or create tool cards" do
    {_owner, _thread, run} = running()

    for {name, args} <- [
          {"history_search", %{"query" => ""}},
          {"history_search", %{"query" => "  "}},
          {"history_search", %{"query" => "x" <> <<0>>}},
          {"history_search", %{"query" => String.duplicate("a", 201)}},
          {"history_search", %{"query" => "x", "thread_id" => Ecto.UUID.generate()}},
          {"history_search", %{"query" => "x", "before_seq" => -1}},
          {"history_read", %{"from_seq" => 4, "to_seq" => 2}},
          {"history_read", %{"from_seq" => 0, "to_seq" => 2}},
          {"history_read", %{"from_seq" => 1, "to_seq" => 2, "offset" => -1}},
          {"history_read", %{"from_seq" => 1, "to_seq" => 2, "offset" => 1_000_001}},
          {"history_read", %{"from_seq" => 1, "to_seq" => 2, "thread_id" => Ecto.UUID.generate()}}
        ] do
      assert {:error, _} = Tools.call(run.id, 0, name, args)
    end

    refute Repo.exists?(from message in Message, where: message.run_id == ^run.id)
  end

  defp running do
    owner = user_fixture()
    {:ok, thread, _} = Orbit.ensure_private(owner)
    run = Repo.insert!(%Run{thread_id: thread.id, acting_user_id: owner.id, status: "running", trigger_seq: 0})
    {owner, thread, run}
  end

  defp append(run, attrs) do
    {:ok, message} = Runs.with_attempt(run.id, 0, fn thread, _ -> Orbit.append!(thread, attrs) end)
    message
  end

  defp call(run, name, args) do
    {:ok, json} = Tools.call(run.id, 0, name, args)
    JSON.decode!(json)
  end
end
