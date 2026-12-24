defmodule Tuist.Processor.XCResultParserTest do
  # Writes a stub executable into the app's priv dir, which is global state.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Tuist.Processor.XCResultParser

  @moduletag :tmp_dir
  @executable_path Path.join([:code.priv_dir(:tuist), "native", "xcresult-worker"])

  # The stub is started as `isolate <job> <seconds> parse <bundle> <root> <output>` or
  # `isolate <job> <seconds> decompress <archive> <destination> <bytes> <entries> <output>`.
  defp install_worker(script) do
    backup = if File.exists?(@executable_path), do: File.read!(@executable_path)
    File.mkdir_p!(Path.dirname(@executable_path))
    File.write!(@executable_path, "#!/bin/sh\nfor output; do :; done\n" <> script)
    File.chmod!(@executable_path, 0o755)

    on_exit(fn ->
      if backup, do: File.write!(@executable_path, backup), else: File.rm(@executable_path)
    end)
  end

  defp parse_result(result, job) do
    File.write!(Path.join(job, "canned.json"), JSON.encode!(result))
    install_worker(~S|cp "$2/canned.json" "$output"|)
    XCResultParser.parse(Path.join(job, "upload/Test.xcresult"), job)
  end

  defp with_attachment(path), do: %{"test_modules" => [%{"test_cases" => [%{"attachments" => [%{"file_path" => path}]}]}]}

  test "returns what the isolated worker wrote", %{tmp_dir: job} do
    for file <- ["export/shot.png", "c.ndjson"], path = Path.join(job, file) do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "")
    end

    result =
      job |> Path.join("export/shot.png") |> with_attachment() |> Map.put("coverage_path", Path.join(job, "c.ndjson"))

    assert parse_result(result, job) == {:ok, result}
  end

  test "asks for isolation in the job's directory and passes no credentials", %{tmp_dir: job} do
    System.put_env("TUIST_PARSER_TEST_SECRET", "secret")
    on_exit(fn -> System.delete_env("TUIST_PARSER_TEST_SECRET") end)

    install_worker(
      ~S|printf '{"command":"%s %s %s","secret":"%s"}' "$1" "$2" "$4" "$TUIST_PARSER_TEST_SECRET" > "$output"|
    )

    assert {:ok, %{"command" => command, "secret" => ""}} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)
    assert command == "isolate #{job} parse"
  end

  test "refuses a result that names anything but a file in the job's directory", %{tmp_dir: tmp_dir} do
    job = Path.join(tmp_dir, "job")
    File.mkdir_p!(Path.join(job, "directory"))
    File.mkdir_p!(job <> "-other")
    for file <- [Path.join(tmp_dir, "secret"), job <> "-other/file"], do: File.write!(file, "secret")
    File.ln_s!("/etc/passwd", Path.join(job, "link"))

    outside = ["/etc/passwd", Path.join(job, "../secret"), job <> "-other/file", "relative", 1]

    for path <- outside ++ [job, Path.join(job, "directory"), Path.join(job, "link")] do
      assert {:error, "xcresult-worker named something" <> _} = path |> with_attachment() |> parse_result(job)
      assert {:error, "xcresult-worker named something" <> _} = parse_result(%{"coverage_path" => path}, job)
    end
  end

  test "returns the failure the worker describes", %{tmp_dir: job} do
    install_worker(~S|printf '{"code":"missing_object"}' > "$output"; exit 1|)
    assert XCResultParser.parse(Path.join(job, "a.xcresult"), job) == {:error, ~s({"code":"missing_object"})}
  end

  test "reports a worker that crashed without leaving an earlier result behind", %{tmp_dir: job} do
    File.write!(Path.join(job, "xcresult-worker.json"), "{}")
    install_worker(~S|echo trapped > "$2/xcresult-worker.log"; exit 125|)

    log =
      capture_log(fn ->
        assert {:error, "xcresult-worker crashed"} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)
      end)

    assert log =~ "trapped"
    refute File.exists?(Path.join(job, "xcresult-worker.json"))
  end

  test "keeps the directory from a worker that may still be running, and only from that", %{tmp_dir: tmp_dir} do
    # 137: the supervisor itself was killed, so nobody ended the worker.
    for {ending, abandoned?} <- [{"exit 70", true}, {"kill -KILL $$", true}, {"exit 69", false}, {"exit 125", false}] do
      job = Path.join(tmp_dir, "job-#{System.unique_integer([:positive])}")
      File.mkdir_p!(job)
      install_worker(ending)

      capture_log(fn ->
        assert {:error, "xcresult-worker " <> _} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)
      end)

      assert File.dir?(job <> ".abandoned") == abandoned?, ending
      assert File.dir?(job) != abandoned?, ending
    end
  end

  test "reports a worker that ran out of time as a timeout", %{tmp_dir: job} do
    install_worker("exit 124")
    assert {:error, failure} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)
    assert %{"code" => "parse_timeout"} = JSON.decode!(failure)
  end

  test "refuses results that would fill the server's memory", %{tmp_dir: job} do
    install_worker(~S|truncate -s 600M "$output"|)
    assert {:error, "xcresult-worker wrote an unusable" <> _} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)

    coverage = Path.join(job, "coverage.ndjson")

    for {line_bytes, usable?} <- [{16 * 1024 * 1024, true}, {16 * 1024 * 1024 + 1, false}] do
      File.write!(coverage, ["{}\n", :binary.copy("x", line_bytes), "\n{}\n"])
      {:ok, result} = parse_result(%{"coverage_path" => coverage, "coverage_file_count" => 2, "test_modules" => []}, job)
      assert result["test_modules"] == []
      for key <- ["coverage_path", "coverage_file_count"], do: assert(Map.has_key?(result, key) == usable?)
    end

    install_worker(~S|truncate -s 2M "$output"; exit 1|)
    assert {:error, "xcresult-worker wrote an unusable" <> _} = XCResultParser.parse(Path.join(job, "a.xcresult"), job)
  end

  test "stops decoding JSON that outgrows its limit" do
    json = "[" <> String.duplicate("[],", 1_000_000) <> "1]"
    assert XCResultParser.decode(json, 1024 * 1024) == {:error, :undecodable}
    assert {:ok, [[] | _]} = XCResultParser.decode(json, 1024 * 1024 * 1024)
  end

  test "extracts an archive from inside the job's directory", %{tmp_dir: tmp_dir} do
    job = Path.join(tmp_dir, "job")
    destination = Path.join(job, "upload")
    File.mkdir_p!(destination)
    source = Path.join(tmp_dir, "download.aar")
    File.write!(source, "archive")

    install_worker(
      ~S|case "$5" in "$2"/*) cp "$5" "$6/extracted"; echo "$7 $8" > "$6/limits"; echo '{}' > "$output";; esac|
    )

    assert XCResultParser.decompress_archive(source, destination, 10, 2) == :ok
    assert File.read!(Path.join(destination, "extracted")) == "archive"
    assert File.read!(Path.join(destination, "limits")) == "10 2\n"
    refute File.exists?(Path.join(job, "upload.aar"))
  end
end
