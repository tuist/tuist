defmodule AtlasWeb.InferenceControllerTest do
  use AtlasWeb.ConnCase, async: true

  alias Atlas.Audit.Activity
  alias Atlas.Inference
  alias Atlas.Inference.ModelBinding
  alias Atlas.Inference.Token
  alias Atlas.Inference.Usage
  alias Atlas.Repo
  alias AtlasWeb.InferenceController

  test "relays and records a billing rejection after a provider requires streaming", %{conn: conn} do
    unique = System.unique_integer([:positive])

    binding =
      Repo.insert!(%ModelBinding{name: "Balanced-#{unique}", upstream_provider: "test", upstream_model: "model"})

    token = Repo.insert!(%Token{name: "test", token_hash: "test-#{unique}", model_binding_id: binding.id})
    body = %{"error" => %{"type" => "credit_limit", "message" => "A positive credit balance is required."}}

    request = fn options ->
      if options[:json]["stream"] do
        response = %Req.Response{status: 402, headers: %{"content-type" => ["application/json"]}, body: ""}
        {first, last} = String.split_at(JSON.encode!(body), 30)
        into = Keyword.fetch!(options, :into)
        {:cont, acc} = into.({:data, first}, {%Req.Request{}, response})
        {:cont, {_request, response}} = into.({:data, last}, acc)
        {:ok, response}
      else
        {:ok, %Req.Response{status: 400, body: %{"error" => %{"code" => "streaming_required"}}}}
      end
    end

    Inference.put_process_config(
      providers: %{"test" => %{base_url: "https://provider.example", api_key: "test"}},
      request: request
    )

    on_exit(&Inference.delete_process_config/0)

    conn =
      conn
      |> assign(:inference_model_binding, binding)
      |> assign(:inference_token, token)
      |> InferenceController.chat_completions(%{"model" => binding.name, "messages" => []})

    assert json_response(conn, 402) == body
    usage = Repo.get_by!(Usage, token_id: token.id)
    assert usage.status == 402
  end

  test "correlates malformed ordinary completions without retaining provider values", %{conn: conn} do
    for {reason, category} <- [{nil, "null"}, {"PRIVATE_SENTINEL", "unrecognized"}, {17, "invalid_type"}] do
      {binding, token} = relay_fixture()

      body = %{
        "choices" => [
          %{"finish_reason" => reason, "message" => %{"content" => "PRIVATE_SENTINEL", "refusal" => "PRIVATE_SENTINEL"}}
        ],
        "error" => %{"message" => "PRIVATE_SENTINEL"}
      }

      Inference.put_process_config(
        providers: %{"test" => %{base_url: "https://provider.example", api_key: "PRIVATE_SENTINEL"}},
        request: fn request ->
          assert request[:json]["messages"] == [%{"role" => "user", "content" => "PRIVATE_SENTINEL"}]
          {:ok, %Req.Response{status: 200, body: body}}
        end
      )

      on_exit(&Inference.delete_process_config/0)

      response =
        conn
        |> put_req_header("x-request-id", "PRIVATE_SENTINEL_REQUEST_ID")
        |> Plug.RequestId.call(Plug.RequestId.init([]))
        |> assign(:inference_model_binding, binding)
        |> assign(:inference_token, token)
        |> InferenceController.chat_completions(%{
          "model" => binding.name,
          "messages" => [%{"role" => "user", "content" => "PRIVATE_SENTINEL"}]
        })

      assert json_response(response, 200) == body
      [correlation_id] = get_resp_header(response, "x-atlas-inference-id")
      assert correlation_id =~ ~r/\A[0-9a-f]{64}\z/
      metadata = Repo.get_by!(Activity, action: "inference.relayed", target_id: binding.id).metadata
      assert metadata["correlation_id"] == correlation_id
      assert metadata["relay_path"] == "ordinary"
      assert metadata["status"] == 200

      assert metadata["response_shape"] == %{
               "choice_count" => 1,
               "finish_reason" => category,
               "text_present" => true,
               "refusal_present" => true,
               "error_present" => true
             }

      refute JSON.encode!(metadata) =~ "PRIVATE_SENTINEL"
      refute Map.has_key?(metadata, "stream_done_seen")
    end
  end

  test "diagnoses incomplete fallback streams without changing reconstruction", %{conn: conn} do
    for {terminal?, done?} <- [{false, false}, {true, false}, {false, true}, {true, true}] do
      {binding, token} = relay_fixture()

      first = %{
        "id" => "PRIVATE_SENTINEL",
        "created" => 1,
        "model" => "PRIVATE_SENTINEL",
        "choices" => [%{"index" => 0, "delta" => %{"role" => "assistant", "reasoning_content" => "PRIVATE_SENTINEL"}}]
      }

      terminal = %{
        "choices" => [%{"index" => 0, "finish_reason" => "stop", "delta" => %{"content" => "PRIVATE_SENTINEL"}}]
      }

      stream =
        "data: #{JSON.encode!(first)}\n\n" <>
          if(terminal?, do: "data: #{JSON.encode!(terminal)}\n\n", else: "") <>
          if(done?, do: "data: [DONE]\n\n", else: "")

      Inference.put_process_config(
        providers: %{"test" => %{base_url: "https://provider.example", api_key: "PRIVATE_SENTINEL"}},
        request: fn request ->
          if request[:json]["stream"] do
            into = Keyword.fetch!(request, :into)
            {first_half, last_half} = String.split_at(stream, 19)
            {:cont, acc} = into.({:data, first_half}, {%Req.Request{}, %Req.Response{status: 200, body: ""}})
            {:cont, {_request, response}} = into.({:data, last_half}, acc)
            {:ok, response}
          else
            {:ok, %Req.Response{status: 400, body: %{"error" => %{"code" => "streaming_required"}}}}
          end
        end
      )

      on_exit(&Inference.delete_process_config/0)

      response =
        conn
        |> assign(:inference_model_binding, binding)
        |> assign(:inference_token, token)
        |> InferenceController.chat_completions(%{"model" => binding.name, "messages" => []})

      body = json_response(response, 200)
      [choice] = body["choices"]
      assert choice["finish_reason"] == if(terminal?, do: "stop")
      assert choice["message"]["content"] == if(terminal?, do: "PRIVATE_SENTINEL")
      [correlation_id] = get_resp_header(response, "x-atlas-inference-id")
      metadata = Repo.get_by!(Activity, action: "inference.relayed", target_id: binding.id).metadata
      assert metadata["correlation_id"] == correlation_id
      assert metadata["relay_path"] == "streaming_required_fallback"
      assert metadata["status"] == 200
      assert metadata["stream_done_seen"] == done?
      assert metadata["stream_terminal_choice_seen"] == terminal?

      assert metadata["response_shape"] == %{
               "choice_count" => 1,
               "finish_reason" => if(terminal?, do: "stop", else: "null"),
               "text_present" => terminal?,
               "refusal_present" => false,
               "error_present" => false
             }

      refute JSON.encode!(metadata) =~ "PRIVATE_SENTINEL"
    end
  end

  test "reconstructs only the final transport attempt of a streaming fallback", %{conn: conn} do
    partial = completion_event("failed", %{"role" => "assistant", "content" => "FIRST-"})
    role_only = completion_event("failed", %{"role" => "assistant"})
    final = completion_event("final", %{"role" => "assistant", "content" => "SECOND"}, "stop") <> "data: [DONE]\n\n"
    rejection = %{"error" => %{"message" => "unavailable"}}

    for {first, status, body, expected_status} <- [
          {partial, 200, final, 200},
          {role_only, 200, "", 502},
          {nil, 200, final, 200},
          {partial, 503, JSON.encode!(rejection), 503}
        ] do
      {binding, token} = relay_fixture()
      {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listener)
      on_exit(fn -> :gen_tcp.close(listener) end)

      server =
        start_supervised!(
          {Task,
           fn ->
             socket = accept_request(listener)

             if first do
               :ok =
                 :gen_tcp.send(socket, [
                   "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n",
                   Integer.to_string(byte_size(first), 16),
                   "\r\n",
                   first,
                   "\r\n"
                 ])

               # Close only after the collector received the failed attempt's bytes.
               await_collected(byte_size(first))
             end

             # No terminating chunk: Mint must report a real transport failure.
             :gen_tcp.close(socket)
             socket = accept_request(listener)
             content_type = if status == 200, do: "text/event-stream", else: "application/json"

             :ok =
               :gen_tcp.send(socket, [
                 "HTTP/1.1 #{status} Response\r\nContent-Type: #{content_type}\r\n",
                 "Connection: close\r\nContent-Length: #{byte_size(body)}\r\n\r\n",
                 body
               ])

             :gen_tcp.close(socket)
           end},
          id: make_ref()
        )

      monitor = Process.monitor(server)

      Inference.put_process_config(
        providers: %{"test" => %{base_url: "http://127.0.0.1:#{port}", api_key: "test"}},
        request: fn request ->
          if request[:json]["stream"] do
            into = Keyword.fetch!(request, :into)

            request
            |> Keyword.put(:receive_timeout, 5000)
            |> Keyword.put(:into, fn {:data, data} = event, acc ->
              result = into.(event, acc)
              send(server, {:collected, byte_size(data)})
              result
            end)
            |> Req.request()
          else
            {:ok, %Req.Response{status: 400, body: %{"error" => %{"code" => "streaming_required"}}}}
          end
        end
      )

      on_exit(&Inference.delete_process_config/0)

      response =
        conn
        |> assign(:inference_model_binding, binding)
        |> assign(:inference_token, token)
        |> InferenceController.chat_completions(%{"model" => binding.name, "messages" => []})

      result = json_response(response, expected_status)

      case expected_status do
        200 ->
          assert result["id"] == "final"
          assert [choice] = result["choices"]
          assert choice["message"]["content"] == "SECOND"
          assert choice["finish_reason"] == "stop"

        502 ->
          assert result["error"]["type"] == "server_error"

        503 ->
          assert result == rejection
      end

      assert_receive {:DOWN, ^monitor, :process, ^server, :normal}, 5000
    end
  end

  defp completion_event(id, delta, finish_reason \\ nil) do
    payload = %{
      "id" => id,
      "created" => 1,
      "model" => "model",
      "choices" => [%{"index" => 0, "delta" => delta, "finish_reason" => finish_reason}]
    }

    "data: #{JSON.encode!(payload)}\n\n"
  end

  defp accept_request(listener) do
    {:ok, socket} = :gen_tcp.accept(listener, 5000)
    :ok = :inet.setopts(socket, packet: :http_bin)
    {:ok, {:http_request, :POST, _, _}} = :gen_tcp.recv(socket, 0, 5000)
    read_request_headers(socket, 0)
    socket
  end

  defp await_collected(remaining) when remaining <= 0, do: :ok

  defp await_collected(remaining) do
    assert_receive {:collected, count}, 5000
    await_collected(remaining - count)
  end

  defp read_request_headers(socket, content_length) do
    case :gen_tcp.recv(socket, 0, 5000) do
      {:ok, {:http_header, _, :"Content-Length", _, length}} ->
        read_request_headers(socket, String.to_integer(length))

      {:ok, {:http_header, _, _, _, _}} ->
        read_request_headers(socket, content_length)

      {:ok, :http_eoh} ->
        :ok = :inet.setopts(socket, packet: :raw)
        if content_length > 0, do: assert({:ok, _} = :gen_tcp.recv(socket, content_length, 5000))
    end
  end

  defp relay_fixture do
    unique = System.unique_integer([:positive])

    binding =
      Repo.insert!(%ModelBinding{name: "Diagnostic-#{unique}", upstream_provider: "test", upstream_model: "model"})

    token = Repo.insert!(%Token{name: "test", token_hash: "test-#{unique}", model_binding_id: binding.id})
    {binding, token}
  end
end
