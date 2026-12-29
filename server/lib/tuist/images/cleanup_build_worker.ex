defmodule Tuist.Images.CleanupBuildWorker do
  @moduledoc """
  Deletes conversion artifacts after seven days, including failed/orphan uploads.
  Enqueued before any upload URL is issued. The encrypted storage actor survives
  account deletion. This conversion tier is temporary, not published images,
  except that a converted image an agent environment selects keeps its artifact
  until no environment does: the job checks again daily (`Images.expire_unless_selected/2`).
  """
  use Oban.Worker, queue: :default, max_attempts: 20

  alias Tuist.Accounts.Account
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias Tuist.Storage

  @salt "account-image-build-cleanup"
  @selected_recheck_seconds 86_400
  @storage_fields [:id, :s3_bucket_name, :s3_access_key_id, :s3_secret_access_key, :s3_region, :s3_endpoint]

  def for_build(account, image) do
    storage = Phoenix.Token.encrypt(Tuist.Web.endpoint(), @salt, Map.take(account, @storage_fields))

    new(%{account_id: account.id, image_id: image.id, build_id: image.build_id, storage: storage},
      schedule_in: 7 * 86_400
    )
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"account_id" => account_id, "image_id" => id, "build_id" => build_id, "storage" => storage}
      }) do
    with {:ok, %{id: ^account_id} = actor} <-
           Phoenix.Token.decrypt(Tuist.Web.endpoint(), @salt, storage, max_age: :infinity),
         :ok <- Builds.cleanup_runtime(build_id),
         # Expired first, so no create installs the template while its object
         # goes; a failed delete retries on an already expired image.
         {:ok, :expired} <- Images.expire_unless_selected(id, build_id),
         :ok <- Storage.delete_object(Builds.object_key(account_id, id, build_id), struct(Account, actor)) do
      :ok
    else
      {:ok, :selected} -> {:snooze, @selected_recheck_seconds}
      _ -> {:snooze, 300}
    end
  rescue
    _ -> {:snooze, 300}
  end
end
