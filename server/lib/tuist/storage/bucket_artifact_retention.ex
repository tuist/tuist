defmodule Tuist.Storage.BucketArtifactRetention do
  @moduledoc false

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Storage
  alias Tuist.Storage.RetentionPolicy

  @default_page_size 1000
  @delete_receive_timeout 60_000
  @delete_task_timeout 65_000

  def delete_expired(target, opts \\ []) do
    bucket_name = Map.fetch!(target, :bucket_name)

    if is_nil(bucket_name) or bucket_name == "" do
      :ok
    else
      page_size = Keyword.get(opts, :page_size, @default_page_size)
      continuation_token = Keyword.get(opts, :continuation_token)
      prefix = Map.get(target, :prefix, "")
      storage_provider = Map.get(target, :storage_provider, :s3)

      list_opts =
        maybe_put_storage_provider(
          [prefix: prefix, max_keys: page_size, continuation_token: continuation_token],
          storage_provider
        )

      with {:ok, %{body: body}} <- Storage.list_objects_from_bucket(bucket_name, list_opts),
           {:ok, next} <- Storage.next_page(body, continuation_token) do
        keys =
          body.contents
          |> Enum.filter(target.object_matches?)
          |> expired_objects(target)
          |> Enum.map(& &1.key)

        delete_opts =
          maybe_put_storage_provider(
            [receive_timeout: @delete_receive_timeout, task_timeout: @delete_task_timeout],
            storage_provider
          )

        with :ok <- Storage.delete_objects_from_bucket(keys, bucket_name, delete_opts), do: {:ok, next}
      end
    end
  end

  defp maybe_put_storage_provider(opts, :s3), do: opts
  defp maybe_put_storage_provider(opts, storage_provider), do: Keyword.put(opts, :storage_provider, storage_provider)

  defp expired_objects(objects, %{cutoff: cutoff}) do
    Enum.filter(objects, &RetentionPolicy.written_before?(&1, cutoff))
  end

  defp expired_objects(objects, target) do
    plan_for_object = plan_resolver(objects, target)
    retention_artifact_type = Map.fetch!(target, :retention_artifact_type)
    retention_days = Map.get(target, :retention_days)
    orphaned_account_plan = Map.get(target, :orphaned_account_plan)

    Enum.filter(objects, fn object ->
      plan = plan_for_object.(object) || orphaned_account_plan

      plan != :skip and (not is_nil(plan) or not is_nil(retention_days)) and
        RetentionPolicy.written_before?(object, RetentionPolicy.cutoff(retention_artifact_type, plan, retention_days))
    end)
  end

  # Targets whose keys carry the account ID resolve plans by it; the rest use
  # the handle that leads the key.
  defp plan_resolver(objects, %{account_id: account_id} = target) do
    plans_by_account_id = managed_plans_by_account_id(objects, target, account_id)
    fn object -> Map.get(plans_by_account_id, account_id.(object)) end
  end

  defp plan_resolver(objects, target) do
    plans_by_account_handle = managed_plans_by_account_handle(objects, target)
    &plan_for_object(&1, plans_by_account_handle)
  end

  defp managed_plans_by_account_id(objects, target, account_id) do
    account_ids =
      objects
      |> Enum.map(account_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    accounts =
      Account
      |> where([account], account.id in ^account_ids)
      |> Repo.all()

    {skipped_accounts, managed_accounts} = split_custom_storage_accounts(accounts, target)

    managed_accounts
    |> RetentionPolicy.current_plans()
    |> Map.merge(Map.new(skipped_accounts, &{&1.id, :skip}))
  end

  defp managed_plans_by_account_handle(objects, target) do
    account_handles =
      objects
      |> Enum.map(&account_handle/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(fn account_handle -> [account_handle, normalize_account_handle(account_handle)] end)
      |> Enum.uniq()

    accounts =
      Account
      |> where([account], account.name in ^account_handles)
      |> Repo.all()

    {skipped_accounts, managed_accounts} = split_custom_storage_accounts(accounts, target)

    plans_by_account_id = RetentionPolicy.current_plans(managed_accounts)

    managed_plans =
      account_values_by_handle(managed_accounts, fn account -> Map.fetch!(plans_by_account_id, account.id) end)

    skipped_plans = account_values_by_handle(skipped_accounts, fn _account -> :skip end)

    Map.merge(managed_plans, skipped_plans)
  end

  defp split_custom_storage_accounts(accounts, target) do
    if Map.get(target, :skip_custom_storage_accounts?, false) do
      Enum.split_with(accounts, &Account.custom_s3_storage_configured?/1)
    else
      {[], accounts}
    end
  end

  defp account_values_by_handle(accounts, value) do
    exact_values = Map.new(accounts, fn account -> {account.name, value.(account)} end)
    normalized_values = Map.new(accounts, fn account -> {normalize_account_handle(account.name), value.(account)} end)

    Map.merge(normalized_values, exact_values)
  end

  defp plan_for_object(object, plans_by_account_handle) do
    account_handle = account_handle(object)

    Map.get(plans_by_account_handle, account_handle) ||
      Map.get(plans_by_account_handle, normalize_account_handle(account_handle))
  end

  defp account_handle(%{key: key}) do
    case String.split(key, "/", parts: 2) do
      [account_handle, _rest] -> account_handle
      _ -> nil
    end
  end

  defp normalize_account_handle(nil), do: nil
  defp normalize_account_handle(account_handle), do: String.downcase(account_handle)
end
