defmodule LuftServer.Threads.ProviderTest do
  use ExUnit.Case, async: true

  import Plug.Conn

  alias Ecto.Adapters.SQL.Sandbox
  alias LuftServer.Agents.Lease
  alias LuftServer.AISubscriptions.Inference
  alias LuftServer.FakeOpenAI
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads.Attachments
  alias LuftServer.Threads.Message
  alias LuftServer.Threads.ModelFence
  alias LuftServer.Threads.Provider
  alias LuftServer.Threads.Run
  alias LuftServer.Threads.Thread

  setup do
    owner = Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    :ok
  end

  test "ReqLLM executes text-part instructions through the delegated transport" do
    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)
    test = self()

    FakeOpenAI.stub(
      respond: fn request ->
        assert request["instructions"] ==
                 "First instruction.\nSecond instruction.\nDeveloper instruction."

        assert request["input"] == [
                 %{
                   "role" => "user",
                   "content" => [%{"type" => "input_text", "text" => "hi again"}]
                 }
               ]

        send(test, :inferred)
        "hello again"
      end
    )

    context =
      ReqLLM.Context.new([
        ReqLLM.Context.system([
          ReqLLM.Message.ContentPart.text("First instruction."),
          ReqLLM.Message.ContentPart.text("Second instruction.")
        ]),
        %ReqLLM.Message{
          role: :developer,
          content: [
            ReqLLM.Message.ContentPart.text("Developer instruction.",
              metadata: %{cache_control: %{type: "ephemeral"}}
            )
          ]
        },
        ReqLLM.Context.user("hi again")
      ])

    {:ok, opts} = Provider.client_opts(thread)
    opts = ModelFence.wrap(opts, run, self())
    {model, opts} = Keyword.pop!(opts, :model)
    opts = Keyword.take(opts, [:api_key, :base_url]) ++ opts[:llm_request_options]

    assert {:ok, response} = ReqLLM.generate_text(model, context, opts)
    assert ReqLLM.Response.text(response) == "hello again"
    assert_received :inferred
  end

  test "requests over Plug's 1MB JSON default reach the delegated transport" do
    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)
    test = self()
    prompt = String.duplicate("a", 2_000_000)

    FakeOpenAI.stub(
      respond: fn request ->
        assert [%{"content" => [%{"text" => ^prompt}]}] = request["input"]
        send(test, :inferred)
        "ok"
      end
    )

    {:ok, opts} = Provider.client_opts(thread)
    opts = ModelFence.wrap(opts, run, self())
    {model, opts} = Keyword.pop!(opts, :model)
    opts = Keyword.take(opts, [:api_key, :base_url]) ++ opts[:llm_request_options]

    assert {:ok, _} =
             ReqLLM.generate_text(model, ReqLLM.Context.new([ReqLLM.Context.user(prompt)]), opts)

    assert_received :inferred
  end

  test "Condukt tool schemas retain optional fields through ReqLLM and the Responses adapter" do
    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)
    test = self()

    schema = %{
      type: "object",
      properties: %{
        base: %{type: "string", enum: ["noora", "nord"]},
        colors: %{
          type: "object",
          properties: %{
            "surface-background-primary" => %{type: "string", pattern: "^#[0-9a-fA-F]{6}$"}
          },
          additionalProperties: false
        }
      },
      additionalProperties: false
    }

    inline =
      Condukt.tool(
        name: "client_set_theme",
        description: "Theme",
        parameters: schema,
        call: fn _, _ -> {:ok, "ok"} end
      )

    spec = Condukt.Tool.to_spec(inline)

    tool =
      ReqLLM.tool(
        name: spec.name,
        description: spec.description,
        parameter_schema: Condukt.Session.Translate.normalize_json_schema(spec.parameters),
        callback: fn _ -> "ok" end
      )

    FakeOpenAI.stub(
      respond: fn request ->
        assert [emitted] = request["tools"]
        assert emitted["name"] == "client_set_theme"
        assert emitted["strict"] == false
        assert emitted["parameters"] == Jason.decode!(Jason.encode!(schema))
        refute Map.has_key?(emitted["parameters"], "required")
        refute Map.has_key?(emitted, "function")
        send(test, :tool_contract_preserved)
        "ok"
      end
    )

    {:ok, opts} = Provider.client_opts(thread)
    opts = ModelFence.wrap(opts, run, self())
    {model, opts} = Keyword.pop!(opts, :model)
    opts = Keyword.take(opts, [:api_key, :base_url]) ++ opts[:llm_request_options]

    assert {:ok, _} =
             ReqLLM.generate_text(
               model,
               ReqLLM.Context.new([ReqLLM.Context.user("hola")]),
               Keyword.put(opts, :tools, [tool])
             )

    assert_received :tool_contract_preserved
  end

  test "invalid tool contracts fail locally with only an index and safe category" do
    valid = %{
      "type" => "function",
      "function" => %{"name" => "valid", "parameters" => %{"type" => "object"}}
    }

    for {field, value, category} <- [
          {"name", "private.invalid.name", "name"},
          {"name", String.duplicate("x", 65), "name"},
          {"description", %{"private" => "content"}, "description"},
          {"strict", "private", "strict"},
          {"strict", nil, "strict"},
          {"parameters", nil, "parameters"},
          {"parameters", %{"type" => "array"}, "parameters"},
          {"parameters", %{"type" => "object", "properties" => []}, "properties"},
          {"parameters", %{"type" => "object", "required" => "private"}, "required"},
          {"parameters", %{"type" => "object", "required" => [42]}, "required"},
          {"parameters", %{"type" => "object", "required" => ["x", "x"]}, "required"}
        ] do
      invalid =
        valid |> put_in(["function", "name"], "other") |> put_in(["function", field], value)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, 400, :invalid_request} =
                   Inference.personal_completion(
                     "11",
                     %{
                       "model" => "test-model",
                       "messages" => [%{"role" => "user", "content" => "hola"}],
                       "tools" => [valid, invalid]
                     },
                     fn -> flunk("invalid tool must not reach credentials or authorization") end
                   )
        end)

      assert log =~ "tool_index: 1, schema_category: #{category}"
      refute log =~ "private"
    end

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, 400, :invalid_request} =
                 Inference.validate_request(%{
                   "model" => "test-model",
                   "messages" => [%{"role" => "user", "content" => "hola"}],
                   "tools" => [valid, valid]
                 })
      end)

    assert log =~ "tool_index: 1, schema_category: duplicate_name"

    assert :ok =
             Inference.validate_request(%{
               "model" => "test-model",
               "messages" => [%{"role" => "user", "content" => "hola"}],
               "tools" => [
                 valid,
                 %{"type" => "function", "function" => %{"name" => String.duplicate("x", 64)}}
               ]
             })
  end

  test "instruction parts stay text-only and bounded before upstream dispatch" do
    for role <- ["system", "developer"],
        content <- [
          [%{"type" => "text", "text" => 42}],
          [%{"type" => "image_url", "image_url" => %{"url" => "https://example.test/image"}}],
          [%{"type" => "unknown"}],
          List.duplicate(%{"type" => "text", "text" => "instruction"}, 33)
        ] do
      assert {:error, 400, :invalid_request} =
               LuftServer.AISubscriptions.Inference.personal_completion(
                 "11",
                 %{
                   "model" => "test-model",
                   "messages" => [%{"role" => role, "content" => content}]
                 },
                 fn ->
                   flunk("invalid instructions must fail before authorization or dispatch")
                 end
               )
    end
  end

  test "provider authentication failures retain their HTTP status and safe diagnostic" do
    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)

    FakeOpenAI.stub(
      respond: fn _request, conn ->
        conn |> put_status(401) |> Req.Test.json(%{error: %{message: "private auth detail"}})
      end
    )

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        conn = completion_conn(thread, run)
        assert conn.status == 401
        refute conn.resp_body =~ "private auth detail"
      end)

    assert log =~ "inference failed: http_error (HTTP 401)"
    refute log =~ "private auth detail"
  end

  test "accepted images cross the buffered provider boundary and inference validation" do
    {thread, run} = running()
    test = self()
    stub_scope()
    FakeOpenAI.connect(11)

    FakeOpenAI.stub(
      respond: fn request ->
        assert length(request["tools"]) == 64
        send(test, :validated)
        "seen"
      end
    )

    for {count, bytes, overhead} <- [{1, 900 * 1024, 10_000}, {4, 1_048_576, 1_048_576}] do
      file = %{
        "name" => "image.png",
        "mime_type" => "image/png",
        "data_base64" => Base.encode64(String.duplicate("x", bytes))
      }

      assert {:ok, files} = Attachments.validate(List.duplicate(file, count))
      images = Attachments.images([%{attachments: files}])

      parts =
        Enum.map(images, fn image ->
          %{type: "image_url", image_url: %{url: "data:#{image.media_type};base64,#{image.data}"}}
        end)

      body =
        Jason.encode!(%{
          # This incoming field is discarded when the stored model is pinned.
          # Also exercises reads above Plug's 8,000,000-byte default without
          # hitting Req.Test's own fixed 8,000,000-byte upstream JSON parser.
          model: String.duplicate("m", if(count == 4, do: 1_572_864, else: 1)),
          tools:
            for(
              n <- 1..64,
              do: %{
                type: "function",
                function: %{
                  name: "tool_#{n}",
                  description: String.duplicate("d", 512),
                  parameters: %{type: "object"}
                }
              }
            ),
          messages: [
            %{role: "system", content: String.duplicate("p", overhead)},
            %{role: "user", content: parts}
          ]
        })

      conn =
        Plug.Test.conn(:post, "/chat/completions", body)
        |> ModelFence.call(
          run_id: run.id,
          attempt: run.attempt,
          worker: self(),
          inner: {Provider, thread: thread}
        )

      assert conn.status == 200
      assert_received :validated
    end

    conn =
      Plug.Test.conn(:post, "/chat/completions", String.duplicate("x", 8_388_609))
      |> ModelFence.call(
        run_id: run.id,
        attempt: run.attempt,
        worker: self(),
        inner: {Provider, thread: thread}
      )

    assert conn.status == 413
    refute_received :validated

    file = %{
      "name" => "big.png",
      "mime_type" => "image/png",
      "data_base64" => Base.encode64(String.duplicate("x", 1_048_577))
    }

    assert {:error, :invalid_arguments} = Attachments.validate([file])

    assert {:error, :invalid_arguments} =
             Attachments.validate(List.duplicate(%{file | "data_base64" => "eA=="}, 5))
  end

  test "attachment compaction retains only the latest user turn's images" do
    image = %{type: :base64, media_type: "image/png", data: "eA=="}
    old = Condukt.Message.user("earlier", [image])
    current = Condukt.Message.user("latest", List.duplicate(image, 4))
    assert {:ok, [compacted, ^current]} = Attachments.compact([old, current], [])
    assert compacted.images == []
    assert compacted.content == old.content
  end

  test "explicit owner and author delegations use their own sessions and fresh scopes" do
    owner = session(11, "owner-token")
    author = session(12, "author-token")

    thread = %Thread{
      owner_id: 11,
      owner_session_id: owner.id,
      account_id: 21,
      account_handle: "team"
    }

    stub_scope()
    assert {:ok, %{id: owner_id}, %{user_id: 11}} = Provider.owner(thread)
    assert owner_id == owner.id

    assert {:ok, %{id: author_id}, %{user_id: 12}} =
             Provider.author(thread, %Message{author_id: 12, author_session_id: author.id})

    assert author_id == author.id
    assert_received {:scope, "Bearer owner-token"}
    assert_received {:scope, "Bearer author-token"}
  end

  test "missing or mismatched delegation never falls back to another live session" do
    owner = session(11, "owner-token")
    _other = session(11, "another-token")

    thread = %Thread{
      owner_id: 11,
      owner_session_id: owner.id,
      account_id: 21,
      account_handle: "team"
    }

    Repo.delete!(owner)

    Req.Test.stub(LuftServer.Tuist, fn _ ->
      flunk("must not contact upstream using another session")
    end)

    assert {:error, :delegation_unavailable} = Provider.owner(thread)
    assert {:error, :delegation_unavailable} = Provider.owner(%{thread | owner_session_id: nil})

    assert {:error, :delegation_unavailable} =
             Provider.author(thread, %Message{author_id: 11, author_session_id: nil})

    wrong = session(12, "author-token")

    assert {:error, :delegation_unavailable} =
             Provider.owner(%{thread | owner_session_id: wrong.id})
  end

  test "fresh scope revocation and tenant mismatch fail closed" do
    owner = session(11, "owner-token")

    thread = %Thread{
      owner_id: 11,
      owner_session_id: owner.id,
      account_id: 21,
      account_handle: "team"
    }

    Req.Test.stub(LuftServer.Tuist, fn conn -> conn |> put_status(403) |> Req.Test.json(%{}) end)
    assert {:error, :delegation_unavailable} = Provider.owner(thread)
    stub_scope(22)
    assert {:error, :delegation_unavailable} = Provider.owner(thread)
    assert {:error, :delegation_unavailable} = Provider.owner(%{thread | account_handle: nil})
  end

  test "the model catalog is the session's own subscription's" do
    owner = session(11, "owner-token")
    other = session(12, "other-token")
    FakeOpenAI.connect(11)
    FakeOpenAI.stub()

    assert :ok = Provider.validate_model(owner, "chatgpt", "test-model")
    assert {:error, :model_unavailable} = Provider.validate_model(other, "chatgpt", "test-model")
    assert {:error, :model_unavailable} = Provider.validate_model(owner, "chatgpt", "not-listed")
  end

  test "buffered transport pins stored provider/model, owner token and lease fence" do
    {thread, run} = running()
    test = self()

    stub_scope()
    FakeOpenAI.connect(11)
    # Another person's subscription is never used for this owner's thread.
    FakeOpenAI.connect(12, "other-person-token")

    FakeOpenAI.stub(
      respond: fn request ->
        # The stored model wins over the one the request named.
        assert request["model"] == "test-model"
        refute Map.has_key?(request, "api_key")
        send(test, :inferred)
        "hello"
      end
    )

    conn = completion_conn(thread, run)
    assert conn.status == 200
    assert_received :inferred
    assert_received {:thread_model_process, _}
    Repo.update!(Ecto.Changeset.change(run, attempt: run.attempt + 1))
    assert completion_conn(thread, run).status == 409
    refute_received :inferred
  end

  test "inference failures log safe categories without upstream content or credentials" do
    {thread, run} = running()
    stub_scope()
    LuftServer.FakeOpenAI.connect(11)

    LuftServer.FakeOpenAI.stub(
      respond: fn _request, conn ->
        conn
        |> put_status(400)
        |> Req.Test.json(%{
          error: %{code: "context_length_exceeded", message: "private upstream content"}
        })
      end
    )

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        conn = completion_conn(thread, run)
        assert conn.status == 400
        refute conn.resp_body =~ "private upstream content"
      end)

    assert log =~ "thread #{thread.id} inference failed: context_length (HTTP 400)"
    refute log =~ "private upstream content"
    refute log =~ LuftServer.FakeOpenAI.token()
  end

  test "invalid requests distinguish local validation from upstream rejection without private details" do
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, 400, :invalid_request} =
                 LuftServer.AISubscriptions.Inference.personal_completion(
                   "11",
                   %{"messages" => "private request content"},
                   fn -> flunk("invalid requests must not reach authorization") end
                 )
      end)

    assert log =~ "source: local_validation"
    refute log =~ "private request content"

    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)

    for {event_type, error, parameter} <- [
          {"error", %{code: "invalid_prompt", param: "private parameter"}, "unknown"},
          {"response.failed",
           %{type: "invalid_request_error", param: "tools[0].private_parameter"}, "tools"},
          {"error", %{type: "invalid_request_error", param: "input[0].private_parameter"},
           "input"}
        ] do
      FakeOpenAI.stub(
        respond: fn _request, conn ->
          error = Map.put(error, :message, "private upstream content")

          event =
            if event_type == "response.failed",
              do: %{type: event_type, response: %{error: error}},
              else: %{type: event_type, error: error}

          send_resp(conn, 200, "data: " <> Jason.encode!(event) <> "\n\n")
        end
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          conn = completion_conn(thread, run)
          assert conn.status == 400
          refute conn.resp_body =~ "private"
        end)

      assert log =~ "source: upstream_stream, parameter: #{parameter}"
      assert log =~ "thread #{thread.id} inference failed: invalid_request (HTTP 400)"
      refute log =~ "source: local_validation"
      refute log =~ "private"
      refute log =~ FakeOpenAI.token()
    end
  end

  test "upstream tool diagnostics retain bounded indices but never private schema paths" do
    {thread, run} = running()
    stub_scope()
    FakeOpenAI.connect(11)

    for transport <- [:stream, :http],
        {parameter, diagnostic} <- [
          {"tools[0].parameters.properties.private_field",
           "tool_index: 0, schema_category: parameters"},
          {"tools[63].function.name", "tool_index: 63, schema_category: name"},
          {"tools[1].private_field", "tool_index: 1, schema_category: unknown"},
          {"tools[64].parameters.private_field", nil},
          {"tools[999999].private_field", nil}
        ] do
      FakeOpenAI.stub(
        respond: fn _request, conn ->
          event = %{
            type: "error",
            error: %{
              type: "invalid_request_error",
              param: parameter,
              message: "private upstream content"
            }
          }

          if transport == :stream,
            do: send_resp(conn, 200, "data: " <> Jason.encode!(event) <> "\n\n"),
            else: conn |> put_status(400) |> Req.Test.json(%{error: event.error})
        end
      )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert completion_conn(thread, run).status == 400
        end)

      if diagnostic, do: assert(log =~ diagnostic), else: refute(log =~ "tool_index:")

      assert log =~
               if(transport == :stream,
                 do: "source: upstream_stream",
                 else: "source: upstream_http"
               )

      refute log =~ "private"
      refute log =~ FakeOpenAI.token()
    end
  end

  test "model process dies with its worker rather than inferring as an orphan" do
    {_thread, run} = running()
    stub_scope()
    test = self()

    worker =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    model =
      spawn(fn ->
        receive do
          :start ->
            ModelFence.call(Plug.Test.conn(:post, "/"),
              run_id: run.id,
              attempt: run.attempt,
              worker: worker,
              inner: fn conn ->
                send(test, :model_started)

                receive do
                  :finish -> conn
                end
              end
            )
        end
      end)

    Sandbox.allow(Repo, self(), model)
    Req.Test.allow(LuftServer.Tuist, self(), model)
    ref = Process.monitor(model)
    send(model, :start)
    assert_receive :model_started
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^ref, :process, ^model, :killed}
  end

  defp completion_conn(thread, run) do
    :post
    |> Plug.Test.conn(
      "/chat/completions",
      Jason.encode!(%{
        model: "not-the-stored-model",
        api_key: "untrusted",
        messages: [%{role: "user", content: "hello"}]
      })
    )
    |> ModelFence.call(
      run_id: run.id,
      attempt: run.attempt,
      worker: self(),
      inner: {Provider, thread: thread}
    )
  end

  defp stub_scope(account \\ 21) do
    test = self()
    Req.Test.stub(LuftServer.Tuist, &scope(&1, test, account))
  end

  defp scope(conn, test, account) do
    assert conn.request_path == "/api/accounts/team/luft-context"
    [token] = get_req_header(conn, "authorization")
    send(test, {:scope, token})
    id = if token == "Bearer owner-token", do: 11, else: 12

    Req.Test.json(conn, %{
      user_id: id,
      account_id: account,
      organization_id: account,
      can_create_threads: true,
      people: [
        %{id: 11, handle: "owner", active: true},
        %{id: 12, handle: "author", active: true}
      ]
    })
  end

  defp running do
    owner = session(11, "owner-token")

    thread =
      Repo.insert!(%Thread{
        owner_id: 11,
        owner_session_id: owner.id,
        account_id: 21,
        account_handle: "team",
        request_id: Ecto.UUID.generate(),
        request_hash: <<1>>,
        title: "Test",
        goal: "hello",
        provider: "chatgpt",
        model: "test-model"
      })

    message =
      Repo.insert!(%Message{
        thread_id: thread.id,
        position: 1,
        kind: "human",
        author_id: 11,
        author_session_id: owner.id,
        body: "hello"
      })

    Lease.want(thread.id, "thread")
    [%{epoch: epoch}] = Lease.claim(Ecto.UUID.generate(), 1)

    run =
      Repo.insert!(%Run{
        thread_id: thread.id,
        message_id: message.id,
        status: "running",
        attempt: epoch
      })

    {thread, run}
  end

  defp session(id, token) do
    {:ok, _, session} =
      Sessions.create(%{
        claims: %{"sub" => to_string(id)},
        tokens: %{"access_token" => token, "refresh_token" => "refresh", "expires_in" => 3600}
      })

    session
  end
end
