defmodule LuftServerWeb.PluginAppsTest do
  @moduledoc """
  Published plugins, through the tools an agent calls and the API clients call.
  The saved plugins in `test/fixtures/plugins` stand for ones somebody published:
  never edit them to make a change pass, because plugins like them are not
  edited either.
  """
  use LuftServerWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog

  alias LuftServer.Agents.Lease
  alias LuftServer.FakeGit
  alias LuftServer.Plugins.App
  alias LuftServer.Plugins.Logic
  alias LuftServer.Plugins.Records
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads
  alias LuftServer.Threads.Message
  alias LuftServer.Threads.PluginTools
  alias LuftServer.Threads.Run
  alias LuftServer.Threads.Thread
  alias LuftServerWeb.Auth

  @fixture "test/fixtures/plugins/support-v1.json" |> File.read!() |> Jason.decode!()
  @expenses "test/fixtures/plugins/expenses-v1-v2.json" |> File.read!() |> Jason.decode!()

  setup do
    previous = Application.get_env(:luft_server, :git_endpoint)
    start_supervised!(FakeGit)
    if LuftServer.Threads.Cards.available?(), do: start_supervised!(LuftServer.Threads.Cards)

    start_supervised!(
      {GRPC.Server.Supervisor,
       endpoint: FakeGit.Endpoint, port: 0, start_server: true, adapter_opts: [ip: {127, 0, 0, 1}]}
    )

    port = :ranch.get_port(inspect(FakeGit.Endpoint))
    Application.put_env(:luft_server, :git_endpoint, "127.0.0.1:#{port}")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:luft_server, :git_endpoint, previous),
        else: Application.delete_env(:luft_server, :git_endpoint)
    end)

    stub_scope()

    {token, session} = session(1)
    ctx = %{token: token, session: session, run: claimed_run(session)}

    save!(ctx)
    {:ok, ctx}
  end

  test "a plugin published from a thread stores, changes and lists records", ctx do
    assert api(ctx, :get, "") == {404, %{"code" => "not_found"}}
    assert {:park, args, _} = publish(ctx, @fixture)
    assert question().decision["question"] =~ "Publish version 1 of the plugin support"
    # Nothing is live until a person answers.
    assert {:park, ^args, _} = publish(ctx, @fixture)
    assert {404, _} = api(ctx, :get, "")

    assert published(ctx, @fixture) == 1
    # A replayed call answers the same version instead of publishing again.
    assert {:ok, again} = publish(ctx, @fixture)
    assert %{"version" => 1, "published" => true} = Jason.decode!(again)

    assert {200,
            %{"version" => 1, "can_act" => true, "screen" => nil, "actions" => %{"vote" => _}}} =
             api(ctx, :get, "")

    # What an agent reads back is what was published, in the same order.
    assert {:ok, %{"app" => app}} = tool(ctx, "read_plugin", %{"id" => "support"})

    assert Enum.map(app["actions"], & &1["name"]) ==
             Enum.map(@fixture["app"]["actions"], & &1["name"])

    assert {:park, _, _} = publish(ctx, Map.put(@fixture, "app", app), "unchanged")
    answer("cancel")

    ada = act!(ctx, "add_customer", %{"name" => "Ada"})

    ticket =
      act!(ctx, "create", %{
        "title" => "Login broken",
        "customer" => ada["id"],
        "due" => "2026-12-31"
      })

    act!(ctx, "create", %{"title" => "Slow search"})
    act!(ctx, "vote", %{"id" => ticket["id"]})

    assert %{
             "items" => [
               %{"title" => "Login broken", "votes" => 1, "revision" => 2, "due" => "2026-12-31"}
             ],
             "total" => 1
           } =
             query!(ctx, %{"where" => %{"customer" => ada["id"]}})

    assert %{"items" => [%{"title" => "Slow search"}], "total" => 2} =
             query!(ctx, %{"sort" => "-title", "limit" => 1})

    assert %{"total" => 1} = query!(ctx, %{"search" => "SLOW"})

    # A refusal reaches the person, and what the action wrote before it doesn't stay.
    act!(ctx, "close", %{"id" => ticket["id"]})

    assert {422, %{"message" => "The ticket is already closed."}} =
             act(ctx, "close", %{"id" => ticket["id"]})

    assert %{"items" => [closed]} = query!(ctx, %{"where" => %{"status" => "closed"}})
    assert %{"title" => "Login broken"} = closed
    refute Map.has_key?(closed, "due")

    assert {422, %{"message" => "Tickets still refer to this record."}} =
             act(ctx, "remove_customer", %{"id" => ada["id"]})
  end

  test "refuses input outside the contract before running anything", ctx do
    published(ctx, @fixture)

    for {action, input, message} <- [
          {"create", %{}, "Title is required."},
          {"create", %{"title" => "  "}, "Title is required."},
          {"create", %{"title" => "A", "due" => "2026-02-30"},
           "Due must be a date such as 2026-01-31."},
          {"create", %{"title" => "A", "votes" => 9}, "There is no field called votes."},
          {"create", %{"title" => "A", "customer" => Ecto.UUID.generate()},
           "Customer refers to a record that isn't there."},
          {"vote", %{"id" => Ecto.UUID.generate()}, "That record isn't there any more."},
          {"vote", %{"id" => "../../logic"}, "That record isn't there any more."}
        ] do
      assert {422, %{"message" => ^message}} = act(ctx, action, input)
    end

    assert {404, _} = act(ctx, "unknown", %{})
    assert %{"total" => 0} = query!(ctx, %{})
  end

  test "repeating a request changes nothing, and a racing write is not lost", ctx do
    published(ctx, @fixture)
    ticket = act!(ctx, "create", %{"title" => "Login"})
    request = Ecto.UUID.generate()

    assert {200, _} = act(ctx, "vote", %{"id" => ticket["id"]}, request)

    assert {200, %{"repeated" => true, "result" => %{"votes" => 1}}} =
             act(ctx, "vote", %{"id" => ticket["id"]}, request)

    assert {422, _} = act(ctx, "close", %{"id" => ticket["id"]}, request)

    # Answering with the first result would lose the second person's entry.
    assert {200, _} = act(ctx, "create", %{"title" => "One"}, other = Ecto.UUID.generate())
    assert {422, _} = act(ctx, "create", %{"title" => "Two"}, other)

    # Another person votes after this vote read the ticket and before it commits.
    Agent.update(
      FakeGit,
      &Map.put(&1, :on_commit, fn -> act!(ctx, "vote", %{"id" => ticket["id"]}) end)
    )

    assert %{"votes" => 3} = act!(ctx, "vote", %{"id" => ticket["id"]})
  end

  test "a new version converts records, says what it removes, and needs agreement", ctx do
    published(ctx, @fixture)
    ticket = act!(ctx, "create", %{"title" => "Total outage", "body" => "Down"})
    act!(ctx, "create", %{"title" => "Typo"})

    next =
      @fixture
      |> edit(["collections", "tickets", "fields"], without(["votes", "body"]))
      |> edit(
        ["collections", "tickets", "fields"],
        &(&1 ++
            [
              %{
                "name" => "priority",
                "title" => "Priority",
                "type" => "enum",
                "values" => ["high", "low"],
                "required" => true
              },
              %{
                "name" => "points",
                "title" => "Points",
                "type" => "integer",
                "default" => 0,
                "was" => "votes"
              }
            ])
      )
      |> edit(["actions", "create", "input"], without(["body"]))
      |> Map.update!("logic", &String.replace(&1, ~w(votes), "points"))
      |> Map.update!(
        "logic",
        &String.replace(
          &1,
          "luft.create('tickets', input)",
          "luft.create('tickets', { title = input.title, due = input.due, customer = input.customer, priority = 'low' })"
        )
      )
      |> Map.update!("tests", &String.replace(&1, "votes", "points"))

    # Records without a priority don't fit, so this can't even be offered.
    assert {:error, "Stored tickets don't fit this version: Priority is required." <> _} =
             publish(ctx, next, "v2")

    broken =
      Map.put(next, "migration", "function migrate.tickets(r) r.priority = 'urgent' return r end")

    assert {:error, "migrate.tickets returned a record that doesn't fit: Priority" <> _} =
             publish(ctx, broken, "v2")

    next =
      Map.put(
        next,
        "migration",
        "function migrate.tickets(r) r.priority = r.title:lower():find('outage', 1, true) and 'high' or 'low' return r end"
      )

    assert {:park, _, _} = publish(ctx, next, "v2")

    assert question().decision["question"] =~
             "It removes data: Tickets: Details (1). It converts 2 records."

    assert %{"total" => 2} = query!(ctx, %{"where" => %{"votes" => 0}})

    act!(ctx, "vote", %{"id" => ticket["id"]})
    assert published(ctx, next, "v2") == 2

    assert %{"items" => [%{"title" => "Total outage", "points" => 1} = converted]} =
             query!(ctx, %{"where" => %{"priority" => "high"}})

    refute Map.has_key?(converted, "body")
    assert converted["created_at"] == ticket["created_at"]
  end

  test "a saved plugin still goes through its rename, migration and screen", ctx do
    [first, second] = Enum.map(@expenses["versions"], &buildable/1)
    published(ctx, first)
    paid = act!(ctx, "add", %{"title" => "Train", "amount" => 12.5})
    act!(ctx, "pay", %{"id" => paid["id"]})
    act!(ctx, "add", %{"title" => "Hotel"})

    assert {:park, _, _} = publish(ctx, second, "second")

    # Everyone's answer to "paid" is kept in "state", but the field itself goes.
    assert question().decision["question"] =~ "It removes data: Expenses: Paid (2)."
    assert published(ctx, second, "second") == 2

    assert [
             %{"what" => "Hotel", "state" => "due"},
             %{"what" => "Train", "state" => "paid", "amount" => 12.5}
           ] = stored(ctx, "expenses", "what")
  end

  # Each of these once lost what people had entered without telling anyone.
  test "names every value a version takes away, however it does", ctx do
    published(ctx, notes(["title", "note"]))
    act!(ctx, "create", %{"title" => "Keep", "note" => "Precious"})

    blanks = "function migrate.notes(r) r.note = nil return r end"
    copies = "function migrate.notes(r) r.title = r.note r.note = nil return r end"

    for {version, loss} <- [
          {Map.put(notes(["title", "note"]), "migration", blanks), "Notes: Note (1)."},
          {Map.put(notes(["title", "note"]), "migration", copies), "Notes: Note (1)."},
          {notes([{"title", "note"}]), "Notes: Note (1)."},
          {notes(["title"]), "Notes: Note (1)."}
        ] do
      assert {:park, _, _} = publish(ctx, version, "loses")
      assert question().decision["question"] =~ "It removes data: " <> loss
      answer("cancel")
      Repo.delete!(question())
    end

    # Two fields can't both be the new name of one, nor can it stay as well.
    assert {:error, "notes gives note more than one new name."} =
             publish(ctx, notes([{"a", "note"}, {"b", "note"}, "title"]), "twice")

    assert {:error, "notes.a can't be the new name of note while note stays." <> _} =
             publish(ctx, notes([{"a", "note"}, "note", "title"]), "stays")
  end

  test "an old name can be used again after a rename", ctx do
    published(ctx, notes(["title"]), "1")
    act!(ctx, "create", %{"title" => "Renamed"})
    published(ctx, notes([{"summary", "title"}]), "2")
    published(ctx, notes([{"summary", "title"}, "title"]), "3")
    act!(ctx, "create", %{"title" => "Only a title"})
    published(ctx, notes([{"summary", "title"}, "title", "more"]), "4")

    assert [%{"title" => "Only a title"} = second, %{"summary" => "Renamed"} = first] =
             stored(ctx, "notes", "title")

    refute Map.has_key?(second, "summary")
    refute Map.has_key?(first, "title")
  end

  test "refuses a version whose losses don't fit in the question", ctx do
    names = for n <- 1..20, do: "a_long_name_to_fill_the_question_#{n}"
    published(ctx, notes(["title" | names]))
    act!(ctx, "create", Map.new(names, &{&1, "x"}))
    asked = question().id

    assert {:error, "This version removes more than one question can name." <> _} =
             publish(ctx, notes(["title"]), "second")

    assert question().id == asked
  end

  test "a field someone emptied stays empty", ctx do
    clearing = fn names ->
      notes(names)
      |> put_in(["app", "collections", Access.at(0), "fields", Access.at(1), "default"], "None")
      |> Map.update!(
        "logic",
        &(&1 <> "function actions.clear(i) return luft.update('notes', i.id, {}, { 'note' }) end")
      )
      |> update_in(
        ["app", "actions"],
        &(&1 ++ [%{"name" => "clear", "title" => "Clear", "record" => "notes"}])
      )
    end

    published(ctx, clearing.(["title", "note"]))
    note = act!(ctx, "create", %{"title" => "A"})
    assert note["note"] == "None"
    refute Map.has_key?(act!(ctx, "clear", %{"id" => note["id"]}), "note")

    published(ctx, clearing.(["title", "note", "more"]), "second")
    refute Map.has_key?(hd(stored(ctx, "notes", "title")), "note")
  end

  test "an answer can't approve a version of a plugin made later with the same id", ctx do
    published(ctx, notes(["title"]), "first")
    assert {:park, _, _} = publish(ctx, notes(["title", "more"]), "old")
    old = question()
    Repo.update_all(Run, set: [status: "running"])

    delete!(ctx)
    save!(ctx)
    published(ctx, notes(["other"]), "new")
    act!(ctx, "create", %{"other" => "Kept"})

    answer("publish", old)

    assert {:error, "Someone published another version" <> _} =
             publish(ctx, notes(["title", "more"]), "old")

    assert [%{"other" => "Kept"}] = stored(ctx, "notes", "other")
  end

  test "deleting a published plugin needs agreement to what goes away", ctx do
    published(ctx, @fixture)
    act!(ctx, "create", %{"title" => "Login"})

    assert {:park, _, _} = remove(ctx, "asked")

    assert question().decision["question"] =~
             "Delete the plugin support for everyone in the organization? It removes its screens, its actions and 1 record."

    assert {:park, _, _} = remove(ctx, "asked")
    assert %{"total" => 1} = query!(ctx, %{})

    # Someone who can only read can't agree.
    answer("delete", nil, 2)
    assert {:error, "The person who answered can't change plugins" <> _} = remove(ctx, "asked")

    assert {:park, _, _} = remove(ctx, "declined")
    answer("cancel")
    assert {:ok, %{deleted: nil, answer: "cancel"}} = remove(ctx, "declined")

    assert {:park, _, _} = remove(ctx, "agreed")
    answer("delete")
    assert {:ok, %{deleted: "support"}} = remove(ctx, "agreed")
    assert {:ok, %{deleted: "support"}} = remove(ctx, "agreed")
    assert {404, _} = api(ctx, :get, "")
  end

  test "an action agreed to on an old version doesn't run on a new one", ctx do
    published(ctx, @fixture)
    ada = act!(ctx, "add_customer", %{"name" => "Ada"})
    published(ctx, @fixture, "second")
    body = %{"request_id" => Ecto.UUID.generate(), "input" => %{"id" => ada["id"]}}
    remove = &api(ctx, :post, "/actions/remove_customer", Map.put(body, "version", &1))

    assert {422, %{"message" => "This plugin has changed since you opened it." <> _}} = remove.(1)
    assert {200, _} = remove.(2)
  end

  test "agreeing to a deletion doesn't cover a version published since", ctx do
    published(ctx, @fixture)
    act!(ctx, "create", %{"title" => "Login"})
    assert {:park, _, _} = remove(ctx, "stale")
    stale = question()
    Repo.update_all(Run, set: [status: "running"])
    published(ctx, @fixture, "second")
    answer("delete", stale)
    assert {:error, "Someone published another version" <> _} = remove(ctx, "stale")
    assert %{"total" => 1} = query!(ctx, %{})
  end

  test "publishing while the plugin is deleted leaves nothing for the next one", ctx do
    assert {:park, _, _} = publish(ctx, @fixture)
    answer("publish")

    Agent.update(
      FakeGit,
      &Map.put(&1, :on_commit, fn ->
        assert {:ok, %{deleted: "support"}} = remove(ctx, "meanwhile")
      end)
    )

    assert {:error, "Not found" <> _} = publish(ctx, @fixture)
    save!(ctx)
    assert {404, _} = api(ctx, :get, "")
  end

  test "deleting while a version is published leaves no plugin behind", ctx do
    assert {:park, _, _} = publish(ctx, @fixture)
    answer("publish")

    # The version lands after the delete looked for one and before the plugin
    # leaves the catalog.
    Agent.update(
      FakeGit,
      &Map.put(&1, :on_commit, fn -> assert {:ok, _} = publish(ctx, @fixture) end)
    )

    assert {:ok, %{deleted: "support"}} = remove(ctx, "delete")
    assert {404, _} = api(ctx, :get, "")
  end

  test "keeps records small enough to read back", ctx do
    names = for n <- 1..4, do: "field_#{n}"
    published(ctx, notes(names, "text"))
    long = String.duplicate("x", 16_000)

    assert {422, %{"message" => "A record holds up to 32 KB." <> _}} =
             act(ctx, "create", Map.new(names, &{&1, long}))

    act!(ctx, "create", %{"field_1" => long})

    copies =
      "function migrate.notes(r) for i = 2, 4 do r['field_' .. i] = r.field_1 end return r end"

    assert {:error, "A record of notes would hold more than 32 KB."} =
             publish(ctx, Map.put(notes(names, "text"), "migration", copies), "second")
  end

  test "lost files are reported as lost storage, not as a mistake in the plugin", ctx do
    published(ctx, @fixture)
    act!(ctx, "create", %{"title" => "Login"})

    Agent.update(FakeGit, fn state ->
      Map.new(state, fn {key, repo} ->
        {key, %{repo | blobs: Map.reject(repo.blobs, fn {_, bytes} -> bytes =~ "Login\"" end)}}
      end)
    end)

    assert {503, %{"code" => "repository_missing"}} =
             api(ctx, :post, "/query", %{"collection" => "tickets"})
  end

  test "declining, or losing to another version, publishes nothing", ctx do
    assert {:park, _, _} = publish(ctx, @fixture, "declined")
    answer("cancel")
    assert {:ok, declined} = publish(ctx, @fixture, "declined")
    assert %{"published" => false, "answer" => "cancel"} = Jason.decode!(declined)
    assert {404, _} = api(ctx, :get, "")

    assert {:park, _, _} = publish(ctx, @fixture, "slow")
    slow = question()
    # The other version comes from another thread, whose run isn't waiting.
    Repo.update_all(Run, set: [status: "running"])
    assert published(ctx, @fixture, "fast") == 1
    answer("publish", slow)
    assert {:error, "Someone published another version" <> _} = publish(ctx, @fixture, "slow")
  end

  test "someone who can only read the organization can't agree to a version", ctx do
    assert {:park, _, _} = publish(ctx, @fixture)
    answer("publish", nil, 2)
    assert {:error, "The person who answered can't change plugins" <> _} = publish(ctx, @fixture)
    assert {404, _} = api(ctx, :get, "")
  end

  test "says what is wrong with a version instead of asking anyone", ctx do
    for {change, message} <- [
          {&Map.put(&1, "tests", ""), "Write at least one test"},
          {&Map.update!(&1, "tests", fn t ->
             t <> "function tests.bad() assert(false, 'no') end"
           end), "Test bad failed: assertion failed: no"},
          {&Map.update!(&1, "logic", fn l -> l <> "function actions.extra() end" end),
           "The logic has actions.extra"},
          {&Map.put(&1, "logic", "function actions."), "Failed to compile Lua"},
          {&put_in(&1, ["app", "network"], true), "The app has keys Luft doesn't know: network."},
          {&edit(&1, ["collections", "tickets", "fields"], fn f ->
             [%{"name" => "id", "title" => "Id", "type" => "string"} | f]
           end), "id can't be a name"},
          {&edit(&1, ["collections"], without(["customers"])),
           "refers to a collection that isn't there"}
        ] do
      assert {:error, problem} = publish(ctx, change.(@fixture))
      assert problem =~ message
    end

    assert is_nil(question())
  end

  test "readers see records and can't change them, and others see nothing", ctx do
    published(ctx, @fixture)
    act!(ctx, "create", %{"title" => "Login"})

    stub_scope(can_create_threads: false)
    assert {200, %{"can_act" => false}} = api(ctx, :get, "")
    assert %{"total" => 1} = query!(ctx, %{})
    assert {403, _} = act(ctx, "create", %{"title" => "No"})

    stub_scope(organization_id: 11)
    assert {404, _} = api(ctx, :get, "")
    assert {404, _} = act(ctx, "create", %{"title" => "No"})
    assert {404, _} = api(ctx, :post, "/query", %{"collection" => "tickets"})
  end

  # Reading leaves nothing in Git, so this is the only record of who did it.
  test "using a plugin logs who did what and how it went, never what it holds", ctx do
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: :warning) end)
    who = "user_sub=1 session_id=#{ctx.session.id} "
    team = "organization_id=10 account=team plugin=support "

    asked = "plugin_event=publish plugin_outcome=asked organization_id=10 plugin=support"
    published = String.replace(asked, "asked", "success")
    log = capture_log(fn -> published(ctx, @fixture) end)
    assert [line] = events(log, asked)
    assert line =~ who
    assert line =~ "thread_id=#{ctx.run.thread_id} "
    assert [line] = events(log, published)
    assert line =~ "approved_by=1 "

    log =
      capture_log(fn ->
        for n <- 1..3, do: act!(ctx, "create", %{"title" => "Secret #{n}"})
        query!(ctx, %{"search" => "secret", "offset" => 1, "limit" => 200})
        act(ctx, "close", %{"id" => "Secret id"})
        api(ctx, :post, "/query", %{"collection" => %{"Secret" => "map"}})
        act(ctx, "Secret%20action%0Aplugin_event=forged", %{})
        api(ctx, :get, "")
      end)

    assert [_, _, _] =
             events(log, "plugin_event=act plugin_outcome=success #{team}plugin_action=create ")

    assert [line] =
             events(
               log,
               "plugin_event=query plugin_outcome=success #{team}plugin_collection=tickets plugin_offset=1 plugin_returned=2 "
             )

    assert line =~ who
    assert line =~ "client_address=198.51.100.23 user_agent=Luft/1.0 (iPhone) "

    assert [_] =
             events(log, "plugin_event=act plugin_outcome=invalid #{team}plugin_action=close ")

    assert [_] =
             events(
               log,
               "plugin_event=query plugin_outcome=invalid #{team}plugin_collection=invalid "
             )

    assert [_] =
             events(
               log,
               "plugin_event=act plugin_outcome=not_found #{team}plugin_action=invalid "
             )

    assert [_] = events(log, "plugin_event=open plugin_outcome=success #{team}")
    # Phoenix's own request line holds the path, so look only at these.
    refute log |> events("plugin_outcome=") |> Enum.join() =~ ~r/secret|forged/i

    # Person 2 can only read, so agreeing to either changes nothing.
    log =
      capture_log(fn ->
        publish(ctx, @fixture, "refused")
        answer("publish", nil, 2)
        assert {:error, _} = publish(ctx, @fixture, "refused")
        remove(ctx, "refused")
        answer("delete", nil, 2)
        assert {:error, _} = remove(ctx, "refused")
        stub_scope(can_create_threads: false)
        assert {403, _} = act(ctx, "create", %{"title" => "No"})
      end)

    for event <- ~w(publish delete) do
      assert [line] = events(log, "plugin_event=#{event} plugin_outcome=approver_forbidden ")
      assert line =~ who
      assert line =~ "approved_by=2 "
    end

    assert [line] = events(log, "plugin_event=act plugin_outcome=forbidden ")
    assert line =~ who

    stub_scope()
    log = capture_log(fn -> delete!(ctx) end)
    assert [line] = events(log, "plugin_event=delete plugin_outcome=success ")
    assert line =~ who
    assert line =~ "approved_by=1 "
  end

  test "slow storage can't hold a query or an action past its time", ctx do
    published(ctx, @fixture)
    for n <- 1..12, do: act!(ctx, "create", %{"title" => "Ticket #{n}"})
    [%{"id" => id} | _] = query!(ctx, %{})["items"]
    ada = act!(ctx, "add_customer", %{"name" => "Ada"})

    Application.put_env(:luft_server, :plugin_call_ms, 300)
    on_exit(fn -> Application.delete_env(:luft_server, :plugin_call_ms) end)
    Agent.update(FakeGit, &Map.put(&1, :object_delay, 60))

    # Reading all twelve takes at least 720 ms. Removing a customer lists them too.
    for call <- [
          fn -> api(ctx, :post, "/query", %{"collection" => "tickets"}) end,
          fn -> act(ctx, "remove_customer", %{"id" => ada["id"]}) end
        ] do
      {time, answer} = :timer.tc(call, :millisecond)
      assert {503, %{"code" => "unavailable"}} = answer
      assert time < 700
    end

    Agent.update(FakeGit, &Map.delete(&1, :object_delay))
    assert %{"votes" => 1} = act!(ctx, "vote", %{"id" => id})
    assert [%{"name" => "Ada"}] = stored(ctx, "customers", "name")
  end

  test "a deleted plugin's records never reach a new plugin with its id", ctx do
    published(ctx, @fixture)
    act!(ctx, "create", %{"title" => "Private"})
    delete!(ctx)
    assert {404, _} = api(ctx, :get, "")
    save!(ctx)
    assert {404, _} = api(ctx, :get, "")
    assert published(ctx, @fixture, "again") == 1
    assert %{"total" => 0} = query!(ctx, %{})
  end

  test "logic can't outlive its limits or reach the server", _ctx do
    records = %Records{
      app: %{"collections" => %{}, "actions" => %{}},
      files: %{},
      read: fn _ -> raise "unused" end,
      request_id: Ecto.UUID.generate(),
      now: "2026-12-24T10:00:00Z"
    }

    run = fn body ->
      Logic.call(
        [{"logic.lua", "function actions.x() #{body} end"}],
        ["actions", "x"],
        [],
        records,
        %{user_id: 1, now: records.now}
      )
    end

    for body <- [
          "while true do pcall(function() while true do end end) end",
          "local t = {} while true do t = {t, {}, {}} end",
          "return string.find(string.rep('a', 30000), '.-.-.-.-.-b')",
          "return io.open('/etc/passwd')",
          "return os.getenv('PATH')",
          "return load('return 1')()",
          "return require('os')"
        ] do
      assert {:error, message} = run.(body)
      assert is_binary(message)
    end

    list = Enum.to_list(1..60)
    assert {:ok, ^list, _} = run.("local r = {} for i = 1, 60 do r[i] = i end return r")
  end

  # Published plugins rely on all of this. Add entries to the file; removing
  # one, or lowering a limit, breaks plugins nobody is going to edit.
  test "nothing published plugins rely on is gone" do
    promised = "priv/plugins/surface.json" |> File.read!() |> Jason.decode!()
    assert promised["field_types"] -- App.types() == []

    assert promised["lua_functions"] -- (Logic.functions() ++ ~w(supports user_id now today)) ==
             []

    for {kept, now} <- [
          {promised["app_limits"], App.limits()},
          {promised["lua_limits"], Logic.limits()},
          {promised["record_limits"], Records.limits()}
        ],
        {name, limit} <- kept do
      assert now[name] >= limit, "#{name} went below #{limit}"
    end

    kit = File.read!("priv/plugins/kit.tsx")

    exported =
      ~r/^export (?:async )?(?:function|type) (\w+)/m
      |> Regex.scan(kit, capture: :all_but_first)
      |> List.flatten()

    forwarded =
      ~r/^export \{([^}]*)\}/m
      |> Regex.scan(kit, capture: :all_but_first)
      |> Enum.flat_map(fn [names] -> String.split(names, [",", " "], trim: true) end)

    assert promised["screen_components"] -- (exported ++ forwarded) == []
  end

  defp events(log, fields),
    do: log |> String.split("\n") |> Enum.filter(&String.contains?(&1, fields))

  defp tool(ctx, name, args, call \\ "call") do
    ctx.run
    |> PluginTools.tools()
    |> Enum.find(&match?(%{name: ^name}, &1))
    |> then(& &1.call.(args, %{tool_call_id: call}))
  end

  defp save!(ctx) do
    args = %{"id" => "support", "name" => "Support", "icon" => "support"}
    assert {:ok, _} = tool(ctx, "save_plugin", args)
  end

  defp remove(ctx, call), do: tool(ctx, "delete_plugin", %{"id" => "support"}, call)

  defp delete!(ctx) do
    assert {:park, _, _} = remove(ctx, "delete")
    answer("delete")
    assert {:ok, %{deleted: "support"}} = remove(ctx, "delete")
  end

  # Servers without NSH, such as CI, can't build a screen.
  defp buildable(version) do
    if LuftServer.Threads.Cards.available?(), do: version, else: Map.delete(version, "screen")
  end

  # A one-collection plugin. A field is its name, or {name, the name it had}.
  defp notes(fields, type \\ "string") do
    fields =
      for field <- fields do
        {name, was} = if is_tuple(field), do: field, else: {field, nil}
        field = %{"name" => name, "title" => String.capitalize(name), "type" => type}
        if was, do: Map.put(field, "was", was), else: field
      end

    %{
      "app" => %{
        "collections" => [%{"name" => "notes", "title" => "Notes", "fields" => fields}],
        "actions" => [
          %{
            "name" => "create",
            "title" => "Create",
            "input" => Enum.map(fields, &Map.delete(&1, "was"))
          }
        ]
      },
      "logic" => "function actions.create(input) return luft.create('notes', input) end\n",
      "tests" => "function tests.creates() actions.create({}) end"
    }
  end

  defp stored(ctx, collection, sort) do
    assert {200, %{"items" => items}} =
             api(ctx, :post, "/query", %{"collection" => collection, "sort" => sort})

    items
  end

  defp publish(ctx, version, call \\ "first") do
    LuftServer.Threads.PublishPlugin.call(Map.put(version, "id", "support"), %{
      opts: [run: ctx.run],
      tool_call_id: call
    })
  end

  defp published(ctx, version, call \\ "first") do
    assert {:park, _, _} = publish(ctx, version, call)
    answer("publish")
    assert {:ok, result} = publish(ctx, version, call)
    Jason.decode!(result)["version"]
  end

  # Edits the list at a path of names, such as ["collections", "tickets", "fields"].
  defp edit(version, path, fun), do: update_in(version["app"], &at(&1, path, fun))

  defp at(value, [], fun), do: fun.(value)

  defp at(value, [key | rest], fun) when is_map(value),
    do: Map.update!(value, key, &at(&1, rest, fun))

  defp at(values, [name | rest], fun),
    do: Enum.map(values, &if(&1["name"] == name, do: at(&1, rest, fun), else: &1))

  defp without(names), do: &Enum.reject(&1, fn value -> value["name"] in names end)

  defp question do
    Repo.one(
      from m in Message, where: m.kind == "decision", order_by: [desc: m.position], limit: 1
    )
  end

  # What `Threads.message/5` records for an answer, and the run resuming after it.
  defp answer(option, message \\ nil, person \\ 1) do
    message = message || question()

    decision =
      Map.merge(message.decision, %{
        "status" => "answered",
        "answer" => %{"option_id" => option, "text" => option},
        "answered_by_id" => person
      })

    Repo.update!(Ecto.Changeset.change(message, decision: decision))
    Repo.update_all(Run, set: [status: "running"])
    last = Repo.aggregate(Message, :max, :position)

    Repo.insert!(%Message{
      thread_id: message.thread_id,
      position: last + 1,
      kind: "human",
      body: option,
      author_id: person,
      author_session_id: session(person) |> elem(1) |> Map.fetch!(:id)
    })
  end

  defp session(id) do
    {:ok, token, session} =
      Sessions.create(%{
        claims: %{"sub" => to_string(id)},
        tokens: %{
          "access_token" => "upstream-#{id}",
          "refresh_token" => "refresh",
          "expires_in" => 3600
        }
      })

    {token, session}
  end

  defp act(ctx, action, input, request_id \\ Ecto.UUID.generate()),
    do: api(ctx, :post, "/actions/#{action}", %{"request_id" => request_id, "input" => input})

  defp act!(ctx, action, input) do
    assert {200, %{"result" => result}} = act(ctx, action, input)
    result
  end

  defp query!(ctx, options) do
    assert {200, page} = api(ctx, :post, "/query", Map.put(options, "collection", "tickets"))
    page
  end

  defp api(ctx, method, path, body \\ %{}) do
    conn =
      build_conn()
      |> put_req_cookie(Auth.cookie_name(), ctx.token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", LuftServer.Config.public_url())
      |> put_req_header("cf-connecting-ip", "198.51.100.23")
      |> put_req_header("user-agent", "Luft/1.0 (iPhone)")
      |> dispatch(
        LuftServerWeb.Endpoint,
        method,
        "/api/accounts/team/plugins/support" <> path,
        if(method == :post, do: Jason.encode!(body))
      )

    {conn.status, Jason.decode!(conn.resp_body)}
  end

  defp claimed_run(session) do
    thread =
      Repo.insert!(%Thread{
        account_id: 100,
        account_handle: "team",
        owner_id: 1,
        owner_session_id: session.id,
        request_id: Ecto.UUID.generate(),
        request_hash: "test",
        title: "Make a plugin",
        goal: "Make a plugin",
        provider: "chatgpt",
        model: "model",
        revision: 2
      })

    message =
      Repo.insert!(%Message{
        thread_id: thread.id,
        position: 1,
        kind: "human",
        body: "Make it",
        author_id: 1,
        author_session_id: session.id
      })

    run = Repo.insert!(%Run{thread_id: thread.id, message_id: message.id})
    Lease.want(thread.id, "thread")
    [%{epoch: epoch}] = Lease.claim("plugin-apps-test", 1)
    {:ok, {run, _}} = Threads.claim(run.id, epoch)
    run
  end

  defp stub_scope(opts \\ []) do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      ["Bearer upstream-" <> person] = Plug.Conn.get_req_header(conn, "authorization")
      person = String.to_integer(person)

      Req.Test.json(conn, %{
        user_id: person,
        account_id: 100,
        organization_id: Keyword.get(opts, :organization_id, 10),
        can_create_threads: person == 1 and Keyword.get(opts, :can_create_threads, true),
        people: [%{id: 1, handle: "person-1", active: true}]
      })
    end)
  end
end
