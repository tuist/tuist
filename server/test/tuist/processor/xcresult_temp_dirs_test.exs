defmodule Tuist.Processor.XCResultTempDirsTest do
  use ExUnit.Case, async: true

  alias Tuist.Processor.XCResultTempDirs
  alias Tuist.Tests.Workers.ProcessXcresultWorker

  @moduletag :tmp_dir

  defp dir(root, created_ms) do
    path = Path.join(root, "tuist_xcresult_processor_#{created_ms}_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(path, "b.xcresult"))
    File.write!(Path.join([path, "b.xcresult", "Info.plist"]), "plist")
    path
  end

  test "sweeps only directories created longer ago than any job runs", %{tmp_dir: root} do
    now = System.os_time(:millisecond)
    max_age = XCResultTempDirs.max_age_ms()
    old = dir(root, now - max_age - 1)
    young = dir(root, now - max_age + 60_000)
    other = Path.join(root, "unrelated_#{now - 10 * max_age}")
    File.mkdir_p!(other)

    # The extraction cannot make a directory look older than its name says.
    File.touch!(young, 0)

    assert XCResultTempDirs.sweep(root, now) == 1
    refute File.exists?(old)
    assert File.exists?(young)
    assert File.exists?(other)
  end

  test "keeps every running job's directory", %{tmp_dir: root} do
    assert XCResultTempDirs.max_age_ms() > ProcessXcresultWorker.timeout(%Oban.Job{})

    path = XCResultTempDirs.create!(root)
    assert XCResultTempDirs.sweep(root, System.os_time(:millisecond) + ProcessXcresultWorker.timeout(%Oban.Job{})) == 0
    assert File.exists?(path)
  end

  test "sweeps a directory named before names carried a time by its age", %{tmp_dir: root} do
    legacy = Path.join(root, "tuist_xcresult_processor_123")
    File.mkdir_p!(legacy)
    File.touch!(legacy, System.os_time(:second) - 3600)

    assert XCResultTempDirs.sweep(root) == 1
    refute File.exists?(legacy)
  end

  test "removes a tree with a directory its owner cannot read", %{tmp_dir: root} do
    path = dir(root, System.os_time(:millisecond))
    locked = Path.join(path, "b.xcresult")
    File.chmod!(locked, 0o000)
    on_exit(fn -> File.chmod(locked, 0o755) end)
    # As root a plain removal succeeds, and the retry this test covers never runs.
    assert {:error, _, _} = File.rm_rf(path)

    assert XCResultTempDirs.remove(path) == :ok
    refute File.exists?(path)
  end

  test "sweeps on start", %{tmp_dir: root} do
    old = dir(root, System.os_time(:millisecond) - XCResultTempDirs.max_age_ms() - 1)

    pid = start_supervised!({XCResultTempDirs, name: nil, root: root})
    :sys.get_state(pid)

    refute File.exists?(old)
  end
end
