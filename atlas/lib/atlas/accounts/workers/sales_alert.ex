defmodule Atlas.Accounts.Workers.SalesAlert do
  @moduledoc "Delivers an opaque sales attention signal to the operator's Amp thread."

  use Oban.Worker,
    queue: :default,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:alert_id]]

  defmodule Config do
    @moduledoc false

    def url, do: System.get_env("ATLAS_SALES_WEBHOOK_URL")
    def secret, do: System.get_env("ATLAS_SALES_WEBHOOK_SECRET")
  end

  def enqueue(account_id, alert_id) do
    if destination() do
      %{account_id: Ecto.UUID.cast!(account_id), alert_id: Ecto.UUID.cast!(alert_id)}
      |> new()
      |> Oban.insert!()
    end

    :ok
  end

  @impl true
  def perform(%Oban.Job{args: %{"account_id" => account_id, "alert_id" => alert_id}}) do
    with {url, secret} <- destination(),
         {:ok, account_id} <- Ecto.UUID.cast(account_id),
         {:ok, alert_id} <- Ecto.UUID.cast(alert_id) do
      body = Jason.encode!(%{account_id: account_id, alert_id: alert_id})
      timestamp = System.system_time(:second)
      mac = :crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{body}")

      post(url, body, [
        {"content-type", "application/json"},
        {"idempotency-key", alert_id},
        {"atlas-signature", "t=#{timestamp},v1=#{Base.encode16(mac, case: :lower)}"}
      ])
    else
      nil -> {:cancel, :delivery_disabled}
      :error -> {:cancel, :invalid_ids}
    end
  end

  defp destination do
    with url when is_binary(url) <- Config.url(),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}} when host not in [nil, ""] <-
           URI.new(url),
         secret when is_binary(secret) and byte_size(secret) >= 32 <- Config.secret() do
      {url, secret}
    else
      _ -> nil
    end
  end

  # The URL is a credential. Never put request exceptions or responses into Oban's error history.
  defp post(url, body, headers) do
    case Req.post(url,
           body: body,
           headers: headers,
           redirect: false,
           retry: false,
           decode_body: false,
           receive_timeout: 10_000
         ) do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      {:error, _} -> {:error, :delivery_failed}
    end
  rescue
    _ -> {:error, :delivery_failed}
  end
end
