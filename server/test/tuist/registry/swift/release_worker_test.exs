defmodule Tuist.Registry.Swift.ReleaseWorkerTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Ecto.Adapters.SQL.Sandbox
  alias ExAws.Operation.S3
  alias ExAws.S3.Upload
  alias Tuist.Registry
  alias Tuist.Registry.Swift.Lock
  alias Tuist.Registry.Swift.Metadata
  alias Tuist.Registry.Swift.ReleaseWorker

  @default_manifest_content "// swift-tools-version:5.9\nimport PackageDescription"

  setup :set_mimic_from_context

  setup do
    Sandbox.checkout(Tuist.Repo)
    stub(Registry, :swift_registry_github_token, fn -> "token" end)
    stub(Registry, :registry_bucket, fn -> "test-bucket" end)
    stub(Registry, :registry_s3_config, fn -> [host: "registry.example.com"] end)
    stub(Lock, :release, fn _ -> :ok end)

    :ok
  end

  test "skips when release already exists" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:ok, %{"releases" => %{"1.0.0" => %{"checksum" => "abc", "manifests" => []}}}}
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
    stub(TuistCommon.GitHub, :list_repository_contents, fn _, _, _, _ -> flunk("unexpected contents request") end)
    stub(TuistCommon.GitHub, :get_file_content, fn _, _, _, _, _ -> flunk("unexpected file request") end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "repairs a legacy skipped release after a transient manifest fetch failure" do
    legacy_metadata = %{
      "releases" => %{},
      "skipped_releases" => %{"1.0.0" => %{"reason" => "missing_manifests"}}
    }

    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:ok, legacy_metadata}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(Finch, :request, fn _request, _finch, _opts ->
      {:error, %Mint.HTTPError{module: Mint.HTTP2, reason: :closed_for_writing}}
    end)

    stub(Finch, :request, fn _request, _finch, _opts ->
      {:ok,
       %Finch.Response{
         status: 200,
         headers: [{"content-type", "application/json"}],
         body: JSON.encode!(%{"content" => Base.encode64(@default_manifest_content), "encoding" => "base64"})
       }}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", opts ->
        Mimic.call_original(TuistCommon.GitHub, :get_file_content, [
          "apple/swift-argument-parser",
          "token",
          "Package.swift",
          "v1.0.0",
          opts
        ])

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)

    stub_archive_upload(3)

    expect(Lock, :try_acquire, fn {:package, "apple", "swift-argument-parser"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:ok, legacy_metadata}
    end)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      assert metadata["scope"] == "apple"
      assert metadata["name"] == "swift-argument-parser"
      assert metadata["repository_full_handle"] == "apple/swift-argument-parser"

      release = metadata["releases"]["1.0.0"]
      assert is_binary(release["checksum"])
      assert [%{"swift_version" => nil, "swift_tools_version" => "5.9"}] = release["manifests"]
      refute Map.has_key?(metadata["skipped_releases"], "1.0.0")
      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "snoozes instead of erroring when the package lock stays contended past the retry budget" do
    stub(Lock, :try_acquire, fn
      {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
        {:ok, :acquired}

      {:package, "apple", "swift-argument-parser"}, _ ->
        {:error, :already_locked}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)

    stub_archive_upload(3)

    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected metadata write while the lock is contended") end)

    assert {:snooze, 30} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "records a skipped release when the tag has no root manifest" do
    stub(Lock, :try_acquire, fn
      {:release, "apple", "swift-argument-parser", "1.0.0"}, _ -> {:ok, :acquired}
      {:package, "apple", "swift-argument-parser"}, _ -> {:ok, :acquired}
    end)

    stub(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "README.md", "type" => "file"}]}
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
    stub(TuistCommon.GitHub, :get_file_content, fn _, _, _, _, _ -> flunk("unexpected file request") end)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      assert metadata["skipped_releases"]["1.0.0"] == %{
               "classification_version" => 2,
               "reason" => "missing_manifests"
             }

      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "publishes the release with the fallback credential when GitHub forbids the installation token" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(Registry, :swift_registry_github_fallback_token, fn "token" -> "pat" end)

    expect(TuistCommon.GitHub, :list_repository_contents, 2, fn
      "apple/swift-argument-parser", "token", "v1.0.0", _ -> {:error, {:http_error, 403}}
      "apple/swift-argument-parser", "pat", "v1.0.0", _ -> {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "pat", "Package.swift", "v1.0.0", _ -> {:ok, @default_manifest_content}
      "apple/swift-argument-parser", "pat", ".gitmodules", "v1.0.0", _ -> {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "pat", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)

    stub_archive_upload(3)

    expect(Lock, :try_acquire, fn {:package, "apple", "swift-argument-parser"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      assert is_binary(metadata["releases"]["1.0.0"]["checksum"])
      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "fails a forbidden release without a skip record when there is no fallback credential" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(Registry, :swift_registry_github_fallback_token, fn "token" -> nil end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:error, {:http_error, 403}}
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected skipped-release write") end)

    capture_log(fn ->
      assert {:error, {:http_error, 403}} =
               ReleaseWorker.perform(%Oban.Job{
                 args: %{
                   "scope" => "apple",
                   "name" => "swift-argument-parser",
                   "repository_full_handle" => "apple/swift-argument-parser",
                   "tag" => "v1.0.0"
                 }
               })
    end)
  end

  test "defers the job to the reported quota reset when GitHub rate limits a manifest request" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(Finch, :request, fn _request, _finch, _opts ->
      {:ok, %Finch.Response{status: 429, headers: [{"retry-after", "420"}]}}
    end)

    stub(Finch, :request, fn _request, _finch, _opts ->
      flunk("rate limits must defer the job without immediate retries")
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)

    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected skipped-release write") end)

    # Snoozing keeps the job, and with it the scope, name and tag it was given.
    # Discarding dropped them, so the release was only revisited if a later
    # catalog rotation happened to notice the version missing again.
    assert {:snooze, 420} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "defers the job when GitHub returns a transient upstream error on a REST call" do
    # Repeats the shape of the Hive report: attempt 1 saw HTTP 502 from GitHub's
    # edge and Oban.PerformError re-raised the bare {:http_error, 502} tuple.
    # The retry budget already covers this; deferring turns each blip into a
    # snooze instead of a Sentry-reported failure.
    for status <- [429, 502, 503, 504] do
      expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
        {:ok, :acquired}
      end)

      expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
        {:error, :not_found}
      end)

      expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
        {:error, {:http_error, status}}
      end)

      stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
      stub(TuistCommon.GitHub, :get_file_content, fn _, _, _, _, _ -> flunk("unexpected file request") end)
      stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected skipped-release write") end)

      assert {:snooze, 600} =
               ReleaseWorker.perform(%Oban.Job{
                 args: %{
                   "scope" => "apple",
                   "name" => "swift-argument-parser",
                   "repository_full_handle" => "apple/swift-argument-parser",
                   "tag" => "v1.0.0"
                 }
               })
    end
  end

  test "defers the job when a transient upstream error is wrapped in a manifest fetch failure" do
    # A per-manifest `{:http_error, 503}` bubbles up as
    # `{:manifest_fetch_failed, [%{path: ..., reason: {:http_error, 503}}]}`,
    # so the deferral walk has to look inside the wrapping tuple/list/map.
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(Finch, :request, fn _request, _finch, _opts ->
      {:ok, %Finch.Response{status: 503}}
    end)

    stub(Finch, :request, fn _request, _finch, _opts ->
      flunk("upstream HTTP failures must defer the job without immediate retries")
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected skipped-release write") end)

    assert {:snooze, 600} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "snoozes immediately without retrying when the skip-write lock is contended" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    stub(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "README.md", "type" => "file"}]}
    end)

    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)
    stub(TuistCommon.GitHub, :get_file_content, fn _, _, _, _, _ -> flunk("unexpected file request") end)

    # A single package-lock acquisition attempt (no in-job retry): a second call
    # would raise, since only this one is expected.
    expect(Lock, :try_acquire, fn {:package, "apple", "swift-argument-parser"}, _ ->
      {:error, :already_locked}
    end)

    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected metadata write while the lock is contended") end)

    assert {:snooze, 30} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "retries the contended package lock in-job and records the release without erroring" do
    {:ok, package_lock_attempts} = Agent.start_link(fn -> 0 end)

    stub(Lock, :try_acquire, fn
      {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
        {:ok, :acquired}

      {:package, "apple", "swift-argument-parser"}, _ ->
        attempt = Agent.get_and_update(package_lock_attempts, &{&1, &1 + 1})
        if attempt < 2, do: {:error, :already_locked}, else: {:ok, :acquired}
    end)

    stub(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)

    stub_archive_upload(3)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      assert is_binary(metadata["releases"]["1.0.0"]["checksum"])
      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })

    assert Agent.get(package_lock_attempts, & &1) == 3
  end

  # Briefly removes a dead process's files from inside its single shared server,
  # which every new job calls with a 5s timeout. Leaving a large package tree
  # for it to delete stalled that server and crashed the next release jobs, so
  # the job must have removed the tree by the time `perform/1` returns.
  describe "release working directory" do
    test "is removed when the release sync returns an error" do
      stub_release_download(fn archive_path ->
        write_package_tree(archive_path)
        {:error, {:http_error, 503}}
      end)

      assert {:snooze, _seconds} = ReleaseWorker.perform(release_job())

      assert_received {:tmp_dir, tmp_dir}
      refute File.exists?(tmp_dir)
    end

    test "is removed when the release sync raises" do
      stub_release_download(fn archive_path ->
        write_package_tree(archive_path)
        raise "download crashed"
      end)

      assert_raise RuntimeError, "download crashed", fn -> ReleaseWorker.perform(release_job()) end

      assert_received {:tmp_dir, tmp_dir}
      refute File.exists?(tmp_dir)
    end

    defp stub_release_download(download) do
      stub(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ -> {:ok, :acquired} end)
      stub(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] -> {:error, :not_found} end)
      stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected metadata write") end)

      stub(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
        {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
      end)

      stub(TuistCommon.GitHub, :get_file_content, fn
        "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ -> {:ok, @default_manifest_content}
        "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ -> {:error, :not_found}
      end)

      stub(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
        download.(archive_path)
      end)
    end

    defp write_package_tree(archive_path) do
      tmp_dir = Path.dirname(archive_path)
      File.mkdir_p!(Path.join(tmp_dir, "extract/repo-v1.0.0/Sources"))
      File.write!(Path.join(tmp_dir, "extract/repo-v1.0.0/Sources/File.swift"), "")
      send(self(), {:tmp_dir, tmp_dir})
    end

    defp release_job do
      %Oban.Job{
        args: %{
          "scope" => "apple",
          "name" => "swift-argument-parser",
          "repository_full_handle" => "apple/swift-argument-parser",
          "tag" => "v1.0.0"
        }
      }
    end
  end

  test "deduplicates manifest metadata by Swift tools version" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok,
       [
         %{"path" => "Package.swift", "type" => "file"},
         %{"path" => "Package@swift-5.9.swift", "type" => "file"},
         %{"path" => "Package@swift-5.10.swift", "type" => "file"}
       ]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 4, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", "Package@swift-5.9.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", "Package@swift-5.10.swift", "v1.0.0", _ ->
        {:ok, "// swift-tools-version:5.10\nimport PackageDescription"}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)

    stub_archive_upload(5)

    expect(Lock, :try_acquire, fn {:package, "apple", "swift-argument-parser"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      manifests = metadata["releases"]["1.0.0"]["manifests"]

      assert manifests == [
               %{"swift_version" => nil, "swift_tools_version" => "5.9"},
               %{"swift_version" => "5.10", "swift_tools_version" => "5.10"}
             ]

      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "treats a GitHub private repository permission error as a skippable submodule failure" do
    output = """
    remote: Write access to repository not granted.
    fatal: unable to access 'https://github.com/tuist/TuistCacheEE/': The requested URL returned error: 403
    """

    assert ReleaseWorker.skippable_submodule_failure?(output)
  end

  test "does not skip a submodule based on unrelated not-found output" do
    for output <- [
          "remote: Not Found",
          "fatal: repository 'https://example.com/dep.git/' not found in local cache",
          "fatal: command not found"
        ] do
      refute ReleaseWorker.skippable_submodule_failure?(output)
    end
  end

  test "treats a submodule host that denies anonymous access as a skippable submodule failure" do
    output = """
    fatal: unable to access 'https://review.mlplatform.org/ml/ethos-u/ethos-u-core-driver/': The requested URL returned error: 403
    fatal: clone of 'https://review.mlplatform.org/ml/ethos-u/ethos-u-core-driver' into submodule path 'backends/arm/third-party/ethos-u-core-driver' failed
    Failed to clone 'backends/arm/third-party/ethos-u-core-driver' a second time, aborting
    """

    assert ReleaseWorker.skippable_submodule_failure?(output)
  end

  test "defers the job when a submodule host throttles the clone" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:ok, "[submodule \"Vendor/Dep\"]\n\tpath = Vendor/Dep\n\turl = https://example.com/dep.git\n"}
    end)

    stub_git(fn args ->
      cond do
        "clone" in args -> {"", 0}
        "ls-files" in args -> {gitlink_record("Vendor/Dep"), 0}
        true -> {"fatal: unable to access 'https://example.com/dep/': The requested URL returned error: 429", 1}
      end
    end)

    # The version must be left in neither releases nor skipped_releases, which is
    # what lets the deferred job publish it once the host stops throttling.
    stub(Metadata, :put_package, fn _, _, _ -> flunk("unexpected metadata write") end)
    stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ -> flunk("unexpected zipball download") end)

    # A third-party host sends no quota headers, so this backs off by the
    # default window rather than to a reported reset.
    assert {:snooze, 600} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  test "does not treat a bare 403 from GitHub as permanent, since it also means throttling" do
    # Git only relays a host's explanation when the error body is text/plain, so
    # a throttled GitHub clone can arrive as the status line alone.
    output = """
    fatal: unable to access 'https://github.com/apple/swift-nio/': The requested URL returned error: 403
    fatal: clone of 'https://github.com/apple/swift-nio' into submodule path 'Vendor/NIO' failed
    """

    refute ReleaseWorker.skippable_submodule_failure?(output)
  end

  test "defers rather than retries when a submodule host returns a bare throttling status" do
    # Asserting the throttled tag rather than `refute skippable?` is what
    # separates deferral from an unclassified failure, which would instead be
    # retried against the host that is already throttling us.
    for status <- ["429", "502", "503", "504"] do
      stub_git(fn args ->
        if "ls-files" in args do
          {gitlink_record("Vendor/Dep"), 0}
        else
          {"fatal: unable to access 'https://example.com/dep/': The requested URL returned error: #{status}", 1}
        end
      end)

      assert {:error, {:git_submodule_update_throttled, "Vendor/Dep", 1, _output}} =
               ReleaseWorker.update_submodules(%{
                 destination: "/nonexistent",
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })
    end
  end

  test "does not treat a throttled submodule host as a skippable submodule failure" do
    output = """
    remote: You have exceeded a secondary rate limit and have been temporarily blocked from content creation.
    fatal: unable to access 'https://github.com/apple/swift-nio/': The requested URL returned error: 403
    """

    refute ReleaseWorker.skippable_submodule_failure?(output)
  end

  test "a throttling marker vetoes an otherwise permanent submodule failure" do
    output = """
    remote: Repository not found. Please try again later.
    fatal: repository 'https://github.com/apple/swift-nio/' not found
    """

    # "repository not found" alone is permanent; the throttling hint must win.
    assert ReleaseWorker.skippable_submodule_failure?("fatal: repository not found")
    refute ReleaseWorker.skippable_submodule_failure?(output)
  end

  test "treats a submodule host asking us to retry as a non-skippable failure" do
    for marker <- ["Too Many Requests", "please try again later"] do
      refute ReleaseWorker.skippable_submodule_failure?("fatal: repository not found\nremote: #{marker}")
    end
  end

  describe "update_submodules/1" do
    test "skips a repository reported as not found and continues with sibling submodules" do
      clone = Briefly.create!(directory: true)
      missing_submodule = Path.join(clone, "homebrew-formulae")
      File.mkdir_p!(missing_submodule)
      File.write!(Path.join(missing_submodule, "partial-checkout"), "incomplete")
      File.write!(Path.join(clone, "Package.swift"), @default_manifest_content)

      stub_git(fn args ->
        cond do
          "ls-files" in args ->
            {gitlink_record("homebrew-formulae") <> gitlink_record("Vendor/Required"), 0}

          List.last(args) == "homebrew-formulae" ->
            {"""
             remote: Not Found
             fatal: repository 'https://github.com/muter-mutation-testing/muter.git/homebrew-formulae/' not found
             fatal: clone of 'https://github.com/muter-mutation-testing/muter.git/homebrew-formulae' into submodule path '#{missing_submodule}' failed
             Failed to clone 'homebrew-formulae' a second time, aborting
             """, 1}

          true ->
            {"", 0}
        end
      end)

      log =
        capture_log(fn ->
          assert :ok =
                   ReleaseWorker.update_submodules(%{
                     destination: clone,
                     repository_full_handle: "muter-mutation-testing/muter",
                     tag: "v0.6.0"
                   })
        end)

      refute File.exists?(missing_submodule)
      assert File.exists?(Path.join(clone, "Package.swift"))
      assert log =~ "Skipping submodule homebrew-formulae"
      assert Enum.any?(git_invocations(), &(List.last(&1) == "Vendor/Required"))
    end

    test "defers a repository reported as not found when the host also asks us to retry" do
      for hint <- ["remote: Please try again later.", "The requested URL returned error: 503"] do
        stub_git(fn args ->
          if "ls-files" in args do
            {gitlink_record("homebrew-formulae"), 0}
          else
            {"fatal: repository 'https://github.com/muter-mutation-testing/muter.git/homebrew-formulae/' not found\n#{hint}",
             1}
          end
        end)

        assert {:error, {:git_submodule_update_throttled, "homebrew-formulae", 1, _output}} =
                 ReleaseWorker.update_submodules(%{
                   destination: "/nonexistent",
                   repository_full_handle: "muter-mutation-testing/muter",
                   tag: "v0.6.0"
                 })
      end
    end

    test "removes only the failing nested submodule and keeps the submodule that reached it" do
      root = Briefly.create!(directory: true)
      clone = superproject_clone_with_nested_submodule(root, nil)

      log =
        capture_log(fn ->
          assert :ok =
                   ReleaseWorker.update_submodules(%{
                     destination: clone,
                     repository_full_handle: "apple/swift-argument-parser",
                     tag: "v1.0.0"
                   })
        end)

      assert File.exists?(Path.join(clone, "Vendor/Required/README.md"))
      refute File.exists?(Path.join(clone, "Vendor/Required/NestedDep"))
      # The skip branch's only observable is this line, so the composed path is
      # asserted here the way the error branch asserts its own.
      assert log =~ "Skipping submodule Vendor/Required/NestedDep"
    end

    test "continues past a skipped submodule to the siblings that follow it" do
      root = Briefly.create!(directory: true)
      clone = superproject_clone_with_unresolvable_submodules(root, ["Vendor/First", "Vendor/Second"])

      log =
        capture_log(fn ->
          assert :ok =
                   ReleaseWorker.update_submodules(%{
                     destination: clone,
                     repository_full_handle: "apple/swift-argument-parser",
                     tag: "v1.0.0"
                   })
        end)

      # A walk that halted on the first skip would never reach the second, and
      # with a single submodule per level `{:cont, :ok}` and `{:halt, :ok}` are
      # indistinguishable.
      assert log =~ "Skipping submodule Vendor/First"
      assert log =~ "Skipping submodule Vendor/Second"
    end

    test "does not descend into a submodule git declined to populate" do
      root = Briefly.create!(directory: true)
      clone = superproject_clone_with_update_none_submodule(root)

      # `update = none` makes git exit 0 without populating the directory.
      # Listing it finds the superproject, which reports its gitlink back as
      # `./`, so descending would re-enter the same directory forever.
      assert :ok =
               ReleaseWorker.update_submodules(%{
                 destination: clone,
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })

      assert File.dir?(Path.join(clone, "Vendor/Dep"))
    end

    test "defers the release when a submodule host is throttling us" do
      stub_git(fn args ->
        if "ls-files" in args do
          {gitlink_record("Vendor/Throttled"), 0}
        else
          {"remote: You have exceeded a secondary rate limit and have been temporarily blocked.", 1}
        end
      end)

      assert {:error, {:git_submodule_update_throttled, "Vendor/Throttled", 1, _output}} =
               ReleaseWorker.update_submodules(%{
                 destination: "/nonexistent",
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })
    end

    test "never hands git a self-referential index entry" do
      # An unpopulated submodule lists the superproject's gitlink back as `./`.
      # This pins the index-parsing guard on its own: the checkout guard cannot
      # absorb it, because the entry is dropped before anything is descended into.
      stub_git(fn args ->
        if "ls-files" in args, do: {gitlink_record("./"), 0}, else: {"", 0}
      end)

      assert :ok =
               ReleaseWorker.update_submodules(%{
                 destination: "/nonexistent",
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })

      assert [["-C", "/nonexistent", "ls-files", "--stage", "-z"]] == git_invocations()
    end

    test "does not list a submodule directory git left unpopulated" do
      # This pins the checkout guard on its own: the path is well-formed, so the
      # index-parsing guard has nothing to reject, and only the missing `.git`
      # stops the descent.
      stub_git(fn args ->
        if "ls-files" in args, do: {gitlink_record("Vendor/Declined"), 0}, else: {"Skipping submodule", 0}
      end)

      assert :ok =
               ReleaseWorker.update_submodules(%{
                 destination: "/nonexistent",
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })

      refute Enum.any?(git_invocations(), &Enum.member?(&1, "/nonexistent/Vendor/Declined"))
    end

    test "initializes each submodule shallowly and passes its path as a pathspec" do
      stub_git(fn args ->
        if "ls-files" in args, do: {gitlink_record("Vendor/Dep"), 0}, else: {"", 0}
      end)

      assert :ok =
               ReleaseWorker.update_submodules(%{
                 destination: "/nonexistent",
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })

      update_args = Enum.find(git_invocations(), &("update" in &1))

      # `--init` is what makes the walk populate each level itself, now that no
      # single invocation recurses through the tree; `--` keeps a submodule path
      # beginning with `-` from being read as an option.
      assert Enum.take(update_args, -9) ==
               ["-C", "/nonexistent", "submodule", "update", "--init", "--depth", "1", "--", "Vendor/Dep"]

      refute "--recursive" in update_args
    end

    test "fetches the full history of a submodule whose pinned commit a shallow fetch cannot reach" do
      root = Briefly.create!(directory: true)
      clone = superproject_clone_with_submodule_pinned_behind_its_branch(root)

      # Under protocol v0 git refuses to serve a commit that is not the tip of a
      # ref, and unlike a plain path a `file://` URL honors `--depth`, so this is
      # the refusal a remote host gives.
      stub_git(fn args ->
        call_original(System, :cmd, [
          "git",
          ["-c", "protocol.version=0", "-c", "protocol.file.allow=always" | args],
          [stderr_to_stdout: true]
        ])
      end)

      log =
        capture_log(fn ->
          assert :ok =
                   ReleaseWorker.update_submodules(%{
                     destination: clone,
                     repository_full_handle: "apple/swift-argument-parser",
                     tag: "v1.0.0"
                   })
        end)

      assert File.read!(Path.join(clone, "Vendor/Dep/README.md")) == "pinned"
      assert log =~ "Retrying submodule Vendor/Dep"
      assert log =~ "did not contain"
      refute log =~ "Skipping submodule"
    end

    test "skips a submodule whose pinned commit is missing from the full history too" do
      clone = Briefly.create!(directory: true)
      submodule = Path.join(clone, "Vendor/Dep")
      File.mkdir_p!(submodule)

      stub_git(fn args ->
        if "ls-files" in args do
          {gitlink_record("Vendor/Dep"), 0}
        else
          {"fatal: Fetched in submodule path 'Vendor/Dep', but it did not contain 0123456789012345678901234567890123456789. Direct fetching of that commit failed.",
           128}
        end
      end)

      log =
        capture_log(fn ->
          assert :ok =
                   ReleaseWorker.update_submodules(%{
                     destination: clone,
                     repository_full_handle: "apple/swift-argument-parser",
                     tag: "v1.0.0"
                   })
        end)

      assert [shallow_args, full_args] = Enum.filter(git_invocations(), &("update" in &1))
      assert "--depth" in shallow_args
      refute "--depth" in full_args
      refute File.exists?(submodule)
      assert log =~ "Skipping submodule Vendor/Dep"
    end

    test "does not retry a submodule failure that has nothing to do with the shallow fetch" do
      for output <- [
            "remote: Repository not found.",
            "remote: Write access to repository not granted.",
            "fatal: No url found for submodule path 'Vendor/Dep' in .gitmodules",
            "fatal: could not read Username for 'https://example.com': terminal prompts disabled"
          ] do
        stub_git(fn args ->
          if "ls-files" in args, do: {gitlink_record("Vendor/Dep"), 0}, else: {output, 128}
        end)

        log =
          capture_log(fn ->
            assert :ok =
                     ReleaseWorker.update_submodules(%{
                       destination: "/nonexistent",
                       repository_full_handle: "apple/swift-argument-parser",
                       tag: "v1.0.0"
                     })
          end)

        assert [_shallow_args] = Enum.filter(git_invocations(), &("update" in &1))
        assert log =~ "Skipping submodule Vendor/Dep"
      end
    end

    test "fails against the nested path instead of deleting the submodule that reached it" do
      root = Briefly.create!(directory: true)
      clone = superproject_clone_with_nested_submodule(root, "ssh://127.0.0.1:1/nested-private-dep.git")

      assert {:error, {:git_submodule_update_failed, "Vendor/Required/NestedDep", _status, _output}} =
               ReleaseWorker.update_submodules(%{
                 destination: clone,
                 repository_full_handle: "apple/swift-argument-parser",
                 tag: "v1.0.0"
               })

      assert File.exists?(Path.join(clone, "Vendor/Required/README.md"))
    end
  end

  # Builds a superproject whose `Vendor/Required` submodule pins a `NestedDep`
  # submodule of its own. A `nested_url` of `nil` leaves the pin out of
  # `.gitmodules`, which git rejects with a permanently skippable "no url found"
  # error; any other value is registered as the nested submodule's URL.
  # `Vendor/Required` is checked out up front because the production code
  # deliberately runs git without `protocol.file.allow`, so only the nested
  # update is left for the walk to resolve.
  defp superproject_clone_with_nested_submodule(root, nested_url) do
    parent_repository = Path.join(root, "parent-submodule")
    superproject = Path.join(root, "superproject")
    clone = Path.join(root, "clone")

    init_git_repo(parent_repository)
    File.write!(Path.join(parent_repository, "README.md"), "required")
    git!(parent_repository, ["add", "README.md"])
    git!(parent_repository, ["commit", "-m", "initial"])

    if nested_url do
      File.write!(Path.join(parent_repository, ".gitmodules"), """
      [submodule "NestedDep"]
      \tpath = NestedDep
      \turl = #{nested_url}
      """)

      git!(parent_repository, ["add", ".gitmodules"])
    end

    git!(parent_repository, [
      "update-index",
      "--add",
      "--cacheinfo",
      "160000,0123456789012345678901234567890123456789,NestedDep"
    ])

    git!(parent_repository, ["commit", "-m", "add nested submodule"])

    init_git_repo(superproject)
    File.write!(Path.join(superproject, "Package.swift"), @default_manifest_content)
    git!(superproject, ["add", "Package.swift"])
    git!(superproject, ["commit", "-m", "initial"])

    git!(superproject, [
      "-c",
      "protocol.file.allow=always",
      "submodule",
      "add",
      parent_repository,
      "Vendor/Required"
    ])

    git!(superproject, ["commit", "-am", "add submodule"])
    git!(root, ["-c", "protocol.file.allow=always", "clone", superproject, clone])
    git!(clone, ["-c", "protocol.file.allow=always", "submodule", "update", "--init", "Vendor/Required"])
    # Dropping the registration while keeping the checkout leaves `Vendor/Required`
    # in the state production sees: the update that walks it also registers it, so
    # git announces `registered for path 'Vendor/Required'` ahead of any nested
    # failure in the same output.
    git!(clone, ["config", "--unset", "submodule.Vendor/Required.url"])

    clone
  end

  # Pins `Vendor/Dep` to a commit its branch has moved past since, which is all
  # it takes for a clone of depth 1 to miss it. `shallow = true` asks for such a
  # clone even when no `--depth` is given.
  defp superproject_clone_with_submodule_pinned_behind_its_branch(root) do
    dependency = Path.join(root, "dependency")
    superproject = Path.join(root, "superproject")
    clone = Path.join(root, "clone")

    init_git_repo(dependency)
    File.write!(Path.join(dependency, "README.md"), "pinned")
    git!(dependency, ["add", "README.md"])
    git!(dependency, ["commit", "-m", "pinned"])

    init_git_repo(superproject)
    File.write!(Path.join(superproject, "Package.swift"), @default_manifest_content)
    git!(superproject, ["add", "Package.swift"])
    git!(superproject, ["-c", "protocol.file.allow=always", "submodule", "add", "file://#{dependency}", "Vendor/Dep"])
    git!(superproject, ["config", "-f", ".gitmodules", "submodule.Vendor/Dep.shallow", "true"])
    git!(superproject, ["add", ".gitmodules"])
    git!(superproject, ["commit", "-m", "add submodule"])

    File.write!(Path.join(dependency, "README.md"), "latest")
    git!(dependency, ["commit", "-am", "latest"])
    git!(root, ["clone", superproject, clone])

    clone
  end

  # Records each git invocation so a test can assert on the commands the walk
  # issues, which is the only observable for the guards that stop it descending.
  defp stub_git(handler) do
    test_pid = self()

    stub(System, :cmd, fn "git", args, _opts ->
      send(test_pid, {:git, args})
      handler.(args)
    end)
  end

  defp git_invocations do
    receive do
      {:git, args} -> [args | git_invocations()]
    after
      0 -> []
    end
  end

  defp gitlink_record(path), do: "160000 0123456789012345678901234567890123456789 0\t#{path}" <> <<0>>

  # Gitlinks with no matching `.gitmodules` entry, which git rejects with the
  # permanently skippable "no url found for submodule path".
  defp superproject_clone_with_unresolvable_submodules(root, submodule_paths) do
    superproject = Path.join(root, "superproject")
    clone = Path.join(root, "clone")

    init_git_repo(superproject)
    File.write!(Path.join(superproject, "Package.swift"), @default_manifest_content)
    git!(superproject, ["add", "Package.swift"])
    git!(superproject, ["commit", "-m", "initial"])

    for submodule_path <- submodule_paths do
      git!(superproject, [
        "update-index",
        "--add",
        "--cacheinfo",
        "160000,0123456789012345678901234567890123456789,#{submodule_path}"
      ])
    end

    git!(superproject, ["commit", "-m", "add submodules"])
    git!(root, ["clone", superproject, clone])

    clone
  end

  defp superproject_clone_with_update_none_submodule(root) do
    dependency = Path.join(root, "dependency")
    superproject = Path.join(root, "superproject")
    clone = Path.join(root, "clone")

    init_git_repo(dependency)
    File.write!(Path.join(dependency, "README.md"), "dependency")
    git!(dependency, ["add", "README.md"])
    git!(dependency, ["commit", "-m", "initial"])

    init_git_repo(superproject)
    File.write!(Path.join(superproject, "Package.swift"), @default_manifest_content)
    git!(superproject, ["add", "Package.swift"])
    git!(superproject, ["commit", "-m", "initial"])
    git!(superproject, ["-c", "protocol.file.allow=always", "submodule", "add", dependency, "Vendor/Dep"])
    git!(superproject, ["config", "-f", ".gitmodules", "submodule.Vendor/Dep.update", "none"])
    git!(superproject, ["add", ".gitmodules"])
    git!(superproject, ["commit", "-m", "add submodule with update = none"])
    git!(root, ["clone", superproject, clone])

    clone
  end

  defp init_git_repo(path) do
    File.mkdir_p!(path)
    git!(path, ["init"])
    git!(path, ["config", "user.name", "Tuist Test"])
    git!(path, ["config", "user.email", "test@tuist.dev"])
  end

  defp git!(working_directory, args) do
    case System.cmd("git", args, cd: working_directory, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {output, status} -> flunk("git #{Enum.join(args, " ")} failed with status #{status}: #{output}")
    end
  end

  describe "zip_directory/2" do
    test "preserves nested symlinks while flattening root-level symlinks" do
      tmp = Path.join(System.tmp_dir!(), "zip_directory_test_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(tmp) end)

      source = Path.join(tmp, "repo-v1.0.0")
      framework = Path.join([source, "Vendor", "Adyen3DS2.xcframework", "ios-maccatalyst", "Adyen3DS2.framework"])
      version_a = Path.join([framework, "Versions", "A"])
      c_target = Path.join([source, "Sources", "CDemo"])
      File.mkdir_p!(Path.join(version_a, "Resources"))
      File.mkdir_p!(Path.join(c_target, "include"))
      File.mkdir_p!(Path.join([c_target, "src", "detail"]))

      File.write!(Path.join(source, "README.md"), "readme")
      # Root-level symlink: should be flattened into a regular file.
      File.ln_s!("README.md", Path.join(source, "CLAUDE.md"))

      # A vendored C target publishing headers that live with its sources, which
      # covers a nested file symlink and a nested directory symlink.
      File.write!(Path.join([c_target, "src", "demo.h"]), "header")
      File.write!(Path.join([c_target, "src", "detail", "internal.h"]), "header")
      File.ln_s!("../src/demo.h", Path.join([c_target, "include", "demo.h"]))
      File.ln_s!("../src/detail", Path.join([c_target, "include", "detail"]))

      File.write!(Path.join(version_a, "Adyen3DS2"), "binary")
      File.write!(Path.join([version_a, "Resources", "Info.plist"]), "plist")
      # Sealed bundle symlinks: must survive as symlinks.
      File.ln_s!("A", Path.join([framework, "Versions", "Current"]))
      File.ln_s!("Versions/Current/Adyen3DS2", Path.join(framework, "Adyen3DS2"))
      File.ln_s!("Versions/Current/Resources", Path.join(framework, "Resources"))

      archive_path = Path.join(tmp, "source_archive.zip")
      assert :ok = ReleaseWorker.zip_directory(source, archive_path)

      extract_dir = Path.join(tmp, "extract")
      File.mkdir_p!(extract_dir)
      {_, 0} = System.cmd("unzip", ["-q", archive_path, "-d", extract_dir])

      extracted_framework =
        Path.join([
          extract_dir,
          "repo-v1.0.0",
          "Vendor",
          "Adyen3DS2.xcframework",
          "ios-maccatalyst",
          "Adyen3DS2.framework"
        ])

      extracted_c_target = Path.join([extract_dir, "repo-v1.0.0", "Sources", "CDemo"])

      assert {:ok, %File.Stat{type: :regular}} = File.lstat(Path.join([extract_dir, "repo-v1.0.0", "CLAUDE.md"]))
      assert {:ok, "A"} = File.read_link(Path.join([extracted_framework, "Versions", "Current"]))
      assert {:ok, "Versions/Current/Adyen3DS2"} = File.read_link(Path.join(extracted_framework, "Adyen3DS2"))
      assert {:ok, "Versions/Current/Resources"} = File.read_link(Path.join(extracted_framework, "Resources"))
      assert {:ok, "../src/demo.h"} = File.read_link(Path.join([extracted_c_target, "include", "demo.h"]))
      assert {:ok, "../src/detail"} = File.read_link(Path.join([extracted_c_target, "include", "detail"]))
    end

    test "repoints nested symlinks copied while flattening a root-level directory symlink" do
      tmp = Path.join(System.tmp_dir!(), "zip_directory_root_directory_link_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(tmp) end)

      source = Path.join(tmp, "repo-v1.0.0")
      c_target = Path.join([source, "Sources", "CDemo"])
      File.mkdir_p!(Path.join(c_target, "include"))
      File.mkdir_p!(Path.join([c_target, "src", "detail"]))

      File.write!(Path.join(source, "README.md"), "readme")
      File.write!(Path.join([c_target, "src", "demo.h"]), "header")
      File.write!(Path.join([c_target, "src", "detail", "internal.h"]), "internal")
      File.ln_s!("../src/demo.h", Path.join([c_target, "include", "demo.h"]))
      File.ln_s!("../src/detail", Path.join([c_target, "include", "detail"]))
      File.ln_s!("../../../README.md", Path.join([c_target, "include", "README.md"]))
      File.ln_s!("Sources/CDemo/include", Path.join(source, "Headers"))
      # Copies are repointed one at a time, so links resolving through the
      # half-repointed copy must not fail the flattening.
      # Several groups keep this independent of the order `find` lists them in.
      for group <- 1..3 do
        File.ln_s!("../Headers/loop_#{group}.h", Path.join([c_target, "include", "loop_#{group}.h"]))

        for index <- 1..10 do
          File.ln_s!("../../../Headers/loop_#{group}.h", Path.join([c_target, "include", "via_#{group}_#{index}.h"]))
        end
      end

      archive_path = Path.join(tmp, "source_archive.zip")
      assert :ok = ReleaseWorker.zip_directory(source, archive_path)

      extract_dir = Path.join(tmp, "extract")
      File.mkdir_p!(extract_dir)
      {_, 0} = System.cmd("unzip", ["-q", archive_path, "-d", extract_dir])

      headers = Path.join([extract_dir, "repo-v1.0.0", "Headers"])

      assert {:ok, %File.Stat{type: :directory}} = File.lstat(headers)
      assert {:ok, "../Sources/CDemo/src/demo.h"} = File.read_link(Path.join(headers, "demo.h"))
      assert {:ok, "../Sources/CDemo/src/detail"} = File.read_link(Path.join(headers, "detail"))
      assert {:ok, "../README.md"} = File.read_link(Path.join(headers, "README.md"))
      assert {:ok, "header"} = File.read(Path.join(headers, "demo.h"))
      assert {:ok, "internal"} = File.read(Path.join([headers, "detail", "internal.h"]))
      assert {:ok, "readme"} = File.read(Path.join(headers, "README.md"))
    end

    test "flattens a root-level symlink even when it is named like a code-signed bundle" do
      tmp = Path.join(System.tmp_dir!(), "zip_directory_bundle_named_link_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(tmp) end)

      source = Path.join(tmp, "repo-v1.0.0")
      File.mkdir_p!(source)
      File.write!(Path.join(source, "README.md"), "readme")
      # A package-root symlink whose own basename matches a bundle extension must
      # still be flattened, since it is a root-level symlink SwiftPM mishandles.
      File.ln_s!("README.md", Path.join(source, "Widget.framework"))
      # A newline in the name must not split it into other paths to act on.
      newline_name = "x\nmissing-#{System.unique_integer([:positive])}"
      File.ln_s!("README.md", Path.join(source, newline_name))

      archive_path = Path.join(tmp, "source_archive.zip")
      assert :ok = ReleaseWorker.zip_directory(source, archive_path)

      extract_dir = Path.join(tmp, "extract")
      File.mkdir_p!(extract_dir)
      {_, 0} = System.cmd("unzip", ["-q", archive_path, "-d", extract_dir])

      assert {:ok, %File.Stat{type: :regular}} =
               File.lstat(Path.join([extract_dir, "repo-v1.0.0", "Widget.framework"]))

      assert {:ok, %File.Stat{type: :regular}} = File.lstat(Path.join(source, newline_name))
    end

    test "prunes symlinks that escape the package root through another symlink" do
      tmp = Path.join(System.tmp_dir!(), "zip_directory_symlink_escape_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(tmp) end)

      sentinel = "sentinel-outside-package-#{System.unique_integer([:positive])}"
      outside = Path.join(tmp, "outside")
      File.mkdir_p!(outside)
      File.write!(Path.join(outside, "sentinel.txt"), sentinel)

      source = Path.join(tmp, "repo-v1.0.0")
      File.mkdir_p!(Path.join([source, "a", "b"]))
      File.mkdir_p!(Path.join(source, "Sources"))
      File.write!(Path.join(source, "README.md"), "readme")
      # `a/b/u` is a legitimate link to the package root, so a `..` after it
      # leaves the package on disk even though the text stays inside it.
      File.ln_s!("../..", Path.join([source, "a", "b", "u"]))
      File.ln_s!("a/b/u/../outside/sentinel.txt", Path.join(source, "leak"))
      File.ln_s!("b/u/..", Path.join([source, "a", "up"]))
      File.ln_s!("a/up/outside", Path.join(source, "leakdir"))
      File.ln_s!("../a/b/u/../outside/sentinel.txt", Path.join([source, "Sources", "leak"]))
      # Control: an escape the textual check already catches.
      File.ln_s!("../outside/sentinel.txt", Path.join(source, "plain"))
      File.ln_s!("a/b/u/README.md", Path.join(source, "CLAUDE.md"))
      # Stays inside while `Deep` is a link, but escapes once `Deep` is
      # flattened into a real directory.
      File.mkdir_p!(Path.join([source, "a", "b", "c"]))
      File.ln_s!("a/b/c", Path.join(source, "Deep"))
      File.ln_s!("../Deep/../../../outside/sentinel.txt", Path.join([source, "Sources", "flattened"]))
      # `l` is missing on a case-sensitive server, but a case-insensitive client
      # resolves it to `L` and climbs out of the package.
      File.ln_s!("..", Path.join([source, "Sources", "L"]))
      File.ln_s!("l/../outside/sentinel.txt", Path.join([source, "Sources", "casefold"]))
      File.ln_s!(Path.join(source, "README.md"), Path.join([source, "Sources", "absolute"]))

      archive_path = Path.join(tmp, "source_archive.zip")
      assert :ok = ReleaseWorker.zip_directory(source, archive_path)

      {listing, 0} = System.cmd("unzip", ["-Z1", archive_path])
      entries = String.split(listing, "\n", trim: true)
      {contents, 0} = System.cmd("unzip", ["-p", archive_path])

      refute contents =~ sentinel
      assert "repo-v1.0.0/CLAUDE.md" in entries
      assert "repo-v1.0.0/a/b/u" in entries
      assert "repo-v1.0.0/Deep/" in entries

      for escaping <- [
            "leak",
            "leakdir",
            "leakdir/sentinel.txt",
            "a/up",
            "Sources/leak",
            "Sources/flattened",
            "Sources/casefold",
            "Sources/absolute",
            "plain"
          ] do
        refute "repo-v1.0.0/#{escaping}" in entries
      end
    end
  end

  test "refuses an archive whose directory entries would not be traversable after extraction" do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_unreadable_directory_zipball(archive_path)
      :ok
    end)

    reject(ExAws.S3, :upload, 4)
    reject(Metadata, :put_package, 3)

    assert {:error, {:archive_directories_not_traversable, 1, sample}} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })

    assert sample =~ "repo-v1.0.0/"
  end

  test "refuses to republish a version whose bytes differ from the published checksum" do
    stub_successful_fetch()

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:ok, %{"releases" => %{"1.0.0" => %{"checksum" => "already-published", "manifests" => []}}}}
    end)

    reject(ExAws.S3, :upload, 4)
    reject(Metadata, :put_package, 3)

    assert {:discard, {:checksum_change_refused, %{published: "already-published", rebuilt: rebuilt}}} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0",
                 "force" => true
               }
             })

    assert is_binary(rebuilt)
  end

  test "republishes a version with different bytes when the override is set" do
    stub_successful_fetch()

    stub(Metadata, :get_package, fn "apple", "swift-argument-parser", _opts ->
      {:ok, %{"releases" => %{"1.0.0" => %{"checksum" => "already-published", "manifests" => []}}}}
    end)

    expect(Lock, :try_acquire, fn {:package, "apple", "swift-argument-parser"}, _ -> {:ok, :acquired} end)
    stub_archive_upload(3)

    expect(Metadata, :put_package, fn "apple", "swift-argument-parser", metadata ->
      refute metadata["releases"]["1.0.0"]["checksum"] == "already-published"
      :ok
    end)

    assert :ok =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0",
                 "force" => true,
                 "allow_checksum_change" => true
               }
             })
  end

  test "leaves the catalog alone when storage does not hold the archive that was uploaded" do
    stub_successful_fetch()

    expect(Metadata, :get_package, fn "apple", "swift-argument-parser", [fresh: true] ->
      {:error, :not_found}
    end)

    expect(Upload, :stream_file, fn path -> [File.read!(path)] end)

    expect(ExAws.S3, :upload, fn _stream, "test-bucket", key, _opts ->
      %S3{http_method: :put, bucket: "test-bucket", path: key}
    end)

    # Storage still holds a different object than the one just uploaded, which
    # is what leaves a catalog entry advertising a checksum nothing can serve.
    expect(ExAws, :request, 2, fn
      %S3{http_method: :head}, _config ->
        {:ok, %{status_code: 200, headers: [{"x-amz-meta-sha256", "a-previously-stored-archive"}]}}

      _operation, _config ->
        {:ok, %{status_code: 200, body: ""}}
    end)

    reject(Metadata, :put_package, 3)

    assert {:error, {:stored_archive_mismatch, _key, %{stored: "a-previously-stored-archive"}}} =
             ReleaseWorker.perform(%Oban.Job{
               args: %{
                 "scope" => "apple",
                 "name" => "swift-argument-parser",
                 "repository_full_handle" => "apple/swift-argument-parser",
                 "tag" => "v1.0.0"
               }
             })
  end

  for failed_path <- ["Package.swift", "Package@swift-5.10.swift"] do
    test "stops after four attempts fetching #{failed_path} without publishing or skipping the release" do
      failed_path = unquote(failed_path)

      stub(Lock, :try_acquire, fn _, _ -> {:ok, :acquired} end)
      stub(Metadata, :get_package, fn _, _, _ -> {:error, :not_found} end)

      stub(Metadata, :put_package, fn _, _, metadata ->
        send(self(), {:metadata_written, metadata})
        :ok
      end)

      stub(TuistCommon.GitHub, :list_repository_contents, fn _, _, _, _ ->
        {:ok, [%{"path" => "Package.swift"}, %{"path" => "Package@swift-5.10.swift"}]}
      end)

      stub(TuistCommon.GitHub, :download_zipball, fn _, _, _, _, _ ->
        flunk("must not publish a release with a failed manifest fetch")
      end)

      stub(TuistCommon.GitHub, :get_file_content, fn handle, token, path, tag, opts ->
        if path == failed_path do
          Mimic.call_original(TuistCommon.GitHub, :get_file_content, [handle, token, path, tag, opts])
        else
          {:ok, @default_manifest_content}
        end
      end)

      expect(Finch, :request, 4, fn _request, _finch, _opts ->
        {:error, %Mint.HTTPError{module: Mint.HTTP2, reason: :closed_for_writing}}
      end)

      stub(Finch, :request, fn _request, _finch, _opts ->
        flunk("must stop after the initial attempt and three retries")
      end)

      assert {:error,
              {:manifest_fetch_failed,
               [%{path: ^failed_path, reason: %Req.HTTPError{protocol: :http2, reason: :closed_for_writing}}]}} =
               ReleaseWorker.perform(%Oban.Job{
                 args: %{
                   "scope" => "apple",
                   "name" => "swift-argument-parser",
                   "repository_full_handle" => "apple/swift-argument-parser",
                   "tag" => "v1.0.0"
                 }
               })

      refute_received {:metadata_written, _}
    end
  end

  defp stub_successful_fetch do
    expect(Lock, :try_acquire, fn {:release, "apple", "swift-argument-parser", "1.0.0"}, _ ->
      {:ok, :acquired}
    end)

    expect(TuistCommon.GitHub, :list_repository_contents, fn "apple/swift-argument-parser", "token", "v1.0.0", _ ->
      {:ok, [%{"path" => "Package.swift", "type" => "file"}]}
    end)

    expect(TuistCommon.GitHub, :get_file_content, 2, fn
      "apple/swift-argument-parser", "token", "Package.swift", "v1.0.0", _ ->
        {:ok, @default_manifest_content}

      "apple/swift-argument-parser", "token", ".gitmodules", "v1.0.0", _ ->
        {:error, :not_found}
    end)

    expect(TuistCommon.GitHub, :download_zipball, fn "apple/swift-argument-parser", "token", "v1.0.0", archive_path, _ ->
      write_basic_zipball(archive_path)
      :ok
    end)
  end

  # Reproduces the shape the pre-2025 writer produced: entries written by
  # Erlang's :zip carry a bare 0644 mode with no directory type bits, so the
  # extracted package root has no execute bit and cannot be descended into.
  defp write_unreadable_directory_zipball(archive_path) do
    {:ok, _path} =
      :zip.create(String.to_charlist(archive_path), [
        {~c"repo-v1.0.0/", <<>>},
        {~c"repo-v1.0.0/Package.swift", @default_manifest_content}
      ])

    :ok
  end

  # The release worker reads the stored object's digest back before it touches
  # the catalog, so the upload and the HEAD share one agent rather than a fixed
  # value the test would have to know in advance.
  defp stub_archive_upload(request_count) do
    {:ok, uploaded_digest} = Agent.start_link(fn -> nil end)

    expect(Upload, :stream_file, fn path ->
      assert File.exists?(path)
      Agent.update(uploaded_digest, fn _previous -> sha256(path) end)
      [File.read!(path)]
    end)

    expect(ExAws.S3, :upload, fn _stream, "test-bucket", key, _opts ->
      assert key == "registry/swift/apple/swift-argument-parser/1.0.0/source_archive.zip"
      %S3{http_method: :put, bucket: "test-bucket", path: key}
    end)

    expect(ExAws, :request, request_count, fn
      %S3{http_method: :head}, config ->
        assert config == [host: "registry.example.com"]
        {:ok, %{status_code: 200, headers: [{"x-amz-meta-sha256", Agent.get(uploaded_digest, & &1)}]}}

      _operation, config ->
        assert config == [host: "registry.example.com"]
        {:ok, %{status_code: 200, body: ""}}
    end)
  end

  defp sha256(path) do
    path
    |> File.stream!(2048)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  defp write_basic_zipball(archive_path) do
    tmp = Path.join(Path.dirname(archive_path), "zipball_content")
    top_dir = Path.join(tmp, "repo-v1.0.0")

    File.mkdir_p!(top_dir)
    File.write!(Path.join(top_dir, "Package.swift"), @default_manifest_content)
    {_, 0} = System.cmd("zip", ["-r", archive_path, "repo-v1.0.0"], cd: tmp)
    File.rm_rf!(tmp)
  end
end
