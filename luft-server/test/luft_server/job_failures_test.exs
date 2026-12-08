defmodule LuftServer.JobFailuresTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias LuftServer.JobFailures

  defp log(reason) do
    job = %Oban.Job{id: 7, worker: "LuftServer.Demo", queue: "push", attempt: 2, max_attempts: 5}

    capture_log(fn ->
      JobFailures.handle_event(
        [:oban, :job, :exception],
        %{},
        %{job: job, state: :failure, reason: reason},
        nil
      )
    end)
  end

  test "names the job and an atom error" do
    line = log(%Oban.PerformError{reason: {:error, :tuist_unavailable}})

    assert line =~ "worker=LuftServer.Demo queue=push id=7 attempt=2/5 state=failure"
    assert line =~ "reason=:tuist_unavailable"
  end

  test "names an exception without its message, which can quote credentials" do
    line = log(%RuntimeError{message: "token sk-secret rejected"})

    assert line =~ "reason=RuntimeError"
    refute line =~ "sk-secret"
  end

  test "does not print an error term" do
    line = log(%Oban.PerformError{reason: {:error, %{"access_token" => "sk-secret"}}})

    assert line =~ "reason=Oban.PerformError"
    refute line =~ "sk-secret"
  end
end
