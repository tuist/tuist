defmodule Atlas.DomainSecurity do
  @moduledoc "Admin-managed domain inventory, observations and change notifications."
  import Ecto.Query

  alias Atlas.Audit
  alias Atlas.DomainSecurity.Alert
  alias Atlas.DomainSecurity.Monitor
  alias Atlas.DomainSecurity.Observation
  alias Atlas.DomainSecurity.Scan
  alias Atlas.DomainSecurity.Watch
  alias Atlas.Repo
  alias Atlas.UUIDv7

  def list, do: Repo.all(from m in Monitor, order_by: [desc: m.enabled, asc: m.name])

  def get(id) do
    case UUIDv7.cast(id) do
      {:ok, id} -> Repo.get(Monitor, id)
      :error -> nil
    end
  end

  def history(id, page) do
    query = from o in Observation, where: o.domain_id == ^id, order_by: [desc: o.inserted_at, desc: o.id]
    Flop.run(query, %Flop{page: page, page_size: 10})
  end

  def change(monitor, attrs), do: Monitor.changeset(monitor, normalize_name(attrs))

  @doc "Adds a monitor. Unlike `save/1`, a name that is already monitored is an error."
  def create(attrs), do: Repo.transact(fn -> write(%Monitor{}, attrs) end)

  @doc "Creates or updates the monitor with the given name."
  def save(%{"name" => name} = attrs) when is_binary(name) do
    %{"name" => name} = normalize_name(attrs)

    Repo.transact(fn ->
      monitor = Repo.one(from m in Monitor, where: m.name == ^name, lock: "FOR UPDATE") || %Monitor{}
      write(monitor, attrs)
    end)
  end

  def save(_), do: {:error, :invalid_name}

  defp write(monitor, attrs) do
    changeset = change(monitor, attrs)

    with {:ok, saved} <- Repo.insert_or_update(changeset) do
      if saved.enabled, do: Scan.enqueue(saved.id)
      audit(saved, "saved", %{fields: Map.keys(changeset.changes)})
      {:ok, saved}
    end
  end

  defp normalize_name(%{"name" => name} = attrs) when is_binary(name),
    do: %{attrs | "name" => name |> String.trim() |> String.downcase(:ascii)}

  defp normalize_name(attrs), do: attrs

  def watch_brand(brand) when is_binary(brand) do
    names = Watch.candidates(String.downcase(String.trim(brand), :ascii))

    Repo.transact(fn ->
      now = DateTime.utc_now()
      rows = Enum.map(names, &%{id: UUIDv7.generate(), name: &1, profile: "watch", inserted_at: now, updated_at: now})
      {_, added} = Repo.insert_all(Monitor, rows, on_conflict: :nothing, conflict_target: :name, returning: true)

      for monitor <- added do
        Scan.enqueue(monitor.id)
        audit(monitor, "watch_added", %{})
      end

      if names == [], do: {:error, :invalid_brand}, else: {:ok, Enum.map(added, & &1.name)}
    end)
  end

  def rescan(id) do
    case get(id) do
      %Monitor{enabled: true} = monitor ->
        Scan.enqueue(monitor.id)
        audit(monitor, "scan_requested", %{})
        :ok

      _ ->
        {:error, :inactive}
    end
  end

  # The network requests run outside the transaction. Discard stale results if
  # another scan or an edit won the race while we waited for the network.
  def record(monitor, snapshot) do
    Repo.transact(fn ->
      current = Repo.one!(from m in Monitor, where: m.id == ^monitor.id, lock: "FOR UPDATE")

      if current.enabled and current.updated_at == monitor.updated_at do
        result = Map.delete(snapshot, "evidence")
        events = events(current.result, result)
        Repo.insert!(%Observation{domain_id: monitor.id, snapshot: snapshot, events: events})
        current |> Ecto.Changeset.change(result: result, checked_at: DateTime.utc_now()) |> Repo.update!()
        Alert.enqueue(monitor.id, events)
        audit(monitor, "checked", %{events: Map.values(events)}, interface: "worker")
        {:ok, events}
      else
        {:ok, :stale}
      end
    end)
  end

  defp events(old, new) do
    changes = %{
      "threat" => new["signals"] -- Map.get(old, "signals", []) != [],
      "expiry" => new["expiry_band"] != nil and new["expiry_band"] != old["expiry_band"],
      "dns_changed" => old["dns"] != nil and new["dns"] != nil and old["dns"] != new["dns"],
      "check_failed" => new["failures"] -- Map.get(old, "failures", []) != [],
      "recovered" => active?(old) and not active?(new)
    }

    for {kind, true} <- changes, into: %{}, do: {UUIDv7.generate(), kind}
  end

  defp active?(result),
    do: result["signals"] not in [nil, []] or result["failures"] not in [nil, []] or result["expiry_band"] != nil

  defp audit(monitor, action, meta, opts \\ []) do
    Audit.record(
      "domain_security.#{action}",
      %{
        target_type: "domain_monitor",
        target_id: monitor.id,
        target_label: monitor.name,
        metadata: Map.put(meta, :path, "/admin/domain-security/#{monitor.id}")
      },
      opts
    )
  end
end
