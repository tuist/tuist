defmodule Tuist.Images.CleanupBuildWorker do
  @moduledoc """
  Deletes conversion artifacts after seven days, including failed/orphan uploads.
  Enqueued before any upload URL is issued. The encrypted storage actor survives
  account deletion. This conversion tier is temporary, not published images.
  """
  use Oban.Worker, queue: :default, max_attempts: 20

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Images.Builds
  alias Tuist.Images.Image
  alias Tuist.Repo
  alias Tuist.Storage

  @salt "account-image-build-cleanup"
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
         :ok <- Storage.delete_object(Builds.object_key(account_id, id, build_id), struct(Account, actor)) do
      Repo.update_all(from(i in Image, where: i.id == ^id and i.build_id == ^build_id and i.state == "converted"),
        set: [state: "expired", artifact: nil, updated_at: DateTime.utc_now(:second)]
      )

      :ok
    else
      _ -> {:snooze, 300}
    end
  rescue
    _ -> {:snooze, 300}
  end
end
