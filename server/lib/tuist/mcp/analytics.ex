defmodule Tuist.MCP.Analytics do
  @moduledoc "Best-effort measurements at the external MCP dispatch boundary."

  alias Plug.Conn
  alias Tuist.MCP.Analytics.Event
  alias Tuist.MCP.Authorization
  alias Tuist.Tasks

  def measure(%{body_params: %{"id" => _, "method" => method}} = conn, server, dispatch)
      when method in ["tools/list", "tools/call"] do
    timestamp = DateTime.utc_now()
    start = System.monotonic_time(:microsecond)

    try do
      dispatch.()
    catch
      kind, reason ->
        record(conn, server, timestamp, start, :exception)
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      response ->
        record(conn, server, timestamp, start, response)
        response
    end
  end

  def measure(_conn, _server, dispatch), do: dispatch.()

  defp record(conn, server, timestamp, start, response) do
    duration = System.monotonic_time(:microsecond) - start
    result = if is_map(response), do: response["result"] || response["error"]
    {kind, tool, input, catalog} = fields(conn.body_params, server, result)
    outcome = outcome(response, tool)
    {session, tag} = correlation(conn, DateTime.to_date(timestamp), tool, input)

    row = %{
      timestamp: timestamp,
      kind: kind,
      tool: tool,
      client: client(conn),
      outcome: outcome,
      duration_us: duration,
      input_bytes: bytes(input),
      output_bytes: if(result, do: bytes(result), else: 0),
      empty_result: if(outcome == "ok" and empty?(result), do: 1, else: 0),
      catalog_size: length(catalog),
      catalog: catalog,
      session: session,
      input_tag: tag
    }

    # Buffer admission waits for ongoing flushes. Drop measurements at capacity
    # instead of blocking MCP requests or spawning unbounded waiting tasks.
    Tasks.run_async(fn -> insert(row) end, __MODULE__.Supervisor)
  catch
    # Neither expose payloads in diagnostics nor change dispatch semantics.
    _, _ -> :ok
  end

  defp insert(row) do
    Event.Buffer.insert(row)
  catch
    _, _ -> :ok
  end

  defp fields(%{"method" => "tools/list"}, server, result) do
    {"list", "", %{}, Enum.map(result["tools"] || [], &label(server, &1["name"]))}
  end

  defp fields(%{"method" => "tools/call", "params" => params}, server, _result) do
    {"call", label(server, params["name"]), params["arguments"] || %{}, []}
  end

  defp label(server, name), do: if(Map.has_key?(server.tools, name), do: name, else: "unknown")
  defp bytes(value), do: value |> JSON.encode_to_iodata!() |> IO.iodata_length()

  defp outcome(:exception, _), do: "exception"
  defp outcome(_, "unknown"), do: "unknown_tool"
  defp outcome(%{"error" => %{"code" => -32_602}}, _), do: "invalid_params"
  defp outcome(%{"error" => _}, _), do: "rpc_error"
  defp outcome(%{"result" => %{"isError" => true}}, _), do: "tool_error"
  defp outcome(_, _), do: "ok"

  defp empty?(%{"tools" => []}), do: true
  defp empty?(%{"structuredContent" => %{"count" => 0}}), do: true

  defp empty?(%{"structuredContent" => data}) when is_map(data) do
    Map.values(Map.delete(data, "pagination_metadata")) in [[], [[]]]
  end

  defp empty?(%{"content" => []}), do: true
  defp empty?(%{"content" => [%{"text" => text}]}), do: text in ["", "[]", "{}", "null"]
  defp empty?(_), do: false

  defp client(conn) do
    case Conn.get_req_header(conn, "user-agent") do
      [agent] -> family(String.downcase(agent, :ascii))
      _ -> "unknown"
    end
  end

  defp family(agent) do
    cond do
      String.starts_with?(agent, ["amp/", "amp-cli/"]) -> "amp"
      String.starts_with?(agent, ["claude/", "claude-code/", "claude-cli/", "claude-desktop/"]) -> "claude"
      String.starts_with?(agent, ["codex/", "codex_cli_rs/", "codex-cli/"]) -> "codex"
      String.starts_with?(agent, "cursor/") -> "cursor"
      String.starts_with?(agent, "chatgpt/") -> "chatgpt"
      String.starts_with?(agent, "vscode/") -> "vscode"
      true -> "unknown"
    end
  end

  @doc false
  def correlation(conn, day, tool, input) do
    with [value] when byte_size(value) == 36 <- Conn.get_req_header(conn, "x-tuist-mcp-thread"),
         {:ok, <<_::48, 4::4, _::12, 2::2, _::62>> = thread} <- Ecto.UUID.dump(value),
         secret when is_binary(secret) and secret != "" <- conn.secret_key_base,
         subject when not is_nil(subject) <- subject(Authorization.authenticated_subject(conn.assigns)) do
      # Separate keys prevent offline guesses of arguments from the stored session.
      key = mac(secret, {:mcp_analytics, day, subject, thread})
      tag = if tool == "", do: "", else: Base.encode16(mac(key, {:input, tool, input}), case: :lower)
      {Base.encode16(mac(key, :session), case: :lower), tag}
    else
      _ -> {"", ""}
    end
  end

  defp subject(%{account: %{id: id}, issued_by: issuer}), do: {:account, id, issuer && issuer.id}
  defp subject(%{__struct__: type, id: id}) when not is_nil(id), do: {type, id}
  defp subject(_), do: nil

  defp mac(key, term), do: :crypto.mac(:hmac, :sha256, key, :erlang.term_to_binary(term, [:deterministic]))
end
