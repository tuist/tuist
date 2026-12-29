defmodule LuftServerWeb.ModelRoutingControllerTest do
  use LuftServerWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.ConnTest

  alias LuftServer.AISubscriptions.Inference
  alias LuftServer.FakeOpenAI
  alias LuftServer.ModelRouting
  alias LuftServer.NativeAuth
  alias LuftServer.Repo
  alias LuftServer.Threads.Provider

  setup do
    Req.Test.set_req_test_to_shared()
    pid = self()

    # Each ChatGPT account's catalog, and responses that report which account
    # and effort served them.
    Req.Test.stub(LuftServer.OpenAI, fn conn ->
      account = Plug.Conn.get_req_header(conn, "chatgpt-account-id") |> List.first()

      case conn.request_path do
        "/backend-api/codex/models" ->
          Req.Test.json(conn, %{
            models: [
              model("fast-model", ["low"]),
              model("gpt-6-sol", ["low", "medium", "high"])
            ]
          })

        "/backend-api/codex/responses" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn, length: 16_000_000)
          request = Jason.decode!(body)
          send(pid, {:response, account, request["model"], request["reasoning"]["effort"]})
          Plug.Conn.send_resp(conn, 200, completed())
      end
    end)

    stub_luft_access()
    work = FakeOpenAI.connect("1", token("work"))
    personal = FakeOpenAI.connect("1", token("personal"))
    # Older first: work is the first connected subscription.
    Repo.update_all(
      from(s in LuftServer.AISubscriptions.Subscription, where: s.id == ^work.id),
      set: [inserted_at: ~U[2026-01-01 00:00:00Z]]
    )

    %{bearer: bearer(), work: work.id, personal: personal.id}
  end

  test "routes start on Luft's defaults, and pins are saved and refused per route", %{
    bearer: bearer,
    personal: personal
  } do
    assert %{"routes" => [threads, home], "subscriptions" => subscriptions} =
             authorized(bearer) |> get("/api/me/model-routing") |> json_response(200)

    assert length(subscriptions) == 2

    assert %{"route" => "threads", "subscription_id" => nil, "model" => nil, "effort" => nil} =
             threads

    assert Enum.map(threads["models"], & &1["id"]) == ["fast-model", "gpt-6-sol"]
    assert %{"route" => "home", "efforts" => ["minimal", "low", "medium"]} = home

    assert %{"routes" => [threads, _home]} =
             authorized(bearer)
             |> put("/api/me/model-routing/threads", %{
               subscription_id: personal,
               model: "gpt-6-sol",
               effort: "high"
             })
             |> json_response(200)

    assert %{"subscription_id" => ^personal, "model" => "gpt-6-sol", "effort" => "high"} =
             threads

    for {route, attrs} <- [
          # The briefing never runs at high effort.
          {"home", %{effort: "high"}},
          # A model can't run at an effort its catalog doesn't list.
          {"threads", %{model: "fast-model", effort: "high"}},
          {"threads", %{model: "missing-model"}},
          {"threads", %{subscription_id: Ecto.UUID.generate()}},
          {"threads", %{subscription_id: "../x"}}
        ] do
      assert authorized(bearer)
             |> put("/api/me/model-routing/#{route}", attrs)
             |> json_response(422),
             "#{route} #{inspect(attrs)}"
    end

    assert authorized(bearer) |> put("/api/me/model-routing/other", %{}) |> json_response(404)

    # Back to Auto.
    assert %{"routes" => [%{"subscription_id" => nil, "model" => nil, "effort" => nil}, _]} =
             authorized(bearer)
             |> put("/api/me/model-routing/threads", %{subscription_id: nil, model: nil})
             |> json_response(200)
  end

  test "runs use the pinned subscription, model and effort, and never fall back", %{
    bearer: bearer,
    personal: personal
  } do
    session = %{user_sub: "1"}
    run = fn route -> Inference.personal_completion("1", params(route), fn -> true end) end

    # Auto: the first subscription, the default model, low effort.
    assert {:ok, _} = run.(ModelRouting.resolve(session, "home"))
    assert_received {:response, "work", "gpt-6-sol", "low"}

    authorized(bearer)
    |> put("/api/me/model-routing/home", %{subscription_id: personal, effort: "medium"})
    |> json_response(200)

    assert {:ok, _} = run.(ModelRouting.resolve(session, "home"))
    assert_received {:response, "personal", "gpt-6-sol", "medium"}

    # New threads start on the routed model, read from the routed subscription.
    authorized(bearer)
    |> put("/api/me/model-routing/threads", %{subscription_id: personal, model: "fast-model"})
    |> json_response(200)

    live = LuftServer.Sessions.get_by_id(hd(Repo.all(LuftServer.Sessions.Session)).id)
    assert {:ok, %{models: [%{"id" => "fast-model"} | _]}} = Provider.models(live)

    # The subscription list marks the pinned one as the one threads run on.
    assert %{"connections" => connections} =
             authorized(bearer) |> get("/api/me/ai-subscriptions") |> json_response(200)

    assert [^personal] = for(%{"runs_threads" => true, "id" => id} <- connections, do: id)

    # A pinned subscription that was disconnected fails the run instead of
    # spending the other one.
    authorized(bearer) |> delete("/api/me/ai-subscriptions/#{personal}") |> json_response(200)
    assert {:error, 503, :not_connected} = run.(ModelRouting.resolve(session, "home"))
    refute_received {:response, _, _, _}

    assert %{"routes" => [_, %{"subscription_available" => false}]} =
             authorized(bearer) |> get("/api/me/model-routing") |> json_response(200)
  end

  defp params(route) do
    %{
      "provider" => "chatgpt",
      "model" => route.model || Inference.default_model(:chatgpt),
      "effort" => route.effort,
      "messages" => [%{"role" => "user", "content" => "hi"}],
      "stream" => false
    }
    |> then(fn params ->
      if route.subscription_id,
        do: Map.put(params, "subscription_id", route.subscription_id),
        else: params
    end)
  end

  defp model(slug, efforts) do
    %{
      slug: slug,
      display_name: slug,
      visibility: "list",
      supported_reasoning_levels: Enum.map(efforts, &%{effort: &1})
    }
  end

  defp token(account) do
    claims = %{
      "exp" => System.os_time(:second) + 3600,
      "https://api.openai.com/auth" => %{"chatgpt_account_id" => account}
    }

    "header." <> Base.url_encode64(Jason.encode!(claims), padding: false) <> ".signature"
  end

  defp completed do
    event = %{
      type: "response.completed",
      response: %{
        id: "response",
        model: "gpt-6-sol",
        status: "completed",
        output: [%{type: "message", content: [%{type: "output_text", text: "ok"}]}],
        usage: %{input_tokens: 1, output_tokens: 1}
      }
    }

    "data: " <> Jason.encode!(event) <> "\n\n"
  end

  defp stub_luft_access do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      Req.Test.json(conn, %{
        user_id: 1,
        account_id: 1,
        organization_id: nil,
        can_create_threads: true,
        people: []
      })
    end)
  end

  defp authorized(bearer) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("accept", "application/json")
  end

  defp bearer do
    verifier = String.duplicate("v", 43)

    request = %{
      "client_id" => NativeAuth.client_id(),
      "response_type" => "code",
      "redirect_uri" => "luft://oauth-callback",
      "state" => "state",
      "code_challenge_method" => "S256",
      "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)
    }

    {:ok, callback, _session} =
      NativeAuth.complete(
        %{
          claims: %{"sub" => "1", "preferred_username" => "one"},
          tokens: %{
            "access_token" => "upstream-secret",
            "refresh_token" => "refresh",
            "expires_in" => 3600
          }
        },
        request
      )

    params = callback |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    {:ok, credentials} =
      NativeAuth.exchange(%{
        "grant_type" => "authorization_code",
        "client_id" => NativeAuth.client_id(),
        "redirect_uri" => "luft://oauth-callback",
        "code" => params["code"],
        "code_verifier" => verifier
      })

    credentials.access_token
  end
end
