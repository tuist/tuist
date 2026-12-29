defmodule Tuist.MemoryWatchTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Tuist.MemoryWatch

  @limit 4 * 1024 * 1024 * 1024

  test "logs the largest processes by what runs in them, without their data, once per cooldown" do
    usage = :counters.new(1, [])
    :counters.put(usage, 1, round(0.5 * @limit))
    read = fn -> {:ok, :counters.get(usage, 1), @limit} end

    secret = "customer-secret-#{System.unique_integer([:positive])}"
    hog = spawn_hog(secret)
    on_exit(fn -> Process.exit(hog, :kill) end)

    log =
      capture_log(fn ->
        watch = start_supervised!({MemoryWatch, read: read, interval: 5, cooldown: 60_000, name: nil})
        Process.sleep(30)
        :counters.put(usage, 1, round(0.8 * @limit))
        Process.sleep(60)
        GenServer.stop(watch)
      end)

    assert length(Regex.scan(~r/Memory at /, log)) == 1
    assert log =~ "Memory at 3276.8 of 4096.0 MiB (80%)"

    assert log =~
             ~r/#{Regex.escape(inspect(hog))} heap=\d+\.\d+MiB .*name=:memory_watch_test_hog .*stack=.*MemoryWatchTest\.hog_loop\/1/

    refute log =~ secret
  end

  test "stays out of the supervision tree without a cgroup memory limit" do
    assert :ignore = MemoryWatch.init(read: fn -> :error end)
  end

  # Holds `secret` in its heap and its loop's argument, and a large heap so it
  # ranks among the largest processes.
  defp spawn_hog(secret) do
    parent = self()

    pid =
      spawn(fn ->
        Process.register(self(), :memory_watch_test_hog)
        data = List.duplicate(secret, 2_000_000)
        send(parent, :ready)
        hog_loop({secret, data})
      end)

    assert_receive :ready, 5_000
    pid
  end

  def hog_loop(state) do
    receive do
      :stop -> state
    after
      1_000 -> hog_loop(state)
    end
  end
end
