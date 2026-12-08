defmodule AtlasWeb.InferenceController do
  use AtlasWeb, :controller

  alias Atlas.Audit
  alias Atlas.Inference
  alias Atlas.Inference.ModelBinding
  alias Atlas.Inference.Token

  require Logger

  def models(conn, _params) do
    binding = conn.assigns.inference_model_binding

    json(conn, %{
      object: "list",
      data: [
        %{
          id: binding.name,
          object: "model",
          created: unix_time(binding.inserted_at),
          owned_by: "atlas"
        }
      ]
    })
  end

  def chat_completions(conn, params) do
    binding = conn.assigns.inference_model_binding
    token = conn.assigns.inference_token
    params = Inference.cap_atlas_inference_output(token, params)

    with {:ok, requested_model} <- fetch_requested_model(params),
         true <- Inference.model_allowed?(binding, requested_model),
         {:ok, request} <- Inference.relay_request(binding, params) do
      if streamed?(params) do
        stream_upstream(conn, binding, token, request)
      else
        # Hash Plug.RequestId's value: callers may supply arbitrary request IDs.
        request_id = List.first(get_resp_header(conn, "x-request-id")) || :crypto.strong_rand_bytes(16)
        correlation_id = Base.encode16(:crypto.hash(:sha256, request_id), case: :lower)
        conn |> put_resp_header("x-atlas-inference-id", correlation_id) |> proxy_upstream(binding, token, request)
      end
    else
      {:error, :missing_model} ->
        openai_error(
          conn,
          :bad_request,
          "The request must include a model.",
          "invalid_request_error"
        )

      false ->
        openai_error(
          conn,
          :forbidden,
          "This token is not allowed to use the requested model.",
          "invalid_request_error"
        )

      {:error, :upstream_not_configured} ->
        openai_error(
          conn,
          :bad_gateway,
          "The requested model is not configured with an upstream provider.",
          "server_error"
        )
    end
  end

  def embeddings(
        %Plug.Conn{assigns: %{inference_model_binding: %ModelBinding{} = binding, inference_token: %Token{} = token}} =
          conn,
        params
      ) do
    with {:ok, requested_model} <- fetch_requested_model(params),
         true <- Inference.model_allowed?(binding, requested_model),
         {:ok, request} <- Inference.relay_embedding_request(binding, params) do
      proxy_upstream(conn, binding, token, request, :embedding)
    else
      {:error, :missing_model} ->
        openai_error(
          conn,
          :bad_request,
          "The request must include a model.",
          "invalid_request_error"
        )

      false ->
        openai_error(
          conn,
          :forbidden,
          "This token is not allowed to use the requested model.",
          "invalid_request_error"
        )

      {:error, :upstream_not_configured} ->
        openai_error(
          conn,
          :bad_gateway,
          "The requested model is not configured with an upstream provider.",
          "server_error"
        )
    end
  end

  def decisions(conn, params) do
    binding = conn.assigns.inference_model_binding
    token = conn.assigns.inference_token

    with {:ok, requested_model} <- fetch_requested_model(params),
         true <- Inference.model_allowed?(binding, requested_model),
         :ok <- decision_token_allowed(token),
         false <- streamed?(params),
         {:ok, request} <- Inference.relay_decision_request(binding, params) do
      proxy_upstream(conn, binding, token, request, :decision)
    else
      {:error, :missing_model} ->
        openai_error(conn, :bad_request, "The request must include a model.", "invalid_request_error")

      false ->
        openai_error(conn, :forbidden, "This token is not allowed to use the requested model.", "invalid_request_error")

      true ->
        openai_error(conn, :bad_request, "Decision requests do not support streaming.", "invalid_request_error")

      {:error, :atlas_role_token} ->
        openai_error(conn, :forbidden, "Decision requests require a dedicated profile token.", "invalid_request_error")

      {:error, :decision_not_configured} ->
        openai_error(conn, :bad_request, "The provider has no decision endpoint configured.", "invalid_request_error")

      {:error, :upstream_not_configured} ->
        openai_error(
          conn,
          :bad_gateway,
          "The requested model is not configured with an upstream provider.",
          "server_error"
        )
    end
  end

  defp decision_token_allowed(%Token{atlas_role: nil}), do: :ok
  defp decision_token_allowed(%Token{}), do: {:error, :atlas_role_token}

  defp proxy_upstream(conn, %ModelBinding{} = binding, %Token{} = token, request, operation \\ :chat_completion) do
    case Inference.request_fun().(request) do
      {:ok, response} ->
        if operation == :chat_completion and Inference.streaming_required?(response) do
          proxy_streaming_completion(conn, binding, token, request, operation)
        else
          diagnostics =
            if operation == :chat_completion, do: completion_diagnostics(conn, response, "ordinary"), else: %{}

          record_relay(binding, token, response, nil, operation, diagnostics)
          send_upstream_response(conn, response, "application/json")
        end

      {:error, reason} ->
        log_upstream_transport_failure(binding, operation, reason)
        openai_error(conn, :bad_gateway, "The upstream provider request failed.", "server_error")
    end
  end

  defp proxy_streaming_completion(conn, binding, token, request, operation) do
    stream_ref = make_ref()
    Process.put(stream_ref, [])

    request =
      request
      |> Inference.streaming_request()
      |> Keyword.put(:into, collect_streamed_completion(stream_ref))
      |> Keyword.update!(:retry, fn retry ->
        fn request, response_or_error ->
          retry? = retry.(request, response_or_error)
          # Req retries the transport, but cannot undo the collector's external writes.
          if retry?, do: Process.put(stream_ref, [])
          retry?
        end
      end)

    try do
      case Inference.request_fun().(request) do
        {:ok, response} ->
          case Inference.completion_from_stream(response, Process.get(stream_ref)) do
            {:ok, response} ->
              diagnostics =
                conn
                |> completion_diagnostics(response, "streaming_required_fallback")
                |> Map.merge(stream_evidence(Process.get(stream_ref)))

              record_relay(binding, token, response, nil, operation, diagnostics)
              send_upstream_response(conn, response, "application/json")

            {:error, reason} ->
              log_upstream_stream_decode_failure(binding, operation, reason)

              openai_error(
                conn,
                :bad_gateway,
                "The upstream provider request failed.",
                "server_error"
              )
          end

        {:error, reason} ->
          log_upstream_transport_failure(binding, operation, reason)

          openai_error(
            conn,
            :bad_gateway,
            "The upstream provider request failed.",
            "server_error"
          )
      end
    after
      Process.delete(stream_ref)
    end
  end

  defp collect_streamed_completion(stream_ref) do
    fn {:data, data}, {request, response} ->
      Process.put(stream_ref, [data | Process.get(stream_ref, [])])
      {:cont, {request, response}}
    end
  end

  defp stream_upstream(conn, %ModelBinding{} = binding, %Token{} = token, request) do
    conn_ref = make_ref()
    Process.put(conn_ref, conn)
    Process.put(stream_usage_ref(conn_ref), nil)
    Process.put(stream_parser_ref(conn_ref), %ServerSentEvents.Parser{phase: :start})

    request = Keyword.put(request, :into, stream_into(conn_ref))

    response =
      case Inference.request_fun().(request) do
        {:ok, response} ->
          record_relay(
            binding,
            token,
            response,
            Process.get(stream_usage_ref(conn_ref)),
            :chat_completion
          )

          response

        {:error, reason} ->
          log_upstream_transport_failure(binding, :chat_completion, reason)
          nil
      end

    conn = Process.get(conn_ref)
    Process.delete(conn_ref)
    Process.delete(stream_usage_ref(conn_ref))
    Process.delete(stream_parser_ref(conn_ref))

    cond do
      chunked?(conn) ->
        conn

      is_nil(response) ->
        openai_error(conn, :bad_gateway, "The upstream provider request failed.", "server_error")

      true ->
        send_upstream_response(conn, response, "text/event-stream")
    end
  end

  defp stream_into(conn_ref) do
    fn {:data, data}, {request, response} ->
      conn =
        conn_ref
        |> Process.get()
        |> ensure_chunked(response, "text/event-stream")

      case chunk(conn, data) do
        {:ok, conn} ->
          put_stream_usage(conn_ref, data)
          Process.put(conn_ref, conn)
          {:cont, {request, response}}

        {:error, _reason} ->
          {:halt, {request, response}}
      end
    end
  end

  defp put_stream_usage(conn_ref, data) do
    parser = Process.get(stream_parser_ref(conn_ref), %ServerSentEvents.Parser{phase: :start})
    {events, parser} = ServerSentEvents.Parser.parse(parser, IO.iodata_to_binary(data))
    Process.put(stream_parser_ref(conn_ref), parser)

    Enum.each(events, &put_stream_event_usage(conn_ref, &1))
  end

  defp put_stream_event_usage(conn_ref, %{data: data}) do
    case Inference.usage_from_stream_event_data(data) do
      nil -> :ok
      usage -> Process.put(stream_usage_ref(conn_ref), usage)
    end
  end

  defp ensure_chunked(conn, response, fallback_content_type) do
    if chunked?(conn) do
      conn
    else
      conn
      |> put_resp_content_type(content_type(response_headers(response), fallback_content_type))
      |> send_chunked(response_status(response))
    end
  end

  defp send_upstream_response(conn, response, fallback_content_type) do
    conn =
      conn
      |> put_status(response_status(response))
      |> put_resp_content_type(content_type(response_headers(response), fallback_content_type))

    case response_body(response) do
      body when is_map(body) or is_list(body) -> json(conn, body)
      body when is_binary(body) -> send_resp(conn, conn.status, body)
      nil -> send_resp(conn, conn.status, "")
      body -> send_resp(conn, conn.status, to_string(body))
    end
  end

  defp stream_usage_ref(conn_ref), do: {conn_ref, :inference_usage}
  defp stream_parser_ref(conn_ref), do: {conn_ref, :inference_stream_parser}

  defp completion_diagnostics(conn, response, path) do
    body = diagnostic_body(response_body(response))
    choices = Map.get(body, "choices")

    choice =
      case choices do
        [choice | _] when is_map(choice) -> choice
        _ -> %{}
      end

    message =
      case Map.get(choice, "message") do
        message when is_map(message) -> message
        _ -> %{}
      end

    %{
      "correlation_id" => List.first(get_resp_header(conn, "x-atlas-inference-id")),
      "relay_path" => path,
      "response_shape" => %{
        "choice_count" => if(is_list(choices), do: length(choices)),
        "finish_reason" => finish_reason_category(Map.fetch(choice, "finish_reason")),
        "text_present" => is_binary(message["content"]) and message["content"] != "",
        "refusal_present" => not is_nil(message["refusal"]),
        "error_present" => not is_nil(body["error"])
      }
    }
  end

  defp diagnostic_body(body) when is_map(body), do: body

  defp diagnostic_body(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, body} when is_map(body) -> body
      _ -> %{}
    end
  end

  defp diagnostic_body(_body), do: %{}

  defp finish_reason_category({:ok, reason})
       when reason in ["stop", "length", "content_filter", "tool_calls", "function_call"], do: reason

  defp finish_reason_category({:ok, nil}), do: "null"
  defp finish_reason_category({:ok, reason}) when is_binary(reason), do: "unrecognized"
  defp finish_reason_category({:ok, _}), do: "invalid_type"
  defp finish_reason_category(:error), do: "missing"

  defp stream_evidence(chunks) do
    {events, _parser} =
      ServerSentEvents.Parser.parse(
        %ServerSentEvents.Parser{phase: :start},
        chunks |> Enum.reverse() |> IO.iodata_to_binary()
      )

    %{
      "stream_done_seen" => Enum.any?(events, &(String.trim(&1.data) == "[DONE]")),
      "stream_terminal_choice_seen" =>
        Enum.any?(events, fn event ->
          case JSON.decode(event.data) do
            {:ok, %{"choices" => choices}} when is_list(choices) ->
              Enum.any?(choices, fn choice -> is_map(choice) and is_binary(choice["finish_reason"]) end)

            _ ->
              false
          end
        end)
    }
  end

  defp record_relay(%ModelBinding{} = binding, %Token{} = token, response, usage_payload, operation, diagnostics \\ %{}) do
    Inference.touch_model_binding(binding)

    {:ok, usage} =
      Inference.record_usage(binding, token, response, usage_payload, operation: operation)

    status = response_status(response)

    metadata = %{
      "operation" => usage.operation,
      "upstream_provider" => binding.upstream_provider,
      "upstream_model" => binding.upstream_model,
      "status" => status,
      "token_id" => token.id,
      "token_name" => token.name,
      "path" => "/admin/inference/profiles/#{binding.id}",
      "input_tokens" => usage.input_tokens,
      "output_tokens" => usage.output_tokens,
      "total_tokens" => usage.total_tokens,
      "cost_usd" => usage.cost_usd
    }

    metadata = metadata |> Map.merge(diagnostics) |> decision_usage_metadata(response, binding, operation)

    Audit.record(:"inference.relayed", %{
      target_type: "inference_model",
      target_id: binding.id,
      target_label: binding.name,
      metadata: metadata
    })
  end

  defp decision_usage_metadata(metadata, response, binding, :decision) do
    if response_status(response) in 200..299 do
      reported? = Inference.decision_usage_reported?(response)

      if not reported? do
        Logger.warning("Decision provider omitted valid token usage for profile #{binding.id}; cost is unknown")
      end

      Map.put(metadata, "usage_reported", reported?)
    else
      metadata
    end
  end

  defp decision_usage_metadata(metadata, _response, _binding, _operation), do: metadata

  defp fetch_requested_model(%{"model" => model}) when is_binary(model) and model != "", do: {:ok, model}

  defp fetch_requested_model(%{model: model}) when is_binary(model) and model != "", do: {:ok, model}

  defp fetch_requested_model(_params), do: {:error, :missing_model}

  defp streamed?(%{"stream" => true}), do: true
  defp streamed?(%{stream: true}), do: true
  defp streamed?(_params), do: false

  defp response_status(%{status: status}) when is_integer(status), do: status
  defp response_status(_response), do: 200

  defp response_headers(%{headers: headers}) when is_list(headers), do: headers
  defp response_headers(%{headers: headers}) when is_map(headers), do: Map.to_list(headers)
  defp response_headers(_response), do: []

  defp response_body(%{body: body}), do: body
  defp response_body(_response), do: nil

  defp content_type(headers, fallback) do
    Enum.find_value(headers, fallback, fn
      {name, value} when is_binary(name) ->
        if String.downcase(name) == "content-type", do: header_value(value)

      {name, value} when is_atom(name) ->
        if name == :content_type, do: header_value(value)

      _other ->
        nil
    end)
  end

  defp header_value([value | _rest]) when is_binary(value), do: value
  defp header_value(value) when is_binary(value), do: value
  defp header_value(_value), do: nil

  defp chunked?(%Plug.Conn{state: :chunked}), do: true
  defp chunked?(_conn), do: false

  defp unix_time(nil), do: 0
  defp unix_time(%DateTime{} = datetime), do: DateTime.to_unix(datetime)

  defp openai_error(conn, status, message, type) do
    conn
    |> put_status(status)
    |> json(%{
      error: %{
        message: message,
        type: type,
        code: nil
      }
    })
  end

  defp log_upstream_transport_failure(%ModelBinding{} = binding, operation, reason) do
    Logger.warning(fn ->
      [
        "atlas.inference upstream transport failure ",
        "operation=",
        inspect(operation),
        " binding=",
        binding.name,
        " provider=",
        to_string(binding.upstream_provider),
        " model=",
        to_string(binding.upstream_model),
        " reason=",
        inspect(reason, limit: 20)
      ]
    end)
  end

  defp log_upstream_stream_decode_failure(%ModelBinding{} = binding, operation, reason) do
    Logger.warning(fn ->
      [
        "atlas.inference upstream stream decode failure ",
        "operation=",
        inspect(operation),
        " binding=",
        binding.name,
        " reason=",
        inspect(reason, limit: 20)
      ]
    end)
  end
end
