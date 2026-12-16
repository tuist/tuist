defmodule LuftServerWeb.AttentionHomeControllerTest do
  use LuftServerWeb.ConnCase, async: true
  use Oban.Testing, repo: LuftServer.Repo

  alias LuftServer.Home.Worker
  alias LuftServer.Sessions

  defmodule Router do
    use Phoenix.Router
    import Phoenix.ConnTest, only: []

    get "/api/accounts/:account_handle/home", LuftServerWeb.AttentionHomeController, :show
    post "/api/accounts/:account_handle/home", LuftServerWeb.AttentionHomeController, :refresh
  end

  setup do
    {:ok, _, session} =
      Sessions.create(%{
        claims: %{"sub" => "1"},
        tokens: %{
          "access_token" => "upstream",
          "refresh_token" => "refresh",
          "expires_in" => 3600
        }
      })

    %{session: session}
  end

  test "account-scoped home reads and refreshes are private and finish through the durable worker",
       ctx do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      assert conn.request_path == "/api/accounts/team/luft-context"

      Req.Test.json(conn, %{
        user_id: 1,
        account_id: 100,
        organization_id: 10,
        can_create_threads: true,
        people: []
      })
    end)

    conn = request(ctx.session, :get)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert %{"status" => "refreshing", "snapshot" => nil} = json_response(conn, 200)
    assert %{"status" => "refreshing"} = ctx.session |> request(:post) |> json_response(200)
    assert [job] = all_enqueued(worker: Worker)
    assert :ok = Worker.perform(job)

    assert %{"status" => "ready", "snapshot" => %{"items" => []}} =
             ctx.session |> request(:get) |> json_response(200)
  end

  test "lost account access fails closed without scheduling work", ctx do
    Req.Test.stub(LuftServer.Tuist, fn conn -> conn |> put_status(403) |> Req.Test.json(%{}) end)
    conn = request(ctx.session, :get)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert json_response(conn, 404)
    assert all_enqueued(worker: Worker) == []
  end

  defp request(session, method) do
    method
    |> Plug.Test.conn("/api/accounts/team/home")
    |> assign(:session, session)
    |> Router.call(Router.init([]))
  end
end
