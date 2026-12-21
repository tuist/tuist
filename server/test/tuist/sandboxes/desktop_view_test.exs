defmodule Tuist.Sandboxes.DesktopViewTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Environment
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Query
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{user: user, account: user.account}
  end

  defp guest_answers(answers) do
    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, ["/bin/bash", "-c", script], opts ->
      send(test_pid, {:exec, script, opts[:env]})
      answer = if script =~ "capabilities --all", do: answers.status, else: answers.wait
      {:ok, answer}
    end)
  end

  test "opening the view starts simstream's display mode once and exposes its port", %{user: user, account: account} do
    sandbox = sandbox_fixture(account: account, platform: :darwin, template: "macos")

    guest_answers(%{
      status: %{exit_code: 0, stdout: "stopped\n", stderr: ""},
      wait: %{exit_code: 0, stdout: "", stderr: ""}
    })

    test_pid = self()

    expect(Commands, :start, fn started, params ->
      send(test_pid, {:serve, started.id, params})
      {:ok, %{id: Ecto.UUID.generate()}}
    end)

    assert {:ok, view} = Query.run(:open_sandbox_view, account, %{"sandbox_id" => sandbox.id}, user)

    assert_received {:serve, sandbox_id, params}
    assert sandbox_id == sandbox.id
    assert params.env["TUIST_VIEW_PORT"] == "3290"
    assert params.env["SIMSTREAM_TOKEN"] == view.stream_token
    assert Enum.at(params.args, 1) =~ "simstream display --port"
    assert params.timeout_ms == to_timeout(hour: 6)
    assert [%{port: 3290, visibility: "members"}] = Ports.list(sandbox)
    assert view.websocket_url =~ ~r{^wss://[0-9a-f-]+\.ports\.example\.net/$}
    assert view.dashboard_url == Environment.app_url(path: "/#{account.name}/sandboxes/#{sandbox.id}?tab=screen")

    # A view that already serves is reused: no second daemon, the same tokens.
    guest_answers(%{status: %{exit_code: 0, stdout: "running\n", stderr: ""}, wait: nil})
    reject(Commands, :start, 2)

    assert {:ok, again} = Query.run(:open_sandbox_view, account, %{"sandbox_id" => sandbox.id}, user)
    assert {again.websocket_url, again.stream_token} == {view.websocket_url, view.stream_token}
  end

  test "an image without the display mode answers desktop_view_unavailable", %{user: user, account: account} do
    sandbox = sandbox_fixture(account: account, platform: :darwin, template: "macos")
    guest_answers(%{status: %{exit_code: 13, stdout: "", stderr: ""}, wait: nil})
    reject(Commands, :start, 2)

    assert {:error, :desktop_view_unavailable} =
             Query.run(:open_sandbox_view, account, %{"sandbox_id" => sandbox.id}, user)

    assert %{status: :conflict, code: "desktop_view_unavailable"} = Query.error(:desktop_view_unavailable)
    assert Ports.list(sandbox) == []
  end

  test "Linux sandboxes, simulator hosts and accounts without the flag have no view", %{user: user, account: account} do
    reject(Sandboxes, :exec, 3)
    linux = sandbox_fixture(account: account, platform: :linux)
    host = sandbox_fixture(account: account, platform: :darwin, template: "macos", simulator_host: true)
    mac = sandbox_fixture(account: account, platform: :darwin, template: "macos")

    for sandbox <- [linux, host] do
      assert {:error, :desktop_view_unsupported} =
               Query.run(:open_sandbox_view, account, %{"sandbox_id" => sandbox.id}, user)
    end

    stub(Environment, :env, fn -> :prod end)

    assert {:error, :desktop_view_unsupported} =
             Query.run(:open_sandbox_view, account, %{"sandbox_id" => mac.id}, user)
  end
end
