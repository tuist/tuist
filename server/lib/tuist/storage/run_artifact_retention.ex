defmodule Tuist.Storage.RunArtifactRetention do
  @moduledoc false

  alias Tuist.Environment
  alias Tuist.Storage.BucketArtifactRetention

  @orphaned_account_plan :air

  def delete_expired(opts \\ []) do
    target()
    |> Map.merge(%{
      orphaned_account_plan: @orphaned_account_plan,
      retention_days: Keyword.get(opts, :retention_days),
      retention_artifact_type: :run_session
    })
    |> BucketArtifactRetention.delete_expired(opts)
  end

  @doc """
  Deletes a page of the run artifacts under an account handle that were last
  written before `cutoff`, whatever plan the handle's current account has.
  """
  def delete_written_before(account_handle, %DateTime{} = cutoff, opts \\ []) do
    target()
    |> Map.merge(%{prefix: account_handle <> "/", cutoff: cutoff})
    |> BucketArtifactRetention.delete_expired(opts)
  end

  defp target do
    storage_provider = Environment.object_storage_provider()

    %{
      bucket_name: bucket_name(storage_provider),
      object_matches?: &run_artifact?/1,
      storage_provider: storage_provider
    }
  end

  defp bucket_name(:azure_blob), do: Environment.azure_blob_container_name()
  defp bucket_name(:s3), do: Environment.s3_bucket_name()

  # Runs are keyed by a command event, test run, or legacy integer id
  # depending on the uploader, so the key shape is all they share.
  defp run_artifact?(object) do
    match?([_account_handle, _project_handle, "runs", _run_id, _object_name], String.split(object.key, "/", parts: 5))
  end
end
