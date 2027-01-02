defmodule Atlas.DomainSecurity.Scan do
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  alias Atlas.DomainSecurity
  alias Atlas.DomainSecurity.Health
  alias Atlas.DomainSecurity.Monitor
  alias Atlas.DomainSecurity.Watch

  def enqueue(id, delay \\ 0), do: %{domain_id: id} |> new(schedule_in: delay) |> Oban.insert!()

  @impl true
  def perform(%Oban.Job{args: %{"domain_id" => id}}) do
    case DomainSecurity.get(id) do
      %Monitor{enabled: true} = domain -> DomainSecurity.record(domain, collect(domain))
      _ -> :ok
    end
  end

  def perform(%Oban.Job{}) do
    for {domain, i} <- Enum.with_index(DomainSecurity.list()), domain.enabled, do: enqueue(domain.id, i * 10)
    :ok
  end

  defp collect(%{profile: "watch"} = domain) do
    snapshot = Watch.check(domain.name)
    cert = get_in(snapshot, ["evidence", "certificate", "id"])

    # An unknown result says nothing new about a third party, so it keeps the last
    # known signals and never counts as a failure. Otherwise one lookup timeout
    # would report the domain as recovered and then as a new threat.
    signals =
      Enum.flat_map(snapshot["checks"], fn
        {"Certificates", "logged"} -> ["certificate:#{cert}"]
        {check, status} when status in ["registered", "reachable"] -> [check]
        {check, "unknown"} -> Enum.filter(domain.result["signals"] || [], &signal_for?(&1, check))
        _ -> []
      end)

    unknown = for {check, "unknown"} <- snapshot["checks"], do: "#{check}: no reliable result"
    Map.merge(snapshot, %{"signals" => signals, "failures" => [], "alerts" => snapshot["alerts"] ++ unknown})
  end

  defp collect(domain) do
    snapshot = Health.check(domain.name, domain.profile, domain.selectors, domain.target)
    registry = Watch.registration(domain.name)
    expires = registry["expires"] || (domain.expires && Date.to_iso8601(domain.expires))

    # The registrar renews these on its own, so a near expiry date needs nobody.
    band = if domain.auto_renew != true, do: expiry_band(expires)
    renewal = %{true => "enabled", false => "disabled", nil => "unknown"}[domain.auto_renew]
    failures = snapshot["alerts"] ++ registration_failures(registry, expires, renewal)

    alerts = if band, do: ["Registration expires on #{expires}" | failures], else: failures

    dns =
      for {key, evidence} <- snapshot["evidence"], not String.starts_with?(key, "HTTPS"), into: %{} do
        if snapshot["checks"][key] == "unavailable",
          do: {key, get_in(domain.result, ["dns", key])},
          else: {key, evidence}
      end

    %{
      "checks" => Map.merge(snapshot["checks"], %{"Auto-renew (manual)" => renewal, "Expiry" => expires || "unknown"}),
      "signals" => [],
      "expiry_band" => band,
      "alerts" => alerts,
      "failures" => failures,
      "dns" => dns,
      "evidence" => Map.put(snapshot["evidence"], "registration", registry)
    }
  end

  defp signal_for?("certificate:" <> _, check), do: check == "Certificates"
  defp signal_for?(signal, check), do: signal == check

  defp expiry_band(nil), do: nil

  defp expiry_band(expires) do
    days = Date.diff(Date.from_iso8601!(expires), Date.utc_today())
    Enum.find([0, 7, 30, 60, 90], &(days <= &1))
  end

  defp registration_failures(registry, expires, renewal) do
    Enum.reject(
      [
        if(is_nil(expires), do: "Confirm the registration expiry date"),
        if(registry["status"] == "not found", do: "Registry returned no registration"),
        if(renewal != "enabled", do: "Auto-renewal: #{renewal}")
      ],
      &is_nil/1
    )
  end
end
