defmodule Tuist.Sandboxes.Uploads do
  @moduledoc """
  One-off files a client hands to one of its sandboxes through the account's
  object storage, such as the bundle of `tuist sandbox sync`. A command's
  stdin moves a few MB/s at most, because every write is one exec in the
  guest; a presigned URL lets the client upload at its own bandwidth and the
  guest download at the node's.

  The client PUTs the file to the upload URL and has a command in the sandbox
  GET the download URL. Both URLs expire after an hour, and the object is
  deleted a few minutes after that, whether or not it was used.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.DeleteUploadWorker
  alias Tuist.Storage

  @url_ttl_seconds 60 * 60
  @delete_after_seconds @url_ttl_seconds + 5 * 60

  def object_prefix(account_id), do: "sandbox-uploads/#{account_id}/"

  @doc """
  Creates an upload for `sandbox`. `expires_in` shortens the URLs' lifetime
  below the default hour; the object is deleted on the same schedule.
  `content_disposition` makes the download URL save the file, such as
  `attachment; filename="capture.har"`, instead of a browser showing it.
  """
  def create(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, opts \\ []) do
    id = Ecto.UUID.generate()
    key = new_key(account, sandbox, id)
    ttl = opts |> Keyword.get(:expires_in, @url_ttl_seconds) |> min(@url_ttl_seconds)

    %{
      # Names the upload to `download_url/3`, so an API can take it instead of a URL.
      id: id,
      upload_url: Storage.generate_upload_url(key, account, expires_in: ttl),
      download_url:
        Storage.generate_download_url(key, account, [expires_in: ttl] ++ Keyword.take(opts, [:content_disposition])),
      # Whole seconds, like the API's other timestamps: the CLI's generated client rejects fractional ones.
      expires_at: DateTime.add(DateTime.utc_now(:second), ttl)
    }
  end

  @doc """
  The download URL of the upload `id` that `create/2` made for `sandbox`,
  whether or not it was uploaded yet. Expires sooner than the object.
  """
  def download_url(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, Storage.generate_download_url(key(account, sandbox, id), account, expires_in: 10 * 60)}
      :error -> {:error, :upload_not_found}
    end
  end

  @doc """
  Puts the server's file at `path` into the upload `id` that `create/2` made
  for `sandbox`.
  """
  def put_file(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, id, path) do
    case Storage.upload_file(path, key(account, sandbox, id), account) do
      {:ok, _} -> :ok
      _ -> {:error, :upload_failed}
    end
  end

  @doc "Streams the content of the upload `id` that `create/2` made for `sandbox`."
  def stream(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, id),
    do: Storage.stream_object(key(account, sandbox, id), account)

  @doc "Deletes the upload `id` now instead of when its deletion is due."
  def delete(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, id),
    do: Storage.delete_object(key(account, sandbox, id), account)

  @doc """
  Uploads the server's file at `path` for `sandbox`, as a client upload
  would, and returns the URL a command in the sandbox downloads it from.
  The object is deleted on the same schedule.
  """
  def stage_file(%Account{id: account_id} = account, %Sandbox{account_id: account_id} = sandbox, path) do
    key = new_key(account, sandbox, Ecto.UUID.generate())

    case Storage.upload_file(path, key, account) do
      {:ok, _} -> {:ok, Storage.generate_download_url(key, account, expires_in: @url_ttl_seconds)}
      _ -> {:error, :upload_failed}
    end
  end

  # The deletion is scheduled before anything is written, so an object is
  # never left behind by a caller that dies mid-upload.
  defp new_key(%Account{id: account_id} = account, sandbox, id) do
    key = key(account, sandbox, id)

    {:ok, _job} =
      %{account_id: account_id, key: key}
      |> DeleteUploadWorker.new(schedule_in: @delete_after_seconds)
      |> Oban.insert()

    key
  end

  defp key(%Account{id: account_id}, sandbox, id), do: object_prefix(account_id) <> "#{sandbox.id}/#{id}"
end
