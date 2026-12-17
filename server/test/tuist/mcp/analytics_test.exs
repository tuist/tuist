defmodule Tuist.MCP.AnalyticsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Plug.Conn

  alias Tuist.Accounts.User
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.MCP.Analytics
  alias Tuist.MCP.Analytics.Event
  alias Tuist.MCP.Transport.StreamableHTTP

  defmodule Tool do
    @moduledoc false
    def name, do: "example"
    def description, do: "Test tool"
    def input_schema, do: %{type: :object, required: [:value]}
    def output_schema, do: %{type: :object}
    def call(_, %{"value" => "error"}), do: EMCP.Tool.error("private message")
    def call(_, %{"value" => "raise"}), do: raise("private exception")

    def call(_, %{"value" => builds}) when is_list(builds) do
      %{"structuredContent" => %{"builds" => builds, "pagination_metadata" => %{"total_count" => length(builds)}}}
    end

    def call(_, _), do: %{"structuredContent" => %{"items" => []}}
  end

  def server, do: EMCP.Server.new(name: "test", version: "1", tools: [Tool])

  setup do
    conn =
      :post
      |> Plug.Test.conn("/mcp")
      |> assign(:current_user, %User{id: 1})
      |> Map.put(:secret_key_base, :crypto.strong_rand_bytes(64))

    %{conn: conn}
  end

  for protocol <- [:legacy, :modern] do
    test "#{protocol} records only bounded tool events and merges their daily statistics", %{conn: conn} do
      thread = Ecto.UUID.generate()
      conn = conn |> put_req_header("user-agent", "Amp/private-version") |> put_req_header("x-tuist-mcp-thread", thread)
      protocol = unquote(protocol)
      input = %{"value" => "private input"}
      assert request(conn, protocol, "tools/list", %{}).status == 200
      assert request(conn, protocol, "tools/call", %{"name" => "example", "arguments" => input}).status == 200
      assert request(conn, protocol, "tools/call", %{"name" => "private name"}).status == 400
      assert request(conn, protocol, "tools/call", %{"name" => "example"}).status == 400
      request(conn, protocol, "prompts/list", %{})

      events = ClickHouseRepo.all(Event)
      assert length(events) == 4
      assert Enum.all?(events, &(&1.client == "amp" and &1.output_bytes > 0))
      refute inspect(events) =~ "private"
      refute inspect(events) =~ thread
      list = Enum.find(events, &(&1.kind == "list"))
      assert %{tool: "", catalog_size: 1, catalog: ["example"], input_tag: ""} = list
      assert byte_size(list.session) == 64
      call = Enum.find(events, &(&1.tool == "example" and &1.outcome == "ok"))
      assert call.session == list.session
      assert byte_size(call.input_tag) == 64
      assert call.input_bytes == byte_size(JSON.encode!(input))
      assert call.empty_result == 1
      assert Enum.any?(events, &(&1.tool == "unknown" and &1.outcome == "unknown_tool"))
      assert Enum.any?(events, &(&1.tool == "example" and &1.outcome == "invalid_params"))

      assert [[4, 1, 1, ["example"], [_, _, _]]] =
               ClickHouseRepo.query!("""
               SELECT sum(events), sum(empties), sum(catalog_sizes), groupUniqArrayArrayMerge(offered),
                      quantilesTDigestMerge(0.5, 0.95, 0.99)(latency) FROM mcp_daily
               """).rows
    end
  end

  test "errors preserve the response or exception without retaining messages", %{conn: conn} do
    conn = conn |> put_req_header("user-agent", "private") |> put_req_header("mcp-session-id", "private")

    call = fn value ->
      request(conn, :legacy, "tools/call", %{"name" => "example", "arguments" => %{"value" => value}})
    end

    assert call.("error").resp_body =~ "private message"
    assert_raise RuntimeError, "private exception", fn -> call.("raise") end
    events = ClickHouseRepo.all(Event)
    assert Enum.sort(Enum.map(events, & &1.outcome)) == ["exception", "tool_error"]
    assert Enum.all?(events, &(&1.client == "unknown" and &1.session == "" and &1.input_tag == ""))
    refute inspect(events) =~ "private"
  end

  test "pagination metadata does not count as an item", %{conn: conn} do
    for builds <- [[], [%{"id" => 42}]] do
      params = %{"name" => "example", "arguments" => %{"value" => builds}}
      assert request(conn, :modern, "tools/call", params).status == 200
    end

    assert [1, 0] = Event |> ClickHouseRepo.all() |> Enum.sort_by(& &1.output_bytes) |> Enum.map(& &1.empty_result)
  end

  test "ingestion failure cannot change a response", %{conn: conn} do
    expect(IngestRepo, :insert_all, fn Event, [_] -> exit(:unavailable) end)
    assert request(conn, :legacy, "tools/list", %{}).status == 200
  end

  test "only a single UUIDv4 enables daily, subject- and thread-scoped tags", %{conn: conn} do
    day = ~D[2026-12-01]
    header = "x-tuist-mcp-thread"
    uuid = Ecto.UUID.generate()
    duplicate = %{conn | req_headers: [{header, uuid}, {header, uuid}]}

    for invalid <- [
          conn,
          duplicate,
          put_req_header(conn, header, "private"),
          put_req_header(conn, header, "00000000-0000-0000-0000-000000000000")
        ] do
      assert Analytics.correlation(invalid, day, "example", %{}) == {"", ""}
    end

    conn = put_req_header(conn, header, uuid)
    {session, tag} = Analytics.correlation(conn, day, "example", %{})
    assert {^session, ^tag} = Analytics.correlation(conn, day, "example", %{})
    assert {^session, other} = Analytics.correlation(conn, day, "example", %{"value" => 1})
    refute other == tag

    for {other_conn, date} <- [
          {conn, Date.add(day, 1)},
          {assign(conn, :current_user, %User{id: 2}), day},
          {put_req_header(conn, header, Ecto.UUID.generate()), day}
        ] do
      {new_session, new_tag} = Analytics.correlation(other_conn, date, "example", %{})
      refute new_session == session
      refute new_tag == tag
    end
  end

  defp request(conn, protocol, method, params) do
    {conn, params} =
      if protocol == :modern do
        meta = %{
          "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
          "io.modelcontextprotocol/clientCapabilities" => %{}
        }

        conn = conn |> put_req_header("mcp-protocol-version", "2026-07-28") |> put_req_header("mcp-method", method)
        conn = if params["name"], do: put_req_header(conn, "mcp-name", params["name"]), else: conn
        {conn, Map.put(params, "_meta", meta)}
      else
        {conn, params}
      end

    body = %{"jsonrpc" => "2.0", "id" => "private id", "method" => method, "params" => params}
    StreamableHTTP.call(%{conn | body_params: body}, server: __MODULE__, allowed_origins: [])
  end
end
