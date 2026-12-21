defmodule Tuist.Sandboxes.SimulatorArtifacts do
  @moduledoc """
  Screenshots and screen recordings of cloud simulators, kept after the
  simulator is gone so its dashboard page (`TuistWeb.SimulatorLive`) can list,
  play and download them, as Revyl's and Expo's session histories do.

  Each artifact is one object in the account's storage under
  `object_prefix/1` and one `simulator_artifacts` row, which names the
  simulator by id only: the simulator's own row is deleted with it. Both are
  deleted `retention_days/0` after capture (`delete_expired/0`, daily) and
  with the account. Download URLs are signed per request and expire after
  `url_ttl_seconds/0`.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.SimulatorArtifact
  alias Tuist.Storage

  require Logger

  @retention_days 30
  @url_ttl_seconds 60 * 60
  @delete_batch 500

  def retention_days, do: @retention_days
  def url_ttl_seconds, do: @url_ttl_seconds

  def object_prefix(account_id), do: "simulator-artifacts/#{account_id}/"

  def key(%SimulatorArtifact{} = artifact),
    do: object_prefix(artifact.account_id) <> "#{artifact.simulator_id}/#{artifact.id}.#{extension(artifact.kind)}"

  defp extension(:screenshot), do: "jpg"
  defp extension(:recording), do: "mp4"

  @doc "When `artifact` is deleted."
  def expires_at(%SimulatorArtifact{inserted_at: inserted_at}), do: DateTime.add(inserted_at, @retention_days, :day)

  @doc """
  Keeps a screenshot `shot` (`Devices.screenshot/2`'s map, base64 `data`) of
  `simulator`. Returns the artifact.
  """
  def put_screenshot(%Simulator{} = simulator, %{data: data, mime_type: mime_type} = shot) do
    bytes = Base.decode64!(data)
    artifact = new(simulator, :screenshot, mime_type, byte_size(bytes), shot[:width], shot[:height])
    account = Repo.get!(Account, simulator.account_id)

    with :ok <- Storage.put_object(key(artifact), bytes, account) do
      {:ok, Repo.insert!(artifact)}
    end
  end

  @doc """
  A recording of `simulator` to be uploaded: the artifact (not inserted yet)
  and the URL its Mac PUTs the MP4 to. `record_uploaded/2` keeps it.
  """
  def prepare_recording(%Simulator{} = simulator) do
    artifact = new(simulator, :recording, "video/mp4", 0, nil, nil)
    account = Repo.get!(Account, simulator.account_id)
    {artifact, Storage.generate_upload_url(key(artifact), account, expires_in: 10 * 60)}
  end

  def record_uploaded(%SimulatorArtifact{} = artifact, size_bytes),
    do: {:ok, Repo.insert!(%{artifact | size_bytes: size_bytes})}

  defp new(simulator, kind, content_type, size, width, height) do
    %SimulatorArtifact{
      id: Ecto.UUID.generate(),
      account_id: simulator.account_id,
      simulator_id: simulator.id,
      platform: simulator.platform,
      device_type: simulator.device_type,
      kind: kind,
      content_type: content_type,
      size_bytes: size,
      width: width,
      height: height,
      inserted_at: DateTime.utc_now(:second)
    }
  end

  @doc """
  The artifacts of the simulator `simulator_id` of `account`, newest first.
  `limit:` caps how many, and `before:` (an artifact of the list) continues
  after it, so a page keeps its place while new captures arrive.
  """
  def list(%Account{} = account, simulator_id, opts \\ []) do
    case of_simulator(account, simulator_id) do
      nil ->
        []

      query ->
        query
        |> order_by([a], desc: a.inserted_at, desc: a.id)
        |> after_artifact(opts[:before])
        |> then(&if(opts[:limit], do: limit(&1, ^opts[:limit]), else: &1))
        |> Repo.all()
    end
  end

  @doc "How many artifacts the simulator `simulator_id` of `account` has kept."
  def count(%Account{} = account, simulator_id) do
    case of_simulator(account, simulator_id) do
      nil -> 0
      query -> Repo.aggregate(query, :count)
    end
  end

  defp of_simulator(%Account{id: account_id}, simulator_id) do
    case Ecto.UUID.cast(simulator_id) do
      {:ok, id} -> from(a in SimulatorArtifact, where: a.account_id == ^account_id and a.simulator_id == ^id)
      :error -> nil
    end
  end

  defp after_artifact(query, nil), do: query

  defp after_artifact(query, %SimulatorArtifact{inserted_at: at, id: id}),
    do: where(query, [a], a.inserted_at < ^at or (a.inserted_at == ^at and a.id < ^id))

  def get(%Account{id: account_id}, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %SimulatorArtifact{} = artifact <- Repo.get_by(SimulatorArtifact, id: uuid, account_id: account_id) do
      {:ok, artifact}
    else
      _ -> {:error, :artifact_not_found}
    end
  end

  @doc """
  A URL to read `artifact` from until `url_ttl_seconds/0` from now; with
  `download: true` the browser saves it under a readable file name.
  """
  def url(%SimulatorArtifact{} = artifact, %Account{} = account, opts \\ []) do
    opts =
      if opts[:download],
        do: [expires_in: @url_ttl_seconds, content_disposition: ~s(attachment; filename="#{file_name(artifact)}")],
        else: [expires_in: @url_ttl_seconds]

    Storage.generate_download_url(key(artifact), account, opts)
  end

  def file_name(%SimulatorArtifact{} = artifact) do
    device = artifact.device_type |> String.replace(~r/[^A-Za-z0-9._-]+/, "-") |> String.trim("-")
    stamp = Calendar.strftime(artifact.inserted_at, "%Y%m%d-%H%M%S")
    "#{device}-#{artifact.kind}-#{stamp}.#{extension(artifact.kind)}"
  end

  @doc """
  Deletes artifacts older than `retention_days/0`, objects first, so a
  storage failure keeps the row for the next run. Daily
  (`Tuist.Sandboxes.Workers.SimulatorArtifactsRetentionWorker`).
  """
  def delete_expired(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -@retention_days, :day)

    expired =
      Repo.all(
        from(a in SimulatorArtifact, where: a.inserted_at < ^cutoff, order_by: a.inserted_at, limit: @delete_batch)
      )

    deleted =
      expired
      |> Enum.group_by(& &1.account_id)
      |> Enum.map(fn {account_id, artifacts} ->
        account = Repo.get(Account, account_id)

        case account && Storage.delete_objects(Enum.map(artifacts, &key/1), account) do
          {:error, reason} ->
            Logger.warning("sandboxes: simulator artifacts not deleted", account_id: account_id, reason: inspect(reason))
            0

          _ ->
            ids = Enum.map(artifacts, & &1.id)
            {count, _} = Repo.delete_all(from(a in SimulatorArtifact, where: a.id in ^ids))
            count
        end
      end)
      |> Enum.sum()

    # A full batch leaves more; a pass that deleted nothing (storage down)
    # leaves the rest to tomorrow.
    if length(expired) == @delete_batch and deleted > 0, do: delete_expired(now), else: :ok
  end

  @doc "Deletes every artifact object of the account, on its deletion (the rows cascade)."
  def purge_account(%Account{} = account), do: Storage.delete_all_objects(object_prefix(account.id), account)
end
