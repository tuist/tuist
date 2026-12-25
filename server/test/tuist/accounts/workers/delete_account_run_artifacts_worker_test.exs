defmodule Tuist.Accounts.Workers.DeleteAccountRunArtifactsWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use TuistTestSupport.Cases.StubCase, billing: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Workers.DeleteAccountRunArtifactsWorker
  alias Tuist.Environment
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @run_id "018fb6aa-c19d-7829-8ed3-934375dfba53"

  setup do
    stub(Storage, :delete_all_objects, fn _prefix, _actor -> :ok end)
    stub(Environment, :object_storage_provider, fn -> :s3 end)
    stub(Environment, :s3_bucket_name, fn -> "instance-bucket" end)
    {:ok, bucket} = Agent.start_link(fn -> %{} end)

    # Lists one object per page, so every cleanup of more than one has to continue.
    stub(Storage, :list_objects_from_bucket, fn "instance-bucket", opts ->
      keys =
        bucket
        |> Agent.get(&Map.keys/1)
        |> Enum.sort()
        |> Enum.filter(&(String.starts_with?(&1, opts[:prefix]) and &1 > (opts[:continuation_token] || "")))

      page = Enum.take(keys, 1)
      contents = Enum.map(page, &%{key: &1, last_modified: Agent.get(bucket, fn objects -> objects[&1] end)})
      truncated? = length(keys) > 1

      {:ok,
       %{
         body: %{
           contents: contents,
           is_truncated: to_string(truncated?),
           next_continuation_token: if(truncated?, do: List.last(page), else: "")
         }
       }}
    end)

    stub(Storage, :delete_objects_from_bucket, fn keys, "instance-bucket", _opts ->
      Agent.update(bucket, &Map.drop(&1, keys))
    end)

    %{bucket: bucket}
  end

  for kind <- [:user, :organization] do
    test "deleting a #{kind} account deletes the run artifacts under every handle it held", %{bucket: bucket} do
      account = account(unquote(kind), "Acme-#{unique()}")
      retired_handle = account.name
      {:ok, account} = Accounts.update_account(account, %{name: "Renamed-#{unique()}"})

      own_keys =
        for handle <- [account.name, String.downcase(account.name), retired_handle],
            name <- ["session.zip", "remote-actions/1/stderr.log"],
            do: "#{handle}/app/runs/#{@run_id}/#{name}"

      other_keys = [
        "#{account.name}bar/app/runs/#{@run_id}/session.zip",
        "#{account.name}-bar/app/runs/#{@run_id}/session.zip",
        "other/#{account.name}/runs/#{@run_id}/session.zip"
      ]

      store(bucket, own_keys ++ other_keys, minutes_ago(5))

      Accounts.delete_account!(account)
      run_cleanup()

      assert keys(bucket) == Enum.sort(other_keys)
    end
  end

  test "deleting the organization of an account its person keeps deletes its run artifacts", %{bucket: bucket} do
    account = account(:user, "acme-#{unique()}")
    assert account.organization_id
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    store(bucket, ["#{account.name}/app/runs/#{@run_id}/session.zip"], minutes_ago(5))

    Accounts.delete_organization!(organization)
    run_cleanup()

    assert {:ok, %{name: name}} = Accounts.get_account_by_id(account.id)
    assert name == account.name
    assert keys(bucket) == []
  end

  test "a deletion that rolls back cleans nothing" do
    account = account(:organization, "acme-#{unique()}")

    Repo.transaction(fn ->
      Accounts.delete_account!(account)
      assert_enqueued(worker: DeleteAccountRunArtifactsWorker, args: %{account_id: account.id})
      Repo.rollback(:abort)
    end)

    assert {:ok, _account} = Accounts.get_account_by_id(account.id)
    refute_enqueued(worker: DeleteAccountRunArtifactsWorker, args: %{account_id: account.id})
  end

  test "keeps what the handle's next owner uploads before the cleanup runs", %{bucket: bucket} do
    account = account(:organization, "acme-#{unique()}")
    old_key = "#{account.name}/app/runs/#{@run_id}/session.zip"
    new_key = "#{account.name}/app/runs/019e2c6c-d9ed-7391-8110-2f38ddd27d2c/session.zip"
    store(bucket, [old_key], minutes_ago(5))

    Accounts.delete_account!(account)
    next_owner = account(:organization, account.name)
    refute next_owner.id == account.id
    store(bucket, [new_key], DateTime.to_iso8601(DateTime.utc_now()))
    run_cleanup()

    assert keys(bucket) == [new_key]
  end

  test "a numeric handle keeps the objects of the account with that ID", %{bucket: bucket} do
    account = account(:organization, "#{unique()}")

    id_keyed = [
      "#{account.name}/42/artifacts/key/digest",
      "#{account.name}/42/shards/#{@run_id}/bundle.zip"
    ]

    store(bucket, ["#{account.name}/42/runs/#{@run_id}/session.zip" | id_keyed], minutes_ago(5))
    Accounts.delete_account!(account)
    run_cleanup()

    assert keys(bucket) == id_keyed
  end

  test "cleans the instance's bucket for an account that moved to its own storage", %{bucket: bucket} do
    account =
      :organization
      |> account("acme-#{unique()}")
      |> Account.s3_storage_changeset(%{
        s3_bucket_name: "customer-bucket",
        s3_access_key_id: "customer-access-key",
        s3_secret_access_key: "customer-secret-key"
      })
      |> Repo.update!()

    store(bucket, ["#{account.name}/app/runs/#{@run_id}/session.zip"], minutes_ago(5))
    Accounts.delete_account!(account)

    for job <- all_enqueued(worker: DeleteAccountRunArtifactsWorker) do
      refute JSON.encode!(job.args) =~ "customer-"
    end

    run_cleanup()
    assert keys(bucket) == []
  end

  test "starts over after a failed page without using up attempts", %{bucket: bucket} do
    account = account(:organization, "acme-#{unique()}")
    store(bucket, for(n <- 1..3, do: "#{account.name}/app/runs/#{n}/session.zip"), minutes_ago(5))
    Accounts.delete_account!(account)

    assert %{snoozed: 1} = Oban.drain_queue(queue: :account_run_artifacts)
    assert [%{args: %{"continuation_token" => _token}}] = all_enqueued(worker: DeleteAccountRunArtifactsWorker)

    expect(Storage, :list_objects_from_bucket, fn _bucket, _opts -> {:error, :invalid_token} end)

    log =
      capture_log(fn ->
        assert %{snoozed: 1, failure: 0} = Oban.drain_queue(queue: :account_run_artifacts, with_scheduled: true)
      end)

    assert log =~ "invalid_token"
    assert [%{state: "scheduled", args: args}] = all_enqueued(worker: DeleteAccountRunArtifactsWorker)
    refute args["continuation_token"]

    run_cleanup()
    assert keys(bucket) == []
  end

  defp account(:user, handle), do: AccountsFixtures.user_fixture(handle: handle).account

  defp account(:organization, handle),
    do: [name: handle] |> AccountsFixtures.organization_fixture() |> Accounts.get_account_from_organization()

  # Recursion runs the pages a snooze schedules.
  defp run_cleanup, do: Oban.drain_queue(queue: :account_run_artifacts, with_scheduled: true, with_recursion: true)

  defp unique, do: TuistTestSupport.Utilities.unique_integer(6)

  defp store(bucket, keys, last_modified),
    do: Agent.update(bucket, &Map.merge(&1, Map.new(keys, fn key -> {key, last_modified} end)))

  defp keys(bucket), do: bucket |> Agent.get(&Map.keys/1) |> Enum.sort()
  defp minutes_ago(minutes), do: DateTime.utc_now() |> DateTime.add(-minutes, :minute) |> DateTime.to_iso8601()
end
