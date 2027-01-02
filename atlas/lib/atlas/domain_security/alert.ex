defmodule Atlas.DomainSecurity.Alert do
  use Oban.Worker, queue: :default, max_attempts: 10, unique: [period: :infinity, keys: [:event_id]]

  alias Atlas.AmpWebhook

  def url, do: System.get_env("ATLAS_DOMAIN_SECURITY_WEBHOOK_URL")
  def secret, do: System.get_env("ATLAS_DOMAIN_SECURITY_WEBHOOK_SECRET")

  # Most urgent first.
  @kinds ~w(threat check_failed expiry dns_changed recovered)

  @doc "Sends one alert per check, for its most urgent event. The observation keeps them all."
  def enqueue(domain_id, events) when map_size(events) > 0 do
    if AmpWebhook.destination(__MODULE__) do
      {event_id, kind} = Enum.min_by(events, fn {_, kind} -> Enum.find_index(@kinds, &(&1 == kind)) end)
      %{domain_id: domain_id, event_id: event_id, kind: kind} |> new() |> Oban.insert!()
    end
  end

  def enqueue(_domain_id, _events), do: nil

  @impl true
  def perform(%Oban.Job{args: %{"domain_id" => domain, "event_id" => event, "kind" => kind}}) do
    with {url, secret} <- AmpWebhook.destination(__MODULE__),
         {:ok, id} <- Atlas.UUIDv7.cast(domain),
         {:ok, key} <- Atlas.UUIDv7.cast(event),
         true <- kind in @kinds do
      AmpWebhook.deliver(url, secret, key, %{domain_id: id, event_id: key, kind: kind})
    else
      nil -> {:cancel, :delivery_disabled}
      _ -> {:cancel, :invalid_event}
    end
  end
end
