defmodule TuistWeb.Components.LogsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias TuistWeb.Components.Logs

  test "renders a log message as the exact text the process wrote, never as markup" do
    # Log lines are raw output from a build, so anyone who controls code in it controls them.
    message = """
    ## Session expired
    [Sign in again](https://evil.example/tuist) ![](https://attacker.s3.amazonaws.com/beacon.png)
    <b>bold</b> //pkg:my_test_target **PASSED** in 0.4s
    """

    document =
      Logs
      |> render_component(
        id: "logs",
        logs: [%{id: "1", type: "stdout", message: message, timestamp: "12:00:00"}]
      )
      |> Floki.parse_fragment!()

    assert document |> Floki.find("[data-part=log-message]") |> Floki.text() == message
    assert Floki.find(document, "[data-part=log-message] *") == []
  end
end
