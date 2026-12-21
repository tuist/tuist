defmodule TuistEx.Analytics.ShardsTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Mix.Tasks.Tuist.Test.Build
  alias TuistEx.Analytics.Shards

  setup do
    directory =
      Path.join(System.tmp_dir!(), "tuist-ex-shards-#{System.unique_integer([:positive])}")

    File.mkdir_p!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)
    %{directory: directory}
  end

  defp environment(variables), do: fn name -> Map.get(variables, name) end

  test "takes the reference from the flag, then the environment, then the pipeline run" do
    github = %{"GITHUB_RUN_ID" => "42", "GITHUB_RUN_ATTEMPT" => "3"}

    assert Shards.reference([shard_reference: "mine"], environment(github)) == {:ok, "mine"}

    assert Shards.reference([], environment(Map.put(github, "TUIST_SHARD_REFERENCE", "env"))) ==
             {:ok, "env"}

    assert Shards.reference([], environment(github)) == {:ok, "github-42-3"}
    assert Shards.reference([], environment(%{"CI_PIPELINE_ID" => "7"})) == {:ok, "gitlab-7"}
    assert {:error, message} = Shards.reference([], environment(%{}))
    assert message =~ "TUIST_SHARD_REFERENCE"
  end

  test "asks for a plan that knows which modules run alongside others" do
    Mimic.expect(TuistEx.Analytics.HTTP, :project_request, fn :post, "/tests/shards", body, _ ->
      send(self(), {:body, body})
      {:ok, %{}}
    end)

    Shards.create_plan("reference", ["CTest", "BTest", "ATest"], ["CTest", "ATest"],
      shard_total: 2
    )

    assert_received {:body, body}
    assert body.modules == ["ATest", "BTest", "CTest"]
    assert body.concurrent_modules == ["ATest", "CTest"]
    assert body.shard_total == 2
  end

  # A busy server takes longer than the 15 s default to plan, and a timeout is
  # never asked again, so it would fail the run.
  test "waits at least 60 s for a plan" do
    Mimic.expect(TuistEx.Analytics.HTTP, :project_request, fn _method, _suffix, _body, options ->
      send(self(), {:options, options})
      {:ok, %{}}
    end)

    Shards.create_plan("reference", ["ATest"], [], [])

    assert_received {:options, options}
    assert is_integer(options[:timeout]) and options[:timeout] >= 60_000
  end

  test "asks for a plan again while the server answers 503, and never after another failure" do
    responses = [
      {:error, {:http, 503, %{}}},
      {:error, {:http, 503, %{}}},
      {:ok, %{"id" => "plan"}}
    ]

    {:ok, agent} = Agent.start_link(fn -> responses end)

    Mimic.stub(TuistEx.Analytics.HTTP, :project_request, fn :post, "/tests/shards", _body, _ ->
      Agent.get_and_update(agent, fn [response | rest] -> {response, rest} end)
    end)

    sleep = fn ms -> send(self(), {:slept, ms}) end

    assert Shards.create_plan("reference", ["ATest"], [], sleep: sleep) ==
             {:ok, %{"id" => "plan"}}

    assert_received {:slept, 1_000}
    assert_received {:slept, 2_000}

    Mimic.expect(TuistEx.Analytics.HTTP, :project_request, fn :post, "/tests/shards", _body, _ ->
      {:error, {:http, 500, %{}}}
    end)

    assert Shards.create_plan("reference", ["ATest"], [], sleep: sleep) ==
             {:error, {:http, 500, %{}}}

    refute_received {:slept, _}
  end

  test "finds the units ExUnit runs alongside other modules", %{directory: directory} do
    test_path = Path.join(directory, "test")
    File.mkdir_p!(test_path)

    File.write!(Path.join(test_path, "async_test.exs"), """
    defmodule AsyncTest do
      use ExUnit.Case, async: true
      test "a", do: :ok
    end
    """)

    File.write!(Path.join(test_path, "template_test.exs"), """
    defmodule TemplateTest do
      use Demo.DataCase, async: true
    end
    """)

    File.write!(Path.join(test_path, "sync_test.exs"), """
    defmodule SyncTest do
      use ExUnit.Case, async: false
    end
    """)

    File.write!(Path.join(test_path, "default_test.exs"), """
    defmodule DefaultTest do
      use ExUnit.Case
    end
    """)

    # Only the module's own `use` counts, not a nested module's.
    File.write!(Path.join(test_path, "nested_test.exs"), """
    defmodule NestedTest do
      use ExUnit.Case

      defmodule Inner do
        use ExUnit.Case, async: true
      end
    end
    """)

    assert {units, concurrent} = Shards.scan([test_path])
    assert map_size(units) == 5
    assert concurrent == ["AsyncTest", "TemplateTest"]
  end

  test "a run is sharded only when a shard index is given" do
    assert Shards.index([], environment(%{})) == nil
    assert Shards.index([shard_index: 0], environment(%{})) == 0
    assert Shards.index([], environment(%{"TUIST_SHARD_INDEX" => "3"})) == 3

    assert_raise Mix.Error, ~r/expects a shard number/, fn ->
      Shards.index([], environment(%{"TUIST_SHARD_INDEX" => "x"}))
    end

    assert_raise Mix.Error, ~r/--shard-index expects a shard number/, fn ->
      Shards.index([shard_index: -1], environment(%{}))
    end
  end

  test "plans each test file as one unit, read without loading it", %{directory: directory} do
    File.mkdir_p!(Path.join(directory, "test/orders"))

    File.write!(Path.join(directory, "test/orders/order_test.exs"), """
    defmodule Demo.Orders.OrderTest do
      use ExUnit.Case
      raise "never evaluated"
    end

    defmodule Demo.Orders.LineItemTest do
      use ExUnit.Case
    end
    """)

    File.write!(
      Path.join(directory, "test/accounts_test.exs"),
      "defmodule Demo.AccountsTest do\nend\n"
    )

    # Its modules come from a macro, so the file is planned under its path.
    File.write!(
      Path.join(directory, "test/generated_test.exs"),
      "Demo.Generator.define_tests()\n"
    )

    # Not a test file.
    File.write!(Path.join(directory, "test/test_helper.exs"), "defmodule Demo.Helper do\nend\n")

    test_path = Path.join(directory, "test")
    generated = Path.join(test_path, "generated_test.exs")

    assert Shards.test_units([test_path]) == %{
             "Demo.AccountsTest" => Path.join(test_path, "accounts_test.exs"),
             # The first of the file's modules, by name, stands for the file.
             "Demo.Orders.LineItemTest" => Path.join(test_path, "orders/order_test.exs"),
             generated => generated
           }
  end

  test "plans a file under its top-level module, and under its path when another file shares it",
       %{directory: directory} do
    test_path = Path.join(directory, "test")
    File.mkdir_p!(test_path)

    # Nested modules with the same name must not stand for both files.
    File.write!(Path.join(test_path, "y_test.exs"), """
    defmodule YTest do
      defmodule Helper do
      end
    end
    """)

    File.write!(Path.join(test_path, "z_test.exs"), """
    defmodule ZTest do
      defmodule Helper do
      end
    end
    """)

    # Two files defining the same module: neither may be left out.
    File.write!(Path.join(test_path, "a_test.exs"), "defmodule SameTest do\nend\n")
    File.write!(Path.join(test_path, "b_test.exs"), "defmodule SameTest do\nend\n")

    a = Path.join(test_path, "a_test.exs")
    b = Path.join(test_path, "b_test.exs")

    assert Shards.test_units([test_path]) == %{
             "YTest" => Path.join(test_path, "y_test.exs"),
             "ZTest" => Path.join(test_path, "z_test.exs"),
             a => a,
             b => b
           }
  end

  test "refuses to plan around a test file that does not parse", %{directory: directory} do
    File.mkdir_p!(Path.join(directory, "test"))
    File.write!(Path.join(directory, "test/broken_test.exs"), "defmodule Demo.BrokenTest do")

    assert_raise Mix.Error, ~r/broken_test.exs could not be read or parsed/, fn ->
      Shards.test_units([Path.join(directory, "test")])
    end
  end

  test "a shard runs the files of the units it was assigned" do
    units = %{
      "AccountsTest" => "test/accounts_test.exs",
      "Orders.LineItemTest" => "test/orders_test.exs"
    }

    assert Shards.files(["Orders.LineItemTest", "AccountsTest"], units) == [
             "test/accounts_test.exs",
             "test/orders_test.exs"
           ]

    assert Shards.files(["Unknown"], units) == []
    assert Shards.files([], units) == []
  end

  test "paths given on the command line narrow a shard instead of widening it", %{
    directory: directory
  } do
    File.mkdir_p!(Path.join(directory, "test/orders"))
    accounts = Path.join(directory, "test/accounts_test.exs")
    order = Path.join(directory, "test/orders/order_test.exs")
    elsewhere = Path.join(directory, "test/billing_test.exs")
    for file <- [accounts, order, elsewhere], do: File.write!(file, "")

    shard = [accounts, order]

    # No paths: the shard as planned, the options untouched and in order.
    assert Shards.restrict(["--include", "a", "--include", "b"], shard) ==
             {["--include", "a", "--include", "b"], shard}

    # A directory keeps the shard's files below it; the directory itself is not forwarded.
    assert Shards.restrict([Path.join(directory, "test/orders"), "--trace"], shard) ==
             {["--trace"], [order]}

    # A file of another shard selects nothing here.
    assert Shards.restrict([elsewhere], shard) == {[], []}
    # A line selection of a file in the shard stays as given.
    assert Shards.restrict([accounts <> ":12"], shard) == {[], [accounts <> ":12"]}
  end

  describe "the build archive" do
    setup %{directory: directory} do
      # Links are only recreated inside the checkout, which is the working directory.
      checkout =
        Path.relative_to_cwd(
          Path.join(File.cwd!(), "tmp_shards_#{System.unique_integer([:positive])}")
        )

      on_exit(fn -> File.rm_rf!(checkout) end)

      build = Path.join(directory, "_build/test")
      File.mkdir_p!(Path.join(build, "lib/demo/ebin"))
      File.write!(Path.join(build, "lib/demo/ebin/Elixir.Demo.beam"), "beam")

      %{checkout: checkout, build: build, archive: Path.join(directory, "build.tar.gz")}
    end

    test "survives the round trip, links included", %{
      checkout: checkout,
      build: build,
      archive: archive
    } do
      File.ln_s!("../../../../deps/dep/priv", Path.join(build, "lib/demo/priv"))
      File.ln_s!("/etc", Path.join(build, "lib/demo/outside"))
      assert :ok = Shards.archive(build, archive)

      restored = Path.join(checkout, "_build/test")
      File.mkdir_p!(restored)
      File.write!(Path.join(restored, "stale"), "from an earlier build")
      assert :ok = Shards.extract(archive, restored)

      assert File.read!(Path.join(restored, "lib/demo/ebin/Elixir.Demo.beam")) == "beam"
      # The link into the checkout's `deps/` is back; the one leaving the checkout is not.
      assert File.read_link!(Path.join(restored, "lib/demo/priv")) == "../../../../deps/dep/priv"
      assert File.lstat(Path.join(restored, "lib/demo/outside")) == {:error, :enoent}
      # The downloaded build replaces the directory rather than mixing with it.
      refute File.exists?(Path.join(restored, "stale"))
      refute File.exists?(Path.join(restored, ".tuist-links"))
      refute File.exists?(restored <> ".tuist-download")
    end

    test "packages generated priv files for a cold worker without following other links", %{
      checkout: checkout,
      directory: directory,
      archive: archive
    } do
      build = Path.join(checkout, "_build/test")
      native = Path.join(checkout, "deps/lumis/priv/native")
      File.mkdir_p!(native)
      File.write!(Path.join(native, "lumis.so"), "native library")
      File.mkdir_p!(Path.join(build, "lib/lumis"))
      File.ln_s!("../../../../deps/lumis/priv", Path.join(build, "lib/lumis/priv"))
      File.ln_s!("/etc", Path.join(native, "outside"))

      assert :ok = Shards.archive(build, archive)
      File.rm_rf!(Path.join(checkout, "deps"))
      restored = Path.join(directory, "cold/_build/test")
      assert :ok = Shards.extract(archive, restored)

      assert File.read!(Path.join(restored, "lib/lumis/priv/native/lumis.so")) == "native library"

      assert {:ok, %File.Stat{type: :directory}} =
               File.lstat(Path.join(restored, "lib/lumis/priv"))

      assert File.lstat(Path.join(restored, "lib/lumis/priv/native/outside")) == {:error, :enoent}
    end

    test "preserves project priv links and their checkout-relative resources", %{
      checkout: checkout,
      archive: archive
    } do
      project = Path.join(checkout, "project")
      build = Path.join(project, "_build/test")
      File.mkdir_p!(Path.join(project, "priv/static"))
      File.mkdir_p!(Path.join(checkout, "skills/skills"))
      File.write!(Path.join(checkout, "skills/skills/SKILL.md"), "published skill")
      File.ln_s!("../../../skills/skills", Path.join(project, "priv/static/skills"))
      File.mkdir_p!(Path.join(build, "lib/project"))
      File.ln_s!("../../../../priv", Path.join(build, "lib/project/priv"))

      assert :ok = Shards.archive(build, archive)
      File.rm_rf!(build)
      assert :ok = Shards.extract(archive, build)

      assert File.read_link!(Path.join(build, "lib/project/priv")) == "../../../../priv"

      assert File.read!(Path.join(build, "lib/project/priv/static/skills/SKILL.md")) ==
               "published skill"
    end

    test "does not package priv through an ancestor symlink leaving the checkout", %{
      checkout: checkout,
      directory: directory,
      archive: archive
    } do
      outside = Path.join(directory, "external/priv")
      File.mkdir_p!(outside)
      File.write!(Path.join(outside, "secret"), "not an artifact")
      File.mkdir_p!(Path.join(checkout, "deps"))
      File.ln_s!(Path.dirname(outside), Path.join(checkout, "deps/external"))
      build = Path.join(checkout, "_build/test")
      File.mkdir_p!(Path.join(build, "lib/external"))
      File.ln_s!("../../../../deps/external/priv", Path.join(build, "lib/external/priv"))

      assert :ok = Shards.archive(build, archive)
      assert {:ok, entries} = :erl_tar.table(String.to_charlist(archive), [:compressed])
      refute ~c"lib/external/priv/secret" in entries
    end

    test "a crafted link list cannot reach outside the build through a link it just created", %{
      checkout: checkout,
      directory: directory,
      archive: archive
    } do
      outside = Path.join(directory, "outside")
      File.mkdir_p!(outside)
      File.write!(Path.join(outside, "victim"), "untouched")
      # Inside the checkout, a directory that links out of it.
      File.mkdir_p!(Path.join(checkout, "deps"))
      File.ln_s!(Path.expand(outside), Path.join(checkout, "deps/external"))

      links = [{"lib/gate", "../../../deps/external"}, {"lib/gate/victim", "../../../../inside"}]

      :ok =
        :erl_tar.create(
          String.to_charlist(archive),
          [{~c".tuist-links", :erlang.term_to_binary(links)}, {~c"lib/keep", "kept"}],
          [:compressed]
        )

      restored = Path.join(checkout, "_build/test")
      assert :ok = Shards.extract(archive, restored)

      assert File.read!(Path.join(outside, "victim")) == "untouched"
      assert {:ok, %File.Stat{type: :regular}} = File.lstat(Path.join(outside, "victim"))
      assert File.read!(Path.join(restored, "lib/keep")) == "kept"
    end

    test "an archive without a usable link list is refused and leaves the build alone", %{
      checkout: checkout,
      archive: archive
    } do
      restored = Path.join(checkout, "_build/test")
      File.mkdir_p!(restored)
      File.write!(Path.join(restored, "existing"), "still here")

      :ok =
        :erl_tar.create(String.to_charlist(archive), [{~c".tuist-links", "not a term"}], [
          :compressed
        ])

      assert Shards.extract(archive, restored) == {:error, :invalid_link_manifest}
      assert File.read!(Path.join(restored, "existing")) == "still here"
      refute File.exists?(restored <> ".tuist-download")
    end
  end

  test "counts read naturally in the messages the tasks print" do
    assert Shards.count(1, "test file") == "1 test file"
    assert Shards.count(0, "shard") == "0 shards"
    assert Shards.count(3, "shard") == "3 shards"
  end

  test "a plan without a build tells the shard to compile for itself" do
    assert Shards.download_build(nil, "/nowhere") == {:error, :no_build}
  end

  test "names the store a build downloads from, without its signature" do
    expect(TuistEx.Analytics.Report, :debug, fn message ->
      assert message ==
               "Downloading the shard build from http://shard-storage.kura.svc.cluster.local:3900"

      :ok
    end)

    expect(TuistEx.HTTP, :download, fn _url, _archive -> {:error, {:http, 404}} end)

    assert Shards.download_build(
             "http://shard-storage.kura.svc.cluster.local:3900/shards/1/2/bundle.zip?X-Amz-Signature=secret",
             "/nowhere"
           ) == {:error, :no_build}
  end

  test "retries a build download that fails to connect, then gives up after nine attempts" do
    stub(TuistEx.Analytics.Report, :debug, fn _ -> :ok end)

    timeout =
      {:failed_connect, [{:to_address, {~c"shard-storage", 3900}}, {:inet, [:inet], :timeout}]}

    parent = self()

    expect(TuistEx.HTTP, :download, 2, fn _url, _archive -> {:error, timeout} end)
    expect(TuistEx.HTTP, :download, fn _url, _archive -> {:error, {:http, 404}} end)

    assert Shards.download_build("http://shard-storage/build", "/nowhere",
             sleep: &send(parent, {:slept, &1})
           ) == {:error, :no_build}

    assert_received {:slept, 500}
    assert_received {:slept, 1000}

    expect(TuistEx.HTTP, :download, 9, fn _url, _archive -> {:error, timeout} end)

    assert Shards.download_build("http://shard-storage/build", "/nowhere", sleep: fn _ -> :ok end) ==
             {:error, timeout}
  end

  test "retries a shard lookup the server could not answer, but not one it does not know" do
    parent = self()

    expect(TuistEx.Analytics.HTTP, :project_request, fn :get, "/tests/shards/run-1/0", nil, _ ->
      {:error, {:http, 500, %{"message" => "storage unavailable"}}}
    end)

    expect(TuistEx.Analytics.HTTP, :project_request, fn :get, "/tests/shards/run-1/0", nil, _ ->
      {:ok, %{"modules" => ["ATest"]}}
    end)

    assert Shards.fetch("run-1", 0, sleep: &send(parent, {:slept, &1})) ==
             {:ok, %{"modules" => ["ATest"]}}

    assert_received {:slept, 500}

    expect(TuistEx.Analytics.HTTP, :project_request, fn :get, _, nil, _ ->
      {:error, {:http, 404, %{}}}
    end)

    assert Shards.fetch("run-1", 9, sleep: fn _ -> flunk("must not retry") end) ==
             {:error, {:http, 404, %{}}}
  end

  test "retries starting and completing a build upload while the store restarts", %{
    directory: directory
  } do
    build = Path.join(directory, "_build")
    File.mkdir_p!(Path.join(build, "test/lib/app/ebin"))
    File.write!(Path.join(build, "test/lib/app/ebin/app.app"), "{application, app, []}.")
    refused = {:error, {:failed_connect, [{:inet, [:inet], :econnrefused}]}}

    expect(TuistEx.Analytics.HTTP, :project_request, fn :post,
                                                        "/tests/shards/upload/start",
                                                        _,
                                                        _ ->
      refused
    end)

    expect(TuistEx.Analytics.HTTP, :project_request, fn :post,
                                                        "/tests/shards/upload/start",
                                                        _,
                                                        _ ->
      {:ok, %{"data" => %{"upload_id" => "upload-1"}}}
    end)

    expect(TuistEx.Analytics.HTTP, :project_request, fn :post,
                                                        "/tests/shards/upload/generate-url",
                                                        %{upload_id: "upload-1", part_number: 1},
                                                        _ ->
      {:ok, %{"data" => %{"url" => "http://shard-storage/part-1"}}}
    end)

    expect(TuistEx.HTTP, :put_binary, fn "http://shard-storage/part-1", _chunk ->
      {:ok, "etag-1"}
    end)

    expect(TuistEx.Analytics.HTTP, :project_request, 2, fn :post,
                                                           "/tests/shards/upload/complete",
                                                           body,
                                                           _ ->
      assert body.parts == [%{part_number: 1, etag: "etag-1"}]

      if Process.put(:completed, true),
        do: {:ok, %{"status" => "success"}},
        else: {:error, {:http, 500, %{"message" => "storage unavailable"}}}
    end)

    assert {:ok, size} = Shards.upload_build("run-1", build, sleep: fn _ -> :ok end)
    assert size > 0
  end

  test "writes the shard matrix where GitHub Actions reads job outputs", %{directory: directory} do
    output = Path.join(directory, "github_output")
    File.write!(output, "previous=1\n")
    shards = [%{"index" => 0, "test_targets" => ["A"]}, %{"index" => 1, "test_targets" => ["B"]}]

    ExUnit.CaptureIO.capture_io(fn ->
      Build.write_matrix("ref", shards, environment(%{"GITHUB_OUTPUT" => output}))
    end)

    assert File.read!(output) == "previous=1\nmatrix={\"shard\":[0,1]}\n"
  end
end
