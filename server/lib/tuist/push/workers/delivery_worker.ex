defmodule Tuist.Push.Workers.DeliveryWorker do
  @moduledoc """
  Sends one notification to one registration, through APNs for iOS and macOS
  (on the topic of the registration's app) and FCM for Android. The token is read
  from the registration when the job runs, so a device that unregistered or was
  retired in the meantime is skipped. A token the provider no longer accepts
  retires the registration.
  """

  use Oban.Worker, queue: :push, max_attempts: 5

  alias Tuist.AppBuilds.Preview
  alias Tuist.Notifications
  alias Tuist.Notifications.Events.PreviewPublished
  alias Tuist.Push
  alias Tuist.Push.APNs
  alias Tuist.Push.FCM
  alias Tuist.Push.Installation
  alias Tuist.Repo

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"oauth_grant_id" => _, "registration_id" => id} = args}) do
    deliver(active_device(id, "luft", args, "oauth_grant_id"), args["payload"])
  end

  def perform(%Oban.Job{args: %{"registration_id" => id, "payload" => %{"preview_id" => preview_id} = payload} = args}) do
    with %Installation{} = device <- active_device(id, "tuist", args, "preview_grant_id"),
         %Preview{} = preview <- Preview |> Repo.get(preview_id) |> Repo.preload(project: :account),
         [{_, actions}] <- Notifications.recipients(PreviewPublished, preview.project, preview, device.user_id),
         true <- "push" in actions do
      deliver(device, payload)
    else
      _ -> :ok
    end
  end

  def perform(%Oban.Job{args: %{"registration_id" => registration_id, "payload" => payload}}) do
    deliver(Repo.get(Installation, registration_id), payload)
  end

  # Preview jobs queued before the grant was recorded still need a live sign-in.
  defp active_device(id, app, args, key) do
    with %Installation{app: ^app, retired_at: nil, oauth_grant_id: grant} = device <- Repo.get(Installation, id),
         true <- Map.get(args, key, grant) == grant,
         true <- Push.grant_active?(app, grant, device.user_id) do
      device
    else
      _ -> nil
    end
  end

  defp deliver(installation, payload) do
    case installation do
      %Installation{retired_at: nil, platform: platform, token: token} = installation
      when platform in ["ios", "macos"] and is_binary(token) ->
        installation.environment |> APNs.deliver(token, payload, Push.apns_topic(installation)) |> handle(installation)

      %Installation{retired_at: nil, platform: "android", token: token} = installation when is_binary(token) ->
        token |> FCM.deliver(payload) |> handle(installation)

      _ ->
        :ok
    end
  end

  defp handle(:ok, _installation), do: :ok

  defp handle({:error, :invalid_token}, installation) do
    Push.retire_rejected(installation)
    :ok
  end

  defp handle({:error, {:retry, reason}}, _installation), do: {:error, reason}

  defp handle({:error, {:rejected, reason}}, installation) do
    Logger.warning(
      "#{installation.platform} push rejected for #{installation.id} (#{installation.environment}): #{reason}"
    )

    {:cancel, reason}
  end
end
