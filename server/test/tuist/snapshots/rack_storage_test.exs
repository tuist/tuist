defmodule Tuist.Snapshots.RackStorageTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Runners.CacheGrant
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build
  alias Tuist.Snapshots.Workers.SyncRackWorker
  alias Tuist.Storage
  alias Tuist.Storage.S3Target
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @store %{
    "access" => "private",
    "site" => "larch",
    "enabled" => true,
    "endpoint" => "http://rustfs.rustfs-larch.svc.cluster.local:9000",
    "region" => "us-east-1",
    "bucket" => "shards",
    "snapshots_bucket" => "snapshots",
    "access_key_id" => "key",
    "secret_access_key" => "secret",
    "runner_endpoints" => %{"larch" => "https://s3-larch.tuist.dev", "ber1" => "https://s3-larch-via-ber1.tuist.dev"}
  }

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id, preload: [:account])

    stub(Environment, :shard_storage_targets, fn -> %{"rustfs-larch" => @store} end)
    stub(FeatureFlags, :snapshots_rack_storage_killed?, fn -> false end)

    stub(CacheGrant, :runner_site, fn
      "ber1-grant", _account_id -> {:ok, :macos, "ber1"}
      _grant, _account_id -> {:error, :invalid_runner_grant}
    end)

    # Two in-memory stores: the rack (any S3Target) and the account's storage.
    objects = :ets.new(:snapshot_objects, [:public])
    store = fn actor -> if match?(%S3Target{bucket: "snapshots"}, actor), do: :rack, else: :account end
    now = DateTime.to_iso8601(DateTime.utc_now())

    stub(Storage, :put_object, fn key, content, actor ->
      :ets.insert(objects, {{store.(actor), key}, content, now}) && :ok
    end)

    stub(Storage, :get_object, fn key, actor ->
      case :ets.lookup(objects, {store.(actor), key}) do
        [{_, content, _}] -> {:ok, content}
        [] -> {:error, :not_found}
      end
    end)

    stub(Storage, :get_object_as_string, fn key, actor ->
      case :ets.lookup(objects, {store.(actor), key}) do
        [{_, content, _}] -> content
        [] -> nil
      end
    end)

    stub(Storage, :object_exists?, fn key, actor -> :ets.member(objects, {store.(actor), key}) end)

    stub(Storage, :list_objects, fn prefix, actor, _opts ->
      contents =
        for {{store_name, key}, _content, modified} <- :ets.tab2list(objects),
            store_name == store.(actor),
            String.starts_with?(key, prefix),
            do: %{key: key, last_modified: modified}

      {:ok, %{body: %{contents: contents, is_truncated: "false"}}}
    end)

    stub(Storage, :delete_objects, fn keys, actor ->
      Enum.each(keys, &:ets.delete(objects, {store.(actor), &1}))
      :ok
    end)

    stub(Storage, :generate_upload_url, fn key, actor, _opts -> url(actor, key) end)
    stub(Storage, :generate_download_url, fn key, actor, _opts -> url(actor, key) end)

    %{project: project, objects: objects}
  end

  defp url(%S3Target{presign_config: %{host: host}}, key), do: "https://#{host}/#{key}"
  defp url(%S3Target{config: %{host: host}}, key), do: "http://#{host}/#{key}"
  defp url(_account, key), do: "https://tigris/#{key}"

  defp in_store?(objects, store, key), do: :ets.member(objects, {store, key})

  defp age(objects, store, key, days) do
    [{id, content, _}] = :ets.lookup(objects, {store, key})
    :ets.insert(objects, {id, content, DateTime.utc_now() |> DateTime.add(-days, :day) |> DateTime.to_iso8601()})
  end

  defp png(x) do
    {:ok, image} = Image.new(100, 80, color: [255, 255, 255])
    {:ok, square} = Image.new(10, 10, color: [0, 0, 255])
    {:ok, image} = Image.compose(image, square, x: x, y: 5)
    {:ok, image} = Image.flatten(image)
    {:ok, binary} = Image.write(image, :memory, suffix: ".png")
    binary
  end

  defp hash(binary), do: Base.encode16(:crypto.hash(:sha256, binary), case: :lower)

  # Uploads like the CLI on a ber1 Mac: through the URLs create_build hands out.
  defp rack_build(project, attrs, images) do
    entries = Enum.map(images, fn {name, binary} -> %{name: name, content_hash: hash(binary), width: 100, height: 80} end)
    grant = Map.get(attrs, :grant, "ber1-grant")
    attrs = attrs |> Map.delete(:grant) |> Map.put_new(:set_name, "phone")
    {:ok, build, missing} = Snapshots.create_build(project, attrs, entries, grant)
    urls = Snapshots.upload_urls(project, missing, grant)

    for {_name, binary} <- images, url = urls[hash(binary)] do
      ["https:", "", host | _] = String.split(url, "/", parts: 4)
      actor = if host == "tigris", do: project.account, else: Snapshots.RackStorage.target()
      Storage.put_object(Snapshots.blob_key(project, hash(binary)), binary, actor)
    end

    {:ok, build} = Snapshots.complete_build(project, build)
    {:ok, build} = Snapshots.process_build(build)
    build
  end

  test "signs a rack Mac's uploads for its site's entrance and other clients' for the account's storage", %{
    project: project
  } do
    key = Snapshots.blob_key(project, "abc")

    assert Snapshots.upload_urls(project, ["abc"], "ber1-grant") == %{
             "abc" => "https://s3-larch-via-ber1.tuist.dev/#{key}"
           }

    assert Snapshots.upload_urls(project, ["abc"], nil) == %{"abc" => "https://tigris/#{key}"}

    stub(FeatureFlags, :snapshots_rack_storage_killed?, fn -> true end)
    assert Snapshots.upload_urls(project, ["abc"], "ber1-grant") == %{"abc" => "https://tigris/#{key}"}
  end

  test "keeps builds uploaded without a rack Mac's grant, or with the kill switch on, out of the rack", %{
    project: project,
    objects: objects
  } do
    base = png(5)
    rack_build(project, %{git_branch: "main", grant: nil}, [{"a.png", base}])
    build = rack_build(project, %{git_branch: "feature", grant: nil}, [{"a.png", png(50)}])

    refute build.rack_storage
    [image] = Snapshots.build_images(build)
    assert in_store?(objects, :account, image.diff_key)
    refute in_store?(objects, :rack, image.diff_key)
    refute_enqueued(worker: SyncRackWorker)

    stub(FeatureFlags, :snapshots_rack_storage_killed?, fn -> true end)
    killed = rack_build(project, %{git_branch: "feature"}, [{"a.png", png(70)}])
    refute killed.rack_storage
    [image] = Snapshots.build_images(killed)
    assert in_store?(objects, :account, image.diff_key)
  end

  test "writes a rack build's diff to the account's storage when the rack refuses it", %{
    project: project,
    objects: objects
  } do
    rack_build(project, %{git_branch: "main"}, [{"a.png", png(5)}])

    stub(Storage, :put_object, fn key, content, actor ->
      if match?(%S3Target{bucket: "snapshots"}, actor) and String.contains?(key, "/diffs/"),
        do: {:error, {:http_error, 403, "quota exceeded"}},
        else: :ets.insert(objects, {{:account, key}, content, DateTime.to_iso8601(DateTime.utc_now())}) && :ok
    end)

    build = rack_build(project, %{git_branch: "feature", grant: "ber1-grant"}, [{"a.png", png(50)}])
    assert build.changed_count == 1
    [image] = Snapshots.build_images(build)
    assert in_store?(objects, :account, image.diff_key)
  end

  test "compares rack uploads, then copies new images and diffs out and keeps the baseline warm", %{
    project: project,
    objects: objects
  } do
    base = png(5)
    moved = png(50)
    baseline = rack_build(project, %{git_branch: "main"}, [{"a.png", base}])
    base_key = Snapshots.blob_key(project, hash(base))

    # Only the rack holds it until the verdict's copy runs.
    assert in_store?(objects, :rack, base_key)
    refute in_store?(objects, :account, base_key)
    assert_enqueued(worker: SyncRackWorker, args: %{build_id: baseline.id})
    :ok = perform_job(SyncRackWorker, %{build_id: baseline.id})
    assert in_store?(objects, :account, base_key)

    build = rack_build(project, %{git_branch: "feature"}, [{"a.png", moved}])
    assert build.changed_count == 1
    [image] = Snapshots.build_images(build)
    assert in_store?(objects, :rack, image.diff_key)

    :ok = perform_job(SyncRackWorker, %{build_id: build.id})
    assert in_store?(objects, :account, Snapshots.blob_key(project, hash(moved)))
    assert in_store?(objects, :account, image.diff_key)

    # A baseline image the rack lost is read from the account's storage and warmed back in.
    :ets.delete(objects, {:rack, base_key})
    assert {:ok, ^base} = Snapshots.image_binary(project, image, :baseline)
    rebuilt = rack_build(project, %{git_branch: "main"}, [{"a.png", base}])
    :ok = perform_job(SyncRackWorker, %{build_id: rebuilt.id})
    assert in_store?(objects, :rack, base_key)
  end

  test "downloads from the rack the images it holds and the rest from the account's storage", %{
    project: project,
    objects: objects
  } do
    in_rack = Snapshots.blob_key(project, "a")
    only_tigris = Snapshots.blob_key(project, "b")
    :ets.insert(objects, {{:rack, in_rack}, "a", DateTime.to_iso8601(DateTime.utc_now())})

    assert Snapshots.download_urls(project, ["a", "b"], "ber1-grant") == %{
             "a" => "https://s3-larch-via-ber1.tuist.dev/#{in_rack}",
             "b" => "https://tigris/#{only_tigris}"
           }
  end

  test "reads images only the rack holds after the kill switch goes on", %{project: project} do
    binary = png(5)
    build = rack_build(project, %{git_branch: "main"}, [{"a.png", binary}])
    stub(FeatureFlags, :snapshots_rack_storage_killed?, fn -> true end)

    [image] = Snapshots.build_images(Repo.reload(build))
    assert {:ok, ^binary} = Snapshots.image_binary(project, image, :head)
  end

  test "evicts old objects no current baseline uses, copying them out first", %{project: project, objects: objects} do
    old_base = png(5)
    current = png(50)
    pr_image = png(70)
    rack_build(project, %{git_branch: "main"}, [{"a.png", old_base}])
    rack_build(project, %{git_branch: "main"}, [{"a.png", current}])
    pr = rack_build(project, %{git_branch: "feature"}, [{"a.png", pr_image}])

    [old_key, current_key, pr_key] = Enum.map([old_base, current, pr_image], &Snapshots.blob_key(project, hash(&1)))
    [%{diff_key: diff_key}] = Snapshots.build_images(pr)
    gone_key = "deleted/project/snapshots/blobs/#{String.duplicate("f", 64)}.png"
    :ets.insert(objects, {{:rack, gone_key}, "x", nil})
    for key <- [old_key, current_key, diff_key, gone_key], do: age(objects, :rack, key, 8)

    # Neither the current baseline nor last week's pull request image goes, the
    # rest only once the account's storage holds them.
    assert Snapshots.evict_rack() == 3
    assert in_store?(objects, :rack, current_key)
    assert in_store?(objects, :rack, pr_key)
    refute in_store?(objects, :rack, old_key)
    refute in_store?(objects, :rack, diff_key)
    refute in_store?(objects, :rack, gone_key)
    assert in_store?(objects, :account, old_key)
    assert in_store?(objects, :account, diff_key)
    refute in_store?(objects, :account, gone_key)
    assert Repo.aggregate(Build, :count) == 3
  end

  test "evicts the oldest objects beyond 90% of the bucket's quota, current baselines last", %{
    project: project,
    objects: objects
  } do
    stub(Environment, :shard_storage_targets, fn -> %{"rustfs-larch" => Map.put(@store, "snapshots_bytes", 300)} end)

    stub(Storage, :list_objects, fn prefix, actor, _opts ->
      contents =
        for {{:rack, key}, content, modified} <- :ets.tab2list(objects),
            match?(%S3Target{bucket: "snapshots"}, actor),
            String.starts_with?(key, prefix),
            do: %{key: key, last_modified: modified, size: Integer.to_string(byte_size(content))}

      {:ok, %{body: %{contents: contents, is_truncated: "false"}}}
    end)

    baseline = rack_build(project, %{git_branch: "main"}, [{"a.png", png(5)}])
    [%{content_hash: baseline_hash}] = Snapshots.build_images(baseline)
    baseline_key = Snapshots.blob_key(project, baseline_hash)
    now = DateTime.utc_now()

    # Three 100-byte pull request images, a day apart: 90% of 300 bytes leaves
    # room for the baseline and the newest one, so the older two go.
    keys =
      for days <- [3, 2, 1] do
        key = Snapshots.blob_key(project, String.duplicate("#{days}", 64))
        modified = now |> DateTime.add(-days, :day) |> DateTime.to_iso8601()
        :ets.insert(objects, {{:rack, key}, String.duplicate("x", 100), modified})
        key
      end

    :ets.delete(objects, {:rack, baseline_key})

    :ets.insert(
      objects,
      {{:rack, baseline_key}, String.duplicate("b", 100), DateTime.to_iso8601(DateTime.add(now, -5, :day))}
    )

    assert Snapshots.evict_rack() == 2
    [oldest, older, newest] = keys
    refute in_store?(objects, :rack, oldest)
    refute in_store?(objects, :rack, older)
    assert in_store?(objects, :rack, newest)
    assert in_store?(objects, :rack, baseline_key)
  end
end
