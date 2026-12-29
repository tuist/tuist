defmodule Tuist.Sandboxes.EgressLog do
  @moduledoc """
  What restricted Linux sandboxes looked up and connected to, with each
  verdict: `allowed`, `denied`, or `observed` (refused by the policy, but let
  through in observe mode). sandboxd records each lookup and connection of
  its guests, sums a busy guest's repeats by destination, and sends them
  every 15 seconds as an `egress_log` frame
  (`infra/sandboxd/AGENTS.md`, "Egress"); `ingest/2` stores it in
  `sandbox_egress_events`, kept 30 days. `traffic/2` reads it back summed by
  destination and `entries/3` as it was reported. Lookups
  count each question the guest asked; connections count each new one, at
  most 20 a second per verdict, so a flood of refused packets shows as a
  sample.
  """

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxEgressEvent

  require Logger

  @kinds ~w(dns connection)
  @verdicts ~w(allowed denied observed)
  # A node holds at most 20,000 records between two frames, 1,000 of them
  # one sandbox's.
  @max_records 20_000
  @default_window_hours 24
  @max_records_read 500
  # How much of the account's log must come before the moment a destination
  # is judged new. With less, every destination would look new.
  @new_history_days 7

  @doc """
  Stores an `egress_log` frame from `node_name`. Records of sandboxes the
  node does not hold are dropped: a node reports only its own guests.
  """
  def ingest(node_name, %{"sandboxes" => sandboxes} = frame) when is_binary(node_name) and is_list(sandboxes) do
    by_id =
      for %{"sandbox_id" => id, "records" => records} <- sandboxes,
          {:ok, id} <- [Ecto.UUID.cast(id)],
          is_list(records),
          into: %{},
          do: {id, records}

    accounts =
      if map_size(by_id) == 0,
        do: %{},
        else:
          from(s in Sandbox,
            where: s.id in ^Map.keys(by_id) and s.node_name == ^node_name,
            select: {s.id, s.account_id}
          )
          |> Repo.all()
          |> Map.new()

    now = DateTime.utc_now()

    for_result =
      for {id, records} <- by_id,
          account_id = accounts[id],
          not is_nil(account_id),
          record <- records,
          row = row(account_id, id, record, now),
          not is_nil(row) do
        row
      end

    rows = Enum.take(for_result, @max_records)

    SandboxEgressEvent.Buffer.insert_all(rows)

    log_dropped(node_name, frame, accounts)
    :ok
  end

  def ingest(_node_name, _frame), do: :ok

  # Nodes that predate a sandbox's own count send only the total.
  defp log_dropped(node_name, %{"sandboxes" => sandboxes} = frame, accounts) do
    for %{"sandbox_id" => id, "dropped" => dropped} when is_integer(dropped) and dropped > 0 <- sandboxes,
        account_id = accounts[id] do
      Logger.warning(
        "sandboxes: node #{node_name} dropped #{dropped} egress log records of sandbox #{id} of account #{account_id}"
      )
    end

    if is_integer(frame["dropped"]) and frame["dropped"] > 0 do
      Logger.warning("sandboxes: node #{node_name} dropped #{frame["dropped"]} egress log records")
    end
  end

  defp row(account_id, sandbox_id, %{"kind" => kind, "verdict" => verdict} = record, now)
       when kind in @kinds and verdict in @verdicts do
    with count when is_integer(count) and count > 0 <- record["count"],
         {:ok, first_seen} <- timestamp(record["first_seen_ms"]),
         {:ok, last_seen} <- timestamp(record["last_seen_ms"]) do
      %{
        account_id: account_id,
        sandbox_id: sandbox_id,
        kind: kind,
        host: text(record["host"], 253),
        addr: text(record["addr"], 15),
        port: if(is_integer(record["port"]) and record["port"] in 0..65_535, do: record["port"], else: 0),
        protocol: text(record["protocol"], 8),
        verdict: verdict,
        count: count,
        first_seen: first_seen,
        last_seen: last_seen,
        inserted_at: now
      }
    else
      _ -> nil
    end
  end

  defp row(_account_id, _sandbox_id, _record, _now), do: nil

  defp timestamp(ms) when is_integer(ms) and ms > 0 do
    # The schema's dumper wants microseconds; the column keeps milliseconds.
    case DateTime.from_unix(ms * 1000, :microsecond) do
      {:ok, at} -> {:ok, at}
      _ -> :error
    end
  end

  defp timestamp(_ms), do: :error

  defp text(value, max) when is_binary(value), do: String.slice(value, 0, max)
  defp text(_value, _max), do: ""

  @doc """
  The sandbox's traffic since `:since` (default the last 24 hours), summed
  by destination and verdict, refused first and then the busiest, at most
  500 destinations. Also returns `suggested_egress`: the sandbox's policy
  plus what observe mode let through, which enforcing would then allow,
  the busiest first as far as a policy has room (`Egress.max_entries/0`).

  Each record also has `account_first_seen`, when any sandbox of the account
  first reached its destination (`first_reached/2`), and `new`: whether that
  was at or after the sandbox's creation, so no sandbox in the account had
  reached it before. `new` is nil, and `new_destinations` empty, when the
  account's log (`history_since`) starts less than 7 days before the
  sandbox's creation.
  """
  def traffic(%Sandbox{} = sandbox, opts \\ []) do
    since = Keyword.get_lazy(opts, :since, fn -> DateTime.add(DateTime.utc_now(), -@default_window_hours, :hour) end)

    records =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^sandbox.account_id and e.sandbox_id == ^sandbox.id and e.last_seen >= ^since,
        group_by: [e.kind, e.host, e.addr, e.port, e.protocol, e.verdict],
        select: %{
          kind: e.kind,
          host: e.host,
          addr: e.addr,
          port: e.port,
          protocol: e.protocol,
          verdict: e.verdict,
          count: sum(e.count),
          first_seen: min(e.first_seen),
          last_seen: max(e.last_seen)
        },
        order_by: [
          asc: fragment("indexOf(['denied', 'observed', 'allowed'], ?)", e.verdict),
          desc: sum(e.count)
        ],
        limit: @max_records_read
      )
      |> ClickHouseRepo.all()
      |> Enum.map(&present/1)

    history_since = history_since(sandbox.account_id)
    records = mark_new(records, sandbox, history_since)

    %{
      since: since,
      records: records,
      suggested_egress: suggestion(sandbox.egress, records),
      history_since: history_since,
      new_destinations: for(%{new: true} = record <- records, uniq: true, do: record_destination(record))
    }
  end

  @doc """
  A page of the sandbox's traffic in `{start_at, end_at}` as its node reported
  it: a record per lookup or connection, or for a busy sandbox per
  destination and verdict, with its attempts as `count`. Records have `new` as in `traffic/2`.
  Returns `{records, has_next_page?}`. Options:

    * `:page`, from 1, and `:page_size`
    * `:sort_by`, `"requested_at"` (default) or `"destination"`, and
      `:sort_order`, `"desc"` (default) or `"asc"`
    * `:search`, part of a name or address
    * `:filters`, `{field, operator, value}` with `"outcome"` (a verdict) or
      `"type"` (`"dns"` or a connection's protocol), and `:==` or `:!=`
  """
  def entries(%Sandbox{} = sandbox, {start_at, end_at}, opts \\ []) do
    page = Keyword.get(opts, :page, 1)
    page_size = Keyword.get(opts, :page_size, 25)
    direction = if Keyword.get(opts, :sort_order) == "asc", do: :asc, else: :desc

    query =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^sandbox.account_id and e.sandbox_id == ^sandbox.id,
        where: e.last_seen >= ^start_at and e.last_seen <= ^end_at,
        select: map(e, [:kind, :host, :addr, :port, :protocol, :verdict, :count, :first_seen, :last_seen]),
        limit: ^(page_size + 1),
        offset: ^((page - 1) * page_size)
      )

    query =
      case Keyword.get(opts, :search, "") do
        "" ->
          query

        search ->
          where(
            query,
            [e],
            fragment(
              "positionCaseInsensitive(?, ?) > 0 OR positionCaseInsensitive(?, ?) > 0",
              e.host,
              ^search,
              e.addr,
              ^search
            )
          )
      end

    records =
      opts
      |> Keyword.get(:filters, [])
      |> Enum.reduce(query, &filter_entries/2)
      |> order_by(^entries_order(Keyword.get(opts, :sort_by), direction))
      |> ClickHouseRepo.all()

    page_records = records |> Enum.take(page_size) |> Enum.map(&present/1)
    history_since = if page_records != [], do: history_since(sandbox.account_id)
    {mark_new(page_records, sandbox, history_since), length(records) > page_size}
  end

  defp filter_entries({"outcome", :==, value}, query), do: where(query, [e], e.verdict == ^value)
  defp filter_entries({"outcome", :!=, value}, query), do: where(query, [e], e.verdict != ^value)
  defp filter_entries({"type", :==, "dns"}, query), do: where(query, [e], e.kind == "dns")
  defp filter_entries({"type", :!=, "dns"}, query), do: where(query, [e], e.kind != "dns")

  defp filter_entries({"type", :==, protocol}, query),
    do: where(query, [e], e.kind == "connection" and e.protocol == ^protocol)

  defp filter_entries({"type", :!=, protocol}, query),
    do: where(query, [e], e.kind != "connection" or e.protocol != ^protocol)

  # Ends in every column that tells records apart, so pages never overlap.
  defp entries_order(sort_by, direction) do
    destination = dynamic([e], fragment("if(? != '', ?, ?)", e.host, e.host, e.addr))

    first =
      case sort_by do
        "destination" -> [{direction, destination}, {:desc, dynamic([e], e.last_seen)}]
        _requested_at -> [{direction, dynamic([e], e.last_seen)}]
      end

    first ++ [asc: destination, asc: :kind, asc: :addr, asc: :port, asc: :protocol, asc: :verdict, asc: :first_seen]
  end

  defp mark_new(records, sandbox, history_since) do
    first_reached = first_reached(sandbox.account_id, records |> Enum.map(&record_destination/1) |> Enum.uniq())

    Enum.map(records, fn record ->
      # A record is in the log, so its destination was reached; the
      # fallback only covers a lookup that expired from the log.
      first_seen = get_in(first_reached, [record_destination(record), :at]) || record.first_seen

      Map.merge(record, %{
        account_first_seen: first_seen,
        new: new?(first_seen, sandbox.inserted_at, history_since)
      })
    end)
  end

  @doc """
  When the account's sandboxes first reached each of `destinations`, as far
  back as the log goes (30 days): `%{destination => %{at, sandbox_id}}`.
  Keys as in `account_traffic/2`; a destination the log doesn't hold is
  missing. A lookup counts as reaching a name even when the policy refused
  it, so a blocked attempt is a first reach too.
  """
  def first_reached(_account_id, []), do: %{}

  def first_reached(account_id, destinations) do
    # Names and bare addresses in two queries: ClickHouse uses
    # `proj_by_account_destination` for each, but not for their `or`.
    names =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^account_id and e.kind == "dns" and e.host in ^destinations,
        group_by: e.host,
        select: {e.host, min(e.first_seen), fragment("toString(argMin(?, ?))", e.sandbox_id, e.first_seen)}
      )

    addresses =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^account_id and e.host == "" and e.addr in ^destinations,
        group_by: e.addr,
        select: {e.addr, min(e.first_seen), fragment("toString(argMin(?, ?))", e.sandbox_id, e.first_seen)}
      )

    for query <- [addresses, names],
        {destination, at, sandbox_id} <- ClickHouseRepo.all(query),
        into: %{},
        do: {destination, %{at: to_utc(at), sandbox_id: sandbox_id}}
  end

  @doc "When the account's egress log starts, or nil without one."
  def history_since(account_id) do
    case ClickHouseRepo.one(
           from(e in SandboxEgressEvent,
             where: e.account_id == ^account_id,
             select: {count(), min(e.first_seen)}
           )
         ) do
      {0, _min} -> nil
      {_count, at} -> to_utc(at)
    end
  end

  # New when first reached at or after `reference`, judged only with a week of
  # the account's log before `reference`.
  defp new?(_first_seen, _reference, nil), do: nil

  defp new?(first_seen, reference, history_since) do
    if DateTime.after?(history_since, DateTime.add(reference, -@new_history_days, :day)),
      do: nil,
      else: not DateTime.before?(first_seen, reference)
  end

  defp record_destination(record), do: record.host || record.addr

  @doc """
  The account's sandbox traffic in `{start_at, end_at}`, one row per destination:
  `%{destination, attempts, outcomes, sandboxes, last_seen}`, where
  `outcomes` maps each verdict that happened (`"denied"`, `"observed"`,
  `"allowed"`) to its attempts. Busiest first, at most 1,500 rows. A
  destination is the name looked up, or the address for connections no
  lookup named; an attempt is a lookup of the name or a connection to the
  bare address, so a name isn't counted twice for its lookups and the
  connections that followed them.

  Each row also has `first_reached`, when any of the account's sandboxes
  first reached it (`first_reached/2`), and `new`: whether that was in the
  last 7 days with at least 7 days of the account's log before it.
  """
  def account_traffic(account_id, {start_at, end_at}) do
    rows = account_traffic_rows(account_id, {start_at, end_at})
    history_since = history_since(account_id)
    first_reached = first_reached(account_id, Enum.map(rows, & &1.destination))
    new_since = DateTime.add(DateTime.utc_now(), -@new_history_days, :day)

    Enum.map(rows, fn row ->
      first_seen = get_in(first_reached, [row.destination, :at]) || row.last_seen

      Map.merge(row, %{
        first_reached: first_seen,
        new: not DateTime.before?(first_seen, new_since) and new?(first_seen, first_seen, history_since) == true
      })
    end)
  end

  defp account_traffic_rows(account_id, {start_at, end_at}) do
    from(e in SandboxEgressEvent,
      where:
        e.account_id == ^account_id and e.last_seen >= ^start_at and e.last_seen <= ^end_at and
          (e.kind == "dns" or e.host == ""),
      group_by: fragment("destination"),
      select: %{
        destination: fragment("if(? != '', ?, ?) AS destination", e.host, e.host, e.addr),
        attempts: sum(e.count),
        denied: fragment("sumIf(?, ? = 'denied')", e.count, e.verdict),
        observed: fragment("sumIf(?, ? = 'observed')", e.count, e.verdict),
        allowed: fragment("sumIf(?, ? = 'allowed')", e.count, e.verdict),
        sandboxes: fragment("uniqExact(?)", e.sandbox_id),
        last_seen: max(e.last_seen)
      },
      order_by: [desc: sum(e.count)],
      limit: 1500
    )
    |> ClickHouseRepo.all()
    |> Enum.map(fn row ->
      outcomes =
        for verdict <- [:denied, :observed, :allowed],
            Map.fetch!(row, verdict) > 0,
            into: %{},
            do: {to_string(verdict), Map.fetch!(row, verdict)}

      row
      |> Map.drop([:denied, :observed, :allowed])
      |> Map.put(:outcomes, outcomes)
      |> Map.update!(:last_seen, &to_utc/1)
    end)
  end

  @doc """
  The account's attempts in `{start_at, end_at}` by outcome over time, for
  the Network charts: `%{dates, denied, observed, allowed}`, a value per
  hour for a period of up to 36 hours and per day otherwise. Attempts count
  as in `account_traffic/2`, at the time of the last one in each record;
  `destination:` keeps only that destination's.
  """
  def attempts_over_time(account_id, {start_at, end_at}, opts \\ []) do
    buckets = Analytics.buckets(start_at, end_at, Analytics.bucket_for_window(start_at, end_at))

    query =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^account_id and e.last_seen >= ^start_at and e.last_seen <= ^end_at,
        group_by: [fragment("hour"), e.verdict],
        select: %{hour: fragment("toStartOfHour(?) AS hour", e.last_seen), verdict: e.verdict, attempts: sum(e.count)}
      )

    query =
      case Keyword.get(opts, :destination) do
        nil -> where(query, [e], e.kind == "dns" or e.host == "")
        destination -> where(query, [e], ^destination_attempts(destination))
      end

    by_verdict =
      query
      |> ClickHouseRepo.all()
      |> Enum.reduce(%{}, fn row, acc ->
        case Analytics.bucket_index(buckets, to_utc(row.hour)) do
          nil -> acc
          index -> Map.update(acc, {row.verdict, index}, row.attempts, &(&1 + row.attempts))
        end
      end)

    values = fn verdict -> for index <- 0..(length(buckets) - 1)//1, do: Map.get(by_verdict, {verdict, index}, 0) end

    %{
      dates: Enum.map(buckets, & &1.date),
      denied: values.("denied"),
      observed: values.("observed"),
      allowed: values.("allowed")
    }
  end

  @doc """
  What the account's sandboxes did with `destination` in `{start_at, end_at}`:
  `sandboxes`, the attempts of each sandbox by verdict
  (`%{sandbox_id, verdict, attempts, last_seen}`), and `connections`, the
  new connections to each address and port by verdict, which a name shows
  for the addresses it resolved to. Each list is busiest first, at most 1,000.
  """
  def destination_detail(account_id, destination, {start_at, end_at}) do
    base =
      from(e in SandboxEgressEvent,
        where: e.account_id == ^account_id and e.last_seen >= ^start_at and e.last_seen <= ^end_at
      )

    sandboxes =
      from(e in base,
        where: ^destination_attempts(destination),
        group_by: [e.sandbox_id, e.verdict],
        select: %{sandbox_id: e.sandbox_id, verdict: e.verdict, attempts: sum(e.count), last_seen: max(e.last_seen)},
        order_by: [desc: sum(e.count)],
        limit: 1000
      )

    connections =
      from(e in base,
        where: e.kind == "connection" and (e.host == ^destination or (e.host == "" and e.addr == ^destination)),
        group_by: [e.addr, e.port, e.protocol, e.verdict],
        select: %{
          addr: e.addr,
          port: e.port,
          protocol: e.protocol,
          verdict: e.verdict,
          connections: sum(e.count),
          sandboxes: fragment("uniqExact(?)", e.sandbox_id),
          last_seen: max(e.last_seen)
        },
        order_by: [desc: sum(e.count)],
        limit: 1000
      )

    utc = fn rows -> Enum.map(rows, &Map.update!(&1, :last_seen, fn at -> to_utc(at) end)) end
    %{sandboxes: utc.(ClickHouseRepo.all(sandboxes)), connections: utc.(ClickHouseRepo.all(connections))}
  end

  defp present(record) do
    record
    |> Map.update!(:first_seen, &to_utc/1)
    |> Map.update!(:last_seen, &to_utc/1)
    |> Map.update!(:host, &blank_to_nil/1)
    |> Map.update!(:addr, &blank_to_nil/1)
    |> Map.update!(:protocol, &blank_to_nil/1)
    |> Map.update!(:port, &if(&1 == 0, do: nil, else: &1))
  end

  # An attempt at `destination`: a lookup of the name, or a connection to the
  # bare address no lookup named.
  defp destination_attempts(destination),
    do: dynamic([e], (e.kind == "dns" and e.host == ^destination) or (e.host == "" and e.addr == ^destination))

  defp to_utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp to_utc(%DateTime{} = at), do: at

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Observed lookups add their name; observed connections to an address no
  # lookup named add the address. Denied traffic stays out: the policy
  # refused it, and a suggestion widens only what observe mode saw work.
  # The guest chooses the names it looks up, so one that no policy can hold,
  # or that a policy would read as a wildcard (`*.com`), is left out.
  defp suggestion(nil, _records), do: nil

  defp suggestion(egress, records) do
    own = for key <- ["cidrs", "domains"], value <- Map.get(egress, key, []), do: {key, value}
    observed = for %{verdict: "observed"} = record <- records, entry = observed_entry(record), do: entry
    entries = (own ++ observed) |> Enum.uniq() |> Enum.take(Egress.max_entries())

    %{
      "cidrs" => for({"cidrs", value} <- entries, do: value),
      "domains" => for({"domains", value} <- entries, do: value),
      "mode" => "enforce"
    }
  end

  # Checked once normalized: a policy trims ` *.com` to the wildcard.
  defp observed_entry(%{kind: "dns", host: host}) when is_binary(host) do
    case policy_entry("domains", host) do
      {"domains", "*" <> _} -> nil
      entry -> entry
    end
  end

  defp observed_entry(%{kind: "connection", host: nil, addr: addr}) when is_binary(addr),
    do: policy_entry("cidrs", addr <> "/32")

  defp observed_entry(_record), do: nil

  defp policy_entry(key, value) do
    case Egress.normalize(%{key => [value]}) do
      {:ok, %{^key => [normalized]}} -> {key, normalized}
      {:error, _message} -> nil
    end
  end
end
