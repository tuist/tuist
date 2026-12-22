defmodule Tuist.AppBuilds.RackStorageTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.AppBuilds.AppBuild
  alias Tuist.AppBuilds.RackStorage
  alias Tuist.AppBuilds.Workers.WarmRackWorker
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Runners.Sites
  alias Tuist.Storage
  alias Tuist.Storage.S3Target
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @key "acme/app/previews/build.zip"
  @larch %{
    "access" => "private",
    "site" => "larch",
    "enabled" => true,
    "endpoint" => "http://rustfs-larch.svc.cluster.local:9000",
    "region" => "us-east-1",
    "bucket" => "shards",
    "previews_bucket" => "previews",
    "access_key_id" => "key",
    "secret_access_key" => "secret",
    "runner_endpoints" => %{"larch" => "https://s3-larch.example.com", "ber1" => "https://s3-via-ber1.example.com"}
  }
  @gra @larch
       |> Map.delete("runner_endpoints")
       |> Map.merge(%{
         "access" => "public",
         "site" => "gra",
         "endpoint" => "https://s3.example.com",
         "private_endpoint" => "http://rustfs-gra.svc.cluster.local:9000"
       })
  # What the chart publishes for a retired store whose buckets moved to `@gra`.
  @retired @gra
           |> Map.delete("private_endpoint")
           |> Map.merge(%{"access" => "private", "endpoint" => "http://rustfs-gra.svc.cluster.local:9000"})

  setup do
    stub(Environment, :shard_storage_targets, fn -> %{"larch" => @larch, "gra" => @gra, "a-gra-alias" => @retired} end)

    stub(Sites, :actions_cache_location, fn
      "mac-ber1" -> {:macos, "ber1"}
      "linux-gra" -> {:linux, "gra"}
      _ -> nil
    end)

    stub(Storage, :available?, fn _target -> true end)
    stub(FeatureFlags, :cloud_simulators_enabled?, fn _account -> true end)
    %{account: AccountsFixtures.user_fixture(preload: [:account]).account}
  end

  defp host(url), do: URI.parse(url).host

  test "a host downloads a copy through the endpoint its guests reach", %{account: account} do
    # The server itself checks for the copy in-cluster.
    stub(Storage, :object_exists?, fn @key, %S3Target{bucket: "previews", config: config} ->
      assert config.host =~ "svc.cluster.local"
      true
    end)

    mac = RackStorage.download_url(@key, account, "mac-ber1", expires_in: 600)
    assert host(mac) == "s3-via-ber1.example.com"
    assert URI.parse(mac).path == "/previews/#{@key}"

    refute_enqueued(worker: WarmRackWorker)
  end

  test "an Android emulator's host downloads from the account's storage", %{account: account} do
    stub(Storage, :object_exists?, fn _key, _target -> true end)

    refute host(RackStorage.download_url(@key, account, "linux-gra", expires_in: 600)) =~ "example.com"
    refute_enqueued(worker: WarmRackWorker)
  end

  test "a miss downloads from the account's storage and queues the copy", %{account: account} do
    stub(Storage, :object_exists?, fn _key, _target -> false end)

    url = RackStorage.download_url(@key, account, "mac-ber1", expires_in: 600)

    refute host(url) =~ "example.com"
    assert_enqueued(worker: WarmRackWorker, args: %{store: "larch", key: @key, account_id: account.id})
  end

  test "an unreachable store, a host without one and an account's own storage skip the copy", %{account: account} do
    reject(&Storage.object_exists?/2)

    refute host(RackStorage.download_url(@key, account, "elsewhere", expires_in: 600)) =~ "example.com"

    stub(Storage, :available?, fn _target -> false end)
    refute host(RackStorage.download_url(@key, account, "mac-ber1", expires_in: 600)) =~ "example.com"

    own = %{
      account
      | s3_bucket_name: "own",
        s3_access_key_id: "id",
        s3_secret_access_key: "secret",
        s3_endpoint: "https://own-s3.test",
        s3_region: "auto"
    }

    stub(Storage, :available?, fn _target -> true end)
    assert host(RackStorage.download_url(@key, own, "mac-ber1", expires_in: 600)) =~ "own-s3.test"
    RackStorage.warm_upload(@key, %AppBuild{type: :app_bundle, supported_platforms: [:ios_simulator]}, own)
    refute_enqueued(worker: WarmRackWorker)
  end

  test "only a simulator app is copied on upload, to the stores rack Macs reach", %{account: account} do
    ios = %AppBuild{type: :app_bundle, supported_platforms: [:ios_simulator]}
    RackStorage.warm_upload("ios.zip", ios, account)
    RackStorage.warm_upload("android.apk", %AppBuild{type: :apk, supported_platforms: [:android]}, account)
    RackStorage.warm_upload("device.zip", %AppBuild{type: :app_bundle, supported_platforms: [:macos]}, account)
    RackStorage.warm_upload("device.ipa", %AppBuild{type: :ipa, supported_platforms: [:ios]}, account)

    queued = [worker: WarmRackWorker] |> all_enqueued() |> Enum.map(&{&1.args["store"], &1.args["key"]}) |> Enum.sort()
    assert queued == [{"larch", "ios.zip"}]

    stub(FeatureFlags, :cloud_simulators_enabled?, fn _account -> false end)
    RackStorage.warm_upload("later.zip", ios, account)
    refute_enqueued(worker: WarmRackWorker, args: %{key: "later.zip"})
  end

  test "the copy uploads the build in multipart-sized parts, once", %{account: account} do
    chunk = :binary.copy("a", 1024 * 1024)
    test_pid = self()
    stub(Storage, :object_exists?, fn @key, %S3Target{} -> false end)
    stub(Storage, :object_missing?, fn @key, _account -> false end)
    stub(Storage, :stream_object, fn @key, %{id: id} when id == account.id -> Stream.duplicate(chunk, 18) end)

    expect(Storage, :upload, fn parts, @key, %S3Target{bucket: "previews"} ->
      send(test_pid, {:parts, Enum.map(parts, &byte_size/1)})
      {:ok, %{}}
    end)

    args = %{store: "larch", key: @key, account_id: account.id}
    assert :ok = perform_job(WarmRackWorker, args)
    assert_received {:parts, [16_777_216, 2_097_152]}

    stub(Storage, :object_exists?, fn @key, %S3Target{} -> true end)
    assert :ok = perform_job(WarmRackWorker, args)
  end
end
