defmodule Atlas.AmpWebhook do
  @moduledoc "Signed delivery of opaque alerts to private Amp threads."

  def destination(config) do
    with url when is_binary(url) <- config.url(),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}} when host not in [nil, ""] <-
           URI.new(url),
         secret when is_binary(secret) and byte_size(secret) >= 32 <- config.secret() do
      {url, secret}
    else
      _ -> nil
    end
  end

  # The URL is a credential. Never put request exceptions or responses into Oban's error history.
  def deliver(url, secret, id, payload) do
    body = Jason.encode!(payload)
    timestamp = System.system_time(:second)
    mac = :crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{body}")

    headers = [
      {"content-type", "application/json"},
      {"idempotency-key", id},
      {"atlas-signature", "t=#{timestamp},v1=#{Base.encode16(mac, case: :lower)}"}
    ]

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
