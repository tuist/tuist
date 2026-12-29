defmodule Tuist.ReleaseIndexTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.KeyValueStore
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.Dependency
  alias Tuist.OnceEvents.DependencyFreshness
  alias Tuist.OnceEvents.DependencyScope
  alias Tuist.OnceEvents.Workers.DependencyFreshnessWorker
  alias Tuist.ReleaseIndex
  alias Tuist.ReleaseIndex.Hex
  alias Tuist.ReleaseIndex.HTTP
  alias Tuist.ReleaseIndex.SyncWorker
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "concurrent builds share a fetch and compare against their own start dates" do
    expect(Req, :get, fn "https://api.deps.dev/v3/systems/npm/packages/%40scope%2Fpublic", opts ->
      assert opts[:retry] == false

      body =
        JSON.encode!(%{
          versions: [
            %{versionKey: %{version: "1.0.0"}, publishedAt: "2025-01-01T00:00:00Z"},
            %{versionKey: %{version: "1.1.0"}, publishedAt: "2025-02-01T00:00:00Z"}
          ]
        })

      {:ok, Req.Response.new(body: body)}
    end)

    before_release = dependency(~U[2025-01-31 23:59:59.999999Z])
    after_release = dependency(~U[2025-02-01 00:00:00.000000Z])
    assert :ok = DependencyFreshnessWorker.perform(%Oban.Job{})
    assert %{update_kind: "current", latest_version: "1.0.0"} = Repo.reload!(before_release)
    assert %{update_kind: "minor", latest_version: "1.1.0"} = Repo.reload!(after_release)
    assert {:ok, %{"1.1.0" => _}} = ReleaseIndex.lookup("npm", "@scope/public", ~U[2025-02-01 00:00:00Z])
  end

  test "a cache hit predating the build is revisited at expiry without an early request" do
    started = DateTime.add(DateTime.utc_now(), -3600)
    d = dependency(started)
    expiry = DateTime.add(DateTime.utc_now(:second), 21 * 3600)

    Repo.query!(
      """
      INSERT INTO package_release_index (ecosystem, name, versions, checked_at, refresh_at)
      VALUES ('npm', '@scope/public', $1, now() - interval '3 hours', $2)
      """,
      [%{"1.0.0" => 1}, expiry]
    )

    stub(Req, :get, fn _, _ -> flunk("cache hit made an early request") end)
    assert :ok = DependencyFreshnessWorker.perform(%Oban.Job{})
    assert %{update_kind: "current", freshness_retry_at: ^expiry} = Repo.reload!(d)

    Repo.query!("UPDATE package_release_index SET refresh_at = now() - interval '1 minute'")
    Repo.query!("UPDATE once_dependencies SET freshness_retry_at = now() - interval '1 minute'")

    expect(Req, :get, fn _, _ ->
      body =
        JSON.encode!(%{
          versions: [
            %{versionKey: %{version: "1.0.0"}, publishedAt: "2025-01-01T00:00:00Z"},
            %{versionKey: %{version: "1.1.0"}, publishedAt: DateTime.to_iso8601(DateTime.add(started, -3600))}
          ]
        })

      {:ok, Req.Response.new(body: body)}
    end)

    assert :ok = DependencyFreshnessWorker.perform(%Oban.Job{})
    assert %{update_kind: "minor", latest_version: "1.1.0", freshness_retry_at: nil} = Repo.reload!(d)
  end

  test "a recent Bazel snapshot must still cover the build start" do
    ReleaseIndex.publish("bazel", [{"rules_swift", %{"1.0.0" => 1}}], "head")
    Repo.query!("UPDATE release_feeds SET checked_at = now() - interval '5 minutes'")
    d = %Dependency{namespace: "bazel", name: "rules_swift", version: "1.0.0"}
    started = DateTime.add(DateTime.utc_now(), -60)
    assert {{:retry_at, %DateTime{}}, {"1.0.0", "current"}} = lookup(d, started)
    ReleaseIndex.checked("bazel")
    assert {:ok, {"1.0.0", "current"}} = lookup(d, started)
  end

  test "an in-flight Hex response cannot overwrite a newer feed publication" do
    ReleaseIndex.invalidate_hex([], "first")

    expect(Hex, :releases, fn "example" ->
      ReleaseIndex.invalidate_hex(["example"], "second")
      {:ok, %{"1.0.0" => 1}}
    end)

    started = ~U[2025-02-01 00:00:00Z]
    assert {:stale, %{}} = ReleaseIndex.lookup("hex", "example", started)
    assert Repo.query!("SELECT name FROM package_release_index").rows == []
    expect(Hex, :releases, fn "example" -> {:ok, %{"2.0.0" => 2}} end)
    assert {:ok, %{"2.0.0" => 2}} = ReleaseIndex.lookup("hex", "example", started)
  end

  test "drains more than one batch with bounded queries for distinct cached packages" do
    reject(&Req.get/2)
    d = dependency(~U[2025-01-01 00:00:00.000000Z])

    rows =
      for i <- 1..129 do
        name = "package#{i}"

        %{
          id: Ecto.UUID.generate(),
          scope_record_id: d.scope_record_id,
          source_id: d.source_id,
          revision: "",
          namespace: "hex",
          name: name,
          version: "1.0.0",
          osv: %{"ecosystem" => "Hex", "name" => name, "version" => "1.0.0"}
        }
      end

    Repo.delete!(d)
    Repo.insert_all(Dependency, rows)
    ReleaseIndex.publish("hex", Enum.map(rows, &{&1.name, %{"1.0.0" => 1, "1.2.0" => 2}}), "feed")
    counter = :counters.new(1, [])
    pid = self()
    id = make_ref()

    :telemetry.attach(
      id,
      [:tuist, :repo, :query],
      fn _, _, _, _ ->
        if self() == pid, do: :counters.add(counter, 1, 1)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    assert :ok = DependencyFreshnessWorker.perform(%Oban.Job{})
    assert :counters.get(counter, 1) in 1..10
    assert [[129]] = Repo.query!("SELECT count(*) FROM once_dependencies WHERE update_kind = 'minor'").rows
  end

  test "a replica with an outdated Hex name list consults the signed shared snapshot" do
    stub(KeyValueStore, :get_or_update, fn :hex_public_names, _, _ -> "\nother\n" end)
    ReleaseIndex.invalidate_hex(["jason"], JSON.encode!(%{fingerprints: %{jason: "hash"}}))
    expect(Req, :get, fn "https://repo.hex.pm/packages/jason", _ -> {:ok, Req.Response.new(status: 503)} end)
    assert {:stale, _} = ReleaseIndex.lookup("hex", "jason", ~U[2025-02-01 00:00:00Z])
    assert [[0]] = Repo.query!("SELECT count(*) FROM package_release_index").rows
  end

  test "an old Swift observation backdates shared tags without resurrecting deleted tags" do
    now = System.system_time(:second)
    ReleaseIndex.observe_swift("Apple/Example", ["1.0.0", "2.0.0"], now)
    ReleaseIndex.observe_swift("Apple/Example", ["1.0.0", "1.5.0"], now - 7200)
    source = :crypto.hash(:sha256, "swift.source.v1\nremoteSourceControl:https://github.com/Apple/Example.git")
    assert {:ok, dates} = ReleaseIndex.lookup("swiftpm", {"example", source}, DateTime.from_unix!(now))
    assert dates == %{"1.0.0" => now - 7200, "2.0.0" => now}
  end

  test "Bazel retries do not consume attempts during the Git cooldown" do
    assert :ok = HTTP.admit("bazel")
    assert {:snooze, 60} = SyncWorker.perform(%Oban.Job{args: %{"provider" => "bazel"}})
  end

  test "429 preserves stale evidence, defers the build and blocks other ecosystems on the same host" do
    d = dependency(~U[2025-01-31 23:59:59.000000Z])

    Repo.query!(
      "INSERT INTO package_release_index (ecosystem, name, versions, checked_at, refresh_at) VALUES ('npm', '@scope/public', $1, now(), now() - interval '1 day')",
      [%{"1.0.0" => 1}]
    )

    expect(Req, :get, fn _, _ -> {:ok, Req.Response.new(status: 429, headers: [{"retry-after", "600"}])} end)
    assert :ok = DependencyFreshnessWorker.perform(%Oban.Job{})
    assert %{freshness_retry_at: %DateTime{}, latest_version: "1.0.0"} = Repo.reload!(d)
    assert {:stale, %{}} = ReleaseIndex.lookup("cargo", "serde", ~U[2025-02-01 00:00:00Z])

    assert [[true]] =
             Repo.query!(
               "SELECT blocked_until >= now() + interval '600 seconds' FROM release_feeds WHERE provider = 'deps.dev'"
             ).rows

    assert :ok = HTTP.admit("hex")
  end

  test "an unchanged signed feed renews its freshness without downloading packages" do
    ReleaseIndex.invalidate_hex([], JSON.encode!(%{etag: "previous", fingerprints: %{}}))
    Repo.query!("UPDATE release_feeds SET checked_at = now() - interval '2 hours' WHERE provider = 'hex'")

    expect(Req, :get, fn "https://repo.hex.pm/versions", opts ->
      assert {"if-none-match", "previous"} in opts[:headers]
      {:ok, Req.Response.new(status: 304)}
    end)

    assert :ok = SyncWorker.perform(%Oban.Job{args: %{"provider" => "hex"}})

    assert [[true]] =
             Repo.query!("SELECT checked_at > now() - interval '1 minute' FROM release_feeds WHERE provider = 'hex'").rows
  end

  test "negative lookups expire sooner and provider bursts are bounded" do
    expect(Req, :get, fn _, _ -> {:ok, Req.Response.new(status: 404)} end)
    for _ <- 1..2, do: assert({:ok, %{}} = ReleaseIndex.lookup("npm", "missing", ~U[2025-02-01 00:00:00Z]))
    assert [[true]] = Repo.query!("SELECT refresh_at - checked_at = interval '1 hour' FROM package_release_index").rows
    for _ <- 1..7, do: assert(:ok = HTTP.admit("deps.dev"))
    assert {:error, :throttled} = HTTP.admit("deps.dev")
  end

  test "only matching public coordinates can initiate remote requests" do
    reject(&Req.get/2)

    for osv <- [nil, %{"ecosystem" => "npm", "name" => "public", "version" => "2.0.0"}] do
      assert {:ok, {nil, "unknown"}} =
               lookup(%Dependency{name: "private", version: "1.0.0", osv: osv}, DateTime.utc_now())
    end
  end

  test "local feeds preserve first observation and ignore out-of-order Swift jobs" do
    reject(&Req.get/2)
    now = System.system_time(:second)

    # Jobs enqueued before the observation moved to `meta` carry it in `args`.
    for {field, at, versions} <- [
          {:args, now - 60, ["1.0.0"]},
          {:meta, now, ["1.0.0", "2.0.0"]},
          {:args, now - 30, []}
        ] do
      job = %Oban.Job{args: %{"provider" => "swiftpm", "name" => "Apple/Example"}}
      observation = %{"versions" => versions, "pins" => Enum.map(versions, &[&1, "sha-#{&1}"]), "at" => at}

      assert :ok = SyncWorker.perform(Map.update!(job, field, &Map.merge(&1, observation)))
    end

    pin = ReleaseIndex.swift_pin("example", "2.0.0", "sha-2.0.0")
    assert {:ok, %{"2.0.0" => ^now}} = ReleaseIndex.lookup("swiftpm", pin, DateTime.from_unix!(now))

    source = :crypto.hash(:sha256, "swift.source.v1\nremoteSourceControl:https://github.com/Apple/Example.git")
    swift = %Dependency{namespace: "swift", name: "example", version: "1.0.0", source_id: source}
    assert {:ok, {nil, "unknown"}} = lookup(%{swift | source_id: <<0::256>>}, DateTime.utc_now())
    assert {:ok, {"1.0.0", "current"}} = lookup(swift, DateTime.from_unix!(now - 1))
    assert {:ok, {"2.0.0", "major"}} = lookup(swift, DateTime.from_unix!(now))
    assert {:stale, %{}} = ReleaseIndex.lookup("bazel", "rules_swift", DateTime.from_unix!(now))
    ReleaseIndex.publish("bazel", [{"rules_swift", %{"1.0.0" => 1}}], "head")
    assert {:ok, %{"1.0.0" => 1}} = ReleaseIndex.lookup("bazel", "rules_swift", DateTime.from_unix!(now))
  end

  defp lookup(dependency, started_at) do
    key = DependencyFreshness.package_key(dependency)
    {status, versions} = DependencyFreshness.history(key, started_at)
    {status, DependencyFreshness.compare(dependency.version, versions, started_at)}
  end

  defp dependency(started_at) do
    project = ProjectsFixtures.project_fixture()
    {:ok, run} = OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate(), started_at: started_at})
    scope = Repo.insert!(%DependencyScope{once_run_id: run.id, scope_id: "scope"})

    Repo.insert!(%Dependency{
      id: Ecto.UUID.generate(),
      scope_record_id: scope.id,
      source_id: <<0::256>>,
      revision: "",
      namespace: "npm",
      name: "@scope/public",
      version: "1.0.0",
      osv: %{"ecosystem" => "npm", "name" => "@scope/public", "version" => "1.0.0"}
    })
  end
end
