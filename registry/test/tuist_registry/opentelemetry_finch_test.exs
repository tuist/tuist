defmodule TuistRegistry.OpentelemetryFinchTest do
  # Telemetry handlers are global, so this cannot run alongside other tests.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias TuistCommon.AWS.Client

  defmodule ObjectStoragePlug do
    @moduledoc false
    def init(opts), do: opts
    def call(conn, _opts), do: Plug.Conn.send_resp(conn, 200, "// swift-tools-version:5.9")
  end

  @handler_id {OpentelemetryFinch, :request_stop}

  setup do
    server = start_supervised!({Bandit, plug: ObjectStoragePlug, ip: :loopback, port: 0, startup_log: false})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    :telemetry.detach(@handler_id)
    :ok = OpentelemetryFinch.setup()
    on_exit(fn -> :telemetry.detach(@handler_id) end)

    %{url: "http://localhost:#{port}/tuist-registry/registry/swift/apple/swift-argument-parser/1.0.0/Package.swift"}
  end

  test "object-storage reads keep the outbound HTTP tracing handler attached", %{url: url} do
    {warnings, log} =
      with_io(:stderr, fn ->
        capture_log(fn ->
          assert {:ok, %{status_code: 200, body: "// swift-tools-version:5.9"}} =
                   Client.request(:get, url)
        end)
      end)

    refute warnings =~ "deprecated"
    refute log =~ "has failed and has been detached"
    assert Enum.any?(:telemetry.list_handlers([:finch, :request, :stop]), &(&1.id == @handler_id))
  end
end
