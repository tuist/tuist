defmodule Tuist.Images.RegistryCleanupWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.Images.Image
  alias Tuist.Images.Registry
  alias Tuist.Images.RegistryCleanupWorker
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @worker "Tuist.Images.RegistryCleanupWorker"
  @storage %{
    "image" => "registry:3",
    "root_directory" => "account-images",
    "region" => "auto",
    "endpoint" => "https://s3.example.test",
    "node_selector" => %{"pool" => "general"}
  }

  setup do
    stub(Environment, :account_image_registry_storage, fn -> @storage end)
    stub(Environment, :s3_bucket_name, fn -> "bucket" end)
    stub(ExAws.Config, :new, fn :s3 -> %{access_key_id: "key", secret_access_key: "secret"} end)
    stub(Registry, :configured?, fn -> true end)
    stub(Client, :list_pods, fn _, _ -> {:ok, []} end)
    account = AccountsFixtures.user_fixture().account
    {:ok, image} = Images.register(account, %{name: "tools", dockerfile: "FROM docker.io/library/ubuntu:24.04"})
    %{account: account, image: image}
  end

  defp cleanups, do: Repo.all(from j in Oban.Job, where: j.worker == @worker)

  defp gc(owner, condition \\ nil) do
    conditions = if condition, do: [%{"type" => condition, "status" => "True"}], else: []
    {:ok, %{"metadata" => %{"labels" => %{"tuist.dev/cleanup-job" => owner}}, "status" => %{"conditions" => conditions}}}
  end

  test "deleting an image erases its repository, then collects its layers", %{account: account, image: image} do
    assert :ok = Images.delete(account, image.id)
    assert [job] = cleanups()
    # Past every push token issued before the deletion.
    assert DateTime.diff(job.scheduled_at, DateTime.utc_now()) >= 49 * 60
    test = self()

    stub(Client, :get, fn _, _ -> {:error, :not_found} end)

    expect(Storage, :delete_all_objects, fn prefix, target ->
      send(test, {:erased, prefix, target.bucket})
      :ok
    end)

    stub(Client, :apply, fn manifest ->
      send(test, {:applied, manifest["kind"], manifest})
      {:ok, manifest}
    end)

    assert {:snooze, 15} = RegistryCleanupWorker.perform(job)
    prefix = "account-images/docker/registry/v2/repositories/accounts/#{account.id}/#{image.id}/"
    assert_received {:erased, ^prefix, "bucket"}
    assert_received {:applied, "Job", manifest}
    [container] = manifest["spec"]["template"]["spec"]["containers"]
    assert %{"name" => "REGISTRY_STORAGE_S3_ROOTDIRECTORY", "value" => "account-images"} in container["env"]
    refute inspect(manifest) =~ "secret_access_key"

    stub(Client, :get, fn _, _ -> gc(to_string(job.id)) end)
    assert {:snooze, 15} = RegistryCleanupWorker.perform(job)

    expect(Client, :delete, 2, fn _ -> :ok end)
    stub(Client, :get, fn _, _ -> gc(to_string(job.id), "Complete") end)
    assert :ok = RegistryCleanupWorker.perform(job)
  end

  test "deleting an account erases all of its repositories and no other account's", %{account: account} do
    # Deleting an account purges its other storage too.
    stub(Storage, :delete_all_objects, fn _, _ -> :ok end)
    other = AccountsFixtures.user_fixture().account
    Accounts.delete_account!(other)
    assert cleanups() == []

    Accounts.delete_account!(account)
    assert [job] = cleanups()
    stub(Client, :get, fn _, _ -> {:error, :not_found} end)
    stub(Client, :apply, fn manifest -> {:ok, manifest} end)

    expect(Storage, :delete_all_objects, fn prefix, _ ->
      assert prefix == "account-images/docker/registry/v2/repositories/accounts/#{account.id}/"
      :ok
    end)

    assert {:snooze, 15} = RegistryCleanupWorker.perform(job)
  end

  test "never collects while a build may push", %{account: account, image: image} do
    job = %Oban.Job{id: 1, args: %{"account_id" => account.id}}
    stub(Storage, :delete_all_objects, fn _, _ -> :ok end)
    reject(&Client.apply/1)
    stub(Client, :get, fn _, _ -> {:error, :not_found} end)

    image |> Ecto.Changeset.change(state: "building", build_id: Ecto.UUID.generate()) |> Repo.update!()
    assert {:snooze, 60} = RegistryCleanupWorker.perform(job)

    # Its Job exists, but the node stopped before marking it building.
    Image |> Repo.get!(image.id) |> Ecto.Changeset.change(state: "queued") |> Repo.update!()

    stub(Client, :get, fn path, _ ->
      if path =~ "tuist-image-sourcebuilds", do: {:ok, %{}}, else: {:error, :not_found}
    end)

    assert {:snooze, 60} = RegistryCleanupWorker.perform(job)

    # A deleted build's Pod is still terminating, or the cluster can't say.
    Repo.delete!(Repo.get!(Image, image.id))
    stub(Client, :list_pods, fn _, _ -> {:ok, [%{"status" => %{"phase" => "Running"}}]} end)
    assert {:snooze, 60} = RegistryCleanupWorker.perform(job)
    stub(Client, :list_pods, fn _, _ -> {:error, :timeout} end)
    assert {:snooze, 60} = RegistryCleanupWorker.perform(job)
  end

  test "holds pushes off while a collection runs, or when that is unknown" do
    for {answer, result} <- [
          {gc("1"), :busy},
          {{:error, :timeout}, :busy},
          {gc("1", "Complete"), :pushed},
          {{:error, :not_found}, :pushed}
        ] do
      stub(Client, :get, fn _, _ -> answer end)
      assert RegistryCleanupWorker.with_pushes_held_off(fn -> :pushed end) == result
    end
  end

  test "waits for another cleanup's collection and retries its own failed one", %{account: account, image: image} do
    assert :ok = Images.delete(account, image.id)
    [other] = cleanups()
    job = %Oban.Job{id: other.id + 1, args: %{"account_id" => account.id}}
    reject(&Storage.delete_all_objects/2)

    # Its owner has yet to see it end.
    stub(Client, :get, fn _, _ -> gc(to_string(other.id), "Complete") end)
    stub(Client, :delete, fn _ -> flunk("deleted another cleanup's Job") end)
    assert {:snooze, 15} = RegistryCleanupWorker.perform(job)

    test = self()

    stub(Client, :delete, fn path ->
      send(test, {:deleted, path})
      :ok
    end)

    Repo.delete!(other)
    assert {:snooze, 15} = RegistryCleanupWorker.perform(job)
    assert_received {:deleted, _}

    stub(Client, :get, fn _, _ -> gc(to_string(job.id), "Failed") end)
    assert {:error, :registry_garbage_collection_failed} = RegistryCleanupWorker.perform(job)
  end
end
