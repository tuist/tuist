defmodule LuftServerWeb.PluginsControllerTest do
  use LuftServerWeb.ConnCase, async: false

  alias LuftServer.Agents.Lease
  alias LuftServer.FakeGit
  alias LuftServer.Git
  alias LuftServer.Git.OpsRepository
  alias LuftServer.Plugins
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads
  alias LuftServer.Threads.Message
  alias LuftServer.Threads.PluginTools
  alias LuftServer.Threads.Run
  alias LuftServer.Threads.Thread
  alias LuftServerWeb.Auth

  setup do
    previous = Application.get_env(:luft_server, :git_endpoint)
    start_supervised!(LuftServer.FakeGit)

    start_supervised!(
      {GRPC.Server.Supervisor,
       endpoint: LuftServer.FakeGit.Endpoint,
       port: 0,
       start_server: true,
       adapter_opts: [ip: {127, 0, 0, 1}]}
    )

    port = :ranch.get_port(inspect(LuftServer.FakeGit.Endpoint))
    Application.put_env(:luft_server, :git_endpoint, "127.0.0.1:#{port}")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:luft_server, :git_endpoint, previous),
        else: Application.delete_env(:luft_server, :git_endpoint)
    end)

    stub_scope()
    {token, session} = session(1)
    {:ok, token: token, session: session}
  end

  test "a person creates, edits and deletes a plugin from a thread", ctx do
    invoke = tools(ctx)
    assert index(ctx.token) == []

    assert {:ok, %{created: true}} =
             invoke.("save_plugin", %{"id" => "sales", "name" => " Sales ", "icon" => "chart"})

    assert {:ok, %{created: true}} =
             invoke.("save_plugin", %{"id" => "crm", "name" => "accounts", "icon" => "people"})

    assert index(ctx.token) == [
             %{"id" => "crm", "name" => "accounts", "icon" => "people"},
             %{"id" => "sales", "name" => "Sales", "icon" => "chart"}
           ]

    assert {:ok, %{created: false, name: "Sales", icon: "money"}} =
             invoke.("save_plugin", %{"id" => "sales", "icon" => "money"})

    assert {:ok, [%{id: "crm"}, %{id: "sales", name: "Sales", icon: "money"}]} =
             invoke.("list_plugins", %{})

    assert {:ok, %{deleted: "sales"}} = invoke.("delete_plugin", %{"id" => "sales"})
    assert {:error, "Not found" <> _} = invoke.("delete_plugin", %{"id" => "sales"})
    assert [%{"id" => "crm"}] = index(ctx.token)
  end

  test "opening an organization creates its repository once", ctx do
    stub_scope(can_create_threads: false)
    assert index(ctx.token) == []
    assert index(ctx.token) == []

    assert [%{id: key, organization_id: 10, provisioned_at: %DateTime{}}] =
             Repo.all(OpsRepository)

    assert Map.keys(Agent.get(FakeGit, & &1)) == [key]
  end

  test "opening finishes a creation that was interrupted before it was recorded", ctx do
    valid = %{"id" => "sales", "name" => "Sales", "icon" => "chart"}
    assert {:ok, _} = tools(ctx).("save_plugin", valid)
    Repo.update_all(OpsRepository, set: [provisioned_at: nil])

    assert [%{"id" => "sales"}] = index(ctx.token)
    assert [%{provisioned_at: %DateTime{}}] = Repo.all(OpsRepository)
  end

  test "opening creates the repository of a row that has none yet", ctx do
    %{id: key} = Repo.insert!(%OpsRepository{organization_id: 10})

    assert index(ctx.token) == []
    assert Map.keys(Agent.get(FakeGit, & &1)) == [key]
    assert [%{id: ^key, provisioned_at: %DateTime{}}] = Repo.all(OpsRepository)
  end

  @tag :capture_log
  test "a lost repository is an error until it is restored, never a new empty one", ctx do
    invoke = tools(ctx)
    valid = %{"id" => "sales", "name" => "Sales", "icon" => "chart"}
    assert {:ok, _} = invoke.("save_plugin", valid)
    stored = Agent.get_and_update(FakeGit, &{&1, %{}})

    assert %{"code" => "repository_missing"} = json_response(get_plugins(ctx.token), 503)

    for {tool, args} <- [
          {"list_plugins", %{}},
          {"save_plugin", valid},
          {"delete_plugin", %{"id" => "sales"}}
        ] do
      assert {:error, "This organization's plugin storage is missing" <> _} = invoke.(tool, args)
    end

    scope = %{organization_id: 10, user_id: 1}
    assert {:error, :repository_missing} = Git.commit(scope, "Save", "areas/sales.md", "# Sales")
    assert {:error, :repository_missing} = Git.main(scope)
    assert Agent.get(FakeGit, & &1) == %{}

    Agent.update(FakeGit, fn _ -> stored end)
    assert [%{"id" => "sales"}] = index(ctx.token)
  end

  test "rejects invalid plugins without storing them", ctx do
    invoke = tools(ctx)
    valid = %{"id" => "sales", "name" => "Sales", "icon" => "chart"}

    for change <- [
          %{"id" => "../sales"},
          %{"id" => "sales\n"},
          %{"name" => "  "},
          %{"name" => "Two\nlines"},
          %{"name" => String.duplicate("a", 41)},
          %{"icon" => "rocket"}
        ] do
      assert {:error, message} = invoke.("save_plugin", Map.merge(valid, change))
      assert is_binary(message)
    end

    assert {:error, _} = invoke.("save_plugin", Map.delete(valid, "icon"))
    assert index(ctx.token) == []

    assert {:ok, _} =
             invoke.("save_plugin", %{valid | "name" => String.duplicate("é", 40)})
  end

  test "keeps other files and manifest keys this version does not know", ctx do
    scope = %{organization_id: 10, user_id: 1, can_create_threads: true}
    :ok = Git.commit(scope, "Other", "areas/sales.md", "# Sales")

    :ok =
      Git.commit(
        scope,
        "Newer",
        "plugins/sales/plugin.json",
        ~s({"format":1,"name":"Sales","icon":"chart","screen":"home"})
      )

    :ok = Git.commit(scope, "Broken", "plugins/broken/plugin.json", "{")

    assert {:ok, _} = tools(ctx).("save_plugin", %{"id" => "sales", "name" => "Deals"})

    assert {:ok, %{"areas/sales.md" => "# Sales", "plugins/sales/plugin.json" => manifest}} =
             Git.files(10, "")

    assert %{"name" => "Deals", "screen" => "home"} = Jason.decode!(manifest)
    assert [%{"id" => "sales", "name" => "Deals"}] = index(ctx.token)
  end

  test "plugins stay inside their organization", ctx do
    assert {:ok, _} =
             tools(ctx).("save_plugin", %{"id" => "sales", "name" => "Sales", "icon" => "chart"})

    assert {:ok, []} = Plugins.list(%{organization_id: 11})
    organizations = Repo.aggregate(OpsRepository, :count)
    assert {:ok, []} = Plugins.list(%{organization_id: nil})
    assert Repo.aggregate(OpsRepository, :count) == organizations
  end

  test "someone who loses thread creation can see plugins but not change them", ctx do
    :ok =
      Git.commit(
        %{organization_id: 10, user_id: 1},
        "Seed",
        "plugins/sales/plugin.json",
        ~s({"format":1,"name":"Sales","icon":"chart"})
      )

    invoke = tools(ctx)
    stub_scope(can_create_threads: false)
    assert {:error, _} = invoke.("save_plugin", %{"id" => "sales", "name" => "Deals"})
    assert {:error, _} = invoke.("delete_plugin", %{"id" => "sales"})
    assert [%{"name" => "Sales"}] = index(ctx.token)
  end

  test "reports Git failures, and offers no tools without Git", ctx do
    run = claimed_run(ctx.session)
    Application.put_env(:luft_server, :git_endpoint, "127.0.0.1:1")
    assert json_response(get_plugins(ctx.token), 503)["code"] == "unavailable"
    assert Repo.all(OpsRepository) == []

    Application.delete_env(:luft_server, :git_endpoint)
    assert PluginTools.tools(run) == []
    assert index(ctx.token) == []
  end

  test "requires a session and membership", ctx do
    assert get_plugins(nil).status == 401
    Req.Test.stub(LuftServer.Tuist, &(&1 |> put_status(404) |> Req.Test.json(%{})))
    assert get_plugins(ctx.token).status in [403, 404]
  end

  defp tools(ctx) do
    tools = ctx.session |> claimed_run() |> PluginTools.tools()
    fn name, args -> Enum.find(tools, &(&1.name == name)).call.(args, %{}) end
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
        body: "Make a Sales plugin",
        author_id: 1,
        author_session_id: session.id
      })

    run = Repo.insert!(%Run{thread_id: thread.id, message_id: message.id})
    Lease.want(thread.id, "thread")
    [%{epoch: epoch}] = Lease.claim("plugins-test", 1)
    {:ok, {run, _}} = Threads.claim(run.id, epoch)
    run
  end

  defp index(token), do: json_response(get_plugins(token), 200)["plugins"]

  defp get_plugins(token) do
    conn = build_conn()
    conn = if token, do: put_req_cookie(conn, Auth.cookie_name(), token), else: conn
    get(conn, "/api/accounts/team/plugins")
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

  defp stub_scope(opts \\ []) do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      Req.Test.json(conn, %{
        user_id: 1,
        account_id: 100,
        organization_id: 10,
        can_create_threads: Keyword.get(opts, :can_create_threads, true),
        people: [%{id: 1, handle: "person-1", active: true}]
      })
    end)
  end
end
