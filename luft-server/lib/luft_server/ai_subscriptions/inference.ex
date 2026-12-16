defmodule LuftServer.AISubscriptions.Inference do
  @moduledoc """
  Personal subscription catalog and buffered ChatGPT inference, for the
  person `user_sub` names. Credentials never leave this module; upstream
  errors are reduced to private-data-free categories.
  """

  alias LuftServer.AISubscriptions
  alias LuftServer.Config

  require Logger

  # Matches `LuftServer.Threads.Provider`: four 1 MiB images expand to ~5.34 MiB
  # of base64, leaving ~2.66 MiB for prompts, history and tool definitions.
  @max_request_bytes 8_388_608

  def default_model(:chatgpt), do: "gpt-6-sol"

  @efforts ~w(minimal low medium high xhigh)

  @doc """
  The models and efforts one subscription can run: `subscription` is a
  subscription ID, or nil for the first connected ChatGPT subscription.
  """
  def subscription_models(user_sub, subscription) do
    with {:ok, %{provider: :chatgpt, access_token: token}} <-
           AISubscriptions.credentials(user_sub, subscription || :chatgpt),
         {:ok, models} <- catalog(token) do
      {:ok, models}
    else
      _ -> {:error, :models_unavailable}
    end
  end

  @doc """
  Fresh account-scoped provider catalog, read from `subscription` (nil for
  the first connected ChatGPT subscription); credentials and upstream
  instructions never leave this boundary.
  """
  def models(user_sub, authorized? \\ fn -> true end, subscription \\ nil) do
    {:ok, subscriptions} = AISubscriptions.list(%{user_sub: user_sub})

    Enum.reduce(subscriptions, %{models: [], errors: []}, fn
      %{"provider" => "chatgpt", "connected" => true}, catalog ->
        result =
          with {:ok, %{provider: :chatgpt, access_token: token}} <-
                 AISubscriptions.credentials(user_sub, subscription || :chatgpt),
               true <- authorized?.(),
               do: catalog(token)

        case result do
          {:ok, models} ->
            %{catalog | models: catalog.models ++ models}

          _ ->
            %{
              catalog
              | errors:
                  catalog.errors ++ [%{"provider" => "chatgpt", "code" => "models_unavailable"}]
            }
        end

      %{"provider" => "claude", "connected" => true}, catalog ->
        # Claude subscription credentials are not approved for third-party
        # inference. Do not impersonate Claude Code to bypass this restriction.
        %{
          catalog
          | errors:
              catalog.errors ++ [%{"provider" => "claude", "code" => "unsupported_subscription"}]
        }

      _, catalog ->
        catalog
    end)
  end

  def validate_model(user_sub, provider, model) do
    if provider == "chatgpt" and valid_model_id?(model) and
         Enum.any?(models(user_sub).models, &(&1["provider"] == provider and &1["id"] == model)),
       do: :ok,
       else: {:error, :model_unavailable}
  end

  def catalog(token) do
    with {:ok, account_id} <- chatgpt_account_id(token),
         {:ok, %{status: 200, body: %{"models" => models}}} when is_list(models) <-
           Req.get(
             Keyword.merge(Config.openai_req_options(),
               url: "https://chatgpt.com/backend-api/codex/models",
               # ChatGPT lists only models this client version supports (each has a
               # `minimal_client_version`), so an old value hides newer models.
               params: [client_version: "0.170.0"],
               headers: [
                 {"authorization", "Bearer " <> token},
                 {"chatgpt-account-id", account_id}
               ],
               retry: false,
               redirect: false,
               receive_timeout: 15_000,
               connect_options: [timeout: 5_000]
             )
           ) do
      choices =
        models
        |> Enum.filter(fn model ->
          is_map(model) and model["visibility"] == "list" and valid_model_id?(model["slug"]) and
            is_binary(model["display_name"]) and String.length(model["display_name"]) in 1..100 and
            is_list(model["supported_reasoning_levels"]) and
            Enum.any?(model["supported_reasoning_levels"], &match?(%{"effort" => "low"}, &1))
        end)
        |> Enum.uniq_by(& &1["slug"])
        |> Enum.take(31)
        |> Enum.map(
          &%{
            "provider" => "chatgpt",
            "id" => &1["slug"],
            "name" => &1["display_name"],
            "efforts" =>
              for(
                %{"effort" => effort} <- &1["supported_reasoning_levels"],
                effort in @efforts,
                uniq: true,
                do: effort
              )
          }
        )

      {:ok, choices}
    else
      _ -> {:error, :models_unavailable}
    end
  end

  def valid_model_id?(id) when is_binary(id),
    do: Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,99}\z/, id)

  def valid_model_id?(_), do: false

  @doc "Checks the request before credentials are loaded or any provider is contacted."
  def validate_request(params) when is_map(params) do
    with true <- byte_size(Jason.encode!(params)) <= @max_request_bytes,
         true <-
           Map.keys(params) --
             ["provider", "model", "effort", "subscription_id", "messages", "tools", "stream"] ==
             [],
         true <- params["effort"] in [nil | @efforts],
         true <-
           is_nil(params["subscription_id"]) or
             match?({:ok, _}, Ecto.UUID.cast(params["subscription_id"])),
         true <- params["provider"] in [nil, "chatgpt", "claude"],
         true <- valid_model_id?(params["model"]),
         true <- params["stream"] in [nil, false],
         true <- bounded_list?(params["messages"], 256, &valid_message?/1),
         true <- params["messages"] != [],
         true <- valid_tools?(params["tools"] || []) do
      :ok
    else
      _ ->
        Logger.warning("Inference request rejected (source: local_validation)")
        {:error, 400, :invalid_request}
    end
  end

  def validate_request(_params) do
    Logger.warning("Inference request rejected (source: local_validation)")
    {:error, 400, :invalid_request}
  end

  @doc "Loads personal credentials and rechecks authority after refresh and before dispatch."
  def personal_completion(user_sub, params, authorized?) do
    with :ok <- validate_request(params),
         :ok <- supported_provider(params["provider"] || "chatgpt"),
         {:ok, %{access_token: token}} <- credentials(user_sub, params["subscription_id"]),
         :ok <- authorize(authorized?),
         {:ok, choices} <- catalog(token),
         :ok <- listed_model(choices, params["model"], params["effort"]),
         :ok <- authorize(authorized?) do
      complete(:chatgpt, token, params)
    else
      {:error, :models_unavailable} -> {:error, 502, :models_unavailable}
      error -> error
    end
  end

  defp authorize(authorized?) do
    if authorized?.(), do: :ok, else: {:error, 403, :forbidden}
  end

  # The subscription's own catalog decides, so a model or effort one account
  # can't run is refused before anything is sent.
  defp listed_model(choices, model, effort) do
    case Enum.find(choices, &(&1["id"] == model)) do
      nil ->
        {:error, 400, :model_unavailable}

      _found when is_nil(effort) ->
        :ok

      found ->
        if effort in found["efforts"], do: :ok, else: {:error, 400, :unsupported_reasoning_effort}
    end
  end

  defp supported_provider("chatgpt"), do: :ok
  defp supported_provider(_), do: {:error, 403, :unsupported_subscription}

  # A named subscription, or the first connected ChatGPT one. A subscription
  # that was disconnected fails rather than falling back to another.
  defp credentials(user_sub, subscription) do
    case AISubscriptions.credentials(user_sub, subscription || :chatgpt) do
      {:ok, %{provider: :chatgpt} = credentials} -> {:ok, credentials}
      {:ok, _other} -> {:error, 403, :unsupported_subscription}
      {:error, :not_connected} -> {:error, 503, :not_connected}
      _ -> {:error, 502, :provider_auth}
    end
  end

  defp bounded_list?(items, limit, validator) when is_list(items),
    do: length(items) <= limit and Enum.all?(items, validator)

  defp bounded_list?(_, _, _), do: false

  defp valid_message?(%{"role" => role} = message)
       when role in ["system", "developer", "user", "assistant", "tool"] do
    valid_content?(role, message["content"]) and
      (role != "tool" or short_string?(message["tool_call_id"])) and
      bounded_list?(message["tool_calls"] || [], 64, &valid_call?/1) and
      bounded_list?(message["reasoning_details"] || [], 64, &valid_reasoning?/1)
  end

  defp valid_message?(_), do: false
  defp valid_content?(_, content) when is_binary(content), do: true
  defp valid_content?("assistant", nil), do: true

  defp valid_content?(role, content) when role in ["system", "developer"],
    do: bounded_list?(content, 32, &valid_text_part?/1)

  defp valid_content?(role, content) when role in ["user", "assistant"],
    do: bounded_list?(content, 32, &valid_part?/1)

  defp valid_content?(_, _), do: false

  defp valid_text_part?(%{"type" => "text", "text" => text}), do: is_binary(text)
  defp valid_text_part?(_), do: false

  defp valid_part?(%{"type" => "text", "text" => text}), do: is_binary(text)
  defp valid_part?(%{"type" => "image_url", "image_url" => %{"url" => url}}), do: is_binary(url)
  defp valid_part?(_), do: false

  defp valid_call?(%{"id" => id, "function" => %{"name" => name, "arguments" => args}}),
    do: short_string?(id) and short_string?(name) and is_binary(args)

  defp valid_call?(_), do: false

  defp valid_tools?(tools) when is_list(tools) and length(tools) <= 64 do
    tools
    |> Enum.with_index()
    |> Enum.reduce_while(MapSet.new(), fn {tool, index}, names ->
      category = tool_contract_error(tool, names)

      if category do
        Logger.warning(
          "Inference tool rejected (source: local_validation, tool_index: #{index}, schema_category: #{category})"
        )

        {:halt, false}
      else
        {:cont, MapSet.put(names, tool["function"]["name"])}
      end
    end)
    |> then(&(&1 != false))
  end

  defp valid_tools?(_), do: false

  defp tool_contract_error(%{"type" => "function", "function" => %{} = function}, names) do
    name = function["name"]
    parameters = Map.get(function, "parameters", %{"type" => "object"})

    cond do
      not (is_binary(name) and Regex.match?(~r/\A[a-zA-Z0-9_-]{1,64}\z/, name)) ->
        :name

      MapSet.member?(names, name) ->
        :duplicate_name

      not (is_nil(function["description"]) or is_binary(function["description"])) ->
        :description

      Map.get(function, "strict", false) not in [true, false] ->
        :strict

      not is_map(parameters) or parameters["type"] != "object" ->
        :parameters

      not is_map(Map.get(parameters, "properties", %{})) ->
        :properties

      not valid_required?(parameters) ->
        :required

      true ->
        nil
    end
  end

  defp tool_contract_error(_, _), do: :envelope

  defp valid_required?(parameters) do
    required = Map.get(parameters, "required", [])

    is_list(required) and Enum.all?(required, &is_binary/1) and
      length(Enum.uniq(required)) == length(required)
  end

  defp valid_reasoning?(%{"format" => "tuist-codex-v1", "item" => %{"type" => "reasoning"}}),
    do: true

  defp valid_reasoning?(_), do: false
  defp short_string?(value), do: is_binary(value) and byte_size(value) in 1..200

  @doc "Subscription protocol adapter; never persist the token or returned errors."
  def complete(provider, token, params)

  def complete(:chatgpt, token, params) do
    with {:ok, account_id} <- chatgpt_account_id(token),
         {:ok, body} <-
           request(
             "https://chatgpt.com/backend-api/codex/responses",
             [
               {"authorization", "Bearer " <> token},
               {"chatgpt-account-id", account_id},
               {"openai-beta", "responses=experimental"},
               {"accept", "text/event-stream"}
             ],
             responses_request(params)
           ) do
      responses_completion(body)
    end
  end

  def complete(:claude, _token, _params), do: {:error, 403, :unsupported_subscription}

  # Higher effort reasons longer before the response completes.
  defp timeout(%{"reasoning" => %{"effort" => "xhigh"}}), do: 300_000
  defp timeout(%{"reasoning" => %{"effort" => "high"}}), do: 150_000
  defp timeout(_body), do: 45_000

  defp request(url, headers, body) do
    opts =
      Keyword.merge(Config.openai_req_options(),
        url: url,
        headers: headers,
        json: body,
        retry: false,
        redirect: false,
        receive_timeout: timeout(body),
        connect_options: [timeout: 5_000]
      )

    case Req.post(opts) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{status: status, body: body}} -> {:error, status, http_error_category(status, body)}
      {:error, %{reason: :timeout}} -> {:error, 504, :timeout}
      {:error, _reason} -> {:error, 502, :request_failed}
    end
  end

  defp http_error_category(status, body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> http_error_category(status, decoded)
      _ -> :http_error
    end
  end

  defp http_error_category(_status, %{"error" => %{"code" => "model_not_found"}}),
    do: :model_not_found

  defp http_error_category(_status, %{"error" => %{"code" => "context_length_exceeded"}}),
    do: :context_length

  defp http_error_category(400, %{"error" => %{"param" => "reasoning.effort"}}),
    do: :unsupported_reasoning_effort

  defp http_error_category(400, %{"error" => %{"param" => parameter}})
       when parameter == "tools" or
              (is_binary(parameter) and binary_part(parameter, 0, 6) == "tools[") do
    Logger.warning(
      "Inference request rejected (source: upstream_http, parameter: tools" <>
        tool_diagnostic(parameter) <> ")"
    )

    :invalid_tools
  end

  defp http_error_category(_status, _body), do: :http_error

  defp chatgpt_account_id(token) do
    with [_header, payload, _signature] <- String.split(token, ".", parts: 3),
         {:ok, decoded} <- Base.url_decode64(payload, padding: false),
         {:ok, claims} <- Jason.decode(decoded),
         id when is_binary(id) and byte_size(id) > 0 <-
           get_in(claims, ["https://api.openai.com/auth", "chatgpt_account_id"]) do
      {:ok, id}
    else
      _ -> {:error, 401, :invalid_account_claim}
    end
  end

  defp responses_request(params) do
    %{
      "model" => params["model"] || default_model(:chatgpt),
      "reasoning" => %{"effort" => params["effort"] || "low"},
      "include" => ["reasoning.encrypted_content"],
      "store" => false,
      "stream" => true,
      "instructions" => system_text(params),
      "input" => Enum.flat_map(conversation(params), &responses_message/1),
      "tools" =>
        Enum.map(
          params["tools"] || [],
          &(&1["function"] |> Map.put("type", "function") |> Map.put_new("strict", false))
        ),
      "parallel_tool_calls" => true
    }
  end

  defp responses_message(%{"role" => "tool"} = message) do
    [
      %{
        "type" => "function_call_output",
        "call_id" => message["tool_call_id"],
        "output" => message["content"]
      }
    ]
  end

  defp responses_message(message) do
    text =
      case message["content"] do
        content when content in [nil, ""] ->
          []

        content ->
          [%{"role" => message["role"], "content" => responses_content(content, message["role"])}]
      end

    calls =
      Enum.map(message["tool_calls"] || [], fn call ->
        Map.merge(call["function"], %{"type" => "function_call", "call_id" => call["id"]})
      end)

    reasoning =
      for %{"format" => "tuist-codex-v1", "item" => %{"type" => "reasoning"} = item} <-
            message["reasoning_details"] || [],
          message["role"] == "assistant",
          do: item

    reasoning ++ text ++ calls
  end

  defp responses_content(content, role) when is_binary(content),
    do: responses_content([%{"type" => "text", "text" => content}], role)

  defp responses_content(parts, role) do
    Enum.map(parts, fn
      %{"type" => "image_url", "image_url" => %{"url" => url}} ->
        %{"type" => "input_image", "image_url" => url}

      %{"type" => "text", "text" => text} ->
        %{
          "type" => if(role == "assistant", do: "output_text", else: "input_text"),
          "text" => text
        }
    end)
  end

  # Buffer complete SSE frames, never deltas. Done items are usable only after
  # a successful terminal event. CRLF and multi-line data follow the SSE wire format.
  defp responses_completion(body) when is_binary(body) do
    body
    |> String.replace("\r\n", "\n")
    |> String.split("\n\n")
    |> Enum.reduce_while([], fn frame, output ->
      data =
        frame
        |> String.split("\n")
        |> Enum.filter(&String.starts_with?(&1, "data:"))
        |> Enum.map_join("\n", fn "data:" <> value -> String.replace_prefix(value, " ", "") end)

      case Jason.decode(data) do
        {:ok, event} -> responses_event(event, output)
        _ -> {:cont, output}
      end
    end)
    |> case do
      output when is_list(output) -> {:error, 502, :incomplete_stream}
      result -> result
    end
  end

  defp responses_completion(_body), do: {:error, 502, :invalid_response}

  defp responses_event(%{"type" => "response.output_item.done", "item" => item}, output)
       when is_map(item),
       do: {:cont, [item | output]}

  defp responses_event(%{"type" => type, "response" => response}, output)
       when type in ["response.completed", "response.done"] and is_map(response) do
    result =
      cond do
        response["status"] not in [nil, "completed"] ->
          {:error, 502, :invalid_response}

        is_list(response["output"]) ->
          response_items(response, response["output"])

        not Map.has_key?(response, "output") and output != [] ->
          response_items(response, Enum.reverse(output))

        true ->
          {:error, 502, :invalid_response}
      end

    {:halt, result}
  end

  defp responses_event(
         %{"type" => "response.failed", "response" => %{"error" => error}},
         _output
       ),
       do: {:halt, upstream_error(error)}

  defp responses_event(%{"type" => "error"} = event, _output),
    do: {:halt, upstream_error(event["error"] || event)}

  defp responses_event(%{"type" => "response.incomplete"}, _output),
    do: {:halt, {:error, 502, :incomplete_response}}

  defp responses_event(%{"type" => type}, _output)
       when type in ["response.completed", "response.done", "response.failed"],
       do: {:halt, {:error, 502, :invalid_response}}

  defp responses_event(_event, output), do: {:cont, output}

  defp upstream_error(%{"code" => code}) when code in ["rate_limit_exceeded", "slow_down"],
    do: {:error, 429, :rate_limited}

  defp upstream_error(%{"code" => code})
       when code in [
              "insufficient_quota",
              "credit_balance_exhausted",
              "organization_spend_limit_exceeded",
              "project_spend_limit_exceeded"
            ],
       do: {:error, 402, :billing}

  defp upstream_error(%{"code" => "model_not_found"}), do: {:error, 400, :model_not_found}
  defp upstream_error(%{"code" => "context_length_exceeded"}), do: {:error, 400, :context_length}
  defp upstream_error(%{"code" => "invalid_prompt"} = error), do: invalid_upstream_request(error)

  defp upstream_error(%{"type" => "invalid_request_error"} = error),
    do: invalid_upstream_request(error)

  defp upstream_error(%{"type" => "usage_limit_reached"}), do: {:error, 429, :rate_limited}
  defp upstream_error(_error), do: {:error, 502, :upstream_error}

  defp invalid_upstream_request(error) do
    parameter =
      case error["param"] do
        "tools" <> _ -> :tools
        "input" <> _ -> :input
        "instructions" -> :instructions
        "model" -> :model
        "reasoning" <> _ -> :reasoning
        _ -> :unknown
      end

    Logger.warning(
      "Inference request rejected (source: upstream_stream, parameter: #{parameter}" <>
        tool_diagnostic(error["param"]) <> ")"
    )

    {:error, 400, :invalid_request}
  end

  defp tool_diagnostic(parameter) when is_binary(parameter) do
    case Regex.run(~r/\Atools\[([0-9]{1,2})\](?:\.(?:function\.)?([a-zA-Z_]+))?/, parameter) do
      [_, index | field] ->
        if String.to_integer(index) < 64 do
          category =
            case field do
              ["name"] -> :name
              ["parameters"] -> :parameters
              ["strict"] -> :strict
              ["description"] -> :description
              _ -> :unknown
            end

          ", tool_index: #{String.to_integer(index)}, schema_category: #{category}"
        else
          ""
        end

      _ ->
        ""
    end
  end

  defp tool_diagnostic(_), do: ""

  defp response_items(response, output) do
    text =
      for %{"type" => "message", "content" => parts} <- output,
          %{"type" => "output_text", "text" => text} <- parts,
          do: text

    calls =
      for %{"type" => "function_call"} = item <- output,
          do: tool_call(item["call_id"], item["name"], item["arguments"])

    reasoning =
      for %{"type" => "reasoning"} = item <- output,
          do: %{"format" => "tuist-codex-v1", "item" => item}

    {:ok, completion} =
      completion(response["id"], response["model"], text, calls, response["usage"] || %{})

    {:ok,
     put_in(completion, ["choices", Access.at(0), "message", "reasoning_details"], reasoning)}
  end

  defp completion(id, model, text, calls, usage) do
    message = %{"role" => "assistant", "content" => Enum.join(text, "\n")}
    message = if calls == [], do: message, else: Map.put(message, "tool_calls", calls)

    {:ok,
     %{
       "id" => id,
       "object" => "chat.completion",
       "created" => System.system_time(:second),
       "model" => model,
       "choices" => [
         %{
           "index" => 0,
           "message" => message,
           "finish_reason" => if(calls == [], do: "stop", else: "tool_calls")
         }
       ],
       "usage" => %{
         "prompt_tokens" => usage["input_tokens"] || 0,
         "completion_tokens" => usage["output_tokens"] || 0
       }
     }}
  end

  defp tool_call(id, name, arguments),
    do: %{
      "id" => id,
      "type" => "function",
      "function" => %{"name" => name, "arguments" => arguments}
    }

  defp conversation(params),
    do: Enum.reject(params["messages"], &(&1["role"] in ["system", "developer"]))

  defp system_text(params) do
    params["messages"]
    |> Enum.filter(&(&1["role"] in ["system", "developer"]))
    |> Enum.flat_map(fn
      %{"content" => content} when is_binary(content) -> [content]
      %{"content" => parts} -> Enum.map(parts, & &1["text"])
    end)
    |> Enum.join("\n")
  end
end
