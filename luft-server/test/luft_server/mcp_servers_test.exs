defmodule LuftServer.MCPServersTest do
  use ExUnit.Case, async: true

  alias LuftServer.MCPServers.OAuth

  test "public initialization accepts SSE and falls back from unsafe titles to names and host" do
    for {info, expected} <- [
          {%{title: "Friendly title", name: "internal"}, "Friendly title"},
          {%{title: String.duplicate("x", 65), name: "Toolbox"}, "Toolbox"},
          {%{title: "bad\nname", name: ""}, "public.example"}
        ] do
      Req.Test.stub(LuftServer.MCPServers, fn conn ->
        result = %{protocolVersion: "2025-03-26", capabilities: %{}, serverInfo: info}
        body = "data: " <> Jason.encode!(%{jsonrpc: "2.0", id: 1, result: result}) <> "\n\n"

        conn
        |> Plug.Conn.put_resp_content_type("text/event-stream")
        |> Plug.Conn.send_resp(200, body)
      end)

      assert {:ok, %{auth_method: "none", name: ^expected}} =
               OAuth.discover_endpoint("https://public.example/mcp")
    end
  end

  test "HTTP failures, redirects and malformed initialization never imply no authentication" do
    for {status, body} <- [
          {302, ""},
          {403, ""},
          {500, ""},
          {200,
           Jason.encode!(%{
             jsonrpc: "2.0",
             id: 1,
             result: %{protocolVersion: "unknown", capabilities: %{}, serverInfo: %{name: "No"}}
           })},
          {200, String.duplicate("x", 262_145)}
        ] do
      Req.Test.stub(LuftServer.MCPServers, &Plug.Conn.send_resp(&1, status, body))
      assert {:error, _} = OAuth.discover_endpoint("https://public.example/mcp")
    end
  end

  test "discovery rejects insecure URLs before dispatch" do
    Req.Test.stub(LuftServer.MCPServers, fn _ -> flunk("invalid URL was requested") end)

    for url <- [
          "http://public.example/mcp",
          "https://user:pass@public.example/mcp",
          "https://public.example/mcp#fragment"
        ] do
      assert {:error, :invalid_url} = OAuth.discover_endpoint(url)
    end
  end
end
