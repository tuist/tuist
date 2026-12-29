defmodule TuistWeb.SimulatorLive.NetworkTest do
  use ExUnit.Case, async: true

  alias TuistWeb.SimulatorLive.Network

  @tag :tmp_dir
  test "a request copied as cURL runs only curl, with what the app sent as it was", %{tmp_dir: dir} do
    # Stands in for curl and prints the arguments the shell gave it.
    File.write!(Path.join(dir, "curl"), ~s(#!/bin/sh\nprintf '%s\\0' "$@"\n))
    File.chmod!(Path.join(dir, "curl"), 0o755)

    method = "GET; touch injected; echo $(touch injected) '"
    url = "https://api.test/it's?a=$(touch injected)"
    # curl reads a file for `--data-binary @path`, so the body must not be one.
    body = "@/etc/hostname"

    command =
      Network.curl(%{
        method: method,
        url: url,
        request_headers: [%{name: "X-Note", value: "`touch injected`"}],
        request_body: %{base64: Base.encode64(body)}
      })

    {output, 0} = System.cmd("/bin/sh", ["-c", command], cd: dir, env: [{"PATH", dir <> ":" <> System.get_env("PATH")}])

    assert String.split(output, "\0", trim: true) ==
             ["-X", method, "-H", "X-Note: `touch injected`", "--data-raw", body, "--", url]

    refute File.exists?(Path.join(dir, "injected"))
  end

  test "a recorded URL is never read as a curl option" do
    command = Network.curl(%{method: "GET", url: "-oinjected", request_headers: []})

    assert command == "curl -X 'GET' -- '-oinjected'"
  end
end
